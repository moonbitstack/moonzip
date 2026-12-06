// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
struct XorCodec {
  key : Byte
}

///|
impl @moonzip.Compressor for XorCodec with fn name(_self) {
  "xor"
}

///|
impl @moonzip.Compressor for XorCodec with fn compress(self, input) {
  let out = Bytes::makei(input.length(), fn(i) { input[i] ^ self.key })
  out
}

///|
impl @moonzip.Decompressor for XorCodec with fn name(_self) {
  "xor"
}

///|
impl @moonzip.Decompressor for XorCodec with fn decompress(self, input, limit~) {
  if input.length() > limit {
    raise @moonzip.Refused::TooBig(limit~)
  }
  Bytes::makei(input.length(), fn(i) { input[i] ^ self.key })
}

///|
test "registry registers diy codec and enforces limit" {
  let reg = @moonzip.Registry::new()
  let diy : XorCodec = { key: b'\x5a', }
  reg.register(diy)
  assert_true(reg.has_compressor("xor"))
  assert_true(reg.has_decompressor("xor"))
  let raw = b"hello moonzip"
  let packed = reg.compress("xor", raw[:])
  assert_eq(reg.decompress("xor", packed[:]), raw)
  let too_big = try {
    ignore(reg.decompress("xor", packed[:], limit=4))
    false
  } catch {
    @moonzip.Refused::TooBig(..) => true
    _ => false
  }
  assert_true(too_big)
}
