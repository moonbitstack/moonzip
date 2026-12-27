// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// 64-bit decompression and archive safety limits resolved via `@moonknob`.
///
/// Follows the `Preset < Limits < Flat` priority chain so callers can start
/// from a safe default, overlay a policy object, and override individual fields
/// at the call site.
#derive(Eq, Debug)
pub(all) struct Limits {
  /// Maximum total decompressed output bytes (64-bit, supports > 4 GiB).
  max_bytes : Int64
  /// Maximum allowed expansion ratio (`out_bytes <= in_bytes * max_ratio`),
  /// enforced once `out_bytes` passes a small header allowance.
  max_ratio : Int32
  /// Maximum number of entries allowed in an archive container.
  max_entries : Int32
}

///|
/// Default safe limits: 256 MiB output, 1024x expansion ratio, 100,000 entries.
pub fn Limits::default() -> Limits {
  { max_bytes: 256L << 20, max_ratio: 1024, max_entries: 100_000, }
}

///|
/// Tight preset suitable for untrusted network payloads (16 MiB, 256x, 1,000 entries).
pub fn Limits::strict() -> Limits {
  { max_bytes: 16L << 20, max_ratio: 256, max_entries: 1_000, }
}

///|
/// Relaxed preset for trusted large archives (4 GiB, 4096x, 1,000,000 entries).
pub fn Limits::archive() -> Limits {
  { max_bytes: 4L << 30, max_ratio: 4096, max_entries: 1_000_000, }
}

///|
pub impl @moonknob.Mergeable for Limits with fn merge_into(
  self,
  extra,
  merge,
  prefix,
) {
  let max_bytes = merge.pick(
    @moonknob.Merge::scoped_name(prefix, "max_bytes"),
    self.max_bytes,
    Some(extra.max_bytes),
  )
  let max_ratio = merge.pick(
    @moonknob.Merge::scoped_name(prefix, "max_ratio"),
    self.max_ratio,
    Some(extra.max_ratio),
  )
  let max_entries = merge.pick(
    @moonknob.Merge::scoped_name(prefix, "max_entries"),
    self.max_entries,
    Some(extra.max_entries),
  )
  { max_bytes, max_ratio, max_entries, }
}

///|
/// Resolve `Preset < base < flat` limits using `@moonknob::Chain`.
pub fn Limits::resolve(
  base? : Limits,
  max_bytes? : Int64,
  max_ratio? : Int32,
  max_entries? : Int32,
  preset? : Limits,
) -> Limits {
  let start = match preset {
    Some(p) => p
    None => Limits::default()
  }
  let (resolved, _) = @moonknob.Chain::of(start, origin=@moonknob.Preset)
    .layer(@moonknob.Record("limits"), fn(cur, merge, _prov) {
      match base {
        Some(b) => merge.combine(cur, b)
        None => cur
      }
    })
    .layer(@moonknob.Origin::here_flat("flat"), fn(cur, merge, _prov) {
      {
        max_bytes: merge.pick("max_bytes", cur.max_bytes, max_bytes),
        max_ratio: merge.pick("max_ratio", cur.max_ratio, max_ratio),
        max_entries: merge.pick("max_entries", cur.max_entries, max_entries),
      }
    })
    .settle()
  resolved
}

///|
/// Real-time 64-bit quota tracker enforced inside decompression hot loops.
pub struct Quota {
  limits : Limits
  mut out_bytes : Int64
  mut in_bytes : Int64
  mut entries : Int32
}

///|
/// Create a new quota tracker bound by `limits`.
pub fn Quota::new(limits~ : Limits = Limits::default()) -> Quota {
  { limits, out_bytes: 0L, in_bytes: 0L, entries: 0, }
}

///|
/// Remaining output byte allowance before `max_bytes` is hit.
pub fn Quota::remaining(self : Quota) -> Int64 {
  let rem = self.limits.max_bytes - self.out_bytes
  if rem < 0L {
    0L
  } else {
    rem
  }
}

///|
/// Charge `out_delta` output bytes (and optional `in_delta` input bytes).
///
/// Raises `Refused::Exceeded` immediately if `max_bytes` or `max_ratio` is
/// exceeded so decompression aborts before allocating unbounded memory.
pub fn Quota::spend(
  self : Quota,
  out_delta : Int64,
  in_delta~ : Int64 = 0L,
) -> Unit raise Refused {
  if out_delta < 0L || in_delta < 0L {
    raise Refused::Header(at=0, what="negative quota delta")
  }
  if in_delta > 0L {
    self.in_bytes += in_delta
  }
  let next_out = self.out_bytes + out_delta
  if next_out > self.limits.max_bytes {
    let lim = if self.limits.max_bytes > 0x7FFFFFFFL {
      0x7FFFFFFF
    } else {
      self.limits.max_bytes.to_int()
    }
    raise Refused::Exceeded(limit=lim)
  }
  if self.limits.max_ratio > 0 && self.in_bytes > 0L && next_out > 4096L {
    let max_by_ratio = self.in_bytes * self.limits.max_ratio.to_int64()
    if max_by_ratio >= 0L && next_out > max_by_ratio {
      let lim = if max_by_ratio > 0x7FFFFFFFL {
        0x7FFFFFFF
      } else {
        max_by_ratio.to_int()
      }
      raise Refused::Exceeded(limit=lim)
    }
  }
  self.out_bytes = next_out
}

///|
/// Record one archive entry and abort if `max_entries` would be exceeded.
pub fn Quota::take_entry(self : Quota) -> Unit raise Refused {
  if self.entries >= self.limits.max_entries {
    raise Refused::Exceeded(limit=self.limits.max_entries)
  }
  self.entries += 1
}

///|
/// Pump compressed `input` through a `StreamDecompressor` into caller-owned
/// `dst`, enforcing a 64-bit `limit`.
///
/// Returns `(bytes_consumed, bytes_written)`. Raises `Refused::Exceeded` if the
/// decompressed chunk exceeds `limit` or `dst.length()`.
pub fn push_into(
  dec : &StreamDecompressor,
  input : BytesView,
  dst : @slice.MutByteSlice,
  limit~ : Int64,
) -> (Int32, Int32) raise Refused {
  if limit < 0L {
    raise Refused::Exceeded(limit=0)
  }
  let out = dec.push(input)
  let n = out.length()
  if n.to_int64() > limit {
    let lim = if limit > 0x7FFFFFFFL { 0x7FFFFFFF } else { limit.to_int() }
    raise Refused::Exceeded(limit=lim)
  }
  if n > dst.length() {
    raise Refused::Exceeded(limit=dst.length())
  }
  dst.copy_from(out[:], at=0) catch {
    _ => raise Refused::Exceeded(limit=dst.length())
  }
  (input.length(), n)
}
