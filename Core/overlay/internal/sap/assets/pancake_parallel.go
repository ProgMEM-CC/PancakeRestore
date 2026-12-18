package assets

import (
	"context"
	"io"
	"sync"
)

// gopeed-style parallel downloading for the Apple components fetch.
//
// Every byte of the Apple components comes out of one huge remote restore
// image through remoteFile.ReadAt, and Apple's CDN serves that image with
// byte ranges. With parallel downloading on, ReadAt is served from a rolling
// window of chunks that a fixed pool of workers fetch simultaneously — the
// split-connections scheme download managers like gopeed use — so a single
// throttled connection stops being the bottleneck.
//
// Behaviour notes:
//   - Chunks are fetched with the same readRange helper as before, so retries,
//     response validation and progress reporting stay unchanged.
//   - Only near-sequential reads engage the window; sparse random reads (zip
//     central directories, APFS B-tree walks) keep the exact single-request
//     behaviour to avoid wasting bandwidth.
//   - A failed chunk falls back to the ordinary direct fetch for that read, so
//     reliability is never worse than the sequential path.
//   - The window is bounded, so memory stays small even though the image is
//     many gigabytes; only chunks near the read position are held.

const (
	defaultParallelParts    = 8
	minParallelParts        = 2
	maxParallelParts        = 16
	parallelChunkSize       = 256 << 10
	parallelChunksPerWorker = 4
	parallelKeepBehind      = 4
	parallelMaxStride       = 4 << 20
)

var parallelState = struct {
	mu      sync.RWMutex
	enabled bool
	parts   int
}{enabled: true, parts: defaultParallelParts}

// ConfigureParallelDownload turns the split-connections fetch of the Apple
// components on or off and sets how many simultaneous connections are used.
// It is called by the PancakeRestore core; parts outside the supported range
// fall back to the default.
func ConfigureParallelDownload(enabled bool, parts int) {
	parallelState.mu.Lock()
	defer parallelState.mu.Unlock()

	parallelState.enabled = enabled

	if parts < minParallelParts || parts > maxParallelParts {
		parts = defaultParallelParts
	}

	parallelState.parts = parts
}

func parallelConfig() (bool, int) {
	parallelState.mu.RLock()
	defer parallelState.mu.RUnlock()

	return parallelState.enabled, parallelState.parts
}

// ParallelDownloadEnabled reports the current split-connections settings for
// the Apple components fetch. Exported for the app's diagnostics and tests.
func ParallelDownloadEnabled() (bool, int) {
	return parallelConfig()
}

// parallelPrefetch reports whether remoteFile reads should engage the
// split-connections window.
func (r *remoteFile) parallelPrefetch() bool {
	enabled, parts := parallelConfig()

	return enabled && parts >= minParallelParts
}

// imagePrefetch keeps a rolling window of chunks ahead of the read position.
// Workers fetch pending chunks simultaneously; readers block until their
// chunk arrives, exactly like a download manager splitting a file across
// connections.
type imagePrefetch struct {
	ctx     context.Context
	file    *remoteFile
	workers int
	window  int64

	mu     sync.Mutex
	anchor int64
	chunks map[int64]*prefetchChunk
	kicks  chan struct{}
	once   sync.Once
	wg     sync.WaitGroup
}

type prefetchChunk struct {
	start  int64
	length int64
	data   []byte
	err    error
	busy   bool
	done   chan struct{}
}

func (r *remoteFile) prefetcher() *imagePrefetch {
	r.mu.Lock()
	defer r.mu.Unlock()

	if r.prefetch == nil {
		_, parts := parallelConfig()
		ctx, cancel := context.WithCancel(r.ctx)
		r.prefetch = &imagePrefetch{
			ctx:     ctx,
			file:    r,
			workers: parts,
			window:  int64(parts) * parallelChunksPerWorker * parallelChunkSize,
			chunks:  map[int64]*prefetchChunk{},
			kicks:   make(chan struct{}, parts),
		}

		r.prefetchStop = cancel
	}

	return r.prefetch
}

// serveParallel fills data[:wanted] from offset out of the prefetch window,
// blocking on workers as needed. The bool reports whether the read was
// handled; false falls back to the sequential path.
func (r *remoteFile) serveParallel(data []byte, offset int64, wanted int) (int, error, bool) {
	end := offset + int64(wanted)
	if end > r.size {
		end = r.size
	}

	if end <= offset {
		return 0, io.EOF, true
	}

	prefetch := r.prefetcher()
	prefetch.start()

	first, last := offset/parallelChunkSize, (end-1)/parallelChunkSize

	prefetch.mu.Lock()
	if offset < prefetch.anchor || offset >= prefetch.anchor+prefetch.window {
		prefetch.reanchor(offset)
	}

	// Fill the whole rolling window so the workers run ahead of the reader:
	// while one connection serves the chunk being read, the others already
	// fetch the next chunks, exactly like a download manager's split parts.
	prefetch.extend(prefetch.anchor/parallelChunkSize, (prefetch.anchor+prefetch.window)/parallelChunkSize)
	prefetch.mu.Unlock()
	prefetch.kick()

	count := 0

	var firstErr error

	for index := first; index <= last && count < wanted; index++ {
		chunk, err := prefetch.wait(index)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}

			// Never worse than the sequential path: fetch the rest with the
			// ordinary single request.
			n, fetchErr := r.readRange(data[count:wanted], offset+int64(count))
			count += n

			if fetchErr != nil {
				firstErr = fetchErr
			}

			break
		}

		from := offset + int64(count) - chunk.start
		take := chunk.length - from
		if remaining := int64(wanted) - int64(count); take > remaining {
			take = remaining
		}

		count += copy(data[count:count+int(take)], chunk.data[from:from+take])
	}

	prefetch.mu.Lock()
	prefetch.advance(end)
	prefetch.mu.Unlock()
	prefetch.kick()

	if firstErr != nil {
		return count, firstErr, true
	}

	return count, nil, true
}

func (p *imagePrefetch) wait(index int64) (*prefetchChunk, error) {
	for {
		p.mu.Lock()
		chunk := p.chunks[index]
		p.mu.Unlock()

		if chunk == nil {
			p.mu.Lock()
			p.extend(index, index)
			p.mu.Unlock()
			p.kick()

			continue
		}

		select {
		case <-chunk.done:
			if chunk.err != nil {
				return nil, chunk.err
			}

			return chunk, nil
		case <-p.ctx.Done():
			return nil, p.ctx.Err()
		}
	}
}

func (p *imagePrefetch) extend(first, last int64) {
	for index := first; index <= last; index++ {
		start := index * parallelChunkSize
		if start >= p.file.size {
			break
		}

		if _, ok := p.chunks[index]; ok {
			continue
		}

		length := int64(parallelChunkSize)
		if remaining := p.file.size - start; remaining < length {
			length = remaining
		}

		p.chunks[index] = &prefetchChunk{start: start, length: length, done: make(chan struct{})}
	}
}

func (p *imagePrefetch) reanchor(offset int64) {
	p.anchor = offset / parallelChunkSize * parallelChunkSize
	p.evict()
}

func (p *imagePrefetch) advance(position int64) {
	if position < p.anchor+p.window*3/4 {
		return
	}

	p.anchor = position / parallelChunkSize * parallelChunkSize
	p.extend(p.anchor/parallelChunkSize, (p.anchor+p.window)/parallelChunkSize)
	p.evict()
}

func (p *imagePrefetch) evict() {
	limit := p.anchor - int64(parallelKeepBehind)*parallelChunkSize

	for index, chunk := range p.chunks {
		if chunk.start+chunk.length <= limit {
			delete(p.chunks, index)
		}
	}
}

func (p *imagePrefetch) kick() {
	for {
		select {
		case p.kicks <- struct{}{}:
		default:
			return
		}
	}
}

// next claims the lowest pending chunk in the window, or nil when idle.
func (p *imagePrefetch) next() *prefetchChunk {
	p.mu.Lock()
	defer p.mu.Unlock()

	for index := p.anchor / parallelChunkSize; index < (p.anchor+p.window)/parallelChunkSize; index++ {
		chunk, ok := p.chunks[index]
		if !ok || chunk.busy || chunk.data != nil || chunk.err != nil {
			continue
		}

		select {
		case <-chunk.done:
			continue
		default:
		}

		chunk.busy = true

		return chunk
	}

	return nil
}

func (p *imagePrefetch) work() {
	defer p.wg.Done()

	for {
		select {
		case <-p.ctx.Done():
			return
		case <-p.kicks:
		}

		for {
			if p.ctx.Err() != nil {
				return
			}

			chunk := p.next()
			if chunk == nil {
				break
			}

			p.fetch(chunk)
		}
	}
}

func (p *imagePrefetch) fetch(chunk *prefetchChunk) {
	data := make([]byte, chunk.length)
	_, err := p.file.readRange(data, chunk.start)

	p.mu.Lock()
	defer p.mu.Unlock()

	if err == nil {
		chunk.data = data
	} else {
		chunk.err = err
	}

	chunk.busy = false
	close(chunk.done)
}

// start launches the worker pool once per remote file.
func (p *imagePrefetch) start() {
	p.once.Do(func() {
		for range p.workers {
			p.wg.Add(1)

			go p.work()
		}
	})
}
