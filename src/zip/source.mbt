// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A random-access ZIP/ZIP64 archive reader backed by a `@slice.ByteSource`.
///
/// Only the tail window (to locate the end-of-central-directory and optional
/// Zip64 records) and the central directory itself are read on `open`; member
/// payloads are fetched on demand at their 64-bit `Int64` local-header offset,
/// supporting archives larger than 2 GiB / 4 GiB without materialising the
/// whole archive in memory.
struct Archive {
  source : &@slice.ByteSource
  entries : Array[Listed]
}

///|
fn read_source(
  source : &@slice.ByteSource,
  offset : Int64,
  len : Int32,
) -> Bytes raise @moonzip.Refused {
  @slice.read_bytes_at(source, offset, len) catch {
    _ => raise @moonzip.Truncated(at=offset.to_int())
  }
}

///|
fn parse_directory_slice(
  dir : BytesView,
  count : Int64,
) -> Array[Listed] raise @moonzip.Refused {
  let out : Array[Listed] = []
  let mut at = 0
  for _ in 0..<count.to_int() {
    guard at + 46 <= dir.length() && read32(dir, at) == 0x02014B50U else {
      raise @moonzip.Header(
        at~,
        what="a central directory entry without its signature",
      )
    }
    let flags = read16(dir, at + 8)
    let name_len = read16(dir, at + 28)
    let extra_len = read16(dir, at + 30)
    let comment_len = read16(dir, at + 32)
    let head = at + 46
    guard head + name_len + extra_len + comment_len <= dir.length() else {
      raise @moonzip.Truncated(at~)
    }
    let extra = dir[head + name_len:head + name_len + extra_len]
    let mut packed = read32(dir, at + 20).to_int64()
    let mut unpacked = read32(dir, at + 24).to_int64()
    let mut offset = read32(dir, at + 42).to_int64()
    if packed == 0xFFFFFFFFL || unpacked == 0xFFFFFFFFL || offset == 0xFFFFFFFFL {
      let wide = widen(
        extra,
        want_unpacked=unpacked == 0xFFFFFFFFL,
        want_packed=packed == 0xFFFFFFFFL,
        want_offset=offset == 0xFFFFFFFFL,
      )
      if unpacked == 0xFFFFFFFFL {
        match wide.unpacked {
          Some(v) => unpacked = v
          None =>
            raise @moonzip.Header(
              at=at + 24,
              what="a size that is in no field this reader can see",
            )
        }
      }
      if packed == 0xFFFFFFFFL {
        match wide.packed {
          Some(v) => packed = v
          None =>
            raise @moonzip.Header(
              at=at + 20,
              what="a size that is in no field this reader can see",
            )
        }
      }
      if offset == 0xFFFFFFFFL {
        match wide.offset {
          Some(v) => offset = v
          None =>
            raise @moonzip.Header(
              at=at + 42,
              what="an offset that is in no field this reader can see",
            )
        }
      }
    }
    let method_field = read16(dir, at + 10)
    let (found, real_method, aes_strength, ae_version) = aes_info(extra)
    let (how, aes, ae) = if method_field == 99 && found {
      (real_method, aes_strength, ae_version)
    } else {
      (method_field, 0, 0)
    }
    out.push({
      name: text(dir[head:head + name_len]),
      how,
      sum: read32(dir, at + 16),
      packed,
      unpacked,
      mtime: unix_time(read16(dir, at + 12), read16(dir, at + 14)),
      comment: text(
        dir[head + name_len + extra_len:head +
        name_len +
        extra_len +
        comment_len],
      ),
      at: offset,
      flags,
      aes,
      ae,
    })
    at = head + name_len + extra_len + comment_len
  }
  out
}

///|
/// Open a ZIP or ZIP64 archive over any random-access `@slice.ByteSource`,
/// reading only the tail end-of-central-directory records and the central
/// directory index.
pub fn Archive::open(
  source : &@slice.ByteSource,
) -> Archive raise @moonzip.Refused {
  let total = source.length()
  let least = 22L
  guard total >= least else {
    raise @moonzip.Header(at=0, what="shorter than a zip end record")
  }
  let max_tail = 22L + 65535L + 20L
  let tail_len = if total > max_tail {
    max_tail.to_int()
  } else {
    total.to_int()
  }
  let tail_start = total - tail_len.to_int64()
  let tail = read_source(source, tail_start, tail_len)
  let tail_view = tail[:]
  let mut at = tail_view.length() - 22
  let floor = if tail_view.length() > 22 + 65535 {
    tail_view.length() - 22 - 65535
  } else {
    0
  }
  let mut found = false
  let mut count = 0L
  let mut cd_size = 0L
  let mut cd_start = 0L
  while at >= floor {
    if read32(tail_view, at) == 0x06054B50U {
      found = true
      count = read16(tail_view, at + 10).to_int64()
      cd_size = read32(tail_view, at + 12).to_int64()
      cd_start = read32(tail_view, at + 16).to_int64()
      let eocd_abs = tail_start + at.to_int64()
      if (count == 0xFFFFL || cd_size == 0xFFFFFFFFL || cd_start == 0xFFFFFFFFL) &&
        eocd_abs >= 20L {
        let loc = if at >= 20 {
          tail_view[at - 20:at]
        } else {
          read_source(source, eocd_abs - 20L, 20)[:]
        }
        if read32(loc, 0) == 0x07064B50U {
          let wide = read64(loc, 8)
          guard wide >= 0L && wide + 56L <= total else {
            raise @moonzip.Header(
              at~,
              what="a Zip64 end record outside the archive",
            )
          }
          let z64 = read_source(source, wide, 56)
          guard read32(z64[:], 0) == 0x06064B50U else {
            raise @moonzip.Header(
              at~,
              what="a Zip64 end record without its signature",
            )
          }
          count = read64(z64[:], 32)
          cd_size = read64(z64[:], 40)
          cd_start = read64(z64[:], 48)
        }
      }
      break
    }
    at = at - 1
  }
  guard found else {
    raise @moonzip.Header(
      at=tail_view.length(),
      what="no end-of-central-directory record",
    )
  }
  guard cd_start >= 0L && cd_size >= 0L && cd_start + cd_size <= total else {
    raise @moonzip.Header(at=0, what="a central directory outside the archive")
  }
  let dir_bytes = read_source(source, cd_start, cd_size.to_int())
  let entries = parse_directory_slice(dir_bytes[:], count)
  { source, entries, }
}

///|
/// Number of members recorded in the archive's central directory.
pub fn Archive::length(self : Archive) -> Int32 {
  self.entries.length()
}

///|
/// Every member's name, in central-directory order, without reading member payloads.
pub fn Archive::names(self : Archive) -> Array[String] {
  self.entries.map(fn(listed) { listed.name })
}

///|
/// Read and expand one member by name directly from its 64-bit local-header offset.
///
/// Returns `None` when `name` is not present. Enforces `limit` before expanding
/// and raises `@moonzip.Exceeded` if the member exceeds `limit`.
pub fn Archive::entry(
  self : Archive,
  name : String,
  limit? : Int32,
  codecs~ : ArrayView[&Codec] = [],
  password? : String,
) -> Entry? raise @moonzip.Refused {
  for listed in self.entries {
    if listed.name == name {
      match limit {
        Some(lim) =>
          if listed.unpacked > lim.to_int64() {
            raise @moonzip.Exceeded(limit=lim)
          }
        None => ()
      }
      let total = self.source.length()
      guard listed.at >= 0L && listed.at + 30L <= total else {
        raise @moonzip.Header(
          at=listed.at.to_int(),
          what="an entry without a local header",
        )
      }
      let lhdr = read_source(self.source, listed.at, 30)
      guard read32(lhdr[:], 0) == 0x04034B50U else {
        raise @moonzip.Header(
          at=listed.at.to_int(),
          what="an entry without a local header",
        )
      }
      let name_len = read16(lhdr[:], 26).to_int64()
      let extra_len = read16(lhdr[:], 28).to_int64()
      let start = listed.at + 30L + name_len + extra_len
      guard start >= 0L && start + listed.packed <= total else {
        raise @moonzip.Truncated(at=start.to_int())
      }
      if listed.packed == 0L &&
        listed.unpacked == 0L &&
        is_directory(listed.name) {
        return Some({
          name: listed.name,
          data: b"",
          kind: kind_of(listed.how),
          mtime: listed.mtime,
          comment: listed.comment,
        })
      }
      let packed = read_source(self.source, start, listed.packed.to_int())
      let check = if (listed.flags & 0x0008) != 0 {
        let (time, _) = dos_time(listed.mtime)
        ((time >> 8) & 0xFF).to_byte()
      } else {
        ((listed.sum >> 24) & 0xFFU).to_byte()
      }
      let data = unpack(
        packed[:],
        listed.how,
        (listed.at + 8L).to_int(),
        limit,
        password,
        check,
        codecs,
        aes=aes_bits(listed.aes),
      )
      if data.length().to_int64() != listed.unpacked {
        raise @moonzip.Length(
          want=listed.unpacked.to_int().reinterpret_as_uint(),
          got=data.length(),
        )
      }
      if listed.ae != 2 {
        let got = @moonzip.crc32(data[:])
        guard got == listed.sum else {
          raise @moonzip.Checksum(want=listed.sum, got~)
        }
      }
      return Some({
        name: listed.name,
        data,
        kind: kind_of(listed.how),
        mtime: listed.mtime,
        comment: listed.comment,
      })
    }
  }
  None
}
