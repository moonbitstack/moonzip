// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Streaming XXH3 hasher supporting both 64-bit and 128-bit digests.
pub struct Xxh3 {
  seed : UInt64
  secret : Bytes
  acc : FixedArray[UInt64]
  buf : FixedArray[Byte]
  mut buf_len : Int32
  mut total : UInt64
  mut nb_stripes_so_far : Int32
}

///|
pub fn Xxh3::new(seed~ : UInt64 = 0UL, secret? : BytesView) -> Xxh3 {
  let base_secret = match secret {
    Some(s) =>
      if s.length() >= 136 {
        s.to_owned()
      } else {
        xxh3_default_secret
      }
    None => xxh3_secret_with_seed(xxh3_default_secret[:], seed)
  }
  let acc : FixedArray[UInt64] = [
    xxh32_p3.to_uint64(),
    xxh64_p1,
    xxh64_p2,
    xxh64_p3,
    xxh64_p4,
    xxh32_p2.to_uint64(),
    xxh64_p5,
    xxh32_p1.to_uint64(),
  ]
  {
    seed,
    secret: base_secret,
    acc,
    buf: FixedArray::make(256, b'\x00'),
    buf_len: 0,
    total: 0UL,
    nb_stripes_so_far: 0,
  }
}

///|
fn Xxh3::consume_stripe(self : Xxh3, stripe : BytesView) -> Unit {
  let nb_stripes_per_block = (self.secret.length() - 64) / 8
  let s_off = self.nb_stripes_so_far * 8
  xxh3_accumulate512(self.acc, stripe, self.secret[s_off:s_off + 64])
  self.nb_stripes_so_far += 1
  if self.nb_stripes_so_far == nb_stripes_per_block {
    xxh3_scramble_acc(
      self.acc,
      self.secret[self.secret.length() - 64:self.secret.length()],
    )
    self.nb_stripes_so_far = 0
  }
}

///|
pub fn Xxh3::push(self : Xxh3, data : BytesView) -> Unit {
  let n = data.length()
  if n == 0 {
    return
  }
  self.total += n.to_uint64()
  if self.buf_len + n <= 256 {
    for i in 0..<n {
      self.buf[self.buf_len + i] = data[i]
    }
    self.buf_len += n
    return
  }
  let mut at = 0
  if self.buf_len > 0 {
    let take = 256 - self.buf_len
    for i in 0..<take {
      self.buf[self.buf_len + i] = data[at + i]
    }
    let b = Bytes::from_array(self.buf[:])
    for s in 0..<4 {
      self.consume_stripe(b[s * 64:s * 64 + 64])
    }
    self.buf_len = 0
    at += take
  }
  while at + 64 < n {
    self.consume_stripe(data[at:at + 64])
    at += 64
  }
  while at < n {
    self.buf[self.buf_len] = data[at]
    self.buf_len += 1
    at += 1
  }
}

///|
fn Xxh3::finalize_acc(self : Xxh3) -> FixedArray[UInt64] {
  let acc = self.acc.copy()
  let nb_stripes_per_block = (self.secret.length() - 64) / 8
  let mut stripes_so_far = self.nb_stripes_so_far
  let mut i = 0
  let rem = Bytes::from_array(self.buf[:self.buf_len])
  while i + 64 < self.buf_len {
    let s_off = stripes_so_far * 8
    xxh3_accumulate512(acc, rem[i:i + 64], self.secret[s_off:s_off + 64])
    stripes_so_far += 1
    if stripes_so_far == nb_stripes_per_block {
      xxh3_scramble_acc(
        acc,
        self.secret[self.secret.length() - 64:self.secret.length()],
      )
      stripes_so_far = 0
    }
    i += 64
  }
  if self.buf_len >= 64 {
    xxh3_accumulate512(
      acc,
      rem[self.buf_len - 64:self.buf_len],
      self.secret[self.secret.length() - 71:self.secret.length() - 7],
    )
  }
  acc
}

///|
/// Finalize the streaming digest as a 64-bit XXH3 hash.
pub fn Xxh3::finish64(self : Xxh3) -> UInt64 {
  if self.total <= 240UL {
    let d = Bytes::from_array(self.buf[:self.buf_len])
    return xxh3_64_short(d[:], xxh3_default_secret[:], self.seed)
  }
  let acc = self.finalize_acc()
  xxh3_merge_accs(acc, self.secret[11:75], self.total * xxh64_p1)
}

///|
/// Finalize the streaming digest as a 128-bit XXH3 hash.
pub fn Xxh3::finish128(self : Xxh3) -> @slice.Words128 {
  if self.total <= 240UL {
    let d = Bytes::from_array(self.buf[:self.buf_len])
    return xxh3_128_short(d[:], xxh3_default_secret[:], self.seed)
  }
  let acc = self.finalize_acc()
  let lo = xxh3_merge_accs(acc, self.secret[11:75], self.total * xxh64_p1)
  let hi = xxh3_merge_accs(
    acc,
    self.secret[self.secret.length() - 75:self.secret.length() - 11],
    0UL - self.total * xxh64_p2,
  )
  { lo, hi, }
}

///|
/// One-shot XXH3-64 checksum.
pub fn xxh3_64(
  data : BytesView,
  seed~ : UInt64 = 0UL,
  secret? : BytesView,
) -> UInt64 {
  if data.length() <= 240 {
    let sec = match secret {
      Some(s) => s
      None => xxh3_default_secret[:]
    }
    return xxh3_64_short(data, sec, seed)
  }
  let h = Xxh3::new(seed~, secret?)
  h.push(data)
  h.finish64()
}

///|
/// One-shot XXH3-128 checksum returning `@slice.Words128`.
pub fn xxh3_128(
  data : BytesView,
  seed~ : UInt64 = 0UL,
  secret? : BytesView,
) -> @slice.Words128 {
  if data.length() <= 240 {
    let sec = match secret {
      Some(s) => s
      None => xxh3_default_secret[:]
    }
    return xxh3_128_short(data, sec, seed)
  }
  let h = Xxh3::new(seed~, secret?)
  h.push(data)
  h.finish128()
}
