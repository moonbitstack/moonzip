///|
/// The width each symbol of an alphabet gets, no longer than `limit`.
///
/// The tree is built by the two-queue merge — the leaves in weight order
/// against the internal nodes, which come out of the merge in weight order by
/// construction — and the depths it produces are then limited. A tree deeper
/// than `limit` is repaired the way zlib repairs one: every over-deep code is
/// forced up to the limit, and each pair of them pays for a shallower code
/// being split to make room. The result is always a prefix code; on the rare
/// alphabet skewed enough to need the repair it is a fraction of a bit off
/// optimal, which is what the trade buys.
fn code_lengths(freq : Array[Int32], limit : Int32) -> FixedArray[Int32] {
  let n = freq.length()
  let lengths = FixedArray::make(n, 0)
  let used : Array[Int32] = []
  for sym in 0..<n {
    if freq[sym] > 0 {
      used.push(sym)
    }
  }
  // An alphabet with nothing in it needs no code at all, and one with a single
  // symbol needs one bit rather than zero — the format says so explicitly, so
  // that the unused code keeps the table well formed.
  if used.length() == 0 {
    return lengths
  }
  if used.length() == 1 {
    lengths[used[0]] = 1
    return lengths
  }
  // Leaves in weight order, ties by symbol so the result never depends on the
  // order the caller counted in.
  for i in 1..<used.length() {
    let sym = used[i]
    let weight = freq[sym]
    let mut j = i - 1
    while j >= 0 &&
          (freq[used[j]] > weight || (freq[used[j]] == weight && used[j] > sym)) {
      used[j + 1] = used[j]
      j -= 1
    }
    used[j + 1] = sym
  }
  let count = used.length()
  let total = 2 * count - 1
  let weight = FixedArray::make(total, 0)
  let parent = FixedArray::make(total, -1)
  for i in 0..<count {
    weight[i] = freq[used[i]]
  }
  let mut next = count
  let mut leaf = 0
  let mut inner = count
  // The two queues hold `count` nodes between them at the start; each merge
  // takes two and puts one back, so there are `count - 1` of them and the
  // tree ends with one root.
  let mut loose = count
  while loose > 1 {
    let a = if leaf < count && (inner >= next || weight[leaf] <= weight[inner]) {
      let taken = leaf
      leaf += 1
      taken
    } else {
      let taken = inner
      inner += 1
      taken
    }
    let b = if leaf < count && (inner >= next || weight[leaf] <= weight[inner]) {
      let taken = leaf
      leaf += 1
      taken
    } else {
      let taken = inner
      inner += 1
      taken
    }
    weight[next] = weight[a] + weight[b]
    parent[a] = next
    parent[b] = next
    next += 1
    loose -= 1
  }
  let depth = FixedArray::make(total, 0)
  for node = total - 1; node >= count; node = node - 1 {
    depth[node] = if parent[node] >= 0 { depth[parent[node]] + 1 } else { 0 }
  }
  let leaf_depth = FixedArray::make(count, 0)
  for i in 0..<count {
    leaf_depth[i] = depth[parent[i]] + 1
  }
  let mut longest = 0
  for i in 0..<count {
    if leaf_depth[i] > longest {
      longest = leaf_depth[i]
    }
  }
  if longest <= limit {
    for i in 0..<count {
      lengths[used[i]] = leaf_depth[i]
    }
    return lengths
  }
  // A tree deeper than the format allows is repaired by two moves that each
  // leave the Kraft sum untouched: the two deepest leaves become their parent,
  // which is one leaf shorter, and the shallowest leaf becomes two children,
  // which gives that leaf back. The first shortens the longest code and the
  // second keeps the number of symbols, so the pair is a complete prefix code
  // throughout — the property a decoder checks, and the one a repair that only
  // moves the depth around loses. The result is a fraction of a bit off optimal
  // on the rare alphabet skewed enough to need it.
  let bl = FixedArray::make(longest + 2, 0)
  for i in 0..<count {
    bl[leaf_depth[i]] += 1
  }
  let mut deepest = longest
  while deepest > limit {
    if bl[deepest] < 2 {
      // A level that is not a sibling pair cannot be folded; a tree built by
      // merging pairs never has one, and folding it anyway would over-subscribe
      // the code.
      deepest -= 1
      continue
    }
    bl[deepest] -= 2
    bl[deepest - 1] += 1
    if bl[deepest] == 0 {
      deepest -= 1
    }
    let mut shallow = 1
    while bl[shallow] == 0 {
      shallow += 1
    }
    bl[shallow] -= 1
    bl[shallow + 1] += 2
  }
  // Shorter widths go to the symbols that were shallower in the tree.
  for i in 1..<count {
    let sym = used[i]
    let d = leaf_depth[i]
    let mut j = i - 1
    while j >= 0 && (leaf_depth[j] > d || (leaf_depth[j] == d && used[j] > sym)) {
      used[j + 1] = used[j]
      leaf_depth[j + 1] = leaf_depth[j]
      j -= 1
    }
    used[j + 1] = sym
    leaf_depth[j + 1] = d
  }
  let mut at = 0
  for width in 1..<=limit {
    for _ in 0..<bl[width] {
      lengths[used[at]] = width
      at += 1
    }
  }
  lengths
}

///|
/// The canonical code for each symbol, given its width: codes of a width are
/// consecutive integers handed out in symbol order, shortest widths first
/// (§3.2.2). A width of zero leaves the code at zero, and nothing reads it.
fn canonical(
  lengths : FixedArray[Int32],
  n : Int32,
  limit : Int32,
) -> FixedArray[Int32] {
  let counts = FixedArray::make(limit + 2, 0)
  for sym in 0..<n {
    if lengths[sym] > 0 {
      counts[lengths[sym]] += 1
    }
  }
  let codes = FixedArray::make(n, 0)
  let next = FixedArray::make(limit + 2, 0)
  // The first code of a width is one past the last code of the width below,
  // moved up one bit: 0 for the shortest, then (first + count) << 1.
  let mut code = 0
  for width in 1..<=limit {
    code = (code + counts[width - 1]) << 1
    next[width] = code
  }
  for sym in 0..<n {
    let width = lengths[sym]
    if width > 0 {
      codes[sym] = next[width]
      next[width] += 1
    }
  }
  codes
}

///|
/// How far a length table reaches: one past the last symbol with a width, and
/// no less than `least`. Trailing zeros are the format's own way of shortening
/// a table, and a decoder reads exactly as many as this says.
fn reach(lengths : FixedArray[Int32], n : Int32, least : Int32) -> Int32 {
  let mut last = least - 1
  for i in least..<n {
    if lengths[i] != 0 {
      last = i
    }
  }
  last + 1
}
