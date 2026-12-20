module retained {
  var held: bool
  var op: str
  var copied: bool
  var attempts: int
  action init = all {held'=false, op'="init", copied'=false, attempts'=0}
  action acquire = all {held'=true, op'="acquire", copied'=false, attempts'=attempts}
  action clear = all {held'=false, op'="clear", copied'=false, attempts'=attempts}
  action request(accept: bool): bool = all {
    held'=held, op'=if (accept) "copy" else "reject",
    copied'=(held and accept), attempts'=attempts+(if (held) 1 else 0)
  }
  action step = any {acquire,clear,request(true),request(false)}
  val safe = (not(copied) or (held and op=="copy" and attempts > 0)) and (op!="clear" or not(held))
  run retryTest = init.then(acquire).then(request(false)).expect(held and not(copied))
    .then(request(true)).expect(copied and attempts==2).then(clear).then(request(true))
    .expect(not(copied) and attempts==2)
}
