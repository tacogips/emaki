// A fixed transcript per run. Each visible line owns one nonempty upload,
// except fixture 4 whose oversized prompt needs two or three device strips.
// A failed cap-one shift moves the first owner and preserves the suffix.
module view {
  type Frame = {
    rows: int, height: int, top: int, head: int, scale: int, x: int,
    keys: int, live: int, pinned: int, made: int, freed: int, rejected: int,
    hop: int, follow: bool, marked: bool, closed: bool
  }
  var fixture: int
  var op: str
  var arg: int
  var prev: Frame
  var frame: Frame

  pure def min2(a: int,b: int): int = if (a < b) a else b
  pure def floor0(a: int): int = if (a < 0) 0 else a
  pure def bottom(s: Frame): int = floor0(s.rows - s.height)
  pure def shown(s: Frame): int = min2(s.rows,s.height)
  pure def base(id: int): Frame = {
    val n = if (id == 4) 1 else id
    val h = if (id == 4) 1 else 3
    { rows:n, height:h, top:floor0(n-h), head:if (id == 4) 3009 else if (n == 1) 10 else 17+2*n,
      scale:1, x:0, keys:0, live:0, pinned:0, made:0, freed:0, rejected:0,
      hop:0, follow:false, marked:false, closed:false }
  }
  action start(id: int): bool = all {
    fixture' = id, op' = "init", arg' = 0, prev' = base(id), frame' = base(id)
  }
  action init = any {start(1), start(3), start(40), start(4)}
  action commitFrame(label: str, input: int, result: Frame): bool = all {
    fixture' = fixture, prev' = frame, frame' = result, op' = label, arg' = input
  }
  val s = frame
  val quiet = not(s.closed) and not(s.marked) and s.hop == 0
  val cold = quiet and s.live + s.pinned == 0
  val wide = fixture == 4
  val volume = if (wide) s.scale+1 else shown(s)
  val fresh = { ...s, keys:0, live:0, pinned:0, freed:s.made }
  val painted = if (s.keys > 0) s else
    { ...fresh, keys:shown(s), live:volume, made:s.made+volume }
  action draw = all {quiet, s.height > 0, commitFrame("draw",0,painted)}
  action drop = all {quiet, s.live > 0, commitFrame("release",0,fresh)}
  action scaleTo(k: int): bool = all {
    quiet, s.pinned == 0, k != s.scale, commitFrame("scale",k,{ ...fresh, scale:k })
  }
  action resize(h: int): bool = all {
    cold, not(wide), h != s.height,
    commitFrame("resize",h,{ ...s, height:h, follow:h == 0 and s.top == bottom(s),
      top:if (h == 0) s.top else if (s.follow or s.top == bottom(s))
        floor0(s.rows-h) else min2(s.top,floor0(s.rows-h)) })
  }
  action wheel(k: int): bool = all {
    cold, not(wide), s.height > 0,
    commitFrame("wheel",k,{ ...s, top:min2(k,bottom(s)) })
  }
  action appendRow = all {
    cold, not(wide), s.height > 0, s.rows < 45,
    commitFrame("append",0,{ ...s, rows:s.rows+2, head:s.head+13,
      top:if (s.top == bottom(s)) floor0(s.rows+2-s.height) else s.top })
  }
  action publish = all {
    quiet, not(wide), s.rows == 1, s.height == 3, s.keys == 1,
    commitFrame("publish",0,{ ...s, rows:3, head:s.head+13, keys:3, live:3, made:s.made+3, freed:s.freed+1 })
  }
  action clear = all {
    cold, s.height == 0, s.rows > 1,
    commitFrame("clear",0,{ ...s, rows:1, top:0, head:10, follow:true })
  }
  action oom = all {quiet, s.height > 0, s.pinned == 0,
    commitFrame("oom",0,{ ...s, rejected:s.rejected+1 })}
  action shift(refuse: bool): bool = all {
    quiet, wide, s.keys == 1, s.x < 256,
    commitFrame("shift",if (refuse) 1 else 0,if (refuse)
      { ...s, x:s.x+32, keys:0, pinned:1, live:s.live-1, rejected:s.rejected+1 }
      else { ...s, x:s.x+32, made:s.made+volume, freed:s.made })
  }
  action mark = all {cold, not(wide), s.rows == 1, s.height > 0,
    commitFrame("mark",0,{ ...painted, marked:true })}
  // 0 targets on a suspended viewport, 1 immediate jump, 3 choosing.
  action capture = all {quiet, not(wide), (s.rows <= 3 or s.height == 0),
    (s.height == 0 or s.keys == s.rows),
    commitFrame("hop",0,{ ...s, hop:if (s.height == 0) -1 else s.rows,
      head:if (s.height > 0 and s.rows == 1) 0 else s.head-1, follow:false })}
  action close = all {not(s.closed),commitFrame("close",0,{ ...fresh, closed:true, follow:false, marked:false, hop:0 })}
  action idle = all {s.closed,commitFrame("idle",0,s)}
  action step = any {
    draw, drop, scaleTo(1), scaleTo(2), resize(0), resize(1), resize(3),
    wheel(0), wheel(16), wheel(64), appendRow, publish, clear, oom,
    shift(true), shift(false), idle,
    all {s.made >= 8, any {mark, capture, close}}
  }
  val safe = and {
    s.live >= 0, s.pinned >= 0, s.pinned <= 1, s.freed >= 0,
    s.made == s.live+s.pinned+s.freed, s.keys >= 0, s.keys <= shown(s),
    s.top >= 0, s.top <= bottom(s), s.scale == 1 or s.scale == 2,
    s.pinned > 0 implies (s.keys == 0 and wide),
    s.closed implies (s.made == s.freed and s.live == 0),
    prev.closed implies s == prev,
    op == "oom" implies (s.rejected == prev.rejected+1 and s.made == prev.made),
    (op == "draw" and prev.keys > 0) implies s == prev
  }
  run followTest = start(3).then(appendRow).then(draw).expect(s.top == 2 and s.keys == 3)
  run readerTest = start(40).then(wheel(0)).then(wheel(16)).then(appendRow).then(draw).expect(s.top == 16)
  run suspendedClearTest = start(40).then(resize(0)).then(clear).then(resize(1)).then(draw).then(capture).expect(s.head == 0)
  run markRevealTest = start(1).then(mark).expect(s.marked and s.keys == 1)
  run promptRoleTest = start(1).then(draw).then(publish).then(capture).expect(s.hop == 3)
  run narrowScrollTest = start(4).then(draw).then(shift(false)).then(draw).expect(s.x == 32)
  run retryTest = start(3).then(oom).then(draw).then(draw).expect(s.rejected == 1 and s.keys == 3)
  run stripRefusalTest = start(4).then(draw).then(shift(true)).then(draw).expect(s.pinned == 0 and s.made == 4)
  run scaleReverseTest = start(4).then(draw).then(scaleTo(2)).then(draw).then(scaleTo(1)).then(draw).expect(s.live == 2)
  run drainedCloseTest = start(40).then(resize(0)).then(capture).then(close).then(idle).expect(s.closed)
}
