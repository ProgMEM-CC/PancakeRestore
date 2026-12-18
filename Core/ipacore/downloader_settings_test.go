package main

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	cookiejar "github.com/juju/persistent-cookiejar"
	"github.com/majd/ipatool/v2/internal/sap/assets"
)

func boolPtr(value bool) *bool { return &value }

func cookieJarForTest() (*cookiejar.Jar, error) {
	return cookiejar.New(&cookiejar.Options{})
}

func keychainForTest(t *testing.T) *fileKeychain {
	t.Helper()

	key, err := hex.DecodeString(strings.Repeat("ab", 32))
	if err != nil {
		t.Fatalf("decode keychain key: %v", err)
	}

	keychain, err := newFileKeychain(filepath.Join(t.TempDir(), "keychain.bin"), key)
	if err != nil {
		t.Fatalf("create keychain: %v", err)
	}

	return keychain
}

// The JSON the app sends must decode into the settings the core reads, with
// sensible fallbacks: absent values keep the default (on, default parts) and
// out-of-range part counts are clamped.
func TestDownloaderSettingsDefaults(t *testing.T) {
	if enabled, parts := downloaderSettings(downloaderArgs{}); !enabled || parts != defaultParallelParts {
		t.Errorf("defaults = %t/%d, want true/%d", enabled, parts, defaultParallelParts)
	}

	if enabled, parts := downloaderSettings(downloaderArgs{Parallel: boolPtr(false), SplitParts: 6}); enabled || parts != 6 {
		t.Errorf("disabled = %t/%d, want false/%d", enabled, parts, 6)
	}

	for _, parts := range []int{0, 1, 17, 99, -3} {
		if _, got := downloaderSettings(downloaderArgs{Parallel: boolPtr(true), SplitParts: parts}); got != defaultParallelParts {
			t.Errorf("parts %d clamped to %d, want %d", parts, got, defaultParallelParts)
		}
	}

	for _, parts := range []int{2, 8, 16} {
		if _, got := downloaderSettings(downloaderArgs{SplitParts: parts}); got != parts {
			t.Errorf("parts %d clamped to %d, want it kept", parts, got)
		}
	}
}

func TestInitConfigDecodesDownloaderSettings(t *testing.T) {
	var cfg initConfig
	if err := json.Unmarshal([]byte(`{"stateDirectory":"/tmp/x","keychainKey":"`+strings.Repeat("ab", 32)+`","parallelDownload":false,"splitParts":12}`), &cfg); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	if cfg.ParallelDownload == nil || *cfg.ParallelDownload {
		t.Errorf("parallelDownload = %v, want false", cfg.ParallelDownload)
	}

	if cfg.SplitParts != 12 {
		t.Errorf("splitParts = %d, want 12", cfg.SplitParts)
	}

	var empty initConfig
	if err := json.Unmarshal([]byte(`{"stateDirectory":"/tmp/x","keychainKey":"`+strings.Repeat("ab", 32)+`"}`), &empty); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}

	if empty.ParallelDownload != nil {
		t.Errorf("absent parallelDownload = %v, want nil", empty.ParallelDownload)
	}

	if empty.SplitParts != 0 {
		t.Errorf("absent splitParts = %d, want 0", empty.SplitParts)
	}
}

// The configureDownloader call must actually flip the switch inside the
// Apple components fetcher.
func TestConfigureDownloaderAppliesToAssets(t *testing.T) {
	t.Cleanup(func() { assets.ConfigureParallelDownload(true, defaultParallelParts) })

	jar, err := cookieJarForTest()
	if err != nil {
		t.Fatalf("create cookie jar: %v", err)
	}

	keychain := keychainForTest(t)

	previous := current
	current = &core{store: nil, jar: jar, keychain: keychain}
	t.Cleanup(func() { current = previous })

	op := operations.create()

	if _, err := run(op, "configureDownloader", []byte(`{"parallel":false}`)); err != nil {
		t.Fatalf("configureDownloader(false): %v", err)
	}

	if enabled, _ := assets.ParallelDownloadEnabled(); enabled {
		t.Error("parallel downloading still on after configuring it off")
	}

	if _, err := run(op, "configureDownloader", []byte(`{"parallel":true,"splitParts":12}`)); err != nil {
		t.Fatalf("configureDownloader(true, 12): %v", err)
	}

	if enabled, parts := assets.ParallelDownloadEnabled(); !enabled || parts != 12 {
		t.Errorf("enabled/parts = %t/%d, want true/12", enabled, parts)
	}

	if _, err := run(op, "configureDownloader", []byte(`{"parallel":true,"splitParts":99}`)); err != nil {
		t.Fatalf("configureDownloader(99): %v", err)
	}

	if _, parts := assets.ParallelDownloadEnabled(); parts != defaultParallelParts {
		t.Errorf("parts = %d, want the default %d", parts, defaultParallelParts)
	}
}

// A damaged keychain.bin must fail with the dedicated kind, and
// resetKeychain must remove the file and leave a working core behind.
func TestResetKeychainRemovesDamagedFile(t *testing.T) {
	state := t.TempDir()

	config := initConfig{
		StateDirectory: state,
		KeychainKey:    hex.EncodeToString(bytes.Repeat([]byte{0xab}, 32)),
	}

	if err := initialise(config); err != nil {
		t.Fatalf("initialise: %v", err)
	}

	t.Cleanup(func() { current = nil })

	keychainPath := filepath.Join(state, "keychain.bin")

	// The file exists but no longer decrypts with the device key.
	if err := os.WriteFile(keychainPath, bytes.Repeat([]byte{0x07}, 64), 0o600); err != nil {
		t.Fatalf("damage keychain: %v", err)
	}

	op := operations.create()

	_, forgetErr := run(op, "forgetPassword", []byte(`{}`))
	operations.finish(op)

	if !errors.Is(forgetErr, errKeychainUndecryptable) {
		t.Fatalf("forgetPassword error = %v, want errKeychainUndecryptable", forgetErr)
	}

	if kind := classify(forgetErr).Kind; kind != "keychainCorrupt" {
		t.Fatalf("error kind = %q, want keychainCorrupt", kind)
	}

	op = operations.create()

	_, resetErr := run(op, "resetKeychain", []byte(`{}`))
	operations.finish(op)

	if resetErr != nil {
		t.Fatalf("resetKeychain: %v", resetErr)
	}

	if _, statErr := os.Stat(keychainPath); !errors.Is(statErr, os.ErrNotExist) {
		t.Fatal("keychain.bin still exists after the reset")
	}

	if _, statErr := os.Stat(filepath.Join(state, "cookies")); !errors.Is(statErr, os.ErrNotExist) {
		t.Fatal("cookies still exist after the reset")
	}

	if current == nil {
		t.Fatal("core was not re-initialised")

		return
	}

	if err := current.keychain.Set("account", []byte(`{"email":"user@example.com"}`)); err != nil {
		t.Fatalf("Set after reset: %v", err)
	}

	data, err := current.keychain.Get("account")
	if err != nil || !bytes.Contains(data, []byte("user@example.com")) {
		t.Fatalf("Get after reset = %q, %v", data, err)
	}
}
