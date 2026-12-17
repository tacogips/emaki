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
  var open: bool
  var installed: bool
  var staged: bool
  var measured: bool
  var settled: bool
  var stampSerial: int
  var err: int
  var again: bool
  var effect: str

  action init = all {
    op' = "init", old' = false, serial' = 0, prevSerial' = 0, gen' = 0,
    open' = false, installed' = false, staged' = false, measured' = false, settled' = false,
    stampSerial' = 0, err' = 0, again' = false, effect' = "none",
  }

  action dispatch(o: str, isOld: bool): bool = {
    val isSample = o == "sample"
    val isStage = o == "stage"
    val isMeasure = o == "measure"
    val isPublish = o == "publish"
    val isInvalidate = o == "invalidate"
    val isReplace = o == "replace"
    val stageOk = isStage and open and not(installed)
    val stageDup = isStage and open and installed
    val measureOk = isMeasure and open and staged
    val measureChanged = measureOk and not(settled)
    val measureStable = measureOk and settled
    val publishOk = isPublish and not(isOld) and open and measured
    val publishNeeds = isPublish and not(isOld) and open and not(measured)
    val errNext =
      if (isSample or isInvalidate or isReplace) 0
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
      else 0
    val effectNext =
      if (isSample) "sampled"
      else if (isStage and stageOk) "staged"
      else if (isInvalidate) "invalidated"
      else if (isReplace) "replaced"
      else if (measureChanged) "changed"
      else if (measureStable) "stable"
      else if (publishOk) "published"
      else if (errNext == 1) "obsolete"
      else if (errNext == 2) "needsLayout"
      else if (errNext == 3) "invalid"
      else "none"
    all {
      op' = o, old' = isOld,
      serial' = if (isSample) serial + 1 else serial,
      prevSerial' = if (isSample) serial else prevSerial,
      gen' = if (isReplace) gen + 1 else gen,
      open' = if (isSample) true
              else if (isInvalidate or isReplace) false
              else if (isMeasure and measureChanged) false
              else if (isPublish and not(isOld) and open) false
              else open,
      // A fresh ticket can install once even when it inherits reusable rows.
      installed' = if (isSample or isInvalidate or isReplace) false else installed or stageOk,
      staged' = if (isReplace or isInvalidate) false
                else if (isStage and stageOk) true
                else if (measureStable) false
                else staged,
      measured' = if (isReplace or isInvalidate) false
                  else if (isStage and stageOk) false
                  else if (measureStable) true
                  else measured,
      settled' = if (isReplace) false
                 else if (measureChanged) true
                 else settled,
      stampSerial' = if (isSample or isInvalidate or isReplace) 0
                     else if (publishOk) serial
                     else stampSerial,
      err' = errNext,
      again' = measureChanged,
      effect' = effectNext,
    }
  }

  action step = {
    nondet o = Set("sample", "stage", "measure", "publish", "invalidate", "replace").oneOf()
    nondet isOld = Set(false, true).oneOf()
    dispatch(o, isOld and o == "publish")
  }

  val safe = all {
    not(measured) or settled,
    not(staged and measured),
    installed implies (staged or measured),
    stampSerial != 0 implies measured,
    stampSerial != 0 implies (stampSerial == serial and not(open)),
    prevSerial <= serial,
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

  run retryStageTest = init.then(dispatch("sample", false)).then(dispatch("stage", false))
    .then(dispatch("publish", false)).expect(safe and staged and not(open) and err == 2)
    .then(dispatch("sample", false)).expect(staged and not(installed))
    .then(dispatch("stage", false)).expect(installed and err == 0)
    .then(dispatch("stage", false)).expect(safe and err == 3)
}
