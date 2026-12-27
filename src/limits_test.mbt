// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "Limits resolve follows Preset < Record < Flat precedence" {
  let base : @moonzip.Limits = {
    max_bytes: 1024L,
    max_ratio: 100,
    max_entries: 50,
  }
  let resolved = @moonzip.Limits::resolve(
    preset=@moonzip.Limits::strict(),
    base~,
    max_ratio=32,
  )
  assert_eq(resolved.max_bytes, 1024L)
  assert_eq(resolved.max_ratio, 32)
  assert_eq(resolved.max_entries, 50)
}

///|
test "Quota enforces max_bytes, max_ratio, and max_entries in real time" {
  let limits : @moonzip.Limits = {
    max_bytes: 10_000L,
    max_ratio: 4,
    max_entries: 2,
  }
  let q = @moonzip.Quota::new(limits~)
  q.spend(4000L, in_delta=1000L)
  assert_eq(q.remaining(), 6000L)
  let ratio_hit = try {
    q.spend(1000L, in_delta=0L)
    false
  } catch {
    @moonzip.Refused::Exceeded(..) => true
    _ => false
  }
  assert_true(ratio_hit)

  q.take_entry()
  q.take_entry()
  let entry_hit = try {
    q.take_entry()
    false
  } catch {
    @moonzip.Refused::Exceeded(..) => true
    _ => false
  }
  assert_true(entry_hit)
}
