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
