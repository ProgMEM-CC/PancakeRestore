package main

import (
	"archive/zip"
	"bytes"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	cookiejar "github.com/juju/persistent-cookiejar"
	"github.com/majd/ipatool/v2/pkg/appstore"
)

// fakeStore implements appstore.AppStore so the license-retry logic can be
// exercised without contacting Apple. Only the methods used by the download
// path are implemented; any other call panics on the nil embedded interface.
type fakeStore struct {
	appstore.AppStore

	mu           sync.Mutex
	downloadPlan []error // one entry per Download call; nil entry = success
	listPlan     []error // one entry per ListVersions call; nil entry = success
	purchaseErr  error
	loginErr     error
	price        float64

	downloads int
	lists     int
	purchases int
	logins    int

	purchasedIDs []int64
}

func (f *fakeStore) AccountInfo() (appstore.AccountInfoOutput, error) {
	return appstore.AccountInfoOutput{Account: appstore.Account{
		Email:               "user@example.com",
		Name:                "Test User",
		StoreFront:          "143441-1,29",
		DirectoryServicesID: "1234567890",
		Password:            "secret-password",
		PasswordToken:       "ABCD1234",
	}}, nil
}

func (f *fakeStore) Lookup(input appstore.LookupInput) (appstore.LookupOutput, error) {
	return appstore.LookupOutput{App: appstore.App{
		ID:       input.AppID,
		BundleID: input.BundleID,
		Name:     "Test App",
		Version:  "2.0",
		Price:    f.price,
	}}, nil
}

func (f *fakeStore) Download(input appstore.DownloadInput) (appstore.DownloadOutput, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	f.downloads++

	if len(f.downloadPlan) == 0 {
		return appstore.DownloadOutput{}, errors.New("fakeStore: unexpected extra Download call")
	}

	next := f.downloadPlan[0]
	f.downloadPlan = f.downloadPlan[1:]

	if next != nil {
		return appstore.DownloadOutput{}, next
	}

	path := filepath.Join(input.OutputPath, fmt.Sprintf("%s_%d_%s.ipa", input.App.BundleID, input.App.ID, "2.0"))

	// A minimal but valid IPA so the post-download Info.plist pass runs.
	var buf bytes.Buffer
	zipWriter := zip.NewWriter(&buf)
	entry, zipErr := zipWriter.Create("Payload/Test.app/Info.plist")
	if zipErr != nil {
		return appstore.DownloadOutput{}, zipErr
	}

	if _, err := entry.Write([]byte(`<?xml version="1.0" encoding="UTF-8"?>` +
		`<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">` +
		`<plist version="1.0"><dict>` +
		`<key>CFBundleIdentifier</key><string>com.example.testapp</string>` +
		`<key>CFBundleShortVersionString</key><string>2.0</string>` +
		`<key>CFBundleVersion</key><string>42</string>` +
		`<key>CFBundleDisplayName</key><string>Test App</string>` +
		`</dict></plist>`)); err != nil {
		return appstore.DownloadOutput{}, err
	}

	if err := zipWriter.Close(); err != nil {
		return appstore.DownloadOutput{}, err
	}

	if err := os.WriteFile(path, buf.Bytes(), 0o644); err != nil {
		return appstore.DownloadOutput{}, err
	}

	return appstore.DownloadOutput{DestinationPath: path}, nil
}

func (f *fakeStore) Purchase(input appstore.PurchaseInput) error {
	f.mu.Lock()
	defer f.mu.Unlock()

	f.purchases++
	f.purchasedIDs = append(f.purchasedIDs, input.App.ID)

	return f.purchaseErr
}

func (f *fakeStore) Login(input appstore.LoginInput) (appstore.LoginOutput, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	f.logins++

	if f.loginErr != nil {
		return appstore.LoginOutput{}, f.loginErr
	}

	return appstore.LoginOutput{Account: appstore.Account{
		Email:               input.Email,
		Password:            input.Password,
		PasswordToken:       "NEWTOKEN",
		DirectoryServicesID: "1234567890",
		StoreFront:          "143441-1,29",
	}}, nil
}

func (f *fakeStore) ReplicateSinf(input appstore.ReplicateSinfInput) error { return nil }

func (f *fakeStore) ListVersions(input appstore.ListVersionsInput) (appstore.ListVersionsOutput, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	f.lists++

	if len(f.listPlan) == 0 {
		return appstore.ListVersionsOutput{}, errors.New("fakeStore: unexpected extra ListVersions call")
	}

	next := f.listPlan[0]
	f.listPlan = f.listPlan[1:]

	if next != nil {
		return appstore.ListVersionsOutput{}, next
	}

	return appstore.ListVersionsOutput{
		ExternalVersionIdentifiers: []string{"111111", "222222"},
		LatestExternalVersionID:    "222222",
	}, nil
}

func runListVersionsWith(t *testing.T, store appstore.AppStore, acquireLicense bool) (any, error, *fakeStore) {
	t.Helper()

	jar, err := cookiejar.New(&cookiejar.Options{})
	if err != nil {
		t.Fatalf("create cookie jar: %v", err)
	}

	key, err := hex.DecodeString(strings.Repeat("ab", 32))
	if err != nil {
		t.Fatalf("decode keychain key: %v", err)
	}

	keychain, err := newFileKeychain(filepath.Join(t.TempDir(), "keychain.bin"), key)
	if err != nil {
		t.Fatalf("create keychain: %v", err)
	}

	previous := current
	current = &core{store: store, jar: jar, keychain: keychain}
	t.Cleanup(func() {
		current = previous
		_ = jar.Save()
	})

	// The exact JSON the Swift app sends to "listVersions" via AppQuery.
	args := fmt.Sprintf(`{"appId":863208447,"bundleId":"com.example.testapp","platform":"iphone","acquireLicense":%t}`, acquireLicense)

	op := operations.create()
	defer operations.finish(op)

	result, err := run(op, "listVersions", []byte(args))

	fake, _ := store.(*fakeStore)

	return result, err, fake
}

func runDownloadWith(t *testing.T, store appstore.AppStore, acquireLicense bool) (any, error, *fakeStore) {
	t.Helper()

	jar, err := cookiejar.New(&cookiejar.Options{})
	if err != nil {
		t.Fatalf("create cookie jar: %v", err)
	}

	key, err := hex.DecodeString(strings.Repeat("ab", 32))
	if err != nil {
		t.Fatalf("decode keychain key: %v", err)
	}

	keychain, err := newFileKeychain(filepath.Join(t.TempDir(), "keychain.bin"), key)
	if err != nil {
		t.Fatalf("create keychain: %v", err)
	}

	previous := current
	current = &core{store: store, jar: jar, keychain: keychain}
	t.Cleanup(func() {
		current = previous
		_ = jar.Save()
	})

	args := fmt.Sprintf(`{"appId":863208447,"bundleId":"com.example.testapp","platform":"iphone","versionId":"123456789","outputDirectory":%q,"acquireLicense":%t}`,
		t.TempDir(), acquireLicense)

	op := operations.create()
	defer operations.finish(op)

	result, err := run(op, "download", []byte(args))

	fake, _ := store.(*fakeStore)

	return result, err, fake
}

func allLogs() string {
	var lines []string
	for _, entry := range logs.since(0) {
		lines = append(lines, entry.Message)
	}

	return strings.Join(lines, "\n")
}

// Toggle ON: Apple refuses the download because the Apple ID has no licence,
// the core must buy the (free) licence and then retry successfully.
func TestToggleOnPurchasesLicenseAndRetries(t *testing.T) {
	store := &fakeStore{downloadPlan: []error{appstore.ErrLicenseRequired, nil}}

	result, err, fake := runDownloadWith(t, store, true)
	if err != nil {
		t.Fatalf("download with acquireLicense=true failed: %v", err)
	}

	if fake.downloads != 2 {
		t.Errorf("Download calls = %d, want 2 (first refused, retry after purchase)", fake.downloads)
	}

	if fake.purchases != 1 {
		t.Errorf("Purchase calls = %d, want 1", fake.purchases)
	}

	if len(fake.purchasedIDs) != 1 || fake.purchasedIDs[0] != 863208447 {
		t.Errorf("purchased app IDs = %v, want [863208447]", fake.purchasedIDs)
	}

	out, ok := result.(downloadResult)
	if !ok {
		t.Fatalf("result type = %T, want downloadResult", result)
	}

	if out.BundleID != "com.example.testapp" || out.DisplayVersion != "2.0" {
		t.Errorf("unexpected result %+v", out)
	}

	if !strings.Contains(allLogs(), "getting it (free apps only)") {
		t.Error("expected a log line announcing the licence purchase")
	}
}

// Toggle OFF: the licence error must surface to the user and no purchase may
// be attempted, even if the download would otherwise succeed after one.
func TestToggleOffNeverPurchases(t *testing.T) {
	store := &fakeStore{downloadPlan: []error{appstore.ErrLicenseRequired}}

	_, err, fake := runDownloadWith(t, store, false)
	if !errors.Is(err, appstore.ErrLicenseRequired) {
		t.Fatalf("error = %v, want ErrLicenseRequired", err)
	}

	if fake.purchases != 0 {
		t.Errorf("Purchase calls = %d, want 0 with the toggle off", fake.purchases)
	}

	if fake.downloads != 1 {
		t.Errorf("Download calls = %d, want 1", fake.downloads)
	}

	if kind := classify(err).Kind; kind != "licenseRequired" {
		t.Errorf("error kind = %q, want licenseRequired (drives the UI hint)", kind)
	}
}

// Toggle ON but Apple refuses the purchase: the purchase error must reach the
// user instead of being swallowed.
func TestToggleOnPurchaseFailurePropagates(t *testing.T) {
	store := &fakeStore{
		downloadPlan: []error{appstore.ErrLicenseRequired},
		purchaseErr:  errors.New("apple refused the purchase"),
	}

	_, err, fake := runDownloadWith(t, store, true)
	if err == nil || !strings.Contains(err.Error(), "apple refused the purchase") {
		t.Fatalf("error = %v, want the purchase failure to propagate", err)
	}

	if fake.purchases != 1 || fake.downloads != 1 {
		t.Errorf("Purchase/Download calls = %d/%d, want 1/1", fake.purchases, fake.downloads)
	}
}

// Toggle ON and the account already owns the licence: "already exists" from
// the purchase must be treated as success and the download retried.
func TestToggleOnLicenseAlreadyExistsStillDownloads(t *testing.T) {
	store := &fakeStore{
		downloadPlan: []error{appstore.ErrLicenseRequired, nil},
		purchaseErr:  appstore.ErrLicenseAlreadyExists,
	}

	result, err, fake := runDownloadWith(t, store, true)
	if err != nil {
		t.Fatalf("download failed: %v", err)
	}

	if fake.downloads != 2 || fake.purchases != 1 {
		t.Errorf("Download/Purchase calls = %d/%d, want 2/1", fake.downloads, fake.purchases)
	}

	if _, ok := result.(downloadResult); !ok {
		t.Fatalf("result type = %T, want downloadResult", result)
	}
}

// Apple keeps refusing after the purchase: the retry must stop instead of
// looping forever.
func TestToggleOnDoesNotRetryForever(t *testing.T) {
	store := &fakeStore{downloadPlan: []error{appstore.ErrLicenseRequired, appstore.ErrLicenseRequired}}

	_, err, fake := runDownloadWith(t, store, true)
	if !errors.Is(err, appstore.ErrLicenseRequired) {
		t.Fatalf("error = %v, want ErrLicenseRequired after the single retry", err)
	}

	if fake.purchases != 1 || fake.downloads != 2 {
		t.Errorf("Purchase/Download calls = %d/%d, want 1/2", fake.purchases, fake.downloads)
	}
}

// Expired session first, then missing licence: both recovery paths must work
// in one download.
func TestExpiredTokenThenLicenseRecovery(t *testing.T) {
	store := &fakeStore{downloadPlan: []error{appstore.ErrPasswordTokenExpired, appstore.ErrLicenseRequired, nil}}

	result, err, fake := runDownloadWith(t, store, true)
	if err != nil {
		t.Fatalf("download failed: %v", err)
	}

	if fake.logins != 1 {
		t.Errorf("Login calls = %d, want 1 (re-login after token expiry)", fake.logins)
	}

	if fake.purchases != 1 || fake.downloads != 3 {
		t.Errorf("Purchase/Download calls = %d/%d, want 1/3", fake.purchases, fake.downloads)
	}

	if _, ok := result.(downloadResult); !ok {
		t.Fatalf("result type = %T, want downloadResult", result)
	}
}

// The JSON the Swift app sends must decode into the flag the core reads.
func TestDownloadArgsDecodeAcquireLicense(t *testing.T) {
	for _, tc := range []struct {
		json  string
		state bool
	}{
		{`{"appId":1,"bundleId":"b","platform":"iphone","versionId":"2","outputDirectory":"/tmp","acquireLicense":true}`, true},
		{`{"appId":1,"bundleId":"b","platform":"iphone","versionId":"2","outputDirectory":"/tmp","acquireLicense":false}`, false},
		{`{"appId":1,"bundleId":"b","platform":"iphone","versionId":"2","outputDirectory":"/tmp"}`, false},
	} {
		var args downloadArgs
		if err := json.Unmarshal([]byte(tc.json), &args); err != nil {
			t.Fatalf("unmarshal %s: %v", tc.json, err)
		}

		if args.AcquireLicense != tc.state {
			t.Errorf("acquireLicense for %s = %t, want %t", tc.json, args.AcquireLicense, tc.state)
		}
	}
}

// Toggle ON, app never downloaded: Apple refuses to LIST versions for an
// Apple ID without a licence, so the core must acquire it (free apps only)
// and then load the version list. This is the path that used to fail before
// the download step could ever run.
func TestListVersionsToggleOnPurchasesLicenseAndLists(t *testing.T) {
	store := &fakeStore{listPlan: []error{appstore.ErrLicenseRequired, nil}}

	result, err, fake := runListVersionsWith(t, store, true)
	if err != nil {
		t.Fatalf("listVersions with acquireLicense=true failed: %v", err)
	}

	if fake.lists != 2 {
		t.Errorf("ListVersions calls = %d, want 2 (first refused, retry after purchase)", fake.lists)
	}

	if fake.purchases != 1 {
		t.Errorf("Purchase calls = %d, want 1", fake.purchases)
	}

	out, ok := result.(versionsResult)
	if !ok {
		t.Fatalf("result type = %T, want versionsResult", result)
	}

	if len(out.Versions) != 2 || out.Latest != "222222" {
		t.Errorf("unexpected versions result %+v", out)
	}

	if !strings.Contains(allLogs(), "so the version list can load") {
		t.Error("expected a log line announcing the licence purchase")
	}
}

// Toggle OFF: the licence error must surface and no purchase may happen.
func TestListVersionsToggleOffNeverPurchases(t *testing.T) {
	store := &fakeStore{listPlan: []error{appstore.ErrLicenseRequired}}

	_, err, fake := runListVersionsWith(t, store, false)
	if !errors.Is(err, appstore.ErrLicenseRequired) {
		t.Fatalf("error = %v, want ErrLicenseRequired", err)
	}

	if fake.purchases != 0 || fake.lists != 1 {
		t.Errorf("Purchase/ListVersions calls = %d/%d, want 0/1", fake.purchases, fake.lists)
	}

	if kind := classify(err).Kind; kind != "licenseRequired" {
		t.Errorf("error kind = %q, want licenseRequired", kind)
	}
}

// Toggle ON but the purchase fails: the purchase error must reach the user.
func TestListVersionsPurchaseFailurePropagates(t *testing.T) {
	store := &fakeStore{
		listPlan:    []error{appstore.ErrLicenseRequired},
		purchaseErr: errors.New("apple refused the purchase"),
	}

	_, err, fake := runListVersionsWith(t, store, true)
	if err == nil || !strings.Contains(err.Error(), "apple refused the purchase") {
		t.Fatalf("error = %v, want the purchase failure to propagate", err)
	}

	if fake.purchases != 1 || fake.lists != 1 {
		t.Errorf("Purchase/ListVersions calls = %d/%d, want 1/1", fake.purchases, fake.lists)
	}
}

// Toggle ON, paid app: PancakeRestore must never buy a paid app; the
// ordinary licence error surfaces so the app can show its usual hint.
func TestListVersionsPaidAppKeepsLicenseError(t *testing.T) {
	store := &fakeStore{listPlan: []error{appstore.ErrLicenseRequired}, price: 9.99}

	_, err, fake := runListVersionsWith(t, store, true)
	if !errors.Is(err, appstore.ErrLicenseRequired) {
		t.Fatalf("error = %v, want ErrLicenseRequired for a paid app", err)
	}

	if fake.purchases != 0 {
		t.Errorf("Purchase calls = %d, want 0 for a paid app", fake.purchases)
	}
}

// Download path, toggle ON, paid app: never buy; keep the licence error.
func TestDownloadToggleOnPaidAppKeepsLicenseError(t *testing.T) {
	store := &fakeStore{downloadPlan: []error{appstore.ErrLicenseRequired}, price: 9.99}

	_, err, fake := runDownloadWith(t, store, true)
	if !errors.Is(err, appstore.ErrLicenseRequired) {
		t.Fatalf("error = %v, want ErrLicenseRequired for a paid app", err)
	}

	if fake.purchases != 0 || fake.downloads != 1 {
		t.Errorf("Purchase/Download calls = %d/%d, want 0/1", fake.purchases, fake.downloads)
	}
}

// The version-list JSON from the app must decode into the flag the core reads.
func TestListVersionsArgsDecodeAcquireLicense(t *testing.T) {
	for _, tc := range []struct {
		json  string
		state bool
	}{
		{`{"appId":1,"bundleId":"b","platform":"iphone","acquireLicense":true}`, true},
		{`{"appId":1,"bundleId":"b","platform":"iphone","acquireLicense":false}`, false},
		{`{"appId":1,"bundleId":"b","platform":"iphone"}`, false},
	} {
		var args versionListArgs
		if err := json.Unmarshal([]byte(tc.json), &args); err != nil {
			t.Fatalf("unmarshal %s: %v", tc.json, err)
		}

		if args.AcquireLicense != tc.state {
			t.Errorf("acquireLicense for %s = %t, want %t", tc.json, args.AcquireLicense, tc.state)
		}
	}
}
