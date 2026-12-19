// One stream of logical cursor events, two independent app conventions.
// Units: hundredths for positions, percent for zoom. Chosen coordinates
// make each quotient integral for every reachable zoom in both policies.
module camera {
  var op: str
  var request: int
  var sx: int
  var sy: int
  var bz: int
  var nx: int
  var ny: int
  var nz: int
  var bx: int
  var by: int
  action init = all {
    op' = "init", request' = 200, sx' = 0, sy' = 0,
    bz' = 200, nz' = 200, bx' = -1300, by' = 2900, nx' = 1300, ny' = -2900
  }
  pure def project(s: int, z: int): int = (s * 10000) / z
  action zoom(r: int, x: int, y: int): bool = {
    val b = if (r < 25) 25 else if (r > 300) 300 else r
    val n = if (r < 10) 10 else if (r > 800) 800 else r
    all {
      op' = "zoom", request' = r, sx' = x, sy' = y,
      bz' = b, nz' = n,
      bx' = bx + project(x,bz) - project(x,b),
      by' = by + project(y,bz) - project(y,b),
      nx' = project(x,n) - (project(x,nz) - nx),
      ny' = project(y,n) - (project(y,nz) - ny)
    }
  }
  action step = {
    nondet r = Set(1,10,25,50,100,125,200,250,300,800,1200).oneOf()
    nondet x = Set(-66,0,6,72,150).oneOf()
    nondet y = Set(-12,0,42,126).oneOf()
    zoom(r,x,y)
  }
  val safe = 25 <= bz and bz <= 300 and 10 <= nz and nz <= 800
  run limitsTest = init.then(zoom(1200,72,126)).then(zoom(1,72,126))
    .then(zoom(200,72,126)).expect(bx == -1300 and by == 2900 and nx == 1300 and ny == -2900)
}
