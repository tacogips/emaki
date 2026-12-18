package consumer

import status ".."
import "../../vim"

main :: proc() {
 value := status.line(vim.Snapshot{label = "NORMAL"})
 buffer: [32]u8
 n, ok := status.write_left(value, buffer[:])
 assert(ok && string(buffer[:n]) == "-- NORMAL --")
}
