///|
test "moonzip formal laws" {
  assert_eq(@laws.clamp_window_bits(4), 9)
  assert_eq(@laws.clamp_window_bits(30), 24)
  assert_eq(@laws.clamp_window_bits(15), 15)
  assert_eq(@laws.remaining_stream_bytes(12, 100), 88)
  assert_true(@laws.valid_deflate_level(6))
  assert_eq(@laws.deduct_quota(100L, 40L), 60L)
  assert_eq(@laws.deduct_quota(40L, 100L), 0L)
  assert_true(@laws.within_ratio(10L, 1000L, 100L))
  assert_false(@laws.within_ratio(10L, 1001L, 100L))
  assert_eq(@laws.zip64_next_offset(5_000_000_000L, 4096L), 5_000_004_096L)
  assert_true(@laws.seek_frame_covers(100L, 200L, 150L))
  assert_false(@laws.seek_frame_covers(100L, 200L, 200L))
}
