// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Sparse virtual `ByteSource` placing a real ZIP64 member + central directory
/// above 4 GiB (`base = 5_000_000_000L`) without allocating gigabytes of RAM.
struct SparseZip64 {
  base : Int64
  tail : Bytes
  mut reads : Int32
}

///|
impl @slice.ByteSource for SparseZip64 with fn length(self) {
  self.base + self.tail.length().to_int64()
}

///|
impl @slice.ByteSource for SparseZip64 with fn read_at(self, offset, dst) {
  let total = self.base + self.tail.length().to_int64()
  if offset < 0L || offset > total {
    raise @slice.Truncated(offset~, need=dst.length(), avail=0)
  }
  self.reads = self.reads + 1
  let avail64 = total - offset
  let n = if avail64 < dst.length().to_int64() {
    avail64.to_int()
  } else {
    dst.length()
  }
  for i = 0; i < n; i = i + 1 {
    let pos = offset + i.to_int64()
    if pos >= self.base {
      dst[i] = self.tail[(pos - self.base).to_int()]
    } else {
      dst[i] = b'\x00'
    }
  }
  n
}

///|
fn push_u16_le(out : Array[Byte], v : Int32) -> Unit {
  out.push((v & 0xFF).to_byte())
  out.push(((v >> 8) & 0xFF).to_byte())
}

///|
fn push_u32_le(out : Array[Byte], v : UInt32) -> Unit {
  for i in 0..<4 {
    out.push(((v >> (i * 8)) & 0xFFU).to_byte())
  }
}

///|
fn push_u64_le(out : Array[Byte], v : Int64) -> Unit {
  for i in 0..<8 {
    out.push(((v >> (i * 8)) & 0xFFL).to_int().to_byte())
  }
}

///|
test "Archive::open reads standard, zip64, segmented and AES-256 archives on demand" {
  let entries = [
    @zip.Entry::new("alpha.txt", b"hello random access zip64"),
    @zip.Entry::new("dir/beta.bin", b"\x00\x01\x02\x03\x04\x05", kind=Stored),
  ]
  let raw = @zip.zip(entries[:], zip64=true)
  let src = @slice.BytesSource::of(raw[:])
  let arch = @zip.Archive::open(src)
  assert_eq(arch.length(), 2)
  assert_eq(arch.names(), ["alpha.txt", "dir/beta.bin"])
  assert_eq(arch.entry("missing.txt"), None)
  let alpha = arch.entry("alpha.txt").unwrap()
  assert_eq(alpha.data, b"hello random access zip64")

  // Segmented ByteSource split across arbitrary chunk boundaries
  let mid = raw.length() / 2
  let seg = @slice.SegmentedSource::of([raw[0:mid], raw[mid:]])
  let arch_seg = @zip.Archive::open(seg)
  assert_eq(
    arch_seg.entry("dir/beta.bin").unwrap().data,
    b"\x00\x01\x02\x03\x04\x05",
  )

  // WinZip AES-256 encrypted archive via ByteSource
  let enc = @zip.zip(entries[:], password="secret-password", aes=256, ae=2)
  let arch_enc = @zip.Archive::open(@slice.BytesSource::of(enc[:]))
  assert_eq(
    arch_enc.entry("alpha.txt", password="secret-password").unwrap().data,
    b"hello random access zip64",
  )
}

///|
test "Archive::open reads >4 GiB virtual Zip64 archive offsets and enforces limit" {
  let base : Int64 = 5_000_000_000L
  let payload = b"beyond-4gib-zip64-payload"
  let name = b"big/item.txt"
  let crc = @moonzip.crc32(payload[:])
  let tail : Array[Byte] = []

  // Local file header at absolute offset `base` (> 4 GiB)
  push_u32_le(tail, 0x04034B50U)
  push_u16_le(tail, 45)
  push_u16_le(tail, 0x0800)
  push_u16_le(tail, 0) // Stored
  push_u16_le(tail, 0)
  push_u16_le(tail, 33)
  push_u32_le(tail, crc)
  push_u32_le(tail, payload.length().reinterpret_as_uint())
  push_u32_le(tail, payload.length().reinterpret_as_uint())
  push_u16_le(tail, name.length())
  push_u16_le(tail, 0)
  for b in name {
    tail.push(b)
  }
  for b in payload {
    tail.push(b)
  }

  // Central directory header with 32-bit sentinel ONLY on local-header offset
  let cd_start = base + tail.length().to_int64()
  let cd_begin_idx = tail.length()
  push_u32_le(tail, 0x02014B50U)
  push_u16_le(tail, 45)
  push_u16_le(tail, 45)
  push_u16_le(tail, 0x0800)
  push_u16_le(tail, 0)
  push_u16_le(tail, 0)
  push_u16_le(tail, 33)
  push_u32_le(tail, crc)
  push_u32_le(tail, payload.length().reinterpret_as_uint())
  push_u32_le(tail, payload.length().reinterpret_as_uint())
  push_u16_le(tail, name.length())
  push_u16_le(tail, 12) // 0x0001 header (4B) + 8B offset only (APPNOTE §4.5.3)
  push_u16_le(tail, 0)
  push_u16_le(tail, 0)
  push_u16_le(tail, 0)
  push_u32_le(tail, 0U)
  push_u32_le(tail, 0xFFFFFFFFU) // sentinel -> read 64-bit offset from extra 0x0001
  for b in name {
    tail.push(b)
  }
  push_u16_le(tail, 0x0001)
  push_u16_le(tail, 8)
  push_u64_le(tail, base)
  let cd_size = (tail.length() - cd_begin_idx).to_int64()

  // Zip64 EOCD record (56 bytes) at absolute offset `z64_offset`
  let z64_offset = base + tail.length().to_int64()
  push_u32_le(tail, 0x06064B50U)
  push_u64_le(tail, 44L)
  push_u16_le(tail, 45)
  push_u16_le(tail, 45)
  push_u32_le(tail, 0U)
  push_u32_le(tail, 0U)
  push_u64_le(tail, 1L)
  push_u64_le(tail, 1L)
  push_u64_le(tail, cd_size)
  push_u64_le(tail, cd_start)

  // Zip64 EOCD locator (20 bytes)
  push_u32_le(tail, 0x07064B50U)
  push_u32_le(tail, 0U)
  push_u64_le(tail, z64_offset)
  push_u32_le(tail, 1U)

  // Classic EOCD with sentinels
  push_u32_le(tail, 0x06054B50U)
  push_u16_le(tail, 0)
  push_u16_le(tail, 0)
  push_u16_le(tail, 0xFFFF)
  push_u16_le(tail, 0xFFFF)
  push_u32_le(tail, 0xFFFFFFFFU)
  push_u32_le(tail, 0xFFFFFFFFU)
  push_u16_le(tail, 0)

  let sparse : SparseZip64 = { base, tail: Bytes::from_array(tail), reads: 0, }
  let arch = @zip.Archive::open(sparse)
  assert_eq(arch.names(), ["big/item.txt"])
  let got = arch.entry("big/item.txt").unwrap()
  assert_eq(got.data, payload)
  assert_true(sparse.reads >= 3)

  // Unpacked limit enforcement raises Exceeded
  let bomb = try {
    ignore(arch.entry("big/item.txt", limit=8))
    false
  } catch {
    @moonzip.Exceeded(limit=8) => true
    _ => false
  }
  assert_true(bomb)
}
