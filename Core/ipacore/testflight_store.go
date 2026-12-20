package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/majd/ipatool/v2/internal/sap"
	"github.com/majd/ipatool/v2/internal/storeauth"
	howettplist "howett.net/plist"
)

// ---------------------------------------------------------------------------
// The TestFlight Store session.
//
// TestFlight's session/authenticate call refuses cookies minted for the
// regular App Store client: Apple checks which client application created
// the session behind the cookies, and answers "credentials for this app is
// invalid" when the cookies carry com.apple.AppStore credentials while
// TestFlight asks with them. The working clients therefore first log into
// Apple's native Store protocol as TestFlight itself — the Mac App Store
// login shape with X-Apple-Client-Application: com.apple.TestFlight — and
// hand exactly those cookies to the session call.
//
// This file implements that exchange, cross-checked against two independent
// working implementations (londek/ipadecrypt's LoginTestFlightStore and
// Re13orn/IPA-Decrypt's native store login):
//
//      GET  bag.xml?os=OS X&product=TestFlight   → authenticateAccount + SAP setup
//      POST authenticateAccount (plist, SAP-signed, credentialSource 5)
//           with the saved password token        → fresh cookies for .apple.com
//      POST testflight.apple.com/v1/session/authenticate with those cookies
//
// The store login reuses the password token the App Store sign-in saved, so
// the user never types their password again for TestFlight.
// ---------------------------------------------------------------------------

const (
	testFlightStoreSessionKey    = "tf-store-session"
	testFlightAccountAnisetteKey = "anisette.account"

	// Apple's native Mac Store authentication protocol. A generic agent is
	// rejected by both the Store and the session API.
	testFlightStoreUserAgent = "MacAppStore/3.0 TestFlight/4.4.0 (Macintosh; OS X 13.1; 22C65) AppleWebKit/8614.3.7.1.5 AMS/1 (dt:1)"

	testFlightBagEndpoint = "https://bag.itunes.apple.com/bag.xml?os=OS%20X&osVersion=13.1&deviceClass=Macintosh&product=TestFlight&productVersion=4.4.0&profile=Accounts&profileVersion=1&format=json"

	testFlightSAPVersion    = 200
	testFlightMaxRedirects  = 5
	testFlightStoreMaxAge   = 60 * 24 * time.Hour
	testFlightResponseLimit = 1 << 20
	testFlightAnisetteLimit = 1 << 20
)

// testFlightStoreSession holds the cookies minted for com.apple.TestFlight.
type testFlightStoreSession struct {
	DSID       string            `json:"dsid"`
	Storefront string            `json:"storefront"`
	Cookies    map[string]string `json:"cookies"`
	Created    time.Time         `json:"created"`
}

// ensureTestFlightStoreSession returns the saved com.apple.TestFlight store
// cookies, re-running the native store exchange when they are missing, stale
// or belong to a different Apple ID than the one now signed in.
func (c *core) ensureTestFlightStoreSession(ctx context.Context) (*testFlightStoreSession, error) {
	if saved := c.restoreTestFlightStoreSession(); saved != nil {
		return saved, nil
	}

	session, err := c.exchangeTestFlightStore(ctx)
	if err != nil {
		return nil, err
	}

	if saved, marshalErr := json.Marshal(session); marshalErr == nil {
		if setErr := c.keychain.Set(testFlightStoreSessionKey, saved); setErr != nil {
			logWarn("Could not persist the TestFlight store session: %v", setErr)
		}
	}

	logInfo("TestFlight: store session ready for this Apple ID (%d cookie(s))", len(session.Cookies))

	return session, nil
}

func (c *core) restoreTestFlightStoreSession() *testFlightStoreSession {
	data, err := c.keychain.Get(testFlightStoreSessionKey)
	if err != nil {
		return nil
	}

	var session testFlightStoreSession
	if err := json.Unmarshal(data, &session); err != nil {
		return nil
	}

	if session.DSID == "" || session.Storefront == "" || len(session.Cookies) == 0 {
		return nil
	}

	// A store session belongs to one Apple ID. When the user signed into a
	// different account, the old cookies would only earn the same
	// "credentials for this app is invalid" refusal, so re-mint them.
	account, err := c.account()
	if err != nil || account.DirectoryServicesID != session.DSID {
		return nil
	}

	if !session.Created.IsZero() && time.Since(session.Created) > testFlightStoreMaxAge {
		return nil
	}

	return &session
}

// exchangeTestFlightStore performs the native TestFlight store login.
func (c *core) exchangeTestFlightStore(ctx context.Context) (*testFlightStoreSession, error) {
	account, err := c.account()
	if err != nil {
		return nil, errNotSignedIn
	}

	dsid, err := strconv.ParseUint(account.DirectoryServicesID, 10, 64)
	if err != nil || dsid == 0 {
		return nil, errors.New("TestFlight needs a signed-in Apple ID with a numeric account ID")
	}

	if account.PasswordToken == "" && account.Password == "" {
		return nil, errors.New("TestFlight needs the Apple ID credentials from sign-in; sign in again and keep the password remembered")
	}

	config, err := c.fetchTestFlightBag(ctx)
	if err != nil {
		return nil, err
	}

	hardware, err := c.testFlightHardware6()
	if err != nil {
		return nil, err
	}

	guid := strings.ToUpper(hex.EncodeToString(hardware))

	anisette, err := c.testFlightAccountAnisette(ctx)
	if err != nil {
		return nil, err
	}

	// Primary attempt: the password token from the App Store sign-in, which
	// is exactly how Apple's own client re-authenticates silently.
	if account.PasswordToken != "" {
		session, exchangeErr := c.postTestFlightStoreLogin(ctx, config, anisette, hardware, guid, account.DirectoryServicesID, account.Email, account.PasswordToken, 5)
		if exchangeErr == nil {
			return session, nil
		}

		logWarn("TestFlight store login with the saved token failed: %v", exchangeErr)

		if !testFlightStoreLoginRejected(exchangeErr) || account.Password == "" {
			return nil, exchangeErr
		}
	}

	// Fallback: the remembered password, when the user kept it on device.
	logInfo("TestFlight: retrying the store login with the saved password")

	session, err := c.postTestFlightStoreLogin(ctx, config, anisette, hardware, guid, account.DirectoryServicesID, account.Email, account.Password, 2)
	if err != nil {
		return nil, err
	}

	return session, nil
}

// testFlightStoreLoginRejected reports whether Apple refused the credential
// itself (rather than the network or an unexpected answer), so the caller can
// decide whether a different credential is worth trying.
func testFlightStoreLoginRejected(err error) bool {
	var refused testFlightStoreLoginError

	return errors.As(err, &refused)
}

// testFlightStoreLoginError carries Apple's own message from a refused store
// login, so the interface can show the real cause.
type testFlightStoreLoginError struct {
	status          int
	failureType     string
	customerMessage string
}

func (e testFlightStoreLoginError) Error() string {
	detail := strings.TrimSpace(e.customerMessage)
	if detail == "" {
		detail = strings.TrimSpace(e.failureType)
	}

	if detail == "" {
		return fmt.Sprintf("Apple's store login returned HTTP %d", e.status)
	}

	return fmt.Sprintf("Apple's store login returned HTTP %d: %s", e.status, detail)
}

// fetchTestFlightBag loads TestFlight's own service bag and validates the
// signing endpoints it advertises. The bag is unsigned data from Apple's
// domain, so every endpoint is pinned before it is ever contacted.
func (c *core) fetchTestFlightBag(ctx context.Context) (sapConfig, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, testFlightBagEndpoint, nil)
	if err != nil {
		return sapConfig{}, err
	}

	request.Header.Set("Accept", "application/json, application/xml")
	request.Header.Set("User-Agent", testFlightStoreUserAgent)

	client := &http.Client{Timeout: 30 * time.Second}

	response, err := client.Do(request)
	if err != nil {
		return sapConfig{}, fmt.Errorf("fetch TestFlight bag: %w", err)
	}

	defer response.Body.Close()

	if response.StatusCode != http.StatusOK {
		return sapConfig{}, fmt.Errorf("fetch TestFlight bag: HTTP %d", response.StatusCode)
	}

	data, err := io.ReadAll(io.LimitReader(response.Body, testFlightResponseLimit))
	if err != nil {
		return sapConfig{}, fmt.Errorf("read TestFlight bag: %w", err)
	}

	config, err := parseTestFlightBag(data)
	if err != nil {
		return sapConfig{}, err
	}

	for _, endpoint := range []struct{ raw, host, path string }{
		{config.setupURL, "fpinit.itunes.apple.com", "/v1/signSapSetup/legacy"},
		{config.certificateURL, "s.mzstatic.com", "/sap/setupCert.plist"},
	} {
		parsed, parseErr := url.Parse(endpoint.raw)
		if parseErr != nil || parsed.Scheme != "https" || parsed.Host != endpoint.host ||
			parsed.Path != endpoint.path || parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" {
			return sapConfig{}, errors.New("untrusted TestFlight store signing endpoint")
		}
	}

	return config, nil
}

type sapConfig struct {
	authEndpoint   string
	setupURL       string
	certificateURL string
	version        uint64
}

func parseTestFlightBag(data []byte) (sapConfig, error) {
	var jsonBag struct {
		URLBag struct {
			AuthEndpoint string `json:"authenticateAccount"`
			SetupURL     string `json:"sign-sap-setup"`
			CertURL      string `json:"sign-sap-setup-cert"`
			SAPVersion   any    `json:"sign-sap-version"`
		} `json:"urlBag"`
	}

	config := sapConfig{}

	if err := json.Unmarshal(data, &jsonBag); err == nil && jsonBag.URLBag.AuthEndpoint != "" {
		config.authEndpoint = jsonBag.URLBag.AuthEndpoint
		config.setupURL = jsonBag.URLBag.SetupURL
		config.certificateURL = jsonBag.URLBag.CertURL
		config.version = uint64(testFlightNumber(jsonBag.URLBag.SAPVersion))
	} else {
		var plistBag struct {
			AuthEndpoint string `plist:"authenticateAccount,omitempty"`
			SetupURL     string `plist:"sign-sap-setup,omitempty"`
			CertURL      string `plist:"sign-sap-setup-cert,omitempty"`
			SAPVersion   string `plist:"sign-sap-version,omitempty"`
			Nested       struct {
				AuthEndpoint string `plist:"authenticateAccount,omitempty"`
				SetupURL     string `plist:"sign-sap-setup,omitempty"`
				CertURL      string `plist:"sign-sap-setup-cert,omitempty"`
				SAPVersion   string `plist:"sign-sap-version,omitempty"`
			} `plist:"urlBag,omitempty"`
		}
		if _, err := howettplist.Unmarshal(data, &plistBag); err != nil {
			return sapConfig{}, errors.New("decode TestFlight bag")
		}

		config.authEndpoint = firstNonEmpty(plistBag.Nested.AuthEndpoint, plistBag.AuthEndpoint)
		config.setupURL = firstNonEmpty(plistBag.Nested.SetupURL, plistBag.SetupURL)
		config.certificateURL = firstNonEmpty(plistBag.Nested.CertURL, plistBag.CertURL)

		version := firstNonEmpty(plistBag.Nested.SAPVersion, plistBag.SAPVersion)
		config.version, _ = strconv.ParseUint(version, 10, 64)
	}

	if config.authEndpoint == "" || config.setupURL == "" || config.certificateURL == "" {
		return sapConfig{}, errors.New("the TestFlight bag is missing its store login endpoints")
	}

	if config.version == 0 {
		config.version = testFlightSAPVersion
	}

	if config.version != testFlightSAPVersion {
		return sapConfig{}, fmt.Errorf("unsupported TestFlight SAP version %d", config.version)
	}

	if err := validateTestFlightStoreEndpoint(config.authEndpoint); err != nil {
		return sapConfig{}, err
	}

	return config, nil
}

func validateTestFlightStoreEndpoint(raw string) error {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Scheme != "https" || parsed.Host == "" || parsed.User != nil ||
		parsed.Fragment != "" || parsed.Opaque != "" || (parsed.Port() != "" && parsed.Port() != "443") {
		return errors.New("invalid TestFlight store endpoint")
	}

	host := strings.ToLower(parsed.Hostname())
	if host != "apple.com" && !strings.HasSuffix(host, ".apple.com") {
		return errors.New("invalid TestFlight store endpoint")
	}

	return nil
}

// testFlightAccountAnisette returns the machine anisette proof the native
// store login carries, keeping this identity's state separate from the store
// AMD provisioning the downloads use.
func (c *core) testFlightAccountAnisette(ctx context.Context) (map[string]string, error) {
	state, _ := c.keychain.Get(testFlightAccountAnisetteKey)

	client := &http.Client{Timeout: 60 * time.Second}

	headers, updated, err := storeauth.AnisetteHeaders(ctx, client, state)
	if err != nil {
		return nil, fmt.Errorf("device proof for the TestFlight store login failed: %w", err)
	}

	if setErr := c.keychain.Set(testFlightAccountAnisetteKey, updated); setErr != nil {
		logWarn("Could not persist the TestFlight anisette state: %v", setErr)
	}

	proof := make(map[string]string, len(headers))
	for key, values := range headers {
		if len(values) > 0 {
			proof[key] = values[0]
		}
	}

	return proof, nil
}

// postTestFlightStoreLogin runs the SAP-signed native store login for
// TestFlight, following the same redirects Apple's store client follows, and
// returns the session's storefront and cookies.
func (c *core) postTestFlightStoreLogin(
	ctx context.Context,
	config sapConfig,
	anisette map[string]string,
	hardware []byte,
	guid, dsid, email, credential string,
	credentialSource int,
) (*testFlightStoreSession, error) {
	signer, err := sap.NewSigner(ctx, sap.Config{
		SetupURL:       config.setupURL,
		CertificateURL: config.certificateURL,
		Version:        uint32(config.version),
		HardwareID:     hardware,
	})
	if err != nil {
		return nil, fmt.Errorf("create TestFlight store signer: %w", err)
	}

	defer func() { _ = signer.Close() }()

	body, err := howettplist.Marshal(map[string]any{
		"createSession":          true,
		"credentialSource":       credentialSource,
		"guid":                   guid,
		"isSilentAuthentication": false,
		"password":               credential,
		"rmp":                    "0",
		"appleId":                email,
		"deviceOffersCheck":      "true",
		"passwordSettings":       map[string]string{"free": "always", "paid": "always"},
	}, howettplist.XMLFormat)
	if err != nil {
		return nil, errors.New("encode TestFlight store login")
	}

	jar, err := cookiejar.New(nil)
	if err != nil {
		return nil, err
	}

	client := &http.Client{
		Timeout: 60 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}

	endpoint := config.authEndpoint

	for attempt := 0; attempt < testFlightMaxRedirects; attempt++ {
		request, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
		if err != nil {
			return nil, err
		}

		request.Header.Set("Content-Type", "application/x-apple-plist")
		request.Header.Set("User-Agent", testFlightStoreUserAgent)
		request.Header.Set("X-Apple-Client-Application", "com.apple.TestFlight")
		request.Header.Set("X-Apple-Tz", "0")

		// Each attempt signs again: the SAP signature is time-bound, so a
		// signature taken before a redirect can already be stale.
		signature, err := signer.Sign(body)
		if err != nil {
			return nil, fmt.Errorf("sign the TestFlight store login: %w", err)
		}

		request.Header.Set("X-Apple-ActionSignature", base64.StdEncoding.EncodeToString(signature))

		for key, value := range anisette {
			request.Header.Set(key, value)
		}

		proof, err := c.storeAMDProof(ctx, endpoint)
		if err != nil {
			return nil, fmt.Errorf("device proof for the TestFlight store login failed: %w", err)
		}

		for key, value := range proof {
			request.Header.Set(key, value)
		}

		response, err := client.Do(request)
		if err != nil {
			return nil, fmt.Errorf("authenticate the TestFlight store: %w", err)
		}

		if response.StatusCode == http.StatusFound || response.StatusCode == http.StatusTemporaryRedirect {
			location := strings.TrimSpace(response.Header.Get("Location"))
			response.Body.Close()

			next, resolveErr := resolveTestFlightStoreRedirect(endpoint, location)
			if resolveErr != nil {
				return nil, resolveErr
			}

			endpoint = next

			continue
		}

		data, readErr := io.ReadAll(io.LimitReader(response.Body, testFlightResponseLimit+1))
		response.Body.Close()

		if readErr != nil {
			return nil, fmt.Errorf("read the TestFlight store answer: %w", readErr)
		}

		if response.StatusCode != http.StatusOK || len(data) > testFlightResponseLimit {
			return nil, fmt.Errorf("the TestFlight store returned HTTP %d", response.StatusCode)
		}

		if err := validateTestFlightStoreLogin(data, dsid); err != nil {
			return nil, err
		}

		storefront := response.Header.Get("X-Set-Apple-Store-Front")
		if storefront == "" {
			storefront = response.Header.Get("X-Apple-Store-Front")
		}

		if storefront == "" || strings.ContainsAny(storefront, "\r\n") {
			return nil, errors.New("the TestFlight store login returned no storefront")
		}

		root, _ := url.Parse("https://apple.com/")

		cookies := make(map[string]string)
		for _, cookie := range jar.Cookies(root) {
			if cookie.Name == "" || cookie.Value == "" || strings.ContainsAny(cookie.Name, "\r\n") {
				continue
			}

			cookies[cookie.Name] = cookie.Value
		}

		if len(cookies) == 0 {
			return nil, errors.New("the TestFlight store login returned no session cookies")
		}

		return &testFlightStoreSession{
			DSID:       dsid,
			Storefront: storefront,
			Cookies:    cookies,
			Created:    time.Now(),
		}, nil
	}

	return nil, errors.New("the TestFlight store login redirected too many times")
}

func resolveTestFlightStoreRedirect(endpoint, location string) (string, error) {
	if strings.TrimSpace(location) == "" {
		return "", errors.New("the TestFlight store login redirected without a destination")
	}

	base, err := url.Parse(endpoint)
	if err != nil {
		return "", errors.New("invalid redirect base URL")
	}

	reference, err := url.Parse(strings.TrimSpace(location))
	if err != nil {
		return "", errors.New("invalid redirect location")
	}

	destination := base.ResolveReference(reference).String()
	if err := validateTestFlightStoreEndpoint(destination); err != nil {
		return "", fmt.Errorf("redirect: %w", err)
	}

	return destination, nil
}

func validateTestFlightStoreLogin(data []byte, dsid string) error {
	var result struct {
		Status        *int   `plist:"status"`
		DSID          string `plist:"dsPersonId"`
		PasswordToken string `plist:"passwordToken"`
		FailureType   string `plist:"failureType,omitempty"`
		CustomerMsg   string `plist:"customerMessage,omitempty"`
	}

	if _, err := howettplist.Unmarshal(data, &result); err != nil {
		return testFlightStoreLoginError{failureType: "undecodable", customerMessage: "Apple's store login answer could not be read"}
	}

	if result.Status != nil && *result.Status != 0 {
		return testFlightStoreLoginError{
			failureType:     result.FailureType,
			customerMessage: result.CustomerMsg,
		}
	}

	if result.Status == nil {
		return testFlightStoreLoginError{failureType: result.FailureType, customerMessage: result.CustomerMsg}
	}

	if result.DSID != dsid || result.PasswordToken == "" {
		return testFlightStoreLoginError{failureType: "mismatch", customerMessage: "the store login did not match this Apple ID"}
	}

	return nil
}
