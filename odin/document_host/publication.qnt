// Host publication ticket lifecycle: sample supersedes, stage installs once,
// a changed measure forces resample, only a stable final measure can publish,
// and stale tickets never replace a newer stamp. Mirrors the production
// transitions in publication.odin driven by the replay executable.
module publication {
  var op: str
  var old: bool
  var serial: int
  var prevSerial: int
  var gen: int
  var version: int
  var open: bool
  var installed: bool
  var staged: bool
  var measured: bool
  var settled: bool
  var stampSerial: int
  var err: int
  var again: bool
  var effect: str
  var metrics: int
  var moved: bool
  var stroke: str
  var token: int
  var ticks: int
  var selLen: int
  var hopActive: bool
  var hopCount: int
  var selAnchor: int
  var selHead: int
  var key: int

  action init = all {
    op' = "init", old' = false, serial' = 0, prevSerial' = 0, gen' = 0, version' = 0,
    open' = false, installed' = false, staged' = false, measured' = false, settled' = false,
    stampSerial' = 0, err' = 0, again' = false, effect' = "none",
    metrics' = 0, moved' = false, stroke' = "idle", token' = 0, ticks' = 0, selLen' = 0,
    hopActive' = false, hopCount' = 0, selAnchor' = 0, selHead' = 0, key' = 0,
  }

  action dispatchK(o: str, isOld: bool, k: int): bool = {
    val isSample = o == "sample"
    val isStage = o == "stage"
    val isMeasure = o == "measure"
    val isPublish = o == "publish"
    val isInvalidate = o == "invalidate"
    val isReplace = o == "replace"
    val isRefresh = o == "refresh"
    val isResize = o == "resize"
    val isLassoStart = o == "lassoStart"
    val isLassoMove = o == "lassoMove"
    val isLassoRelease = o == "lassoRelease"
    val isLassoRetry = o == "lassoRetry"
    val isLassoTick = o == "lassoTick"
    val lassoReleaseReady = isLassoRelease and stroke == "drawing" and moved and stampSerial != 0
    val lassoPendingReady = (isLassoRetry or isLassoTick) and stroke == "pending" and stampSerial != 0
    val lassoTickCancel = isLassoTick and stroke == "pending" and stampSerial == 0 and ticks + 1 >= 2
    val isHopStart = o == "hopStart"
    val isKey = o == "key"
    val isEscape = o == "escape"
    val w2 = if (gen % 2 == 0) 8 else 9
    val hopTarget1 = if (selHead == 0) 4 else if (selHead == 4) (if (gen % 2 == 0) w2 else 0) else if (selHead == w2) 4 else w2
    val hopTarget2 = if (selHead == 0) w2 else if (selHead == 4) (if (gen % 2 == 0) 0 else w2) else 4
    val selNext = if (isReplace) 0 else if (isKey and hopActive and k == 97) hopTarget1 else if (isKey and hopActive and k == 115) hopTarget2 else selHead
    val strokeNext =
      if (isReplace or isRefresh or isEscape) "idle"
      else if (isLassoStart) "drawing"
      else if (isLassoRelease and stroke == "drawing" and not(moved)) "idle"
      else if (isLassoRelease and stroke == "drawing") (if (stampSerial != 0) "idle" else "pending")
      else if (lassoPendingReady) "idle"
      else if (lassoTickCancel) "idle"
      else stroke
    val stageOk = isStage and open and not(installed)
    val stageDup = isStage and open and installed
    val measureOk = isMeasure and open and staged
    val measureChanged = measureOk and not(settled)
    val measureStable = measureOk and settled
    val publishOk = isPublish and not(isOld) and open and measured
    val publishNeeds = isPublish and not(isOld) and open and not(measured)
    val hopNext =
      if (isHopStart and measured) true
      else if (isLassoStart or isEscape or isReplace or isRefresh or isResize or isInvalidate) false
      else if (isStage and stageOk) false
      else if (measureChanged) false
      else if (isKey and hopActive) false
      else hopActive
    val errNext =
      if (isSample or isInvalidate or isReplace or isRefresh or isResize or isLassoStart or isLassoMove or isLassoRelease or isLassoRetry or isLassoTick) 0
      else if (o == "staleRefresh" and version > 0) 1
      else if (isPublish and isOld) 1
      else if (isStage and not(open)) 1
      else if (stageDup) 3
      else if (isStage) 0
      else if (isMeasure and not(open)) 1
      else if (isMeasure and not(staged)) 2
      else if (isMeasure) 0
      else if (publishOk) 0
      else if (publishNeeds) 2
      else if (isPublish) 1
      else if (isHopStart and not(measured)) 2
      else if (isKey and not(hopActive) and k != 49) 4
      else 0
    val effectNext =
      if (isSample) "sampled"
      else if (isStage and stageOk) "staged"
      else if (isInvalidate) "invalidated"
      else if (isReplace) "replaced"
      else if (isRefresh) "refreshed"
      else if (isResize) "resized"
      else if (isLassoStart) "drawing"
      else if (isLassoMove) (if (stroke == "drawing") "moved" else "none")
      else if (isLassoRelease and stroke == "drawing" and not(moved)) "cancelled"
      else if (isLassoRelease) (if (stroke != "drawing") "none" else if (stampSerial != 0) "emitted" else "pending")
      else if (isLassoRetry) (if (stroke != "pending") "none" else if (stampSerial != 0) "emitted" else "pending")
      else if (isLassoTick) (if (stroke != "pending") "none" else if (stampSerial != 0) "emitted" else if (ticks + 1 >= 2) "cancelled" else "pending")
      else if (measureChanged) "changed"
      else if (measureStable) "stable"
      else if (publishOk) "published"
      else if (isHopStart) (if (measured) "hopping" else "needsLayout")
      else if (isEscape) "escaped"
      else if (isKey and hopActive) (if (k == 97 or k == 115) "jumped" else "hopMiss")
      else if (isKey) (if (k == 49) "consumed" else "denied")
      else if (errNext == 1) "obsolete"
      else if (errNext == 2) "needsLayout"
      else if (errNext == 3) "invalid"
      else "none"
    all {
      op' = o, old' = isOld,
      serial' = if (isSample) serial + 1 else serial,
      prevSerial' = if (isSample) serial else prevSerial,
      gen' = if (isReplace or isRefresh) gen + 1 else gen,
      version' = if (isReplace) 0 else if (isRefresh) version + 1 else version,
      metrics' = if (isResize) metrics + 1 else metrics,
      open' = if (isSample) true
              else if (isInvalidate or isReplace or isRefresh or isResize) false
              else if (isMeasure and measureChanged) false
              else if (isPublish and not(isOld) and open) false
              else open,
      // A fresh ticket can install once even when it inherits reusable rows.
      installed' = if (isSample or isInvalidate or isReplace or isRefresh or isResize) false else installed or stageOk,
      staged' = if (isReplace or isInvalidate or isResize or isRefresh) false
                else if (isStage and stageOk) true
                else if (measureStable) false
                else staged,
      measured' = if (isReplace or isInvalidate or isResize or isRefresh) false
                  else if (isStage and stageOk) false
                  else if (measureStable) true
                  else measured,
      settled' = if (isReplace or isRefresh) false
                 else if (measureChanged) true
                 else settled,
      stampSerial' = if (selNext != selHead or isSample or isInvalidate or isReplace or isRefresh or isResize) 0
                     else if (publishOk) serial
                     else stampSerial,
      // Start and release alone provide only two vertices. A move adds two.
      moved' = if (strokeNext == "drawing" and not(isLassoStart)) (moved or isLassoMove) else false,
      stroke' = strokeNext,
      token' = if (isLassoStart) token + 1 else token,
      ticks' = if (isReplace or isRefresh or isEscape) 0
               else if (isLassoStart) 0
               else if (isLassoRelease and stroke == "drawing" and stampSerial == 0) 0
               else if (isLassoTick and stroke == "pending" and stampSerial == 0 and not(lassoTickCancel)) ticks + 1
               else if (strokeNext == "idle" and (isLassoRelease or isLassoRetry or isLassoTick)) 0
               else ticks,
      selLen' = if (lassoReleaseReady or lassoPendingReady) (if (gen % 2 == 0) 13 else 14)
                else if (isLassoStart or isReplace or isRefresh or isEscape) 0
                else selLen,
      hopActive' = hopNext,
      hopCount' = if (hopNext) (if (isHopStart) 2 else hopCount) else 0,
      selAnchor' = selNext,
      selHead' = selNext,
      key' = k,
      err' = errNext,
      again' = measureChanged,
      effect' = effectNext,
    }
  }

  action dispatch(o: str, isOld: bool): bool = dispatchK(o, isOld, 0)

  action step = {
    nondet o = Set("sample", "stage", "measure", "publish", "invalidate", "replace", "refresh", "resize", "lassoStart", "lassoMove", "lassoRelease", "lassoRetry", "lassoTick", "hopStart", "key", "escape").oneOf()
    nondet isOld = Set(false, true).oneOf()
    nondet k = Set(97, 115, 49).oneOf()
    dispatchK(o, isOld and o == "publish", if (o == "key") k else 0)
  }

  val safe = all {
    not(measured) or settled,
    not(staged and measured),
    installed implies (staged or measured),
    stampSerial != 0 implies measured,
    stampSerial != 0 implies (stampSerial == serial and not(open)),
    prevSerial <= serial,
    stroke != "pending" or ticks < 2,
    selLen != 0 implies stroke == "idle",
    hopActive implies measured,
  }

  run publishTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("measure", false)).expect(safe and effect == "changed" and not(open))
    .then(dispatch("sample", false)).then(dispatch("measure", false))
    .expect(safe and effect == "stable" and measured)
    .then(dispatch("publish", false))
    .expect(safe and effect == "published" and stampSerial == serial and serial == 2)

  run staleAfterPublishTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("measure", false)).then(dispatch("sample", false)).then(dispatch("measure", false))
    .then(dispatch("publish", false)).then(dispatch("publish", true))
    .expect(safe and effect == "obsolete" and stampSerial == 2)

  run needsLayoutTest = init.then(dispatch("sample", false)).then(dispatch("publish", false))
    .expect(safe and err == 2 and effect == "needsLayout" and not(open))

  run replaceTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("replace", false)).then(dispatch("publish", false))
    .expect(safe and effect == "obsolete" and gen == 1 and stampSerial == 0)
    .then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("measure", false)).then(dispatch("sample", false))
    .then(dispatch("measure", false)).then(dispatch("publish", false))
    .expect(safe and effect == "published" and gen == 1)

  run invalidateTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("invalidate", false)).then(dispatch("measure", false))
    .expect(safe and err == 1 and effect == "obsolete")

  run resizeTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("resize", false)).expect(safe and metrics == 1 and effect == "resized" and not(staged))
    .then(dispatch("measure", false)).expect(safe and err == 1 and effect == "obsolete")

  run refreshTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("measure", false)).then(dispatch("sample", false)).then(dispatch("measure", false))
    .then(dispatch("publish", false)).then(dispatch("refresh", false))
    .expect(safe and gen == 1 and stampSerial == 0 and effect == "refreshed" and not(settled))
    .then(dispatch("sample", false)).then(dispatch("stage", false)).then(dispatch("measure", false))
    .expect(safe and effect == "changed")

  run shortLassoTest = init.then(dispatch("lassoStart", false)).then(dispatch("lassoRelease", false))
    .expect(safe and effect == "cancelled" and stroke == "idle" and ticks == 0)

  run lassoPendingTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("lassoStart", false)).then(dispatch("lassoMove", false)).then(dispatch("lassoRelease", false))
    .expect(safe and stroke == "pending" and token == 1 and ticks == 0)
    .then(dispatch("lassoTick", false)).expect(safe and stroke == "pending" and ticks == 1)
    .then(dispatch("lassoTick", false)).expect(safe and stroke == "idle" and effect == "cancelled" and ticks == 0)

  run lassoEmitTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("measure", false)).then(dispatch("sample", false)).then(dispatch("measure", false))
    .then(dispatch("publish", false))
    .then(dispatch("lassoStart", false)).then(dispatch("lassoMove", false)).then(dispatch("lassoRelease", false))
    .expect(safe and effect == "emitted" and selLen == 13 and stroke == "idle")

  run lassoRetryTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("lassoStart", false)).then(dispatch("lassoMove", false)).then(dispatch("lassoRelease", false))
    .expect(safe and stroke == "pending")
    .then(dispatch("measure", false)).then(dispatch("sample", false)).then(dispatch("measure", false))
    .then(dispatch("publish", false)).then(dispatch("lassoRetry", false))
    .expect(safe and effect == "emitted" and selLen == 13 and stroke == "idle")

  run hopTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("measure", false)).then(dispatch("sample", false)).then(dispatch("measure", false))
    .then(dispatch("publish", false))
    .then(dispatchK("hopStart", false, 0)).expect(safe and hopActive and hopCount == 2 and effect == "hopping")
    .then(dispatchK("key", false, 115)).expect(safe and not(hopActive) and selHead == 8 and effect == "jumped")
    .then(dispatchK("key", false, 97)).expect(safe and effect == "denied" and err == 4 and selHead == 8)
    .then(dispatchK("key", false, 49)).expect(safe and effect == "consumed" and err == 0)

  run hopMissEscapeTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("measure", false)).then(dispatch("sample", false)).then(dispatch("measure", false))
    .then(dispatch("publish", false))
    .then(dispatchK("hopStart", false, 0)).then(dispatchK("key", false, 49))
    .expect(safe and not(hopActive) and effect == "hopMiss" and selHead == 0)
    .then(dispatchK("hopStart", false, 0)).then(dispatch("escape", false))
    .expect(safe and not(hopActive) and effect == "escaped" and selHead == 0)

  run hopNeedsLayoutTest = init.then(dispatchK("hopStart", false, 0))
    .expect(safe and err == 2 and effect == "needsLayout" and not(hopActive))

  run retryStageTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("publish", false)).expect(safe and staged and not(open) and err == 2)
    .then(dispatch("sample", false)).expect(staged and not(installed))
    .then(dispatch("stage", false)).expect(installed and err == 0)
    .then(dispatch("stage", false)).expect(safe and err == 3)

  run staleRefreshTest = init.then(dispatch("refresh", false)).then(dispatch("sample", false))
    .then(dispatch("stage", false)).then(dispatch("staleRefresh", false))
    .expect(safe and err == 1 and open and installed and staged and version == 1)
    .then(dispatch("replace", false)).expect(not(open) and version == 0 and gen == 2)

  run resizeABATest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("resize", false)).then(dispatch("resize", false))
    .then(dispatch("publish", false)).expect(safe and metrics == 2 and err == 1 and stampSerial == 0)
}
