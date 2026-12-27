///|
pub fn Reader::push(
  self : Reader,
  data : BytesView,
) -> Bytes raise @moonzip.Refused {
  for b in data {
    self.pending.push(b)
  }
  let view = Bytes::from_array(self.pending)[:]
  let out : Array[Byte] = []
  let mut used = 0
  while true {
    let left = view.length() - used
    if self.stage == 0 {
      if left < 4 {
        break
      }
      let tag = read32(view, used)
      if tag >= 0x184D2A50U && tag <= 0x184D2A5FU {
        if left < 8 {
          break
        }
        let size = read32(view, used + 4).reinterpret_as_int()
        if left < 8 + size {
          break
        }
        used += 8 + size
        continue
      }
      if tag != 0xFD2FB528U {
        raise @moonzip.Header(at=used, what="this is not a zstd frame")
      }
      if left < 5 {
        break
      }
      let descriptor = view[used + 4].to_int()
      if (descriptor & 0x08) != 0 {
        raise @moonzip.Header(
          at=used + 4,
          what="a reserved bit that must be zero",
        )
      }
      let need = header_length(descriptor)
      if left < 4 + need {
        break
      }
      let mut at = used + 5
      let single_segment = (descriptor & 0x20) != 0
      let mut window = 0
      if !single_segment {
        let byte = view[at].to_int()
        at += 1
        let exponent = byte >> 3
        let mantissa = byte & 7
        let base = 1 << (10 + exponent)
        window = base + base / 8 * mantissa
      }
      let fcs_flag = descriptor >> 6
      let fcs_size = match fcs_flag {
        0 => if single_segment { 1 } else { 0 }
        1 => 2
        2 => 4
        _ => 8
      }
      let mut size = 0L
      for i in 0..<fcs_size {
        size = size | (view[at + i].to_int().to_int64() << (i * 8))
      }
      if fcs_size == 2 {
        size = size + 256L
      }
      if single_segment {
        window = size.to_int()
      }
      self.frame = Frame::{
        out: [],
        window: if window < 1024 {
          1024
        } else {
          window
        },
        repeats: [1, 4, 8],
        literals_tree: None,
        ll_table: None,
        of_table: None,
        ml_table: None,
      }
      self.content_size = size
      self.sum = @moonzip.Crc::new()
      self.frame_sum = (descriptor & 0x04) != 0
      used += 4 + need
      self.stage = 1
      continue
    }
    if self.stage == 1 {
      if left < 3 {
        break
      }
      let header = view[used].to_int() |
        (view[used + 1].to_int() << 8) |
        (view[used + 2].to_int() << 16)
      let last = (header & 1) != 0
      let kind = (header >> 1) & 3
      let size = header >> 3
      let payload = if kind == 1 { 1 } else { size }
      if left < 3 + payload {
        break
      }
      let body = view[used + 3:used + 3 + payload]
      let mark = self.frame.out.length()
      if kind == 0 {
        for b in body {
          self.frame.out.push(b)
        }
      } else if kind == 1 {
        for _ in 0..<size {
          self.frame.out.push(body[0])
        }
      } else if kind == 2 {
        decode_block(self.frame, body)
      } else {
        raise @moonzip.Header(
          at=used,
          what="a block type the format does not define",
        )
      }
      let made : Array[Byte] = []
      for i in mark..<self.frame.out.length() {
        made.push(self.frame.out[i])
      }
      self.sum.push(Bytes::from_array(made)[:])
      for b in made {
        out.push(b)
      }
      self.total += made.length()
      if self.limit >= 0 && self.total > self.limit {
        raise @moonzip.Exceeded(limit=self.limit)
      }
      self.trim()
      used += 3 + payload
      if last {
        self.stage = if self.frame_sum { 2 } else { 0 }
      }
      continue
    }
    if self.stage == 2 {
      if left < 4 {
        break
      }
      let want = read32(view, used)
      used += 4
      let got = self.sum.finish()
      if self.checksum && want != got {
        raise @moonzip.Checksum(want~, got~)
      }
      self.stage = 0
      continue
    }
    break
  }
  self.drop(used)
  Bytes::from_array(out)
}

///|
pub fn Reader::finish(self : Reader) -> Bytes raise @moonzip.Refused {
  let tail = self.push(b"")
  if self.stage != 0 || self.pending.length() > 0 {
    raise @moonzip.Truncated(at=self.pending.length())
  }
  if self.content_size > 0L && self.total.to_int64() != self.content_size {
    raise @moonzip.Length(
      want=self.content_size.to_int().reinterpret_as_uint(),
      got=self.total,
    )
  }
  tail
}
