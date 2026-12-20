// Sizes 1 and 2 identify overview and normal. Camera 3 is a user view.
module fit {
  var op: str
  var viewport: int
  var camera: int
  var manual: bool
  var dragging: bool
  action init = all { op' = "init", viewport' = 1, camera' = 1, manual' = false, dragging' = false }
  action layout(n: int, held: bool): bool = all { op' = "layout",
    viewport' = n, dragging' = held, manual' = manual,
    camera' = if (manual or held) camera else n
  }
  action navigate = all { op' = "navigate", viewport' = viewport, dragging' = dragging, manual' = true, camera' = 3 }
  action fitNow = all { op' = "fitNow", viewport' = viewport, dragging' = false, manual' = false, camera' = viewport }
  action step = any { layout(1,true), layout(2,true), layout(1,false), layout(2,false), navigate, fitNow }
  val safe = (manual implies camera == 3) and ((not(manual) and not(dragging)) implies camera == viewport)
  run overviewTest = init.then(layout(2,true)).expect(camera == 1)
    .then(layout(2,false)).expect(camera == 2)
    .then(navigate).then(layout(1,false)).expect(camera == 3)
    .then(fitNow).then(layout(2,false)).expect(camera == 2)
}
