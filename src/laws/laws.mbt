///|
/// Clamp a compression sliding window width to `[9, 24]` bits.
pub fn clamp_window_bits(
  bits : Int32,
) -> Int32 where {
  proof_ensure: r => valid_window_bits(r),
} {
  if bits < 9 {
    9
  } else if bits > 24 {
    24
  } else {
    bits
  }
}

///|
/// Compute the remaining stream bytes from `pos` to `len`.
pub fn remaining_stream_bytes(
  pos : Int32,
  len : Int32,
) -> Int32 where {
  proof_require: pos >= 0 && len >= 0 && pos <= len,
  proof_ensure: r => r >= 0 && pos + r == len,
} {
  len - pos
}

///|
/// Verify that a deflate compression level lies in `[0, 9]`.
pub fn valid_deflate_level(
  level : Int32,
) -> Bool where {
  proof_require: level >= 0 && level <= 9,
  proof_ensure: r => r,
} {
  level >= 0 && level <= 9
}

///|
/// 64-bit quota deduction never underflows below zero.
pub fn deduct_quota(
  remaining : Int64,
  delta : Int64,
) -> Int64 where {
  proof_require: remaining >= 0L && delta >= 0L,
  proof_ensure: r => non_negative_quota(r) && r <= remaining,
} {
  if delta >= remaining {
    0L
  } else {
    remaining - delta
  }
}

///|
/// Expansion-ratio guard: returns true iff `out_bytes <= in_bytes * max_ratio`.
pub fn within_ratio(
  in_bytes : Int64,
  out_bytes : Int64,
  max_ratio : Int64,
) -> Bool where {
  proof_require: in_bytes >= 0L && out_bytes >= 0L && max_ratio >= 0L,
  proof_ensure: r => !r || out_bytes <= in_bytes * max_ratio,
} {
  out_bytes <= in_bytes * max_ratio
}

///|
/// ZIP64 monotonic offset law: advancing from `offset` by `size` stays ordered.
pub fn zip64_next_offset(
  offset : Int64,
  size : Int64,
) -> Int64 where {
  proof_require: offset >= 0L &&
  size >= 0L &&
  offset <= 9223372036854775807L - size,
  proof_ensure: r => valid_interval(offset, r) && r - offset == size,
} {
  offset + size
}

///|
/// Zstd SeekTable frame coverage law: `target` lies inside `[start, stop)`.
pub fn seek_frame_covers(
  start : Int64,
  stop : Int64,
  target : Int64,
) -> Bool where {
  proof_require: start >= 0L && stop >= start,
  proof_ensure: r => !r || (target >= start && target < stop),
} {
  target >= start && target < stop
}
