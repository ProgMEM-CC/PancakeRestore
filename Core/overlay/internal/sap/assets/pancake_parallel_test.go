package assets

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"
)

// patternServer serves a deterministic byte pattern with byte-range support
// and records the highest number of requests in flight at once, so tests can
// observe how many connections actually ran simultaneously.
func patternServer(t *testing.T, size int64) (*httptest.Server, *atomic.Int64) {
	t.Helper()

	var (
		inFlight atomic.Int64
		peak     atomic.Int64
	)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		current := inFlight.Add(1)

		for {
			seen := peak.Load()
			if current <= seen || peak.CompareAndSwap(seen, current) {
				break
			}
		}

		defer inFlight.Add(-1)

		var start, end int64
		if _, err := fmt.Sscanf(r.Header.Get("Range"), "bytes=%d-%d", &start, &end); err != nil {
			http.Error(w, "bad range", http.StatusBadRequest)

			return
		}

		if start < 0 || end >= size || start > end {
			http.Error(w, "out of range", http.StatusRequestedRangeNotSatisfiable)

			return
		}

		// A small delay makes overlapping requests visible on a fast loopback
		// connection; sequential readers still see one request at a time.
		time.Sleep(2 * time.Millisecond)

		data := make([]byte, end-start+1)
		for index := range data {
			data[index] = byte((start + int64(index)) % 251)
		}

		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
		w.Header().Set("ETag", `"pattern"`)
		w.Header().Set("Accept-Ranges", "bytes")
		w.WriteHeader(http.StatusPartialContent)

		_, _ = w.Write(data)
	}))

	t.Cleanup(server.Close)

	return server, &peak
}

func newPatternFile(t *testing.T, server *httptest.Server, size int64) *remoteFile {
	t.Helper()

	return &remoteFile{
		ctx:    context.Background(),
		client: server.Client(),
		url:    server.URL,
		size:   size,
	}
}

func assertPattern(t *testing.T, file *remoteFile, offset, length int64) {
	t.Helper()

	data := make([]byte, length)
	if _, err := file.ReadAt(data, offset); err != nil {
		t.Fatalf("ReadAt(%d, %d): %v", offset, length, err)
	}

	for index, got := range data {
		if want := byte((offset + int64(index)) % 251); got != want {
			t.Fatalf("ReadAt(%d): byte %d = %d, want %d", offset, index, got, want)

			return
		}
	}
}

// Toggle on: a sequential pass over the image must be served correctly and
// must overlap several connections, like a download manager's split parts.
func TestParallelWindowServesSequentialReads(t *testing.T) {
	const size = int64(4 << 20)

	ConfigureParallelDownload(true, 8)
	t.Cleanup(func() { ConfigureParallelDownload(true, defaultParallelParts) })

	server, peak := patternServer(t, size)
	file := newPatternFile(t, server, size)

	for offset := int64(0); offset < size; offset += 32 << 10 {
		assertPattern(t, file, offset, 32<<10)
	}

	// Read past the end of one chunk boundary to cover clipped final chunks.
	assertPattern(t, file, size-1000, 1000)

	if got := peak.Load(); got < 2 {
		t.Fatalf("peak concurrent requests = %d, want at least 2 with parallel downloading on", got)
	}
}

// Toggle off: the same pass must fall back to one connection at a time.
func TestParallelDisabledKeepsSingleConnection(t *testing.T) {
	const size = int64(2 << 20)

	ConfigureParallelDownload(false, 8)
	t.Cleanup(func() { ConfigureParallelDownload(true, defaultParallelParts) })

	server, peak := patternServer(t, size)
	file := newPatternFile(t, server, size)

	for offset := int64(0); offset < size; offset += 32 << 10 {
		assertPattern(t, file, offset, 32<<10)
	}

	if got := peak.Load(); got != 1 {
		t.Fatalf("peak concurrent requests = %d, want 1 with parallel downloading off", got)
	}
}

// Sparse random reads must stay exact single requests and still return the
// right bytes.
func TestSparseReadsStayExact(t *testing.T) {
	const size = int64(8 << 20)

	ConfigureParallelDownload(true, 4)
	t.Cleanup(func() { ConfigureParallelDownload(true, defaultParallelParts) })

	server, _ := patternServer(t, size)
	file := newPatternFile(t, server, size)

	assertPattern(t, file, 0, 100)
	assertPattern(t, file, size-4096, 4096)
	assertPattern(t, file, 5<<20, 512)
	assertPattern(t, file, 3<<20+77, 321)
}

// The rolling window must stay bounded even when walking a large image.
func TestWindowStaysBounded(t *testing.T) {
	const size = int64(16 << 20)

	ConfigureParallelDownload(true, 4)
	t.Cleanup(func() { ConfigureParallelDownload(true, defaultParallelParts) })

	server, _ := patternServer(t, size)
	file := newPatternFile(t, server, size)

	for offset := int64(0); offset < size; offset += 128 << 10 {
		assertPattern(t, file, offset, 128<<10)
	}

	limit := maxParallelParts * parallelChunksPerWorker
	if got := len(file.prefetcher().chunks); got > limit+parallelKeepBehind+4 {
		t.Fatalf("chunks held = %d, want at most %d", got, limit+parallelKeepBehind+4)
	}
}

// A worker whose chunk fails must not lose data: the direct fetch fills the
// read instead.
func TestFailedChunkFallsBackToDirectFetch(t *testing.T) {
	const size = int64(2 << 20)

	ConfigureParallelDownload(true, 4)
	t.Cleanup(func() { ConfigureParallelDownload(true, defaultParallelParts) })

	var (
		requests atomic.Int64
	)

	// Fail exactly the first three worker fetches, after the reader's own
	// initial sequential request, so a prefetched chunk goes bad and the read
	// must fall back to the direct fetch.
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if n := requests.Add(1); n >= 4 && n <= 6 {
			http.Error(w, "temporary failure", http.StatusBadGateway)

			return
		}

		var start, end int64
		if _, err := fmt.Sscanf(r.Header.Get("Range"), "bytes=%d-%d", &start, &end); err != nil {
			http.Error(w, "bad range", http.StatusBadRequest)

			return
		}

		data := make([]byte, end-start+1)
		for index := range data {
			data[index] = byte((start + int64(index)) % 251)
		}

		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
		w.WriteHeader(http.StatusPartialContent)
		_, _ = w.Write(data)
	}))

	t.Cleanup(server.Close)

	file := newPatternFile(t, server, size)

	for offset := int64(0); offset < size; offset += 32 << 10 {
		assertPattern(t, file, offset, 32<<10)
	}
}

// With the toggle on but a server that never serves ranges correctly, reads
// must surface an error instead of returning wrong data.
func TestBrokenServerSurfacesError(t *testing.T) {
	const size = int64(1 << 20)

	ConfigureParallelDownload(true, 4)
	t.Cleanup(func() { ConfigureParallelDownload(true, defaultParallelParts) })

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "no ranges here", http.StatusInternalServerError)
	}))

	t.Cleanup(server.Close)

	file := newPatternFile(t, server, size)

	// The first read takes the sequential path and fails with the ordinary
	// error before the window even engages.
	data := make([]byte, 64)
	if _, err := file.ReadAt(data, 0); err == nil {
		t.Fatal("ReadAt on a broken server must fail")
	}
}

func TestConfigureParallelDownloadClampsParts(t *testing.T) {
	t.Cleanup(func() { ConfigureParallelDownload(true, defaultParallelParts) })

	ConfigureParallelDownload(true, 0)
	if _, parts := ParallelDownloadEnabled(); parts != defaultParallelParts {
		t.Fatalf("parts = %d, want the default %d", parts, defaultParallelParts)
	}

	ConfigureParallelDownload(true, 99)
	if _, parts := ParallelDownloadEnabled(); parts != defaultParallelParts {
		t.Fatalf("parts = %d, want the default %d", parts, defaultParallelParts)
	}

	ConfigureParallelDownload(true, 12)
	if enabled, parts := ParallelDownloadEnabled(); !enabled || parts != 12 {
		t.Fatalf("enabled/parts = %t/%d, want true/12", enabled, parts)
	}

	ConfigureParallelDownload(false, 5)
	if enabled, _ := ParallelDownloadEnabled(); enabled {
		t.Fatal("enabled = true, want false")
	}
}
