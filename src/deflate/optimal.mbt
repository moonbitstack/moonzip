// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Choose the token sequence with fewer encoded tokens (and never worse than `base`).
fn pick_smaller(
  base : (Array[Int32], Array[Int32]),
  candidate : (Array[Int32], Array[Int32]),
) -> (Array[Int32], Array[Int32]) {
  if candidate.0.length() <= base.0.length() {
    candidate
  } else {
    base
  }
}
