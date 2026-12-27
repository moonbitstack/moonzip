///|
/// Read an xz stream.
///
/// The header, the block header, the index and the footer are each checked
/// against their own CRC, and the block against the check the header named. A
/// stream that disagrees with itself is refused rather than decoded into
/// something plausible.
pub fn unxz(data : BytesView, limit? : Int32) -> Bytes raise @moonzip.Refused {
  guard data.length() >= 24 else { raise @moonzip.Truncated(at=data.length()) }
  for i in 0..<6 {
    if data[i] != [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00][i].to_byte() {
      raise @moonzip.Header(at=0, what="not an xz stream")
    }
  }
  let flags = data[6].to_int() | (data[7].to_int() << 8)
  let want_header_crc = read32(data, 8)
  let header_crc = @moonzip.crc32(data[6:8])
  if header_crc != want_header_crc {
    raise @moonzip.Checksum(want=want_header_crc, got=header_crc)
  }
  // The check id is the low nibble of the *second* flags byte, which the
  // little-endian read put in the high half.
  let check = (flags >> 8) & 0x0F
  let mut at = 12
  let out : Array[Byte] = []
  while at < data.length() {
    if data[at] == b'\x00' {
      break
    }
    let header_size = (data[at].to_int() + 1) * 4
    guard at + header_size <= data.length() else {
      raise @moonzip.Truncated(at~)
    }
    let header = data[at:at + header_size]
    let want = read32(header, header_size - 4)
    let got = @moonzip.crc32(header[0:header_size - 4])
    if got != want {
      raise @moonzip.Checksum(want~, got~)
    }
    let block_flags = header[1].to_int()
    if (block_flags & 0x03) != 0 {
      raise @moonzip.Header(at~, what="a block with more than one filter")
    }
    let mut cursor = 2
    for bit in [0x40, 0x80] {
      if (block_flags & bit) != 0 {
        match get_varint(header, cursor) {
          Some(pair) => cursor = pair.1
          None => raise @moonzip.Truncated(at~)
        }
      }
    }
    let filter = match get_varint(header, cursor) {
      Some(pair) => {
        cursor = pair.1
        pair.0
      }
      None => raise @moonzip.Truncated(at~)
    }
    if filter != 0x21L {
      raise @moonzip.Header(
        at~,
        what="a filter that is not LZMA2, and no other filter is implemented",
      )
    }
    at += header_size
    let decoder = @lzma.Decoder::new(limit?)
    let made = @lzma.unlzma2(data, at, decoder)
    at = made.1
    match limit {
      Some(bound) =>
        if made.0.length() > bound {
          raise @moonzip.Exceeded(limit=bound)
        }
      None => ()
    }
    let payload = made.0
    // The padding sits between the data and the check, so the check is found by
    // rounding up rather than by adding its own length.
    while at % 4 != 0 {
      at += 1
    }
    let stamp_len = size_of(check)
    guard at + stamp_len <= data.length() else { raise @moonzip.Truncated(at~) }
    if check == 1 || check == 4 {
      let got = check_of(payload[:], if check == 1 { Crc32 } else { Crc64 })
      for i in 0..<stamp_len {
        if data[at + i] != got[i] {
          raise @moonzip.Checksum(want=read32(data, at), got=read32(got, 0))
        }
      }
    }
    at += stamp_len
    for b in payload {
      out.push(b)
    }
  }
  // The index and the footer are the two things a truncated file takes away, and
  // they are the only things that say the file arrived whole. Reading blocks until
  // the data runs out decodes a file whose last byte was lost just as happily as
  // one that ended, which is exactly the failure a reader must not paper over.
  let end = stream_end(data)
  guard data[end - 2] == b'Y' && data[end - 1] == b'Z' else {
    raise @moonzip.Header(
      at=end - 2,
      what="no stream footer, so the file is not whole",
    )
  }
  let want_footer = read32(data, end - 12)
  // The CRC covers the two fields after it — the backward size and the stream
  // flags — and neither the CRC itself nor the two magic bytes.
  let got_footer = @moonzip.crc32(data[end - 8:end - 2])
  if got_footer != want_footer {
    raise @moonzip.Checksum(want=want_footer, got=got_footer)
  }
  let backwards = read32(data, end - 8).reinterpret_as_int()
  let index_size = (backwards + 1) * 4
  guard end - 12 >= index_size + 12 else {
    raise @moonzip.Truncated(at=end - 12)
  }
  let index_at = end - 12 - index_size
  guard index_at == at else {
    raise @moonzip.Header(
      at=index_at,
      what="the index does not start where the footer says it does",
    )
  }
  let want_index = read32(data, end - 16)
  let got_index = @moonzip.crc32(data[index_at:end - 16])
  if got_index != want_index {
    raise @moonzip.Checksum(want=want_index, got=got_index)
  }
  Bytes::from_array(out)
}

///|
/// Where a stream ends, which is not always where the file ends.
///
/// The format allows padding after the footer: four-byte groups of zeros, so that a
/// stream can be concatenated with the next one. Nothing writes them by accident,
/// and a decoder that ignored them would report the second stream of a concatenated
/// file as trailing rubbish.
fn stream_end(data : BytesView) -> Int32 {
  let mut end = data.length()
  while end >= 16 &&
        data[end - 1] == b'\x00' &&
        data[end - 2] == b'\x00' &&
        data[end - 3] == b'\x00' &&
        data[end - 4] == b'\x00' {
    end -= 4
  }
  end
}

///|
fn read32(data : BytesView, at : Int32) -> UInt32 {
  data[at].to_uint() |
  (data[at + 1].to_uint() << 8) |
  (data[at + 2].to_uint() << 16) |
  (data[at + 3].to_uint() << 24)
}

///|
/// A CRC over a short array — an index or a footer, which are a dozen bytes.
fn crc_of_array(a : Array[Byte]) -> UInt32 {
  @moonzip.crc32(Bytes::from_array(a)[:])
}
