package main

import "core:math"
import "core:os"
import h "../../odin/heightmap"

// Isolate fatal precondition checks from the unit test process.
main :: proc() {
    a, b: h.Heightmap
    defer h.destroy(&a)
    defer h.destroy(&b)
    switch os.args[1] {
    case "zero": h.init(&a, 0)
    case "nan": h.init(&a, math.QNAN_F32)
    case "reinit":
        h.init(&a, 10)
        h.init(&a, 20)
    case "self":
        h.init(&a, 10)
        h.clone(&a, &a)
    case "occupied":
        h.init(&a, 10)
        h.init(&b, 20)
        h.clone(&a, &b)
    }
}
