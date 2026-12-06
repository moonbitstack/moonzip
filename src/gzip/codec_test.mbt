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
    @moonzip.Refused::TooBig(..) => true
    _ => false
  }
  assert_true(too_big)
}
