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
    raise @moonzip.Refused::Exceeded(limit~)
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
    @moonzip.Refused::Exceeded(..) => true
    _ => false
  }
  assert_true(too_big)
}

///|
struct XorStream {
  key : Byte
}

///|
impl @moonzip.StreamCompressor for XorStream with fn name(_self) {
  "xor-stream"
}

///|
impl @moonzip.StreamCompressor for XorStream with fn push(self, input) {
  Bytes::makei(input.length(), i => input[i] ^ self.key)
}

///|
impl @moonzip.StreamCompressor for XorStream with fn flush(_self) {
  b""
}

///|
impl @moonzip.StreamCompressor for XorStream with fn finish(_self) {
  b""
}

///|
struct XorUnstream {
  key : Byte
  limit : Int32
  mut seen : Int32
}

///|
impl @moonzip.StreamDecompressor for XorUnstream with fn name(_self) {
  "xor-stream"
}

///|
impl @moonzip.StreamDecompressor for XorUnstream with fn push(self, input) {
  self.seen += input.length()
  if self.seen > self.limit {
    raise @moonzip.Refused::Exceeded(limit=self.limit)
  }
  Bytes::makei(input.length(), i => input[i] ^ self.key)
}

///|
impl @moonzip.StreamDecompressor for XorUnstream with fn finish(_self) {
  b""
}

///|
test "ErrorClassified maps Exceeded to Exceeded and format errors to Refused" {
  assert_eq(
    @moonward.ErrorClassified::error_class(@moonzip.Refused::Exceeded(limit=10)),
    @moonward.Exceeded,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(@moonzip.Refused::Truncated(at=3)),
    @moonward.Refused,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      @moonzip.Refused::Header(at=0, what="bad"),
    ),
    @moonward.Refused,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      @moonzip.Refused::Checksum(want=1U, got=2U),
    ),
    @moonward.Refused,
  )
}

///|
test "Registry streaming factories and safe_entry_path guard traversal" {
  let reg = @moonzip.Registry::new()
  reg.register_stream_compressor("xor", () => XorStream::{ key: b'\x2a', })
  reg.register_stream_decompressor("xor", limit => XorUnstream::{
    key: b'\x2a',
    limit,
    seen: 0,
  })
  assert_true(reg.has_stream_compressor("xor"))
  assert_true(reg.has_stream_decompressor("xor"))

  let w = reg.open_compressor("xor")
  let c1 = w.push(b"hello ")
  let c2 = w.push(b"stream")
  let c3 = w.finish()
  let r = reg.open_decompressor("xor", limit=32)
  let out = r.push(c1) + r.push(c2) + r.push(c3) + r.finish()
  assert_eq(out, b"hello stream")

  let bounded = reg.open_decompressor("xor", limit=4)
  let hit_limit = try {
    ignore(bounded.push(c1))
    false
  } catch {
    @moonzip.Refused::Exceeded(limit=4) => true
    _ => false
  }
  assert_true(hit_limit)

  assert_eq(
    @moonzip.safe_entry_path("/var/extract", "sub/file.txt"),
    "/var/extract/sub/file.txt",
  )
  let zipslip = try {
    ignore(@moonzip.safe_entry_path("/var/extract", "../../etc/passwd"))
    false
  } catch {
    @moonzip.Refused::Header(..) => true
    _ => false
  }
  assert_true(zipslip)
  let abs_escape = try {
    ignore(@moonzip.safe_entry_path("/var/extract", "/etc/passwd"))
    false
  } catch {
    @moonzip.Refused::Header(..) => true
    _ => false
  }
  assert_true(abs_escape)
}
