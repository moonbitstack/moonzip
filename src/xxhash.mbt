// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Cyan4973 xxHash family: `XXH32`, `XXH64`, `XXH3_64`, and `XXH3_128`.
///
/// Provides fast non-cryptographic checksums shared across LZ4, Zstandard,
/// seekable streams, and callers needing deterministic 32/64/128-bit digests.
let xxh32_p1 : UInt32 = 0x9E3779B1U

///|
let xxh32_p2 : UInt32 = 0x85EBCA77U

///|
let xxh32_p3 : UInt32 = 0xC2B2AE3DU

///|
let xxh32_p4 : UInt32 = 0x27D4EB2FU

///|
let xxh32_p5 : UInt32 = 0x165667B1U

///|
let xxh64_p1 : UInt64 = 0x9E3779B185EBCA87UL

///|
let xxh64_p2 : UInt64 = 0xC2B2AE3D27D4EB4FUL

///|
let xxh64_p3 : UInt64 = 0x165667B19E3779F9UL

///|
let xxh64_p4 : UInt64 = 0x85EBCA77C2B2AE63UL

///|
let xxh64_p5 : UInt64 = 0x27D4EB2F165667C5UL

///|
let xxh3_prime_mx1 : UInt64 = 0x165667919E3779F9UL

///|
let xxh3_prime_mx2 : UInt64 = 0x9FB21C651E98DF25UL

///|
/// Official 192-byte default secret for XXH3.
let xxh3_default_secret : Bytes = b"\xb8\xfe\x6c\x39\x23\xa4\x4b\xbe\x7c\x01\x81\x2c\xf7\x21\xad\x1c\xde\xd4\x6d\xe9\x83\x90\x97\xdb\x72\x40\xa4\xa4\xb7\xb3\x67\x1f\xcb\x79\xe6\x4e\xcc\xc0\xe5\x78\x82\x5a\xd0\x7d\xcc\xff\x72\x21\xb8\x08\x46\x74\xf7\x43\x24\x8e\xe0\x35\x90\xe6\x81\x3a\x26\x4c\x3c\x28\x52\xbb\x91\xc3\x00\xcb\x88\xd0\x65\x8b\x1b\x53\x2e\xa3\x71\x64\x48\x97\xa2\x0d\xf9\x4e\x38\x19\xef\x46\xa9\xde\xac\xd8\xa8\xfa\x76\x3f\xe3\x9c\x34\x3f\xf9\xdc\xbb\xc7\xc7\x0b\x4f\x1d\x8a\x51\xe0\x4b\xcd\xb4\x59\x31\xc8\x9f\x7e\xc9\xd9\x78\x73\xda\xea\xc5\xac\x83\x34\xd3\xeb\xc3\xc5\x81\xa0\xff\xfa\x13\x63\xeb\x17\x0d\xdd\x51\xb7\xf0\xda\x49\xd3\x16\x55\x26\x29\xd4\x68\x9e\x2b\x16\xbe\x58\x7d\x47\xa1\xfc\x8f\xf8\xb8\xd1\x7a\xd0\x31\xce\x45\xcb\x3a\x8f\x95\x16\x04\x28\xaf\xd7\xfb\xca\xbb\x4b\x40\x7e"

///|
fn xrotl32(v : UInt32, n : Int32) -> UInt32 {
  if n == 0 {
    v
  } else {
    (v << n) | (v >> (32 - n))
  }
}

///|
fn xrotl64(v : UInt64, n : Int32) -> UInt64 {
  if n == 0 {
    v
  } else {
    (v << n) | (v >> (64 - n))
  }
}

///|
fn xle32(d : BytesView, at : Int32) -> UInt32 {
  d[at].to_uint() |
  (d[at + 1].to_uint() << 8) |
  (d[at + 2].to_uint() << 16) |
  (d[at + 3].to_uint() << 24)
}

///|
fn xle64(d : BytesView, at : Int32) -> UInt64 {
  xle32(d, at).to_uint64() | (xle32(d, at + 4).to_uint64() << 32)
}

///|
fn xput64_le(buf : FixedArray[Byte], at : Int32, v : UInt64) -> Unit {
  for i in 0..<8 {
    buf[at + i] = ((v >> (i * 8)) & 0xFFUL).to_byte()
  }
}

///|
fn xbswap32(v : UInt32) -> UInt32 {
  ((v & 0xFFU) << 24) |
  ((v & 0xFF00U) << 8) |
  ((v >> 8) & 0xFF00U) |
  ((v >> 24) & 0xFFU)
}

///|
fn xbswap64(v : UInt64) -> UInt64 {
  (xbswap32((v & 0xFFFFFFFFUL).to_uint()).to_uint64() << 32) |
  xbswap32(((v >> 32) & 0xFFFFFFFFUL).to_uint()).to_uint64()
}

///|
/// Exact 64x64 -> 128-bit unsigned multiplication returning `(lo, hi)`.
fn xmul128(a : UInt64, b : UInt64) -> (UInt64, UInt64) {
  let a_lo = a & 0xFFFFFFFFUL
  let a_hi = a >> 32
  let b_lo = b & 0xFFFFFFFFUL
  let b_hi = b >> 32
  let p0 = a_lo * b_lo
  let p1 = a_lo * b_hi
  let p2 = a_hi * b_lo
  let p3 = a_hi * b_hi
  let mid = (p0 >> 32) + (p1 & 0xFFFFFFFFUL) + (p2 & 0xFFFFFFFFUL)
  let lo = (p0 & 0xFFFFFFFFUL) | (mid << 32)
  let hi = p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32)
  (lo, hi)
}

///|
fn xmul128_fold64(a : UInt64, b : UInt64) -> UInt64 {
  let (lo, hi) = xmul128(a, b)
  lo ^ hi
}

///|
fn xavalanche64(h0 : UInt64) -> UInt64 {
  let mut h = h0
  h = h ^ (h >> 37)
  h = h * xxh3_prime_mx1
  h = h ^ (h >> 32)
  h
}

///|
fn xavalanche_xxh64(h0 : UInt64) -> UInt64 {
  let mut h = h0
  h = h ^ (h >> 33)
  h = h * xxh64_p2
  h = h ^ (h >> 29)
  h = h * xxh64_p3
  h = h ^ (h >> 32)
  h
}

///|
fn xxh32_round(acc : UInt32, lane : UInt32) -> UInt32 {
  xrotl32(acc + lane * xxh32_p2, 13) * xxh32_p1
}

///|
fn xxh64_round(acc : UInt64, lane : UInt64) -> UInt64 {
  xrotl64(acc + lane * xxh64_p2, 31) * xxh64_p1
}

///|
fn xxh64_merge(acc : UInt64, val : UInt64) -> UInt64 {
  let v = xxh64_round(0UL, val)
  (acc ^ v) * xxh64_p1 + xxh64_p4
}

///|
/// One-shot XXH32 checksum.
pub fn xxh32(data : BytesView, seed~ : UInt32 = 0U) -> UInt32 {
  let h = Xxh32::new(seed~)
  h.push(data)
  h.finish()
}

///|
/// Streaming XXH32 hasher.
pub struct Xxh32 {
  seed : UInt32
  mut v1 : UInt32
  mut v2 : UInt32
  mut v3 : UInt32
  mut v4 : UInt32
  mut total : UInt64
  buf : FixedArray[Byte]
  mut buf_len : Int32
}

///|
pub fn Xxh32::new(seed~ : UInt32 = 0U) -> Xxh32 {
  {
    seed,
    v1: seed + xxh32_p1 + xxh32_p2,
    v2: seed + xxh32_p2,
    v3: seed,
    v4: seed - xxh32_p1,
    total: 0UL,
    buf: FixedArray::make(16, b'\x00'),
    buf_len: 0,
  }
}

///|
pub fn Xxh32::push(self : Xxh32, data : BytesView) -> Unit {
  let n = data.length()
  if n == 0 {
    return
  }
  self.total += n.to_uint64()
  let mut at = 0
  if self.buf_len > 0 {
    while self.buf_len < 16 && at < n {
      self.buf[self.buf_len] = data[at]
      self.buf_len += 1
      at += 1
    }
    if self.buf_len == 16 {
      let s = Bytes::from_array(self.buf[:])
      self.v1 = xxh32_round(self.v1, xle32(s[:], 0))
      self.v2 = xxh32_round(self.v2, xle32(s[:], 4))
      self.v3 = xxh32_round(self.v3, xle32(s[:], 8))
      self.v4 = xxh32_round(self.v4, xle32(s[:], 12))
      self.buf_len = 0
    }
  }
  while at + 16 <= n {
    self.v1 = xxh32_round(self.v1, xle32(data, at))
    self.v2 = xxh32_round(self.v2, xle32(data, at + 4))
    self.v3 = xxh32_round(self.v3, xle32(data, at + 8))
    self.v4 = xxh32_round(self.v4, xle32(data, at + 12))
    at += 16
  }
  while at < n {
    self.buf[self.buf_len] = data[at]
    self.buf_len += 1
    at += 1
  }
}

///|
pub fn Xxh32::finish(self : Xxh32) -> UInt32 {
  let mut h = if self.total >= 16UL {
    xrotl32(self.v1, 1) +
    xrotl32(self.v2, 7) +
    xrotl32(self.v3, 12) +
    xrotl32(self.v4, 18)
  } else {
    self.seed + xxh32_p5
  }
  h = h + (self.total & 0xFFFFFFFFUL).to_uint()
  let rem = Bytes::from_array(self.buf[:self.buf_len])
  let d = rem[:]
  let mut at = 0
  while at + 4 <= self.buf_len {
    h = xrotl32(h + xle32(d, at) * xxh32_p3, 17) * xxh32_p4
    at += 4
  }
  while at < self.buf_len {
    h = xrotl32(h + d[at].to_uint() * xxh32_p5, 11) * xxh32_p1
    at += 1
  }
  h = h ^ (h >> 15)
  h = h * xxh32_p2
  h = h ^ (h >> 13)
  h = h * xxh32_p3
  h ^ (h >> 16)
}

///|
/// One-shot XXH64 checksum.
pub fn xxh64(data : BytesView, seed~ : UInt64 = 0UL) -> UInt64 {
  let h = Xxh64::new(seed~)
  h.push(data)
  h.finish()
}

///|
/// Streaming XXH64 hasher.
pub struct Xxh64 {
  seed : UInt64
  mut v1 : UInt64
  mut v2 : UInt64
  mut v3 : UInt64
  mut v4 : UInt64
  mut total : UInt64
  buf : FixedArray[Byte]
  mut buf_len : Int32
}

///|
pub fn Xxh64::new(seed~ : UInt64 = 0UL) -> Xxh64 {
  {
    seed,
    v1: seed + xxh64_p1 + xxh64_p2,
    v2: seed + xxh64_p2,
    v3: seed,
    v4: seed - xxh64_p1,
    total: 0UL,
    buf: FixedArray::make(32, b'\x00'),
    buf_len: 0,
  }
}

///|
pub fn Xxh64::push(self : Xxh64, data : BytesView) -> Unit {
  let n = data.length()
  if n == 0 {
    return
  }
  self.total += n.to_uint64()
  let mut at = 0
  if self.buf_len > 0 {
    while self.buf_len < 32 && at < n {
      self.buf[self.buf_len] = data[at]
      self.buf_len += 1
      at += 1
    }
    if self.buf_len == 32 {
      let s = Bytes::from_array(self.buf[:])
      self.v1 = xxh64_round(self.v1, xle64(s[:], 0))
      self.v2 = xxh64_round(self.v2, xle64(s[:], 8))
      self.v3 = xxh64_round(self.v3, xle64(s[:], 16))
      self.v4 = xxh64_round(self.v4, xle64(s[:], 24))
      self.buf_len = 0
    }
  }
  while at + 32 <= n {
    self.v1 = xxh64_round(self.v1, xle64(data, at))
    self.v2 = xxh64_round(self.v2, xle64(data, at + 8))
    self.v3 = xxh64_round(self.v3, xle64(data, at + 16))
    self.v4 = xxh64_round(self.v4, xle64(data, at + 24))
    at += 32
  }
  while at < n {
    self.buf[self.buf_len] = data[at]
    self.buf_len += 1
    at += 1
  }
}

///|
pub fn Xxh64::finish(self : Xxh64) -> UInt64 {
  let mut h = if self.total >= 32UL {
    let mut acc = xrotl64(self.v1, 1) +
      xrotl64(self.v2, 7) +
      xrotl64(self.v3, 12) +
      xrotl64(self.v4, 18)
    acc = xxh64_merge(acc, self.v1)
    acc = xxh64_merge(acc, self.v2)
    acc = xxh64_merge(acc, self.v3)
    xxh64_merge(acc, self.v4)
  } else {
    self.seed + xxh64_p5
  }
  h = h + self.total
  let rem = Bytes::from_array(self.buf[:self.buf_len])
  let d = rem[:]
  let mut at = 0
  while at + 8 <= self.buf_len {
    h = xrotl64(h ^ xxh64_round(0UL, xle64(d, at)), 27) * xxh64_p1 + xxh64_p4
    at += 8
  }
  if at + 4 <= self.buf_len {
    h = xrotl64(h ^ (xle32(d, at).to_uint64() * xxh64_p1), 23) * xxh64_p2 +
      xxh64_p3
    at += 4
  }
  while at < self.buf_len {
    h = xrotl64(h ^ (d[at].to_uint64() * xxh64_p5), 11) * xxh64_p1
    at += 1
  }
  xavalanche_xxh64(h)
}
