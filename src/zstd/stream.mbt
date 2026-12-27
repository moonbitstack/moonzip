// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A frame writer that takes the body a piece at a time.
///
/// A zstd frame is a run of blocks, each with its own literals and sequences, so
/// the unit of work is one block: what is held between calls is the sixty-four
/// kilobytes being filled. The frame says its window in the header instead of its
/// content size, because a writer that has not seen the body cannot promise one.
///
/// ```moonbit nocheck
/// let w = @zstd.Writer::new(level=3)
/// let mut out : Array[Byte] = []
/// for part in parts {
///   for b in w.push(part[:]) {
///     out.push(b)
///   }
/// }
/// for b in w.finish() {
///   out.push(b)
/// }
/// ```
struct Writer {
  level : Int32
  /// The block being filled.
  mut held : Array[Byte]
  /// The header, handed out with the first chunk that produces any output.
  mut header : Array[Byte]
  mut closed : Bool
}

///|
pub fn Writer::new(level~ : Int32 = 3) -> Writer {
  let out : Array[Byte] = []
  for b in magic {
    out.push(b.to_byte())
  }
  // No content size, no checksum, no dictionary: what is left is the window
  // descriptor, which is the only thing a frame without a size must state.
  out.push(0x00)
  out.push(window_descriptor(block_limit))
  { level, held: [], header: out, closed: false, }
}

///|
/// The window size, as the header's one byte: a power of two from 1 KiB, plus
/// an eighth of it in the low three bits.
fn window_descriptor(size : Int32) -> Byte {
  let mut exponent = 10
  while exponent < 41 && 1 << (exponent + 1) <= size {
    exponent += 1
  }
  let base = 1 << exponent
  let mantissa = if base >= size { 0 } else { (size - base) * 8 / base }
  (((exponent - 10) << 3) | mantissa).to_byte()
}

///|
/// Put the header in front of the first non-empty output, so a body that fits in
/// one block comes back as one array rather than two.
fn Writer::emit(self : Writer, made : Array[Byte]) -> Bytes {
  if self.header.length() == 0 {
    return Bytes::from_array(made)
  }
  let out : Array[Byte] = []
  for b in self.header {
    out.push(b)
  }
  self.header = []
  for b in made {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
/// Take one whole block: its literals and sequences when that is smaller than
/// the bytes themselves, verbatim when it is not.
fn Writer::block(
  self : Writer,
  out : Array[Byte],
  part : BytesView,
  last : Bool,
) -> Unit {
  let packed = compress_block(part, self.level)
  let stored = packed.length() >= part.length()
  let body = if stored { part.to_owned() } else { packed }
  let header = (if last { 1 } else { 0 }) |
    ((if stored { 0 } else { 2 }) << 1) |
    (body.length() << 3)
  for i in 0..<3 {
    out.push(((header >> (i * 8)) & 0xFF).to_byte())
  }
  for b in body {
    out.push(b)
  }
}

///|
pub fn Writer::push(self : Writer, data : BytesView) -> Bytes {
  if self.closed {
    abort("zstd: the writer is finished")
  }
  let out : Array[Byte] = []
  let mut at = 0
  while at < data.length() {
    let room = block_limit - self.held.length()
    let take = if data.length() - at < room { data.length() - at } else { room }
    for i in at..<(at + take) {
      self.held.push(data[i])
    }
    at += take
    if self.held.length() == block_limit {
      let part = Bytes::from_array(self.held)
      self.block(out, part[:], false)
      self.held = []
    }
  }
  self.emit(out)
}

///|
pub fn Writer::finish(self : Writer) -> Bytes {
  if self.closed {
    return b""
  }
  self.closed = true
  let out : Array[Byte] = []
  // The frame ends with a block marked last, and an empty body still needs one,
  // because a frame with no block at all is not a frame.
  let part = Bytes::from_array(self.held)
  self.held = []
  self.block(out, part[:], true)
  self.emit(out)
}

///|
/// A frame reader that is fed a piece at a time.
///
/// The blocks of a frame are not independent — the repeat offsets and the four
/// entropy tables carry from one to the next — so what a reader keeps is the
/// frame's state, trimmed to its window: a back-reference reaches at most that
/// far, and the bytes past it can never be asked for again.
struct Reader {
  checksum : Bool
  limit : Int32
  /// Bytes received and not yet consumed: a part of the header, or one block.
  mut pending : Array[Byte]
  mut frame : Frame
  /// The content size the header promised, or zero when it promised none.
  mut content_size : Int64
  /// Whether the frame in progress carries a checksum, from its descriptor.
  mut frame_sum : Bool
  /// The frame's content checksum, over the bytes before the window dropped
  /// them: a checksum computed on what is left would be a checksum of the tail.
  mut sum : @moonzip.Crc
  /// How much has come out of the whole stream, for `limit`.
  mut total : Int32
  /// Zero at a frame header, one at a block header, two at a frame's checksum.
  mut stage : Int32
}

///|
pub fn Reader::new(checksum~ : Bool = true, limit? : Int32) -> Reader {
  let frame = Frame::{
    out: [],
    window: 1024,
    repeats: [1, 4, 8],
    literals_tree: None,
    ll_table: None,
    of_table: None,
    ml_table: None,
  }
  {
    checksum,
    limit: match limit {
      Some(n) => n
      None => -1
    },
    pending: [],
    frame,
    content_size: 0L,
    sum: @moonzip.Crc::new(),
    frame_sum: false,
    total: 0,
    stage: 0,
  }
}

///|
/// Drop the bytes that have been consumed.
fn Reader::drop(self : Reader, used : Int32) -> Unit {
  if used <= 0 {
    return
  }
  let rest : Array[Byte] = []
  for i in used..<self.pending.length() {
    rest.push(self.pending[i])
  }
  self.pending = rest
}

///|
/// How many bytes a frame header takes, from its descriptor. Zero means the
/// buffer does not hold enough of it yet to say.
fn header_length(descriptor : Int32) -> Int32 {
  let fcs_flag = descriptor >> 6
  let single_segment = (descriptor & 0x20) != 0
  let dict_flag = descriptor & 0x03
  let dict_size = match dict_flag {
    0 => 0
    1 => 1
    2 => 2
    _ => 4
  }
  let fcs_size = match fcs_flag {
    0 => if single_segment { 1 } else { 0 }
    1 => 2
    2 => 4
    _ => 8
  }
  1 + (if single_segment { 0 } else { 1 }) + dict_size + fcs_size
}

///|
/// Keep only what a back-reference can still reach, and only as much of that as
/// the window covers.
fn Reader::trim(self : Reader) -> Unit {
  let over = self.frame.out.length() - self.frame.window
  if over <= 0 {
    return
  }
  let kept : Array[Byte] = []
  for i in over..<self.frame.out.length() {
    kept.push(self.frame.out[i])
  }
  self.frame.out = kept
}
