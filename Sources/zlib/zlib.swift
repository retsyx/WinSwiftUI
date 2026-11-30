// WSUzlib: stands in for the `zlib` module of Apple's SDKs.
//
// The C library is vendored unmodified in `Sources/CWSUZlib` (zlib 1.3.1, with
// its licence file). This module only re-exports it, so that an app's
// `import zlib` sees `compress2`, `uncompress2`, `z_stream` and the rest.
//
// One difference from macOS follows from the platform's C data model:
// `uLong` is `unsigned long`, which is 32 bits wide on Windows and 64 on
// macOS. Swift therefore imports `uLong` and `uLongf` as `UInt32` here.
// Owner: work package 1.5A.

@_exported import CWSUZlib
