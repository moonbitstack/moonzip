///|
/// Close the archive: the central directory, then the end record — and the
/// Zip64 end record and its locator as well if any entry needed widening.
pub fn Writer::finish(self : Writer) -> Bytes {
  if self.closed {
    return b""
  }
  self.closed = true
  let out : Array[Byte] = []
  let directory = self.at
  let mut any_wide = false
  for placed in self.placed {
    if placed.widened {
      any_wide = true
    }
    let name = @utf8.encode(placed.name[:])
    let comment = @utf8.encode(placed.comment[:])
    let (time, date) = dos_time(placed.mtime)
    let extra = if placed.widened {
      zip64_central(placed.unpacked, placed.packed, placed.offset)
    } else {
      []
    }
    if placed.aes > 0 {
      le16(extra, 0x9901)
      le16(extra, 7)
      le16(extra, if placed.ae == 2 { 0x0002 } else { 0x0001 })
      extra.push(b'A')
      extra.push(b'E')
      extra.push(aes_byte(placed.aes).to_byte())
      le16(extra, number(placed.how))
    }
    le32(out, 0x02014B50U)
    // "Made by" keeps the DOS host, as it always has, so the bytes of an
    // archive that needs no widening do not change; the version needed says
    // 4.5 when it does, because that is the first one that can read it.
    le16(out, 20)
    le16(out, if placed.widened { 45 } else { 20 })
    le16(
      out,
      (if self.password is Some(_) { 0x0001 } else { 0 }) |
      (if self.descriptor { 0x0008 } else { 0 }) |
      0x0800,
    )
    le16(out, if placed.aes > 0 { 99 } else { number(placed.how) })
    le16(out, time)
    le16(out, date)
    le32(out, placed.sum)
    le32(
      out,
      if placed.widened {
        0xFFFFFFFFU
      } else {
        placed.packed.to_int().reinterpret_as_uint()
      },
    )
    le32(
      out,
      if placed.widened {
        0xFFFFFFFFU
      } else {
        placed.unpacked.to_int().reinterpret_as_uint()
      },
    )
    le16(out, name.length())
    le16(out, extra.length())
    le16(out, comment.length())
    le16(out, 0)
    le16(out, 0)
    le32(out, 0U)
    le32(
      out,
      if placed.widened {
        0xFFFFFFFFU
      } else {
        placed.offset.to_int().reinterpret_as_uint()
      },
    )
    for b in name {
      out.push(b)
    }
    for b in extra {
      out.push(b)
    }
    for b in comment {
      out.push(b)
    }
  }
  let size = out.length().to_int64()
  let end_at = directory + size
  let count = self.placed.length().to_int64()
  if any_wide || self.zip64 {
    le32(out, 0x06064B50U)
    le64(out, 44L)
    le16(out, 45)
    le16(out, 45)
    le32(out, 0U)
    le32(out, 0U)
    le64(out, count)
    le64(out, count)
    le64(out, size)
    le64(out, directory)
    le32(out, 0x07064B50U)
    le32(out, 0U)
    le64(out, end_at)
    le32(out, 1U)
  }
  le32(out, 0x06054B50U)
  le16(out, 0)
  le16(out, 0)
  le16(out, if any_wide || self.zip64 { 0xFFFF } else { count.to_int() })
  le16(out, if any_wide || self.zip64 { 0xFFFF } else { count.to_int() })
  le32(
    out,
    if any_wide || self.zip64 {
      0xFFFFFFFFU
    } else {
      size.to_int().reinterpret_as_uint()
    },
  )
  le32(
    out,
    if any_wide || self.zip64 {
      0xFFFFFFFFU
    } else {
      directory.to_int().reinterpret_as_uint()
    },
  )
  le16(out, 0)
  Bytes::from_array(out)
}
