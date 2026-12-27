// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn xxh3_secret_with_seed(secret : BytesView, seed : UInt64) -> Bytes {
  if seed == 0UL {
    return secret.to_owned()
  }
  let n = secret.length()
  let out = FixedArray::make(n, b'\x00')
  let mut i = 0
  while i + 16 <= n {
    xput64_le(out, i, xle64(secret, i) + seed)
    xput64_le(out, i + 8, xle64(secret, i + 8) - seed)
    i += 16
  }
  Bytes::from_array(out[:])
}

///|
fn xxh3_mix16(data : BytesView, secret : BytesView, seed : UInt64) -> UInt64 {
  let lo = xle64(data, 0) ^ (xle64(secret, 0) + seed)
  let hi = xle64(data, 8) ^ (xle64(secret, 8) - seed)
  xmul128_fold64(lo, hi)
}

///|
fn xxh3_mix32(
  acc : (UInt64, UInt64),
  d1 : BytesView,
  d2 : BytesView,
  secret : BytesView,
  seed : UInt64,
) -> (UInt64, UInt64) {
  let (lo0, hi0) = acc
  let lo = lo0 + xxh3_mix16(d1, secret[0:16], seed)
  let lo2 = lo ^ (xle64(d2, 0) + xle64(d2, 8))
  let hi = hi0 + xxh3_mix16(d2, secret[16:32], seed)
  let hi2 = hi ^ (xle64(d1, 0) + xle64(d1, 8))
  (lo2, hi2)
}

///|
fn xxh3_accumulate512(
  acc : FixedArray[UInt64],
  stripe : BytesView,
  secret : BytesView,
) -> Unit {
  for i in 0..<8 {
    let data_val = xle64(stripe, i * 8)
    let data_key = data_val ^ xle64(secret, i * 8)
    acc[i ^ 1] = acc[i ^ 1] + data_val
    acc[i] = acc[i] + (data_key & 0xFFFFFFFFUL) * (data_key >> 32)
  }
}

///|
fn xxh3_scramble_acc(acc : FixedArray[UInt64], secret : BytesView) -> Unit {
  for i in 0..<8 {
    let key = xle64(secret, i * 8)
    let mut v = acc[i]
    v = v ^ (v >> 47)
    v = v ^ key
    v = v * xxh32_p1.to_uint64()
    acc[i] = v
  }
}

///|
fn xxh3_merge_accs(
  acc : FixedArray[UInt64],
  secret : BytesView,
  start : UInt64,
) -> UInt64 {
  let mut result = start
  for i in 0..<4 {
    result += xmul128_fold64(
      acc[i * 2] ^ xle64(secret, i * 16),
      acc[i * 2 + 1] ^ xle64(secret, i * 16 + 8),
    )
  }
  xavalanche64(result)
}

///|
fn xxh3_64_short(data : BytesView, secret : BytesView, seed : UInt64) -> UInt64 {
  let len = data.length()
  if len == 0 {
    return xavalanche_xxh64(seed ^ (xle64(secret, 56) ^ xle64(secret, 64)))
  }
  if len <= 3 {
    let c1 = data[0].to_uint()
    let c2 = data[len >> 1].to_uint()
    let c3 = data[len - 1].to_uint()
    let combined = (c1 << 16) |
      (c2 << 24) |
      c3 |
      (len.reinterpret_as_uint() << 8)
    let bitflip = (xle32(secret, 0) ^ xle32(secret, 4)).to_uint64() + seed
    return xavalanche_xxh64(combined.to_uint64() ^ bitflip)
  }
  if len <= 8 {
    let s = seed ^ (xbswap32((seed & 0xFFFFFFFFUL).to_uint()).to_uint64() << 32)
    let input_first = xle32(data, 0).to_uint64()
    let input_last = xle32(data, len - 4).to_uint64()
    let bitflip = (xle64(secret, 8) ^ xle64(secret, 16)) - s
    let keyed = (input_last + (input_first << 32)) ^ bitflip
    let mut r = keyed ^ (xrotl64(keyed, 49) ^ xrotl64(keyed, 24))
    r = r * xxh3_prime_mx2
    r = r ^ ((r >> 35) + len.to_uint64())
    r = r * xxh3_prime_mx2
    return r ^ (r >> 28)
  }
  if len <= 16 {
    let bitflip1 = (xle64(secret, 24) ^ xle64(secret, 32)) + seed
    let bitflip2 = (xle64(secret, 40) ^ xle64(secret, 48)) - seed
    let input_lo = xle64(data, 0) ^ bitflip1
    let input_hi = xle64(data, len - 8) ^ bitflip2
    let acc = len.to_uint64() +
      xbswap64(input_lo) +
      input_hi +
      xmul128_fold64(input_lo, input_hi)
    return xavalanche64(acc)
  }
  if len <= 128 {
    let mut acc = len.to_uint64() * xxh64_p1
    if len > 32 {
      if len > 64 {
        if len > 96 {
          acc += xxh3_mix16(data[48:64], secret[96:112], seed)
          acc += xxh3_mix16(data[len - 64:len - 48], secret[112:128], seed)
        }
        acc += xxh3_mix16(data[32:48], secret[64:80], seed)
        acc += xxh3_mix16(data[len - 48:len - 32], secret[80:96], seed)
      }
      acc += xxh3_mix16(data[16:32], secret[32:48], seed)
      acc += xxh3_mix16(data[len - 32:len - 16], secret[48:64], seed)
    }
    acc += xxh3_mix16(data[0:16], secret[0:16], seed)
    acc += xxh3_mix16(data[len - 16:len], secret[16:32], seed)
    return xavalanche64(acc)
  }
  let mut acc = len.to_uint64() * xxh64_p1
  let nb_rounds = len / 16
  for i in 0..<8 {
    acc += xxh3_mix16(
      data[i * 16:i * 16 + 16],
      secret[i * 16:i * 16 + 16],
      seed,
    )
  }
  acc = xavalanche64(acc)
  for i in 8..<nb_rounds {
    let s_off = (i - 8) * 16 + 3
    acc += xxh3_mix16(data[i * 16:i * 16 + 16], secret[s_off:s_off + 16], seed)
  }
  acc += xxh3_mix16(data[len - 16:len], secret[119:135], seed)
  xavalanche64(acc)
}

///|
fn xxh3_128_short(
  data : BytesView,
  secret : BytesView,
  seed : UInt64,
) -> @slice.Words128 {
  let len = data.length()
  if len == 0 {
    let bitflipl = xle64(secret, 64) ^ xle64(secret, 72)
    let bitfliph = xle64(secret, 80) ^ xle64(secret, 88)
    return {
      lo: xavalanche_xxh64(seed ^ bitflipl),
      hi: xavalanche_xxh64(seed ^ bitfliph),
    }
  }
  if len <= 3 {
    let c1 = data[0].to_uint()
    let c2 = data[len >> 1].to_uint()
    let c3 = data[len - 1].to_uint()
    let combinedl = (c1 << 16) |
      (c2 << 24) |
      c3 |
      (len.reinterpret_as_uint() << 8)
    let combinedh = xrotl32(xbswap32(combinedl), 13)
    let bitflipl = (xle32(secret, 0) ^ xle32(secret, 4)).to_uint64() + seed
    let bitfliph = (xle32(secret, 8) ^ xle32(secret, 12)).to_uint64() - seed
    return {
      lo: xavalanche_xxh64(combinedl.to_uint64() ^ bitflipl),
      hi: xavalanche_xxh64(combinedh.to_uint64() ^ bitfliph),
    }
  }
  if len <= 8 {
    let s = seed ^ (xbswap32((seed & 0xFFFFFFFFUL).to_uint()).to_uint64() << 32)
    let input_first = xle32(data, 0).to_uint64()
    let input_last = xle32(data, len - 4).to_uint64()
    let combined = input_first + (input_last << 32)
    let bitflip = (xle64(secret, 16) ^ xle64(secret, 24)) + s
    let keyed = combined ^ bitflip
    let (m_lo, m_hi) = xmul128(keyed, xxh64_p1 + (len.to_uint64() << 2))
    let hi = m_hi + (m_lo << 1)
    let lo = m_lo ^ (hi >> 3)
    let lo2 = xavalanche64(lo ^ (lo >> 35))
    return { lo: lo2, hi: xavalanche64(hi), }
  }
  if len <= 16 {
    let bitflipl = (xle64(secret, 32) ^ xle64(secret, 40)) - seed
    let bitfliph = (xle64(secret, 48) ^ xle64(secret, 56)) + seed
    let input_lo = xle64(data, 0)
    let input_hi = xle64(data, len - 8)
    let (m1_lo, _m1_hi) = xmul128(input_lo ^ input_hi ^ bitflipl, xxh64_p1)
    let lo = m1_lo + ((len.to_uint64() - 1UL) << 54)
    let hi = input_hi ^ bitfliph
    let hi2 = hi + (hi & 0xFFFFFFFFUL) * (xxh64_p2 - 1UL)
    let lo2 = lo ^ xbswap64(hi2)
    let (m2_lo, m2_hi) = xmul128(lo2, xxh64_p2)
    let hi3 = m2_hi + hi2 * xxh64_p2
    return { lo: xavalanche64(m2_lo), hi: xavalanche64(hi3), }
  }
  if len <= 128 {
    let mut acc = (len.to_uint64() * xxh64_p1, 0UL)
    if len > 32 {
      if len > 64 {
        if len > 96 {
          acc = xxh3_mix32(
            acc,
            data[48:64],
            data[len - 64:len - 48],
            secret[96:128],
            seed,
          )
        }
        acc = xxh3_mix32(
          acc,
          data[32:48],
          data[len - 48:len - 32],
          secret[64:96],
          seed,
        )
      }
      acc = xxh3_mix32(
        acc,
        data[16:32],
        data[len - 32:len - 16],
        secret[32:64],
        seed,
      )
    }
    acc = xxh3_mix32(acc, data[0:16], data[len - 16:len], secret[0:32], seed)
    let (lo0, hi0) = acc
    let lo = lo0 + hi0
    let hi = lo0 * xxh64_p1 +
      hi0 * xxh64_p4 +
      (len.to_uint64() - seed) * xxh64_p2
    return { lo: xavalanche64(lo), hi: 0UL - xavalanche64(hi), }
  }
  let mut acc = (len.to_uint64() * xxh64_p1, 0UL)
  let nb_rounds = len / 32
  for i in 0..<4 {
    acc = xxh3_mix32(
      acc,
      data[i * 32:i * 32 + 16],
      data[i * 32 + 16:i * 32 + 32],
      secret[i * 32:i * 32 + 32],
      seed,
    )
  }
  let (lo0, hi0) = acc
  acc = (xavalanche64(lo0), xavalanche64(hi0))
  for i in 4..<nb_rounds {
    let s_off = (i - 4) * 32 + 3
    acc = xxh3_mix32(
      acc,
      data[i * 32:i * 32 + 16],
      data[i * 32 + 16:i * 32 + 32],
      secret[s_off:s_off + 32],
      seed,
    )
  }
  acc = xxh3_mix32(
    acc,
    data[len - 16:len],
    data[len - 32:len - 16],
    secret[103:135],
    0UL - seed,
  )
  let (l1, h1) = acc
  let lo = l1 + h1
  let hi = l1 * xxh64_p1 + h1 * xxh64_p4 + (len.to_uint64() - seed) * xxh64_p2
  { lo: xavalanche64(lo), hi: 0UL - xavalanche64(hi), }
}
