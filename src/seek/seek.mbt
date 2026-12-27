// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Seekable multi-frame compressed streams: Zstandard Seekable Format and BGZF.
///
/// Both formats wrap independent compressed frames with frame offset metadata so
/// `SeekReader::open` over any `&@slice.ByteSource` can satisfy arbitrary
/// `read_at(uncompressed_offset, dst)` requests by decoding only the frames
/// that overlap the requested byte range.
let zstd_skippable_magic : UInt32 = 0x184D2A5EU

///|
let zstd_seek_magic : UInt32 = 0x8F92EAB1U

///|
/// Compression container kind for seekable streams.
#derive(Eq, Debug)
pub(all) enum Kind {
  SeekableZstd
  Bgzf
}

///|
/// One frame index entry in uncompressed/compressed coordinate space.
#derive(Eq, Debug)
pub(all) struct FrameEntry {
  comp_offset : Int64
  comp_size : Int32
  raw_offset : Int64
  raw_size : Int32
}

///|
fn read_u16_le(d : BytesView, at : Int32) -> Int32 {
  d[at].to_int() | (d[at + 1].to_int() << 8)
}

///|
fn read_u32_le(d : BytesView, at : Int32) -> UInt32 {
  d[at].to_uint() |
  (d[at + 1].to_uint() << 8) |
  (d[at + 2].to_uint() << 16) |
  (d[at + 3].to_uint() << 24)
}

///|
fn put_u16_le(out : Array[Byte], v : Int32) -> Unit {
  out.push((v & 0xFF).to_byte())
  out.push(((v >> 8) & 0xFF).to_byte())
}

///|
fn put_u32_le(out : Array[Byte], v : UInt32) -> Unit {
  out.push((v & 0xFFU).to_byte())
  out.push(((v >> 8) & 0xFFU).to_byte())
  out.push(((v >> 16) & 0xFFU).to_byte())
  out.push(((v >> 24) & 0xFFU).to_byte())
}

///|
fn read_src(
  src : &@slice.ByteSource,
  off : Int64,
  len : Int32,
) -> Bytes raise @moonzip.Refused {
  @slice.read_bytes_at(src, off, len) catch {
    _ => raise @moonzip.Truncated(at=off.to_int())
  }
}

///|
/// Encode `data` as a Zstandard Seekable Format stream with `frame_size`-byte chunks.
pub fn encode_zstd(
  data : BytesView,
  frame_size~ : Int32 = 65536,
  level~ : Int32 = 3,
) -> Bytes {
  let step = if frame_size <= 0 { 65536 } else { frame_size }
  let out : Array[Byte] = []
  let entries : Array[(UInt32, UInt32)] = []
  let n = data.length()
  let mut at = 0
  while at < n {
    let stop = if n - at < step { n } else { at + step }
    let chunk = data[at:stop]
    let packed = @zstd.zstd(chunk, level~)
    for b in packed {
      out.push(b)
    }
    entries.push(
      (
        packed.length().reinterpret_as_uint(),
        chunk.length().reinterpret_as_uint(),
      ),
    )
    at = stop
  }
  let table_payload = entries.length() * 8 + 9
  put_u32_le(out, zstd_skippable_magic)
  put_u32_le(out, table_payload.reinterpret_as_uint())
  for entry in entries {
    put_u32_le(out, entry.0)
    put_u32_le(out, entry.1)
  }
  put_u32_le(out, entries.length().reinterpret_as_uint())
  out.push(b'\x00')
  put_u32_le(out, zstd_seek_magic)
  Bytes::from_array(out)
}

///|
/// Encode `data` as a BGZF (Blocked GNU Zip Format) stream with `frame_size`-byte blocks.
pub fn encode_bgzf(
  data : BytesView,
  frame_size~ : Int32 = 65280,
  level~ : Int32 = 6,
) -> Bytes {
  let step = if frame_size <= 0 || frame_size > 65280 {
    65280
  } else {
    frame_size
  }
  let out : Array[Byte] = []
  let n = data.length()
  let mut at = 0
  while at < n {
    let stop = if n - at < step { n } else { at + step }
    let chunk = data[at:stop]
    let gz = @gzip.gzip(chunk, level~)
    let gz_view = gz[:]
    // Rewrite gzip header to inject FEXTRA subfield 'BC' with BSIZE.
    let body_start = 10
    let body = gz_view[body_start:gz_view.length()]
    let total_len = 18 + body.length()
    let bsize = total_len - 1
    out.push(0x1F)
    out.push(0x8B)
    out.push(0x08)
    out.push(0x04) // FEXTRA
    put_u32_le(out, 0U)
    out.push(0x00)
    out.push(0xFF)
    put_u16_le(out, 6) // XLEN
    out.push(b'B')
    out.push(b'C')
    put_u16_le(out, 2) // SLEN
    put_u16_le(out, bsize)
    for b in body {
      out.push(b)
    }
    at = stop
  }
  // Standard BGZF EOF empty block.
  let eof : Bytes = b"\x1f\x8b\x08\x04\x00\x00\x00\x00\x00\xff\x06\x00\x42\x43\x02\x00\x1b\x00\x03\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  for b in eof {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
/// Random-access reader over a `SeekableZstd` or `BGZF` `&@slice.ByteSource`.
pub struct SeekReader {
  source : &@slice.ByteSource
  kind : Kind
  frames : Array[FrameEntry]
  total_raw : Int64
}

///|
/// Open a seekable compressed stream, parsing only the seek table or BGZF headers.
pub fn SeekReader::open(
  source : &@slice.ByteSource,
) -> SeekReader raise @moonzip.Refused {
  let total = source.length()
  if total >= 9L {
    let tail = read_src(source, total - 9L, 9)
    if read_u32_le(tail[:], 5) == zstd_seek_magic {
      let num_frames = read_u32_le(tail[:], 0).reinterpret_as_int()
      let desc = tail[4].to_int()
      let has_crc = (desc & 0x80) != 0
      let entry_size = if has_crc { 12 } else { 8 }
      let table_bytes = num_frames.to_int64() * entry_size.to_int64() + 9L
      let table_start = total - table_bytes
      if table_start < 0L {
        raise @moonzip.Header(at=0, what="invalid zstd seek table size")
      }
      let raw_table = read_src(source, table_start, num_frames * entry_size)
      let frames : Array[FrameEntry] = []
      let mut comp_off = 0L
      let mut raw_off = 0L
      for i in 0..<num_frames {
        let base = i * entry_size
        let csize = read_u32_le(raw_table[:], base).reinterpret_as_int()
        let rsize = read_u32_le(raw_table[:], base + 4).reinterpret_as_int()
        frames.push({
          comp_offset: comp_off,
          comp_size: csize,
          raw_offset: raw_off,
          raw_size: rsize,
        })
        comp_off += csize.to_int64()
        raw_off += rsize.to_int64()
      }
      return { source, kind: SeekableZstd, frames, total_raw: raw_off, }
    }
  }
  // Fall back to BGZF block scan.
  let frames : Array[FrameEntry] = []
  let mut comp_off = 0L
  let mut raw_off = 0L
  while comp_off + 18L <= total {
    let hdr = read_src(source, comp_off, 18)
    let hv = hdr[:]
    guard hv[0] == 0x1F && hv[1] == 0x8B && hv[2] == 0x08 && (hv[3] & 0x04) != 0 else {
      raise @moonzip.Header(
        at=comp_off.to_int(),
        what="not a seekable zstd or bgzf stream",
      )
    }
    let xlen = read_u16_le(hv, 10)
    if xlen < 6 || hv[12] != b'B' || hv[13] != b'C' {
      raise @moonzip.Header(at=comp_off.to_int(), what="missing bgzf BC field")
    }
    let bsize = read_u16_le(hv, 16) + 1
    if bsize < 28 || comp_off + bsize.to_int64() > total {
      raise @moonzip.Truncated(at=comp_off.to_int())
    }
    let tail = read_src(source, comp_off + bsize.to_int64() - 4L, 4)
    let rsize = read_u32_le(tail[:], 0).reinterpret_as_int()
    if rsize > 0 {
      frames.push({
        comp_offset: comp_off,
        comp_size: bsize,
        raw_offset: raw_off,
        raw_size: rsize,
      })
      raw_off += rsize.to_int64()
    }
    comp_off += bsize.to_int64()
  }
  { source, kind: Bgzf, frames, total_raw: raw_off, }
}

///|
/// Total uncompressed length across all indexed frames.
pub fn SeekReader::length(self : SeekReader) -> Int64 {
  self.total_raw
}

///|
/// Format detected when opening this seekable stream.
pub fn SeekReader::kind(self : SeekReader) -> Kind {
  self.kind
}

///|
/// Number of indexed frames.
pub fn SeekReader::frame_count(self : SeekReader) -> Int32 {
  self.frames.length()
}

///|
fn SeekReader::find_frame(self : SeekReader, offset : Int64) -> Int32 {
  let mut lo = 0
  let mut hi = self.frames.length() - 1
  while lo <= hi {
    let mid = lo + (hi - lo) / 2
    let f = self.frames[mid]
    let stop = f.raw_offset + f.raw_size.to_int64()
    if offset < f.raw_offset {
      hi = mid - 1
    } else if offset >= stop {
      lo = mid + 1
    } else {
      return mid
    }
  }
  -1
}

///|
/// Read uncompressed bytes starting at `offset` into `dst`, decoding only the
/// overlapping frames. Returns the number of bytes written into `dst`.
pub fn SeekReader::read_at(
  self : SeekReader,
  offset : Int64,
  dst : @slice.MutByteSlice,
) -> Int32 raise @moonzip.Refused {
  if offset < 0L {
    raise @moonzip.Header(at=0, what="negative seek offset")
  }
  if offset >= self.total_raw || dst.length() == 0 {
    return 0
  }
  let mut idx = self.find_frame(offset)
  if idx < 0 {
    return 0
  }
  let mut written = 0
  let mut cur = offset
  let want = dst.length()
  while written < want && idx < self.frames.length() {
    let f = self.frames[idx]
    let packed = read_src(self.source, f.comp_offset, f.comp_size)
    let plain = match self.kind {
      SeekableZstd => @zstd.unzstd(packed[:], limit=f.raw_size + 16)
      Bgzf => @gzip.gunzip(packed[:], limit=f.raw_size + 16)
    }
    let start_in_frame = (cur - f.raw_offset).to_int()
    let avail = plain.length() - start_in_frame
    if avail <= 0 {
      break
    }
    let take = if want - written < avail { want - written } else { avail }
    for i in 0..<take {
      dst.set_at(written + i, plain[start_in_frame + i])
    }
    written += take
    cur += take.to_int64()
    idx += 1
  }
  written
}
