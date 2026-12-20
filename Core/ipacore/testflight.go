package main

import (
        "bytes"
        "context"
        "crypto/rand"
        "crypto/sha1" //nolint:gosec // TestFlight's protocol requires SHA-1.
        "encoding/base64"
        "encoding/hex"
        "encoding/json"
        "errors"
        "fmt"
        "io"
        "net"
        "net/http"
        "net/url"
        "os"
        "path/filepath"
        "strconv"
        "strings"
        "sync"
        "time"

        "github.com/majd/ipatool/v2/internal/sap/assets"
        "github.com/majd/ipatool/v2/internal/sap/machine"
        "github.com/majd/ipatool/v2/internal/storeauth"
        "github.com/majd/ipatool/v2/pkg/appstore"
        "howett.net/plist"
)

// ---------------------------------------------------------------------------
// The TestFlight service protocol.
//
// Everything here mirrors what the official TestFlight client puts on the
// wire, cross-checked against three independent working implementations
// (londek/ipadecrypt, mengangs/ipadn and the duo-updater session replay):
//
//      POST /v1/session/authenticate                       → sessionId + accountId
//      GET  /v3/accounts/{account}/ru/{code}               → public-link preview
//      PUT  /v3/accounts/{account}/ru/{code}               → join (userAction=ACCEPTED)
//      GET  /v4/accounts/{account}/apps?allDetailsCount=…  → enrolled-beta catalog
//      GET  /v3/accounts/{account}/apps?allDetailsCount=…  → per-app build details
//      POST /v2/accounts/{account}/apps/{app}/builds/{b}/install → FairPlay ticket
//
// Signed calls carry X-Session-Id, X-Request-Id and
// X-Session-Digest = SHA1(sessionId + requestId + dsid + salt), plus the same
// Store AMD proof (X-Apple-AMD / X-Apple-AMD-M) the App Store downloads use.
// ---------------------------------------------------------------------------

const (
        testFlightOrigin      = "https://testflight.apple.com"
        testFlightDeviceModel = "iPhone19,4"
        testFlightAgent       = "Oasis/4.4.1 iOS/27.2.1 model/" + testFlightDeviceModel

        // Digest salt. Verified against TFAuthSessionInfo in TestFlightServices
        // 4.4.1; both independent implementations pin the identical string.
        testFlightDigestSalt = "LWzxL71nAUJTbK9X54DDQU5KC6oTcBFuibEJXIZglPRkhCSmh68PREebiNDZXctOKXpIcOfbnndI2FjMveKfRYOLPfYFRTgua1vg"

        testFlightSessionKeychainKey = "tf-session"
        testFlightUDIDKeychainKey    = "tf-udid20"
)

// Public-link statuses Apple answers with for a /ru/ resolve.
const (
        testFlightStatusOpen       = "OPEN"
        testFlightStatusFull       = "FULL"
        testFlightStatusDisabled   = "DISABLED"
        testFlightStatusNoBuilds   = "NO_BUILDS"
        testFlightStatusWithdrawn  = "WITHDRAWN"
        testFlightStatusMissingApp = "MISSING_APP"
        testFlightStatusInvalid    = "INVALID"
)

// errTestFlightSession marks a signed call the service refused because the
// session is gone; the caller re-authenticates once and retries.
var errTestFlightSession = errors.New("TestFlight session expired")

// testFlightSession is the authenticated server session. AccountID is
// TestFlight's own account UUID — not the Store DSID — and keys every
// account-scoped path.
type testFlightSession struct {
        SessionID string `json:"sessionId"`
        AccountID string `json:"accountId"`
        DSID      string `json:"dsid"`
}

// tfClient holds the live TestFlight state for the running core.
type tfClient struct {
        mu       sync.Mutex
        session  *testFlightSession
        amd      *storeauth.StoreAMDSession
        amdState []byte
}

func (c *core) testflight() *tfClient {
        if c.tf == nil {
                c.tf = &tfClient{}
        }

        return c.tf
}

// The os/path shims keep the TestFlight code independent of direct package
// calls, mirroring store.go's injected file access.
var (
        filepathIsAbs = func(path string) bool { return filepath.IsAbs(path) }
        filepathBase  = filepath.Base
        osMkdirAll    = func(path string) error { return os.MkdirAll(path, 0o755) }
        osStat        = os.Stat
        osCreateTemp  = os.CreateTemp
        osRemove      = os.Remove
        osRename      = os.Rename
        netParseMAC   = net.ParseMAC

        appstoreAnisetteKey = "anisette-v4"
)

func fileExists(path string) bool {
        info, err := osStat(path)

        return err == nil && !info.IsDir()
}

// ---------------------------------------------------------------------------
// Core method surface (called from Swift through StoreCore.call)
// ---------------------------------------------------------------------------

// testFlightResolveArgs carries the pasted invite code or full join URL.
type testFlightResolveArgs struct {
        Code string `json:"code"`
}

// testFlightPlatform summarises one platform entry of a link preview.
type testFlightPlatform struct {
        Compatible bool   `json:"compatible"`
        Message    string `json:"message,omitempty"`
}

// testFlightPreview is the answer for a public link before joining.
type testFlightPreview struct {
        Code                 string               `json:"code"`
        Status               string               `json:"status"`
        AppID                int64                `json:"appId"`
        Name                 string               `json:"name"`
        Developer            string               `json:"developer,omitempty"`
        Compatible           bool                 `json:"compatible"`
        CompatibilityMessage string               `json:"compatibilityMessage,omitempty"`
        Platforms            []testFlightPlatform `json:"platforms,omitempty"`
}

// testFlightBuild is the active build of an enrolled beta.
type testFlightBuild struct {
        BuildID      int64  `json:"buildId"`
        ShortVersion string `json:"shortVersion"`
        BuildVersion string `json:"buildVersion"`
        Expiration   string `json:"expiration,omitempty"`
        ReleaseDate  string `json:"releaseDate,omitempty"`
        FileSize     int64  `json:"fileSize,omitempty"`
        WhatsNew     string `json:"whatsNew,omitempty"`
        Compatible   *bool  `json:"compatible,omitempty"`
}

// testFlightApp is one enrolled beta, matching the official app's list rows.
type testFlightApp struct {
        AppID      int64           `json:"appId"`
        Name       string          `json:"name"`
        BundleID   string          `json:"bundleId,omitempty"`
        Developer  string          `json:"developer,omitempty"`
        Status     string          `json:"status"` // testing | previouslyTested
        Build      *testFlightBuild `json:"build,omitempty"`
}

// testFlightResolve resolves a public invite code (or full /join/ URL) into
// the beta it points at, without joining anything.
func (c *core) testflightResolve(ctx context.Context, args testFlightResolveArgs) (any, error) {
        code, err := parseTestFlightCode(args.Code)
        if err != nil {
                return nil, err
        }

        session, err := c.ensureTestFlightSession(ctx)
        if err != nil {
                return nil, err
        }

        preview, err := c.resolveTestFlightLink(ctx, session, code)
        if err != nil {
                return nil, err
        }

        logInfo("TestFlight invite %s: %s (%s)", code, preview.Name, preview.Status)

        return preview, nil
}

// testFlightJoin resolves the link and accepts it with the signed-in Apple
// ID, then fetches the beta's active build so the UI can list it at once.
func (c *core) testflightJoin(ctx context.Context, args testFlightResolveArgs) (any, error) {
        code, err := parseTestFlightCode(args.Code)
        if err != nil {
                return nil, err
        }

        session, err := c.ensureTestFlightSession(ctx)
        if err != nil {
                return nil, err
        }

        preview, err := c.resolveTestFlightLink(ctx, session, code)
        if err != nil {
                return nil, err
        }

        switch preview.Status {
        case testFlightStatusOpen, "":
                // Joinable; fall through to the accept call.
        case testFlightStatusFull:
                return nil, fmt.Errorf("%s is full: this beta has no tester slots left right now", preview.Name)
        case testFlightStatusDisabled:
                return nil, fmt.Errorf("%s is not accepting new testers at the moment", preview.Name)
        case testFlightStatusNoBuilds:
                return nil, fmt.Errorf("%s has no available builds to test right now", preview.Name)
        case testFlightStatusWithdrawn, testFlightStatusMissingApp:
                return nil, fmt.Errorf("%s is no longer available on TestFlight", preview.Name)
        case testFlightStatusInvalid:
                return nil, fmt.Errorf("%q is not a valid TestFlight invite code", code)
        default:
                return nil, fmt.Errorf("this beta cannot be joined right now (%s)", preview.Status)
        }

        if preview.AppID <= 0 {
                return nil, errors.New("Apple answered without an app ID for this invite")
        }

        body := map[string]string{"userAction": "ACCEPTED"}
        _, err = c.tfCall(ctx, session, http.MethodPut,
                "/v3/accounts/"+session.AccountID+"/ru/"+url.PathEscape(code), body)
        if err != nil {
                return nil, fmt.Errorf("joining %s failed: %w", preview.Name, err)
        }

        logInfo("TestFlight: joined %s (app %d) with this Apple ID", preview.Name, preview.AppID)

        detail := c.testFlightAppDetail(ctx, session, preview.AppID)
        if detail == nil {
                // The join succeeded; the detail fetch is only a convenience.
                return testFlightApp{
                        AppID:     preview.AppID,
                        Name:      preview.Name,
                        Developer: preview.Developer,
                        Status:    "testing",
                }, nil
        }

        return detail, nil
}

// testFlightApps lists the betas the signed-in Apple ID is enrolled in, with
// their active builds, newest first.
func (c *core) testflightApps(ctx context.Context) (any, error) {
        session, err := c.ensureTestFlightSession(ctx)
        if err != nil {
                return nil, err
        }

        catalogData, err := c.tfCall(ctx, session, http.MethodGet,
                "/v4/accounts/"+session.AccountID+"/apps?allDetailsCount=10000", nil)
        if err != nil {
                return nil, err
        }

        type catalogApp struct {
                AppID      any    `json:"appAdamId"`
                Name       string `json:"name"`
                BundleID   string `json:"bundleId"`
                Provider   string `json:"providerName"`
                Developer  string `json:"developerName"`
                Previously bool   `json:"previouslyTested"`
        }

        var catalog struct {
                Data struct {
                        Apps []catalogApp `json:"apps"`
                } `json:"data"`
                Apps []catalogApp `json:"apps"`
        }
        if err := json.Unmarshal(catalogData, &catalog); err != nil {
                return nil, fmt.Errorf("TestFlight catalog was not in the expected shape: %w", err)
        }

        catalogApps := catalog.Data.Apps
        if len(catalogApps) == 0 {
                catalogApps = catalog.Apps
        }

        detailsData, err := c.tfCall(ctx, session, http.MethodGet,
                "/v3/accounts/"+session.AccountID+"/apps?allDetailsCount=10000", nil)
        if err != nil {
                return nil, err
        }

        type detailItem map[string]any

        var details struct {
                Data json.RawMessage `json:"data"`
        }
        if err := json.Unmarshal(detailsData, &details); err != nil {
                return nil, fmt.Errorf("TestFlight details were not in the expected shape: %w", err)
        }

        var detailItems []detailItem
        if err := json.Unmarshal(details.Data, &detailItems); err != nil {
                // The bulk details answer wraps the array in an object on some
                // service versions; unwrap and retry once.
                var wrapped struct {
                        Apps []detailItem `json:"apps"`
                }
                if wrapErr := json.Unmarshal(details.Data, &wrapped); wrapErr == nil {
                        detailItems = wrapped.Apps
                }
        }

        detailsByID := map[int64]detailItem{}
        for _, item := range detailItems {
                if id := testFlightNumber(item["appAdamId"]); id > 0 {
                        detailsByID[id] = item
                }
        }

        apps := make([]testFlightApp, 0, len(catalogApps))
        // Iterate the same slice the fallback picked above: some service
        // versions answer {"apps":[…]} without the {"data":…} wrapper, and
        // dropping that shape silently emptied the whole tab.
        for _, entry := range catalogApps {
                id := testFlightNumber(entry.AppID)
                if id <= 0 {
                        continue
                }

                app := testFlightApp{
                        AppID:     id,
                        Name:      entry.Name,
                        BundleID:  entry.BundleID,
                        Developer: firstNonEmpty(entry.Provider, entry.Developer),
                        Status:    "testing",
                }
                if entry.Previously {
                        app.Status = "previouslyTested"
                }

                if item, ok := detailsByID[id]; ok {
                        if name := testFlightString(item, "name"); name != "" {
                                app.Name = name
                        }
                        if bundle := testFlightString(item, "bundleId"); bundle != "" {
                                app.BundleID = bundle
                        }
                        if developer := firstNonEmpty(testFlightString(item, "providerName"), testFlightString(item, "developerName")); developer != "" {
                                app.Developer = developer
                        }
                        if item["previouslyTested"] == true {
                                app.Status = "previouslyTested"
                        }

                        app.Build = pickTestFlightBuild(item)
                        if app.Build == nil {
                                // No active build on any platform: the beta belongs in the
                                // previously-tested group even when the catalog still lists it.
                                app.Status = "previouslyTested"
                        }
                } else if app.Status == "testing" {
                        app.Status = "previouslyTested"
                }

                if app.Name == "" {
                        app.Name = strconv.FormatInt(id, 10)
                }

                apps = append(apps, app)
        }

        logInfo("TestFlight: %d enrolled beta(s)", len(apps))

        return struct {
                Apps []testFlightApp `json:"apps"`
        }{Apps: apps}, nil
}

// testFlightDownloadArgs picks the build to bring down.
type testFlightDownloadArgs struct {
        AppID           int64  `json:"appId"`
        BuildID         int64  `json:"buildId"`
        OutputDirectory string `json:"outputDirectory"`
}

// testflightDownload authorises a build for this device, streams the
// FairPlay package from Apple's CDN, writes the licence (sinf) into the IPA
// and returns the finished file — the same result shape as a store download,
// so the app's existing installer handles it unchanged.
func (c *core) testflightDownload(ctx context.Context, op int64, args testFlightDownloadArgs) (any, error) {
        if args.OutputDirectory == "" || !filepathIsAbs(args.OutputDirectory) {
                return nil, errors.New("output directory must be an absolute path")
        }

        if err := osMkdirAll(args.OutputDirectory); err != nil {
                return nil, fmt.Errorf("create output directory: %w", err)
        }

        if args.AppID <= 0 || args.BuildID <= 0 {
                return nil, errors.New("a TestFlight download needs an app ID and a build ID")
        }

        session, err := c.ensureTestFlightSession(ctx)
        if err != nil {
                return nil, err
        }

        udid, err := c.testFlightUDID()
        if err != nil {
                return nil, err
        }

        operations.setPhase(op, "preparing")

        ticket, err := c.authoriseTestFlightDownload(ctx, session, args.AppID, args.BuildID, udid)
        if err != nil {
                return nil, err
        }

        operations.setPhase(op, "downloading")

        target, err := c.fetchTestFlightPackage(ctx, op, ticket, args.OutputDirectory)
        if err != nil {
                return nil, err
        }

        operations.setPhase(op, "finishing")

        if len(ticket.sinfs) > 0 {
                logInfo("TestFlight: writing %d licence file(s) into the IPA", len(ticket.sinfs))

                if err := c.store.ReplicateSinf(appstore.ReplicateSinfInput{Sinfs: ticket.sinfs, PackagePath: target}); err != nil {
                        return nil, fmt.Errorf("write app licence into package: %w", err)
                }
        }

        info, err := readBundleInfo(target)
        if err != nil {
                return nil, fmt.Errorf("validate TestFlight IPA: %w", err)
        }

        if ticket.frameworkBundleID != "" && info.BundleID != "" && info.BundleID != ticket.frameworkBundleID {
                return nil, errors.New("downloaded IPA is not the build Apple authorised")
        }

        if stat, statErr := osStat(target); statErr == nil {
                logInfo("TestFlight: downloaded %s (%s)", filepathBase(target), megabytes(stat.Size()))
        }

        result := downloadResult{
                Path:           target,
                BundleID:       info.BundleID,
                DisplayVersion: info.Version,
                Build:          info.Build,
                Name:           info.Name,
        }

        if result.BundleID == "" {
                result.BundleID = ticket.frameworkBundleID
        }
        if result.DisplayVersion == "" {
                result.DisplayVersion = ticket.frameworkVersion
                result.Build = ticket.frameworkBuild
        }
        if result.Name == "" {
                result.Name = ticket.appName
        }

        return result, nil
}

// ---------------------------------------------------------------------------
// Session
// ---------------------------------------------------------------------------

// ensureTestFlightSession returns a live session, authenticating (or
// re-authenticating once after a 401) as needed.
func (c *core) ensureTestFlightSession(ctx context.Context) (*testFlightSession, error) {
        if session := c.testflight().cachedSession(); session != nil {
                return session, nil
        }

        if restored := c.testflight().restoreSavedSession(c.keychain); restored != nil {
                c.testflight().setSession(restored)

                // A restored session may be stale; the first signed call refreshes
                // it via the 401 retry path.
                return restored, nil
        }

        return c.authenticateTestFlight(ctx)
}

func (t *tfClient) cachedSession() *testFlightSession {
        t.mu.Lock()
        defer t.mu.Unlock()

        return t.session
}

func (t *tfClient) setSession(session *testFlightSession) {
        t.mu.Lock()
        defer t.mu.Unlock()

        t.session = session
}

func (t *tfClient) restoreSavedSession(keychain *fileKeychain) *testFlightSession {
        data, err := keychain.Get(testFlightSessionKeychainKey)
        if err != nil {
                return nil
        }

        var session testFlightSession
        if err := json.Unmarshal(data, &session); err != nil {
                return nil
        }

        if session.SessionID == "" || session.AccountID == "" || session.DSID == "" {
                return nil
        }

        return &session
}

// authenticateTestFlight creates a TestFlight session from the signed-in
// store account: its cookies, storefront and a fresh Store AMD proof.
func (c *core) authenticateTestFlight(ctx context.Context) (*testFlightSession, error) {
        account, err := c.account()
        if err != nil {
                return nil, errNotSignedIn
        }

        dsid, err := strconv.ParseUint(account.DirectoryServicesID, 10, 64)
        if err != nil || dsid == 0 {
                return nil, errors.New("TestFlight needs a signed-in Apple ID with a numeric account ID")
        }

        cookies := c.testFlightStoreCookies()
        if len(cookies) == 0 {
                return nil, errors.New("the Apple ID session has no cookies; sign in again")
        }

        endpoint := testFlightOrigin + "/v1/session/authenticate"

        proof, err := c.storeAMDProof(ctx, endpoint)
        if err != nil {
                return nil, fmt.Errorf("device proof for TestFlight failed: %w", err)
        }

        vendor := make([]byte, 16)
        if _, err := rand.Read(vendor); err != nil {
                return nil, fmt.Errorf("create device vendor ID: %w", err)
        }

        vendor[6] = (vendor[6] & 0x0f) | 0x40
        vendor[8] = (vendor[8] & 0x3f) | 0x80

        vendorUUID := formatUUID(vendor)

        body := map[string]any{
                "deviceModel":         testFlightDeviceModel,
                "deviceName":          "PancakeRestore",
                "dsId":                json.Number(strconv.FormatUint(dsid, 10)),
                "deviceVendorId":      vendorUUID,
                "storeFrontIdentifier": strings.Split(account.StoreFront, ",")[0],
                "storeCookies":        cookies,
        }

        payload, err := json.Marshal(body)
        if err != nil {
                return nil, err
        }

        request, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(payload))
        if err != nil {
                return nil, err
        }

        request.Header.Set("Content-Type", "application/json")
        request.Header.Set("Accept", "application/json")
        request.Header.Set("Accept-Language", "en-US")
        request.Header.Set("User-Agent", testFlightAgent)
        request.Header.Set("X-Apple-Store-Front", account.StoreFront)
        request.Header.Set("X-Apple-Device-Model", testFlightDeviceModel)
        request.Header.Set("X-Apple-TA-Device", testFlightDeviceModel)
        request.Header.Set("X-Apple-TestFlight-iOS", "0")
        for key, value := range proof {
                request.Header.Set(key, value)
        }

        logInfo("TestFlight: creating a session for this Apple ID")

        data, status, err := doTestFlightRequest(ctx, request)
        if err != nil {
                return nil, err
        }

        if status != http.StatusOK {
                message := testFlightErrorMessage(data)
                if message == "" {
                        message = fmt.Sprintf("HTTP %d", status)
                }

                return nil, fmt.Errorf("TestFlight sign-in was refused: %s", message)
        }

        var answer struct {
                Data struct {
                        SessionID string `json:"sessionId"`
                        AccountID string `json:"accountId"`
                } `json:"data"`
        }
        if err := json.Unmarshal(data, &answer); err != nil {
                return nil, fmt.Errorf("TestFlight session answer was not in the expected shape: %w", err)
        }

        if answer.Data.SessionID == "" || answer.Data.AccountID == "" {
                return nil, errors.New("TestFlight sign-in returned no session")
        }

        session := &testFlightSession{
                SessionID: answer.Data.SessionID,
                AccountID: answer.Data.AccountID,
                DSID:      strconv.FormatUint(dsid, 10),
        }

        c.testflight().setSession(session)

        if saved, marshalErr := json.Marshal(session); marshalErr == nil {
                if setErr := c.keychain.Set(testFlightSessionKeychainKey, saved); setErr != nil {
                        logWarn("Could not persist the TestFlight session: %v", setErr)
                }
        }

        logInfo("TestFlight: session ready")

        return session, nil
}

// testFlightStoreCookies collects the Apple ID session cookies the
// authenticate call forwards in its body.
func (c *core) testFlightStoreCookies() map[string]string {
        cookies := map[string]string{}

        hosts := []string{
                "https://testflight.apple.com/",
                "https://buy.itunes.apple.com/",
                "https://idmsa.apple.com/",
        }

        for _, host := range hosts {
                parsed, err := url.Parse(host)
                if err != nil {
                        continue
                }

                for _, cookie := range c.jar.Cookies(parsed) {
                        name := strings.ToLower(cookie.Name)
                        if name == "" || cookie.Value == "" {
                                continue
                        }

                        // Prefer canonical cookie names over any variant that leaked
                        // through with a different case.
                        if _, exists := cookies[cookie.Name]; exists && cookie.Name != "myacinfo" && cookie.Name != "dssid2" {
                                continue
                        }

                        cookies[cookie.Name] = cookie.Value
                }
        }

        return cookies
}

// testFlightUDID returns the stable 20-byte device identifier (40 hex chars)
// the install call binds the download to.
func (c *core) testFlightUDID() (string, error) {
        if data, err := c.keychain.Get(testFlightUDIDKeychainKey); err == nil {
                value := strings.TrimSpace(string(data))
                if len(value) == 40 && !strings.ContainsAny(value, "\r\n") {
                        return value, nil
                }
        }

        raw := make([]byte, 20)
        if _, err := rand.Read(raw); err != nil {
                return "", fmt.Errorf("create device identifier: %w", err)
        }

        value := hex.EncodeToString(raw)
        if err := c.keychain.Set(testFlightUDIDKeychainKey, []byte(value)); err != nil {
                return "", fmt.Errorf("save device identifier: %w", err)
        }

        return value, nil
}

// ---------------------------------------------------------------------------
// Signed transport
// ---------------------------------------------------------------------------

// tfCall performs a signed TestFlight call, retrying once after a fresh
// authentication when the service says the session is gone.
func (c *core) tfCall(ctx context.Context, session *testFlightSession, method, path string, payload any) (json.RawMessage, error) {
        data, err := c.tfCallOnce(ctx, session, method, path, payload)
        if !errors.Is(err, errTestFlightSession) {
                return data, err
        }

        logInfo("TestFlight: session expired, signing in again")

        fresh, authErr := c.authenticateTestFlight(ctx)
        if authErr != nil {
                return nil, authErr
        }

        return c.tfCallOnce(ctx, fresh, method, path, payload)
}

func (c *core) tfCallOnce(ctx context.Context, session *testFlightSession, method, path string, payload any) (json.RawMessage, error) {
        dsid, err := strconv.ParseUint(session.DSID, 10, 64)
        if err != nil || dsid == 0 {
                return nil, errors.New("TestFlight session carries no account ID")
        }

        endpoint := testFlightOrigin + path

        var body []byte
        if payload != nil {
                body, err = json.Marshal(payload)
                if err != nil {
                        return nil, err
                }
        }

        request, err := http.NewRequestWithContext(ctx, method, endpoint, bytes.NewReader(body))
        if err != nil {
                return nil, err
        }

        requestID := strings.ToUpper(newTestFlightUUID())

        request.Header.Set("Accept", "application/json")
        request.Header.Set("Content-Type", "application/json")
        request.Header.Set("Accept-Language", "en-US")
        request.Header.Set("User-Agent", testFlightAgent)
        request.Header.Set("X-Apple-Device-Model", testFlightDeviceModel)
        request.Header.Set("X-Apple-TA-Device", testFlightDeviceModel)
        request.Header.Set("X-Session-Id", session.SessionID)
        request.Header.Set("X-Request-Id", requestID)
        request.Header.Set("X-Session-Digest", testFlightDigest(session.SessionID, requestID, session.DSID))

        proof, err := c.storeAMDProof(ctx, endpoint)
        if err != nil {
                return nil, fmt.Errorf("device proof for TestFlight failed: %w", err)
        }

        for key, value := range proof {
                request.Header.Set(key, value)
        }

        data, status, err := doTestFlightRequest(ctx, request)
        if err != nil {
                return nil, err
        }

        switch {
        case status == http.StatusUnauthorized || status == http.StatusForbidden:
                c.testflight().setSession(nil)
                _ = c.keychain.Remove(testFlightSessionKeychainKey)
                return nil, errTestFlightSession
        case status < 200 || status >= 300:
                message := testFlightErrorMessage(data)
                if message == "" {
                        message = fmt.Sprintf("HTTP %d", status)
                }

                return nil, errors.New(message)
        }

        var envelope struct {
                Data json.RawMessage `json:"data"`
        }
        if err := json.Unmarshal(data, &envelope); err != nil {
                return nil, fmt.Errorf("TestFlight answer was not in the expected shape: %w", err)
        }

        if len(envelope.Data) == 0 || bytes.Equal(bytes.TrimSpace(envelope.Data), []byte("null")) {
                return []byte("{}"), nil
        }

        return envelope.Data, nil
}

func doTestFlightRequest(ctx context.Context, request *http.Request) ([]byte, int, error) {
        client := &http.Client{
                Timeout: 60 * time.Second,
                CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
                        return http.ErrUseLastResponse
                },
        }

        response, err := client.Do(request)
        if err != nil {
                return nil, 0, fmt.Errorf("TestFlight request did not complete: %w", err)
        }

        defer response.Body.Close()

        data, err := io.ReadAll(io.LimitReader(response.Body, 32<<20))
        if err != nil {
                return nil, response.StatusCode, fmt.Errorf("read TestFlight answer: %w", err)
        }

        return data, response.StatusCode, nil
}

// testFlightErrorMessage extracts Apple's human message out of an error
// envelope: {"data":null,"messages":[{"message":"…","messageType":"ERROR"}]}.
func testFlightErrorMessage(data []byte) string {
        var envelope struct {
                Messages []struct {
                        Message     string `json:"message"`
                        MessageType string `json:"messageType"`
                } `json:"messages"`
        }

        if err := json.Unmarshal(data, &envelope); err != nil {
                return ""
        }

        for _, message := range envelope.Messages {
                if strings.EqualFold(message.MessageType, "ERROR") && message.Message != "" {
                        return message.Message
                }
        }

        for _, message := range envelope.Messages {
                if message.Message != "" {
                        return message.Message
                }
        }

        return ""
}

func testFlightDigest(sessionID, requestID, dsid string) string {
        material := sessionID + requestID + dsid + testFlightDigestSalt
        sum := sha1.Sum([]byte(material))

        return hex.EncodeToString(sum[:])
}

func newTestFlightUUID() string {
        raw := make([]byte, 16)
        if _, err := rand.Read(raw); err != nil {
                return strings.ToUpper(fmt.Sprintf("%08x-xxxx-4xxx-yxxx-xxxxxxxxxxxx", time.Now().UnixNano()))
        }

        raw[6] = (raw[6] & 0x0f) | 0x40
        raw[8] = (raw[8] & 0x3f) | 0x80

        return formatUUID(raw)
}

func formatUUID(raw []byte) string {
        encoded := hex.EncodeToString(raw)
        return strings.ToUpper(encoded[0:8] + "-" + encoded[8:12] + "-" + encoded[12:16] + "-" + encoded[16:20] + "-" + encoded[20:32])
}

// ---------------------------------------------------------------------------
// Store AMD proof (X-Apple-AMD / X-Apple-AMD-M)
// ---------------------------------------------------------------------------

// storeAMDProof computes the machine proof for one TestFlight endpoint,
// keeping the emulated AMD runtime warm across calls.
func (c *core) storeAMDProof(ctx context.Context, endpoint string) (map[string]string, error) {
        tf := c.testflight()

        tf.mu.Lock()
        defer tf.mu.Unlock()

        hardware, err := c.testFlightHardware6()
        if err != nil {
                return nil, err
        }

        if len(tf.amdState) == 0 {
                state, err := c.keychain.Get(appstoreAnisetteKey)
                if err == nil && len(state) > 0 {
                        tf.amdState = state
                }
        }

        if len(tf.amdState) == 0 {
                return nil, errors.New("no device provisioning found; sign in again")
        }

        if tf.amd != nil {
                headers, state, err := tf.amd.Headers(endpoint, hardware)
                if err == nil {
                        tf.amdState = state
                        _ = c.keychain.Set(appstoreAnisetteKey, state)

                        return headers, nil
                }

                _ = tf.amd.Close()
                tf.amd = nil
        }

        session, err := storeauth.OpenStoreAMDSession(ctx, tf.amdState)
        if err != nil {
                return nil, err
        }

        tf.amd = session

        headers, state, err := session.Headers(endpoint, hardware)
        if err != nil {
                _ = session.Close()
                tf.amd = nil

                return nil, err
        }

        tf.amdState = state
        _ = c.keychain.Set(appstoreAnisetteKey, state)

        return headers, nil
}

func (c *core) testFlightHardware6() ([]byte, error) {
        address, err := c.machine.MacAddress()
        if err != nil {
                return nil, fmt.Errorf("device address: %w", err)
        }

        parsed, err := netParseMAC(address)
        if err != nil {
                return nil, fmt.Errorf("device address: %w", err)
        }

        if len(parsed) == 0 {
                return nil, errors.New("device address is empty")
        }

        return parsed, nil
}

// ---------------------------------------------------------------------------
// Public links
// ---------------------------------------------------------------------------

// parseTestFlightCode accepts a bare code, a /join/ URL or an itms-beta link.
func parseTestFlightCode(raw string) (string, error) {
        text := strings.TrimSpace(raw)
        if text == "" {
                return "", errors.New("enter a TestFlight invite code or link")
        }

        if parsed, err := url.Parse(text); err == nil && parsed.Hostname() != "" {
                host := strings.ToLower(parsed.Hostname())
                if strings.HasSuffix(host, "testflight.apple.com") {
                        parts := strings.Split(strings.Trim(parsed.EscapedPath(), "/"), "/")
                        if len(parts) == 2 && strings.EqualFold(parts[0], "join") {
                                code, unescapeErr := url.PathUnescape(parts[1])
                                if unescapeErr != nil || !validTestFlightCode(code) {
                                        return "", errors.New("that TestFlight link has no usable invite code")
                                }

                                return code, nil
                        }

                        return "", errors.New("that TestFlight link does not point at an invite")
                }
        }

        if !validTestFlightCode(text) {
                return "", errors.New("an invite code is letters and numbers only")
        }

        return text, nil
}

func validTestFlightCode(code string) bool {
        if code == "" || len(code) > 128 {
                return false
        }

        for _, char := range code {
                if !((char >= 'a' && char <= 'z') || (char >= 'A' && char <= 'Z') || (char >= '0' && char <= '9')) {
                        return false
                }
        }

        return true
}

func (c *core) resolveTestFlightLink(ctx context.Context, session *testFlightSession, code string) (testFlightPreview, error) {
        data, err := c.tfCall(ctx, session, http.MethodGet,
                "/v3/accounts/"+session.AccountID+"/ru/"+url.PathEscape(code), nil)
        if err != nil {
                return testFlightPreview{}, err
        }

        var answer struct {
                App struct {
                        AppAdamID any    `json:"appAdamId"`
                        Name      string `json:"name"`
                        Platforms []struct {
                                Build struct {
                                        Compatible           bool   `json:"compatible"`
                                        CompatibilityMessage string `json:"compatibilityMessage"`
                                        ProviderName         string `json:"providerName"`
                                } `json:"build"`
                        } `json:"platforms"`
                        ProviderName string `json:"providerName"`
                } `json:"app"`
                Status string `json:"status"`
        }
        if err := json.Unmarshal(data, &answer); err != nil {
                return testFlightPreview{}, fmt.Errorf("the invite preview was not in the expected shape: %w", err)
        }

        preview := testFlightPreview{
                Code:    code,
                Status:  answer.Status,
                Name:    answer.App.Name,
                AppID:   testFlightNumber(answer.App.AppAdamID),
                Compatible: true,
        }

        preview.Developer = answer.App.ProviderName
        if preview.Developer == "" {
                for _, platform := range answer.App.Platforms {
                        if platform.Build.ProviderName != "" {
                                preview.Developer = platform.Build.ProviderName
                                break
                        }
                }
        }

        for _, platform := range answer.App.Platforms {
                preview.Platforms = append(preview.Platforms, testFlightPlatform{
                        Compatible: platform.Build.Compatible,
                        Message:    platform.Build.CompatibilityMessage,
                })

                if !platform.Build.Compatible {
                        preview.Compatible = false
                        preview.CompatibilityMessage = platform.Build.CompatibilityMessage
                }
        }

        return preview, nil
}

// ---------------------------------------------------------------------------
// Build details
// ---------------------------------------------------------------------------

func pickTestFlightBuild(item map[string]any) *testFlightBuild {
        platforms, _ := item["platforms"].([]any)

        var best *testFlightBuild

        for _, raw := range platforms {
                platform, _ := raw.(map[string]any)
                if platform == nil {
                        continue
                }

                name := strings.ToLower(testFlightString(platform, "name"))
                build, _ := platform["build"].(map[string]any)
                if build == nil {
                        continue
                }

                if build["expired"] == true || build["removed"] == true || build["buildRemoved"] == true {
                        continue
                }

                if removal, ok := build["buildRemovalType"].(string); ok && removal != "" {
                        continue
                }

                if !isIOSPlatform(name) {
                        continue
                }

                candidate := &testFlightBuild{
                        BuildID:      testFlightNumber(build["id"]),
                        ShortVersion: firstNonEmpty(testFlightString(build, "cfBundleShortVersion"), testFlightString(build, "shortVersion")),
                        BuildVersion: firstNonEmpty(testFlightString(build, "cfBundleVersion"), testFlightString(build, "version")),
                        Expiration:   firstNonEmpty(testFlightString(build, "expiration"), testFlightString(build, "expirationDate")),
                        ReleaseDate:  firstNonEmpty(testFlightString(build, "releaseDate"), testFlightString(build, "lastModified")),
                        FileSize:     testFlightInt64(firstNonZeroAny(build["fileSize"], build["fileSizeUncompressed"])),
                        WhatsNew:     strings.TrimSpace(firstNonEmpty(testFlightString(build, "whatsNew"), testFlightString(build, "description"))),
                }

                if compatible, ok := build["compatible"].(bool); ok {
                        value := compatible
                        candidate.Compatible = &value
                }

                if candidate.BuildID <= 0 {
                        continue
                }

                if best == nil || candidate.BuildID > best.BuildID {
                        best = candidate
                }
        }

        return best
}

// testFlightAppDetail fetches one app's active iOS build, used right after a
// join so the UI can show the beta without a full catalog refresh.
func (c *core) testFlightAppDetail(ctx context.Context, session *testFlightSession, appID int64) *testFlightApp {
        data, err := c.tfCall(ctx, session, http.MethodGet,
                "/v3/accounts/"+session.AccountID+"/apps/"+strconv.FormatInt(appID, 10)+"?allDetailsCount=10000", nil)
        if err != nil {
                logWarn("TestFlight: build details for app %d failed: %v", appID, err)

                return nil
        }

        var item map[string]any
        if err := json.Unmarshal(data, &item); err != nil {
                return nil
        }

        app := &testFlightApp{
                AppID:     appID,
                Name:      testFlightString(item, "name"),
                BundleID:  testFlightString(item, "bundleId"),
                Developer: firstNonEmpty(testFlightString(item, "providerName"), testFlightString(item, "developerName")),
                Status:    "testing",
        }

        app.Build = pickTestFlightBuild(item)
        if app.Build == nil {
                app.Status = "previouslyTested"
        }

        return app
}

// ---------------------------------------------------------------------------
// Download authorisation (FairPlay ticket)
// ---------------------------------------------------------------------------

type testFlightTicket struct {
        url               string
        sinfs             []appstore.Sinf
        packageSize       int64
        appName           string
        frameworkBundleID string
        frameworkVersion  string
        frameworkBuild    string
}

// authoriseTestFlightDownload POSTs the install request: kbSync proves this
// device + account pair, and Apple answers with the FairPlay package URL and
// its licence.
func (c *core) authoriseTestFlightDownload(ctx context.Context, session *testFlightSession, appID, buildID int64, udid string) (*testFlightTicket, error) {
        account, err := c.account()
        if err != nil {
                return nil, errNotSignedIn
        }

        dsid, err := strconv.ParseUint(account.DirectoryServicesID, 10, 64)
        if err != nil || dsid == 0 {
                return nil, errors.New("TestFlight needs a signed-in Apple ID with a numeric account ID")
        }

        kbsync, err := c.testFlightKBSync(ctx, dsid, udid)
        if err != nil {
                return nil, err
        }

        path := fmt.Sprintf("/v2/accounts/%s/apps/%d/builds/%d/install",
                url.PathEscape(session.AccountID), appID, buildID)

        payload := map[string]any{
                "deviceName":       "PancakeRestore",
                "isFromAutoUpdate": false,
                "kbSync":           kbsync,
                "storefrontId":     strings.Split(account.StoreFront, ",")[0],
                "udid":             udid,
        }

        data, err := c.tfCall(ctx, session, http.MethodPost, path, payload)
        if err != nil {
                return nil, fmt.Errorf("Apple did not authorise this build for your device: %w", err)
        }

        var answer struct {
                URL            string         `json:"url"`
                Sinf           string         `json:"sinf"`
                DPInfo         string         `json:"dpInfo"`
                PackageSize    int64          `json:"packageSize"`
                ITunesMetadata map[string]any `json:"iTunesMetadata"`
                Framework      struct {
                        BundleID     string `json:"bundleId"`
                        ShortVersion string `json:"shortVersion"`
                        BuildVersion string `json:"bundleVersion"`
                } `json:"framework"`
                Packages struct {
                        Full struct {
                                URL         string `json:"url"`
                                Sinf        string `json:"sinf"`
                                DPInfo      string `json:"dpInfo"`
                                PackageSize int64  `json:"packageSizeBytes"`
                        } `json:"full"`
                } `json:"packages"`
        }
        if err := json.Unmarshal(data, &answer); err != nil {
                return nil, fmt.Errorf("the download authorisation was not in the expected shape: %w", err)
        }

        ticket := &testFlightTicket{
                packageSize:       answer.PackageSize,
                frameworkBundleID: answer.Framework.BundleID,
                frameworkVersion:  answer.Framework.ShortVersion,
                frameworkBuild:    answer.Framework.BuildVersion,
        }

        ticket.url = answer.Packages.Full.URL
        encodedSinf := answer.Packages.Full.Sinf
        if ticket.url == "" {
                ticket.url = answer.URL
        }
        if encodedSinf == "" {
                encodedSinf = answer.Sinf
        }
        if answer.Packages.Full.PackageSize > 0 {
                ticket.packageSize = answer.Packages.Full.PackageSize
        }

        if ticket.url == "" {
                return nil, errors.New("Apple's authorisation carried no download address")
        }

        ticket.sinfs = parseTestFlightSinfs(encodedSinf)
        if len(ticket.sinfs) == 0 {
                return nil, errors.New("Apple's authorisation carried no licence (sinf)")
        }

        if metadata := answer.ITunesMetadata; metadata != nil {
                if name, ok := metadata["itemName"].(string); ok {
                        ticket.appName = name
                }
        }

        if ticket.packageSize > 0 {
                logInfo("TestFlight: build %d/%d authorised (%s)", appID, buildID, megabytes(ticket.packageSize))
        } else {
                logInfo("TestFlight: build %d/%d authorised", appID, buildID)
        }

        return ticket, nil
}

// testFlightKBSync generates the account-and-hardware FairPlay blob the
// install call needs, using the same emulated StoreAgent as store downloads.
func (c *core) testFlightKBSync(ctx context.Context, dsid uint64, udid string) (string, error) {
        hardware, err := hex.DecodeString(udid)
        if err != nil || len(hardware) != 20 {
                return "", errors.New("the TestFlight device identifier is damaged; retry the download")
        }

        bundle, err := assets.LoadStoreAgent(ctx)
        if err != nil {
                return "", fmt.Errorf("load StoreAgent: %w", err)
        }

        data, err := machine.GenerateKBSync(ctx, bundle, hardware, dsid)
        if err != nil {
                return "", fmt.Errorf("generate device proof: %w", err)
        }

        if len(data) == 0 {
                return "", errors.New("generate device proof: empty answer")
        }

        return base64.StdEncoding.EncodeToString(data), nil
}

func parseTestFlightSinfs(encoded string) []appstore.Sinf {
        if encoded == "" {
                return nil
        }

        var envelope struct {
                Sinfs []appstore.Sinf `plist:"sinfs"`
        }

        if _, err := plist.Unmarshal([]byte(encoded), &envelope); err != nil {
                logWarn("TestFlight: could not decode the licence envelope: %v", err)

                return nil
        }

        return envelope.Sinfs
}

// ---------------------------------------------------------------------------
// Package fetch
// ---------------------------------------------------------------------------

// fetchTestFlightPackage streams the FairPlay package into the output
// directory with progress and cancellation, staging through a temp file.
func (c *core) fetchTestFlightPackage(ctx context.Context, op int64, ticket *testFlightTicket, directory string) (string, error) {
        parsed, err := url.Parse(ticket.url)
        if err != nil || parsed.Scheme != "https" {
                return "", errors.New("Apple's download address is not a valid HTTPS URL")
        }

        request, err := http.NewRequestWithContext(ctx, http.MethodGet, ticket.url, nil)
        if err != nil {
                return "", err
        }

        response, err := (&http.Client{Timeout: 4 * time.Hour}).Do(request)
        if err != nil {
                return "", fmt.Errorf("the download did not complete: %w", err)
        }

        defer response.Body.Close()

        if response.StatusCode != http.StatusOK {
                return "", fmt.Errorf("Apple's download server answered HTTP %d", response.StatusCode)
        }

        total := ticket.packageSize
        if total <= 0 {
                total = response.ContentLength
        }

        staged, err := osCreateTemp(directory, ".tf-download-*.ipa")
        if err != nil {
                return "", fmt.Errorf("stage the download: %w", err)
        }

        stagedName := staged.Name()
        cleanup := func() {
                _ = staged.Close()
                _ = osRemove(stagedName)
        }

        var downloaded int64
        buffer := make([]byte, 512*1024)

        for {
                read, readErr := response.Body.Read(buffer)

                if read > 0 {
                        if _, writeErr := staged.Write(buffer[:read]); writeErr != nil {
                                cleanup()

                                return "", fmt.Errorf("write the download: %w", writeErr)
                        }

                        downloaded += int64(read)
                        operations.setProgress(op, "downloading", downloaded, total)

                        if total > 0 && downloaded/8_000_000 != (downloaded-int64(read))/8_000_000 {
                                logInfo("TestFlight: %s of %s", megabytes(downloaded), megabytes(total))
                        }
                }

                if readErr == io.EOF {
                        break
                }

                if readErr != nil {
                        cleanup()

                        return "", fmt.Errorf("the download was interrupted: %w", readErr)
                }

                if err := ctx.Err(); err != nil {
                        cleanup()

                        return "", err
                }
        }

        if err := staged.Close(); err != nil {
                _ = osRemove(stagedName)

                return "", fmt.Errorf("finish the download: %w", err)
        }

        target := fmt.Sprintf("%s/%s.ipa", directory, testFlightFileName(ticket, directory))
        if err := osRename(stagedName, target); err != nil {
                _ = osRemove(stagedName)

                return "", fmt.Errorf("publish the download: %w", err)
        }

        return target, nil
}

func testFlightFileName(ticket *testFlightTicket, directory string) string {
        name := ticket.appName
        if name == "" {
                name = ticket.frameworkBundleID
        }
        if name == "" {
                name = "TestFlight"
        }

        name = sanitizeFileName(name)
        version := ticket.frameworkVersion
        if version == "" {
                version = ticket.frameworkBuild
        }

        base := name
        if version != "" {
                base = fmt.Sprintf("%s %s", name, version)
        }

        candidate := base
        for counter := 2; fileExists(directory + "/" + candidate + ".ipa"); counter++ {
                candidate = fmt.Sprintf("%s %d", base, counter)
        }

        return candidate
}

func sanitizeFileName(name string) string {
        var builder strings.Builder

        for _, char := range name {
                switch {
                case char >= 'a' && char <= 'z', char >= 'A' && char <= 'Z', char >= '0' && char <= '9',
                        char == ' ', char == '.', char == '-', char == '_':
                        builder.WriteRune(char)
                default:
                        builder.WriteRune(' ')
                }
        }

        cleaned := strings.TrimSpace(builder.String())
        if cleaned == "" {
                return "TestFlight"
        }

        return cleaned
}

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

func testFlightNumber(value any) int64 {
        switch typed := value.(type) {
        case float64:
                return int64(typed)
        case json.Number:
                number, _ := typed.Int64()

                return number
        case string:
                number, _ := strconv.ParseInt(strings.TrimSpace(typed), 10, 64)

                return number
        case int64:
                return typed
        case int:
                return int64(typed)
        default:
                return 0
        }
}

func testFlightInt64(value any) int64 {
        return testFlightNumber(value)
}

func testFlightString(item map[string]any, key string) string {
        if value, ok := item[key].(string); ok {
                return value
        }

        return ""
}

func firstNonEmpty(values ...string) string {
        for _, value := range values {
                if value != "" {
                        return value
                }
        }

        return ""
}

func firstNonZeroAny(values ...any) any {
        for _, value := range values {
                if testFlightNumber(value) != 0 {
                        return value
                }
        }

        return nil
}

func isIOSPlatform(name string) bool {
        return name == "ios" || strings.HasPrefix(name, "ios")
}

