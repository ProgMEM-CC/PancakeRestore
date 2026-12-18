#!/usr/bin/env python3
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
unicorn = root / "internal/sap/unicorn"


def edit(path, old, new):
    source = path.read_text()
    if new in source:
        return
    if source.count(old) != 1:
        raise SystemExit(f"patch-ipatool: unexpected source in {path.relative_to(root)}; "
                         "the pinned ipatool commit may have changed")
    path.write_text(source.replace(old, new))


edit(unicorn / "library.go",
     "type library struct {\n\thandle uintptr\n\tclose  func() error\n}",
     "type library struct {\n\thandle uintptr\n\tclose  func() error\n"
     "\tlookup func(string) uintptr\n}")

edit(unicorn / "engine.go",
     "\tengine.register(library.handle)\n",
     "\tif library.lookup != nil {\n"
     "\t\tengine.registerStatic(library.lookup)\n"
     "\t} else {\n"
     "\t\tengine.register(library.handle)\n"
     "\t}\n")

ios = unicorn / "library_ios.go"
source = ios.read_text()
if not source.startswith("//go:build ios && !pancakerestore_static"):
    if not source.startswith("package unicorn"):
        raise SystemExit("patch-ipatool: unexpected header in library_ios.go")
    ios.write_text("//go:build ios && !pancakerestore_static\n\n" + source)

assets = root / "internal/sap/assets"

edit(assets / "http_range.go",
     "\t\tcount, readErr := io.ReadFull(response.Body, data[total:wanted])\n",
     "\t\tcount, readErr := io.ReadFull(response.Body, data[total:wanted])\n"
     "\t\treportDownloaded(int64(count))\n")

# gopeed-style split connections: the rolling prefetch window lives in
# pancake_parallel.go (from Core/overlay), and these edits hook it into the
# remote image reader so several connections download ahead at once.
edit(assets / "http_range.go",
     "\tprevious    bool\n\tlastEnd     int64\n}",
     "\tprevious    bool\n\tlastEnd     int64\n\n"
     "\tprefetch *imagePrefetch\n\n"
     "\tprefetchStop context.CancelFunc\n}")

edit(assets / "http_range.go",
     "\tahead := r.previous && offset == r.lastEnd && wanted <= remoteSmallReadSize\n"
     "\tr.previous, r.lastEnd = true, offset+int64(wanted)\n"
     "\tr.mu.Unlock()\n"
     "\tfetchSize := wanted\n\tif ahead {\n"
     "\t\tfetchSize = int(min(int64(remoteReadAheadSize), r.size-offset))\n\t}\n",
     "\tahead := r.previous && offset == r.lastEnd && wanted <= remoteSmallReadSize\n"
     "\t// gopeed-style split connections: near-sequential reads are served out of\n"
     "\t// the rolling prefetch window so several connections download ahead at\n"
     "\t// once. Computed before the position moves on.\n"
     "\tsequential := r.previous && offset >= r.lastEnd && offset-r.lastEnd <= parallelMaxStride\n"
     "\tr.previous, r.lastEnd = true, offset+int64(wanted)\n"
     "\tr.mu.Unlock()\n\n"
     "\tif r.parallelPrefetch() && sequential {\n"
     "\t\tif count, err, handled := r.serveParallel(data, offset, wanted); handled {\n"
     "\t\t\tif count < wanted {\n"
     "\t\t\t\treturn count, err\n"
     "\t\t\t}\n\n"
     "\t\t\treturn count, nil\n"
     "\t\t}\n"
     "\t}\n\n"
     "\tfetchSize := wanted\n\tif ahead {\n"
     "\t\tfetchSize = int(min(int64(remoteReadAheadSize), r.size-offset))\n\t}\n")

edit(assets / "assets.go",
     "\tl.installed = &bundle\n",
     "\tl.installed = &bundle\n"
     "\tassetsLoaded.Store(true)\n")

# The mock-scripted specs below encode the single-connection contract, so
# they must keep the gopeed-style parallel fetcher off while they run.
edit(assets / "http_buffer_test.go",
     "var _ = Describe(\"Buffered remote ranges\", func() {\n",
     "var _ = Describe(\"Buffered remote ranges\", func() {\n"
     "\tBeforeEach(func() { ConfigureParallelDownload(false, defaultParallelParts) })\n"
     "\tAfterEach(func() { ConfigureParallelDownload(true, defaultParallelParts) })\n")

edit(assets / "http_buffer_test.go",
     "var _ = Describe(\"Interrupted remote responses\", func() {\n",
     "var _ = Describe(\"Interrupted remote responses\", func() {\n"
     "\tBeforeEach(func() { ConfigureParallelDownload(false, defaultParallelParts) })\n"
     "\tAfterEach(func() { ConfigureParallelDownload(true, defaultParallelParts) })\n")

# Purchases must reach the store backend so a free licence can be acquired.
edit(root / "internal/store/backend.go",
     "\tif operation != \"authenticate\" {\n",
     "\tif operation != \"authenticate\" && operation != \"purchase\" {\n")

print("ipatool patched for PancakeRestore")
