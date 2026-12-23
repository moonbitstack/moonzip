///|
test "moonzip formal laws" {
  assert_eq(@laws.clamp_window_bits(4), 9)
  assert_eq(@laws.clamp_window_bits(30), 24)
  assert_eq(@laws.clamp_window_bits(15), 15)
  assert_eq(@laws.remaining_stream_bytes(12, 100), 88)
  assert_true(@laws.valid_deflate_level(6))
}
