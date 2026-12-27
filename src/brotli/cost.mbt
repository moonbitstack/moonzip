///|
/// One round of the walk: the tables, the queue, and the prices they work from.
///
/// The step that reaches a position is stored as the four things a command needs —
/// how many literals it inserts, how many bytes it copies, at what distance, and
/// which dictionary word if it is one — plus the flag that says whether that
/// distance was a fresh one. The flag is what makes the ring recoverable: a command
/// at a repeated distance leaves the ring alone, so the chain of positions with
/// fresh distances is the ring's own history.
priv struct Search {
  span : Int32
  cost : FixedArray[Int32]
  take : FixedArray[Int32]
  dist : FixedArray[Int32]
  insert : FixedArray[Int32]
  dict : FixedArray[Int32]
  word : FixedArray[Int32]
  fresh : FixedArray[Bool]
  shortcut : FixedArray[Int32]
  queue : FixedArray[Int32]
  diff : FixedArray[Int32]
  ring : FixedArray[Int32]
  scratch : FixedArray[Int32]
  /// The command symbol for every insert length up to the block size, and for
  /// every copy length the format codes. Both are lookups an inner loop would
  /// otherwise do as a walk.
  ins_code : FixedArray[Int32]
  cpy_code : FixedArray[Int32]
  mut size : Int32
}

///|
fn Search::new(span : Int32) -> Search {
  let ins_code = FixedArray::make(span + 1, 0)
  let insert_offsets = offsets_of(insert_bits, 0)
  for i in 0..<(span + 1) {
    ins_code[i] = length_code(insert_offsets, i).0
  }
  let cpy_code = FixedArray::make(260, 0)
  for i in 2..<260 {
    cpy_code[i] = length_code(copy_offsets_table, i).0
  }
  {
    span,
    cost: FixedArray::make(span + 1, 0),
    take: FixedArray::make(span + 1, 0),
    dist: FixedArray::make(span + 1, 0),
    insert: FixedArray::make(span + 1, 0),
    dict: FixedArray::make(span + 1, -1),
    word: FixedArray::make(span + 1, 0),
    fresh: FixedArray::make(span + 1, false),
    shortcut: FixedArray::make(span + 1, 0),
    queue: FixedArray::make(QUEUE, 0),
    diff: FixedArray::make(QUEUE, 0),
    ring: FixedArray::make(QUEUE * 4, 0),
    scratch: FixedArray::make(4, 0),
    ins_code,
    cpy_code,
    size: 0,
  }
}

///|
/// Empty the tables for another round.
fn Search::reset(self : Search) -> Unit {
  let inf = 1 << 30
  for i in 0..<(self.span + 1) {
    self.cost[i] = inf
    self.take[i] = 0
    self.dist[i] = 0
    self.insert[i] = 0
    self.dict[i] = -1
    self.word[i] = 0
    self.fresh[i] = false
    self.shortcut[i] = 0
  }
  self.cost[0] = 0
  self.size = 0
}

///|
/// The ring the cheapest path to `pos` would have left behind, newest first.
///
/// Walk back along the positions whose distance was fresh, newest first, and let
/// the four the stream started with fill whatever is left. A path with fewer than
/// four fresh distances reaches the initial ring for the rest — which is what the
/// decoder does too, so the ring the search prices is the ring the reader will
/// have.
fn Search::ring_at(
  self : Search,
  pos : Int32,
  into : FixedArray[Int32],
) -> Unit {
  let mut idx = 0
  let mut p = self.shortcut[pos]
  while idx < 4 && p > 0 {
    into[idx] = self.dist[p]
    idx += 1
    p = self.shortcut[p - self.insert[p] - self.take[p]]
  }
  while idx < 4 {
    into[idx] = start_ring[idx]
    idx += 1
  }
}

///|
/// Note that `pos` is reachable and, if it is worth expanding, put it in the queue.
///
/// `cost - literals` is the number that orders the queue: two starts that cost the
/// same to reach are not equally good, because the one that leaves fewer bytes to
/// code as literals between it and the copy is the cheaper command. `shortcut` is
/// filled in either way, since a start that is not expanded may still be on the
/// path a later position's ring is read from.
fn Search::evaluate(
  self : Search,
  lcost : FixedArray[Int32],
  pos : Int32,
) -> Unit {
  if pos > 0 {
    let prev = pos - self.insert[pos] - self.take[pos]
    self.shortcut[pos] = if self.fresh[pos] {
      pos
    } else if prev >= 0 {
      self.shortcut[prev]
    } else {
      0
    }
  }
  if self.cost[pos] > lcost[pos] {
    // The path is dearer than coding everything up to here as literals, so no
    // command starting here can beat one starting further back.
    return
  }
  self.ring_at(pos, self.scratch)
  self.push(pos, self.cost[pos] - lcost[pos])
}

///|
/// Insert into the queue by "cost beyond literals", keeping the eight cheapest.
fn Search::push(self : Search, pos : Int32, diff : Int32) -> Unit {
  let held = if self.size < QUEUE { self.size } else { QUEUE }
  let mut at = 0
  while at < held && self.diff[at] <= diff {
    at += 1
  }
  if held == QUEUE && at == QUEUE {
    // Dearer than everything already in the queue: it would be the ninth.
    return
  }
  let mut j = if self.size < QUEUE { self.size } else { QUEUE - 1 }
  while j > at {
    self.queue[j] = self.queue[j - 1]
    self.diff[j] = self.diff[j - 1]
    for r in 0..<4 {
      self.ring[j * 4 + r] = self.ring[(j - 1) * 4 + r]
    }
    j -= 1
  }
  self.queue[at] = pos
  self.diff[at] = diff
  for r in 0..<4 {
    self.ring[at * 4 + r] = self.scratch[r]
  }
  if self.size < QUEUE {
    self.size += 1
  }
}

///|
/// Walk the block once, relaxing every command that could reach further.
///
/// The order matters and is the reference's: at each position, first note that the
/// position is reachable, then try the copies from the cheapest starts, ring first
/// because a ring copy needs no distance symbol at all.
fn Search::run(
  self : Search,
  data : BytesView,
  at : Int32,
  prices : Prices,
  lcost : FixedArray[Int32],
  blen : FixedArray[Int32],
  bdist : FixedArray[Int32],
  dwlen : FixedArray[Int32],
  dtaken : FixedArray[Int32],
  daddr : FixedArray[Int32],
  distance_codes : Distances,
  reach : Int32,
) -> Unit {
  let span = self.span
  for i in 0..<span {
    self.evaluate(lcost, i)
    let expand = if self.size < EXPAND { self.size } else { EXPAND }
    let room = span - i
    for k in 0..<expand {
      let start = self.queue[k]
      let ins = self.ins_code[i - start]
      let base = self.diff[k] + lcost[i] + insert_bits[ins] * price_scale
      let mut best = 1
      // The ring, which the chain cannot see: sixteen distances the last few
      // commands used, each of which names itself in two to six bits.
      for j in 0..<16 {
        if best >= room {
          break
        }
        let back = self.ring[k * 4 + cache_index[j]] + cache_offset[j]
        if back <= 0 || back > i {
          continue
        }
        let mut length = 0
        while length < room &&
              data[at + i - back + length] == data[at + i + length] {
          length += 1
        }
        if length <= best {
          continue
        }
        self.relax(
          i,
          start,
          best + 1,
          length,
          back,
          base,
          if j == 0 {
            prices.dist[0]
          } else {
            prices.dist[j]
          },
          prices,
          j,
        )
        best = length
      }
      // The chain's matches. Only the two cheapest starts bother: a start that
      // costs more than the second cheapest differs by enough that the same copy
      // from it cannot win.
      if k >= 2 {
        continue
      }
      for c in 0..<CANDIDATES {
        let length = blen[i * CANDIDATES + c]
        if length < 4 {
          continue
        }
        let lo = if c == 0 { 4 } else { blen[i * CANDIDATES + c - 1] + 1 }
        let distance = bdist[i * CANDIDATES + c]
        let (code, extra, _) = distance_codes.code(distance)
        let dist_cost = prices.dist[code] + extra * price_scale
        // Past a certain length only the longest copy at this distance is worth a
        // command; below it, every length is, because a cut leaves room for the
        // next match.
        if length > LONG_COPY {
          self.relax(
            i, start, length, length, distance, base, dist_cost, prices, -1,
          )
        } else {
          self.relax(
            i, start, lo, length, distance, base, dist_cost, prices, -1,
          )
        }
      }
      // A dictionary word: its address is a distance past the window, so it is
      // never a repeat and always pays a distance code.
      let taken = dtaken[i]
      if taken >= 4 {
        let stop = i + taken
        if stop <= span {
          let word = dwlen[i]
          let address = step_distance(
            { insert: 0, copy: word, taken, distance: 0, dict: daddr[i], },
            at + i,
            reach,
          )
          let (code, extra, _) = distance_codes.code(address)
          let cc = self.cpy_code[word]
          let cmd = command_code(ins, cc)
          let cost = base +
            prices.cmd[cmd] +
            prices.dist[code] +
            extra * price_scale +
            copy_bits[cc] * price_scale
          if cost < self.cost[stop] {
            self.cost[stop] = cost
            self.take[stop] = taken
            self.dist[stop] = 0
            self.insert[stop] = i - start
            self.dict[stop] = daddr[i]
            self.word[stop] = word
            self.fresh[stop] = false
          }
        }
      }
    }
  }
}

///|
/// Relax every copy length from `lo` to `hi` at one distance, as one command of
/// `i - start` literals followed by the copy.
///
/// `dist_cost` is what naming the distance costs, or the symbol 0's own price for
/// the newest one. `short` is the ring code this distance names, or -1 when it is a
/// fresh one: a copy at the newest distance needs no distance symbol at all when
/// the lengths allow the command group that means "the distance before", and that
/// group is worth more than a short code because a short code still has to be
/// named in the distance tree.
fn Search::relax(
  self : Search,
  i : Int32,
  start : Int32,
  lo : Int32,
  hi : Int32,
  back : Int32,
  base : Int32,
  dist_cost : Int32,
  prices : Prices,
  short : Int32,
) -> Unit {
  let ins = self.ins_code[i - start]
  let span = self.span
  let mut length = lo
  while length <= hi && i + length <= span {
    // Copies past a few hundred bytes are rare enough that the table stops
    // there; a body of one repeated byte reaches for the walk instead.
    let cc = if length < 260 {
      self.cpy_code[length]
    } else {
      length_code(copy_offsets_table, length).0
    }
    let extras = copy_bits[cc] * price_scale
    let implicit = if short == 0 { implicit_command_code(ins, cc) } else { -1 }
    let cost = if implicit >= 0 {
      base + prices.cmd[implicit] + extras
    } else {
      base + prices.cmd[command_code(ins, cc)] + dist_cost + extras
    }
    let stop = i + length
    if cost < self.cost[stop] {
      self.cost[stop] = cost
      self.take[stop] = length
      self.dist[stop] = back
      self.insert[stop] = i - start
      self.dict[stop] = -1
      self.word[stop] = 0
      self.fresh[stop] = short != 0
    }
    length += 1
  }
}
