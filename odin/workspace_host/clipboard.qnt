// Model a workspace with an explicit board and two editors sharing it.
// A rejected operation never retries on the system pasteboard.
module clipboard {
  var actionName: str
  var codePane: bool
  var command: int
  var availableBoard: bool
  var success: bool
  var code: int
  var rich: int
  var board: int
  var writes: int
  var deletions: int
  var blockedChange: bool

  action init = all {
    actionName' = "init", codePane' = true, command' = 0, availableBoard' = true, success' = true,
    code' = 1, rich' = 2, board' = 0,
    writes' = 0, deletions' = 0, blockedChange' = false
  }
  action edit(isCode: bool, op: int, supported: bool, accepted: bool): bool = {
    val value = if (isCode) code else rich
    val publish = op != 2 and value != 0 and supported and accepted
    val remove = op == 1 and publish
    val paste = op == 2 and supported and accepted and board != 0
    val edited = if (remove) 0 else if (paste) board else value
    all {
      actionName' = "edit", codePane' = isCode, command' = op, availableBoard' = supported, success' = accepted,
      code' = if (isCode) edited else code,
      rich' = if (isCode) rich else edited,
      board' = if (publish) value else board,
      writes' = writes + (if (publish) 1 else 0),
      deletions' = deletions + (if (remove) 1 else 0),
      blockedChange' = ((not(supported) or not(accepted)) and (edited != value or publish))
    }
  }
  action step = {
    nondet pane = Bool.oneOf()
    nondet op = 0.to(2).oneOf()
    nondet available = Bool.oneOf()
    nondet ok = Bool.oneOf()
    edit(pane,op,available,ok)
  }
  val safe = not(blockedChange) and deletions <= writes and
    (board == 0 iff writes == 0) and (code != 0 or rich != 0 or board != 0)
  run blockedCutTest = init.then(edit(true,1,true,false)).then(edit(false,1,false,true))
    .expect(code == 1 and rich == 2 and writes == 0 and board == 0)
  run crossPaneTest = init.then(edit(true,1,true,true)).then(edit(false,2,true,true))
    .expect(code == 0 and rich == 1 and board == 1 and writes == 1 and deletions == 1)
}
