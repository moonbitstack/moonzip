///|
/// The literals section: raw bytes, one repeated byte, or Huffman-coded streams.
fn read_literals(
  frame : Frame,
  block : BytesView,
) -> (Bytes, Int32) raise @moonzip.Refused {
  if block.length() == 0 {
    raise @moonzip.Truncated(at=0)
  }
  let first = block[0].to_int()
  let kind = first & 3
  let format = (first >> 2) & 3
  if kind == 0 || kind == 1 {
    let mut size = 0
    let mut header = 0
    if format == 0 || format == 2 {
      size = first >> 3
      header = 1
    } else if format == 1 {
      if block.length() < 2 {
        raise @moonzip.Truncated(at=0)
      }
      size = (first >> 4) + (block[1].to_int() << 4)
      header = 2
    } else {
      if block.length() < 3 {
        raise @moonzip.Truncated(at=0)
      }
      size = (first >> 4) + (block[1].to_int() << 4) + (block[2].to_int() << 12)
      header = 3
    }
    if kind == 0 {
      if header + size > block.length() {
        raise @moonzip.Truncated(at=0)
      }
      return (block[header:header + size].to_owned(), header + size)
    }
    if header >= block.length() {
      raise @moonzip.Truncated(at=0)
    }
    let byte = block[header]
    let out : Array[Byte] = []
    for _ in 0..<size {
      out.push(byte)
    }
    return (Bytes::from_array(out), header + 1)
  }
  // Huffman-coded. Four streams when the sizes are large enough to need them.
  let mut regenerated = 0
  let mut compressed = 0
  let mut header = 0
  if format == 0 || format == 1 {
    if block.length() < 3 {
      raise @moonzip.Truncated(at=0)
    }
    regenerated = (first >> 4) | ((block[1].to_int() & 0x3F) << 4)
    compressed = (block[1].to_int() >> 6) | (block[2].to_int() << 2)
    header = 3
  } else if format == 2 {
    if block.length() < 4 {
      raise @moonzip.Truncated(at=0)
    }
    regenerated = (first >> 4) |
      (block[1].to_int() << 4) |
      ((block[2].to_int() & 0x03) << 12)
    compressed = ((block[2].to_int() >> 2) | (block[3].to_int() << 6)) & 0x3FFF
    header = 4
  } else {
    if block.length() < 5 {
      raise @moonzip.Truncated(at=0)
    }
    regenerated = (first >> 4) |
      (block[1].to_int() << 4) |
      ((block[2].to_int() & 0x3F) << 12)
    compressed = (
        (block[2].to_int() >> 6) |
        (block[3].to_int() << 2) |
        (block[4].to_int() << 10)
      ) &
      0x3FFFF
    header = 5
  }
  if header + compressed > block.length() {
    raise @moonzip.Truncated(at=0)
  }
  let section = block[header:header + compressed]
  let mut offset = 0
  let tree = if kind == 2 {
    let made = Tree::read(section)
    offset = made.1
    frame.literals_tree = Some(made.0)
    made.0
  } else {
    match frame.literals_tree {
      Some(t) => t
      None =>
        raise @moonzip.Header(
          at=0,
          what="a literals block that reuses a tree that was never sent",
        )
    }
  }
  if format == 0 {
    // One stream.
    return (
      decode_literals(section[offset:], regenerated, tree),
      header + compressed,
    )
  }
  // Four streams: three sizes stated, the fourth implied.
  if offset + 6 > section.length() {
    raise @moonzip.Truncated(at=0)
  }
  let s1 = section[offset].to_int() | (section[offset + 1].to_int() << 8)
  let s2 = section[offset + 2].to_int() | (section[offset + 3].to_int() << 8)
  let s3 = section[offset + 4].to_int() | (section[offset + 5].to_int() << 8)
  let total = section.length() - offset - 6
  let s4 = total - s1 - s2 - s3
  if s4 < 1 {
    raise @moonzip.Header(
      at=0,
      what="a literals jump table that does not fit its own block",
    )
  }
  let each = (regenerated + 3) / 4
  let out : Array[Byte] = []
  let mut cursor = offset + 6
  let sizes : Array[Int32] = [s1, s2, s3, s4]
  let counts : Array[Int32] = [each, each, each, regenerated - each * 3]
  for i in 0..<4 {
    let piece = decode_literals(
      section[cursor:cursor + sizes[i]],
      counts[i],
      tree,
    )
    for b in piece {
      out.push(b)
    }
    cursor += sizes[i]
  }
  (Bytes::from_array(out), header + compressed)
}
