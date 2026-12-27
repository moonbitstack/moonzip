///|
fn parse(
  data : BytesView,
  at : Int32,
  span : Int32,
  reach : Int32,
  table : FixedArray[Int32],
  chain : FixedArray[Int32],
  depth : Int32,
  lazymatch : Bool,
  dictionary : Bool,
) -> Array[Step] {
  let steps : Array[Step] = []
  let end = at + span
  let mask = CHAIN_SIZE - 1
  let words = if dictionary { Some(DictIndex::build()) } else { None }
  let mut cursor = at
  let mut literal_start = at
  while cursor + 4 <= end {
    let hash = hash_at(data, cursor)
    let (length, distance) = search(
      data,
      cursor,
      end,
      reach,
      table[hash],
      chain,
      mask,
      depth,
    )
    record(cursor, hash, table, chain, mask)
    // A dictionary word is worth taking over a back-reference when it is longer,
    // and it needs no lazy step: a back-reference a byte later cannot be longer
    // than the longest word the format can name.
    match words {
      Some(index) => {
        let (word_len, taken, slot, transform) = index.find(data, cursor, end)
        // A transform that drops the word's tail produces fewer bytes than the word
        // it names, so its distance is spread over less text. It has to beat the
        // match finder by a margin to be worth the address.
        if taken > length {
          steps.push({
            insert: cursor - literal_start,
            copy: word_len,
            taken,
            distance: 0,
            dict: DictIndex::address(word_len, slot, transform),
          })
          let stop = cursor + taken
          let mut fill = cursor + 1
          while fill + 4 <= stop {
            let h = hash_at(data, fill)
            record(fill, h, table, chain, mask)
            fill += 1
          }
          cursor = stop
          literal_start = cursor
          continue
        }
      }
      None => ()
    }
    if length < 4 {
      cursor += 1
      continue
    }
    // One step of lazy matching: if the next position matches two bytes longer,
    // this byte is better spent as a literal. It costs one extra probe and pays
    // for itself on almost every text file, so only the lowest qualities skip it.
    if lazymatch && cursor + 5 <= end {
      let next = table[hash_at(data, cursor + 1)]
      let (other, _) = search(
        data,
        cursor + 1,
        end,
        reach,
        next,
        chain,
        mask,
        depth,
      )
      if other > length + 1 {
        cursor += 1
        continue
      }
    }
    steps.push({
      insert: cursor - literal_start,
      copy: length,
      taken: length,
      distance,
      dict: -1,
    })
    let stop = cursor + length
    let mut fill = cursor + 1
    while fill + 4 <= stop {
      let h = hash_at(data, fill)
      record(fill, h, table, chain, mask)
      fill += 1
    }
    cursor = stop
    literal_start = cursor
  }
  steps
}

///|
/// Put `pos` at the head of its hash chain, remembering the previous head.
fn record(
  pos : Int32,
  hash : Int32,
  table : FixedArray[Int32],
  chain : FixedArray[Int32],
  mask : Int32,
) -> Unit {
  chain[pos & mask] = table[hash]
  table[hash] = pos
}

///|
/// The longest match for `pos` among the chain's candidates, and its distance.
fn search(
  data : BytesView,
  pos : Int32,
  end : Int32,
  reach : Int32,
  start : Int32,
  chain : FixedArray[Int32],
  mask : Int32,
  depth : Int32,
) -> (Int32, Int32) {
  let limit = if end - pos > 65536 { 65536 } else { end - pos }
  let mut best = 0
  let mut distance = 0
  let mut candidate = start
  let mut seen = 0
  while candidate >= 0 && seen < depth {
    let away = pos - candidate
    if away <= 0 || away > reach {
      break
    }
    // Someone else's business: if the byte just past the best match so far does
    // not repeat, no candidate can beat it.
    if best == 0 || data[candidate + best] == data[pos + best] {
      let mut length = 0
      while length < limit && data[candidate + length] == data[pos + length] {
        length += 1
      }
      if length > best {
        best = length
        distance = away
        if best >= limit || best >= NICE_LENGTH {
          break
        }
      }
    }
    candidate = chain[candidate & mask]
    seen += 1
  }
  (best, distance)
}

///|
fn hash_at(data : BytesView, at : Int32) -> Int32 {
  let mut value = data[at].to_int()
  value = (value << 8) | data[at + 1].to_int()
  value = (value << 8) | data[at + 2].to_int()
  value = (value << 8) | data[at + 3].to_int()
  ((value * 0x1E35A7BD) >> 8) & 0xFFFF
}
