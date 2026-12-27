// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// High-compression LZ4 block encoder (`LZ4-HC`) using full hash-chain search
/// with lazy matching.
///
/// Produces standard LZ4 blocks decoded identically by `unlz4`, C `lz4`, and
/// Python `lz4.block`. Optional `dict` supplies a prefix window for matching.
pub fn lz4_hc(data : BytesView, level~ : Int32 = 9, dict? : BytesView) -> Bytes {
  let prefix = match dict {
    Some(d) => d.to_array()
    None => []
  }
  let prefix_len = prefix.length()
  let src = data.to_array()
  let n = src.length()
  let out : Array[Byte] = []
  if n < 13 {
    write_last_literals(out, src, 0, n)
    return Bytes::from_array(out)
  }
  let depth = if level < 1 { 16 } else if level > 12 { 256 } else { level * 16 }
  let total = prefix_len + n
  let win : Array[Byte] = []
  for b in prefix {
    win.push(b)
  }
  for b in src {
    win.push(b)
  }
  let head = Array::make(1 << 15, -1)
  let prev = Array::make(total, -1)
  let insert = fn(pos : Int32) {
    if pos + 4 <= total {
      let h = hash4(win, pos) & 0x7FFF
      prev[pos] = head[h]
      head[h] = pos
    }
  }
  let pstart = if prefix_len > 65535 { prefix_len - 65535 } else { 0 }
  for p in pstart..<prefix_len {
    insert(p)
  }
  let mastart = total - 12
  let find_best = fn(ip : Int32) -> (Int32, Int32) {
    let h = hash4(win, ip) & 0x7FFF
    let mut cand = head[h]
    prev[ip] = cand
    head[h] = ip
    let mut best_len = 0
    let mut best_pos = -1
    let mut left = depth
    while cand >= 0 && left > 0 {
      let dist = ip - cand
      if dist > 65535 {
        break
      }
      if win[cand + best_len] == win[ip + best_len] &&
        word_at(win, cand) == word_at(win, ip) {
        let mut len = 4
        while ip + len < mastart && win[cand + len] == win[ip + len] {
          len += 1
        }
        if len > best_len {
          best_len = len
          best_pos = cand
          if ip + len >= mastart {
            break
          }
        }
      }
      cand = prev[cand]
      left -= 1
    }
    (best_pos, best_len)
  }
  let mut ip = prefix_len
  let mut anchor = prefix_len
  while ip < mastart {
    let (best_pos, best_len) = find_best(ip)
    if best_pos < 0 || best_len < 4 {
      ip += 1
      continue
    }
    // Lazy matching: probe ip + 1 to see if a longer match is available.
    if ip + 1 < mastart {
      let (lazy_pos, lazy_len) = find_best(ip + 1)
      if lazy_pos >= 0 && lazy_len > best_len + 1 {
        ip += 1
        let dist = ip - lazy_pos
        write_sequence(out, win, anchor, ip, dist, lazy_len)
        for k in 2..<lazy_len {
          if ip + k < mastart {
            insert(ip + k)
          }
        }
        ip += lazy_len
        anchor = ip
        continue
      }
    }
    let dist = ip - best_pos
    write_sequence(out, win, anchor, ip, dist, best_len)
    for k in 2..<best_len {
      if ip + k < mastart {
        insert(ip + k)
      }
    }
    ip += best_len
    anchor = ip
  }
  write_last_literals(out, win, anchor, total)
  Bytes::from_array(out)
}

///|
/// Wrap `LZ4-HC` blocks into a standard LZ4 frame with content checksum.
pub fn frame_hc(data : BytesView, level~ : Int32 = 9) -> Bytes {
  let out : Array[Byte] = []
  put32(out, frame_magic)
  let flags = 0x64
  let descriptor = 0x40
  out.push(flags.to_byte())
  out.push(descriptor.to_byte())
  let header = Bytes::from_array([flags.to_byte(), descriptor.to_byte()])
  out.push(((xxh32(header[:]) >> 8) & 0xFFU).to_byte())
  let mut at = 0
  let n = data.length()
  while at < n {
    let stop = if n - at < block_size { n } else { at + block_size }
    let chunk = data[at:stop]
    let packed = lz4_hc(chunk, level~)
    if packed.length() < chunk.length() {
      put32(out, packed.length().reinterpret_as_uint())
      for b in packed {
        out.push(b)
      }
    } else {
      put32(out, chunk.length().reinterpret_as_uint() | 0x80000000U)
      for b in chunk {
        out.push(b)
      }
    }
    at = stop
  }
  put32(out, 0U)
  put32(out, xxh32(data))
  Bytes::from_array(out)
}
