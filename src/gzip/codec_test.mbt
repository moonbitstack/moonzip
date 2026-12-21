// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "gzip codec satisfies Compressor and Decompressor through Registry" {
  let reg = @moonzip.Registry::new()
  reg.register(@gzip.codec)
  let raw = b"the quick brown fox jumps over the lazy dog"
  let packed = reg.compress("gzip", raw[:])
  assert_eq(reg.decompress("gzip", packed[:]), raw)
  let too_big = try {
    ignore(reg.decompress("gzip", packed[:], limit=4))
    false
  } catch {
    @moonzip.Refused::Exceeded(..) => true
    _ => false
  }
  assert_true(too_big)
}

///|
test "gzip Writer and Reader work through StreamCompressor and StreamDecompressor" {
  let reg = @moonzip.Registry::new()
  reg.register_stream_compressor("gzip", () => @gzip.Writer::new())
  reg.register_stream_decompressor("gzip", limit => @gzip.Reader::new(limit~))
  let w = reg.open_compressor("gzip")
  let packed = w.push(b"alpha ") + w.flush() + w.push(b"beta") + w.finish()
  let r = reg.open_decompressor("gzip", limit=1024)
  let out = r.push(packed[:]) + r.finish()
  assert_eq(out, b"alpha beta")
}
