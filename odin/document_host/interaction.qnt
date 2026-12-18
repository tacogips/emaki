// Native input beside input.qnt's Vim reducer. Scalar positions in "a😀\nx\n日b"
// have UTF-8 boundaries 0,1,5,6,7,8,11,12. The two long lines have different
// advances. A short middle line cannot display the rightmost preferred x.
// Each named pointer operation fixes its own point in the fixture.
module interaction {
  var op: str
  var focused: bool
  var dragging: bool
  var anchor: int
  var caret: int
  var goalX: int
  var consumed: bool
  var denied: bool
  var changed: bool
  var redraw: bool
  var copies: int
  var copyLo: int
  var copyHi: int

  // 99 means no preferred column. Ties choose the earlier scalar.
  pure def xOf(h: int): int =
    if (h == 0 or h == 3 or h == 5) 0 else if (h == 1 or h == 4) 8 else if (h == 6) 16 else 28
  pure def vertical(h: int, x: int, down: bool): int =
    if (down and h >= 5) 7
    else if (not(down) and h <= 2) 0
    else if (h <= 2 or h >= 5) (if (x <= 4) 3 else 4)
    else if (down) (if (x <= 8) 5 else if (x <= 22) 6 else 7)
    else (if (x <= 4) 0 else if (x <= 18) 1 else 2)

  action init = all {
    op' = "init", focused' = false, dragging' = false, anchor' = 0, caret' = 0,
    goalX' = 99, consumed' = false, denied' = false, changed' = false,
    redraw' = false, copies' = 0, copyLo' = 0, copyHi' = 0,
  }

  action send(k: str): bool = {
    val press = k == "press"
    val drag = k == "drag" or k == "release"
    val focus = k == "focus" or k == "blur"
    val key = focused and not(press or drag or focus or k == "edit")
    val vert = key and (k == "up" or k == "down")
    val goal = if (goalX == 99) xOf(caret) else goalX
    val lo = if (anchor < caret) anchor else caret
    val hi = if (anchor > caret) anchor else caret
    val copying = key and k == "copy" and lo < hi
    val h =
      if (press) 2
      else if (drag and dragging) (if (k == "drag") 0 else 1)
      else if (not(key)) caret
      else if (vert) vertical(caret, goal, k == "down")
      else if (k == "left" and lo != hi) lo
      else if (k == "right" and lo != hi) hi
      else if ((k == "left" or k == "extendLeft") and caret > 0) caret - 1
      else if ((k == "right" or k == "extendRight") and caret < 7) caret + 1
      else caret
    val a = if (press or vert or (key and (k == "left" or k == "right"))) h else anchor
    val moved = a != anchor or h != caret
    val nextFocus = if (focus) k == "focus" else press or focused
    all {
      op' = k, focused' = nextFocus,
      dragging' = if (k == "blur" or k == "release") false else press or dragging,
      anchor' = a, caret' = h,
      goalX' = if (vert) goal else if (key or press or (drag and dragging) or k == "blur") 99 else goalX,
      consumed' = if (drag) dragging else focus or press or key or k == "edit",
      denied' = (k == "edit"), changed' = moved,
      redraw' = (moved or press or nextFocus != focused),
      copies' = if (copying) copies + 1 else copies,
      copyLo' = if (copying) lo else 0, copyHi' = if (copying) hi else 0,
    }
  }

  action step = {
    nondet k = Set("focus","blur","press","drag","release","up","down","left","right",
                   "extendLeft","extendRight","copy","edit").oneOf()
    send(k)
  }

  val safe = all {
    0 <= caret and caret <= 7, 0 <= anchor and anchor <= 7,
    dragging implies focused, denied implies (consumed and not(changed)),
    0 <= copyLo and copyLo <= copyHi and copyHi <= 7,
    Set(0,8,16,28,99).contains(goalX),
  }

  run retainedTest = init.then(send("focus")).then(send("right")).then(send("right"))
    .then(send("down")).expect(caret == 4 and goalX == 28)
    .then(send("down")).expect(caret == 7 and goalX == 28)
    .then(send("up")).then(send("up")).expect(caret == 2 and safe)
  run reverseCopyTest = init.then(send("press")).then(send("drag")).expect(anchor == 2 and caret == 0)
    .then(send("release")).then(send("copy")).expect(copyLo == 1 and copyHi == 2 and copies == 1)
    .then(send("edit")).expect(denied and anchor == 2 and caret == 1 and safe)
  run blurCaptureTest = init.then(send("press")).then(send("blur")).then(send("release"))
    .then(send("left")).expect(not(consumed) and caret == 2 and not(dragging) and safe)
  run midpointTest = init.then(send("focus")).then(send("right")).then(send("down"))
    .then(send("down")).expect(caret == 5 and goalX == 8 and safe)
}
