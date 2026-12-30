#+build ignore
// verify:editable-lasso copies this file, without the line above, beside the generated binding
// of proofs/Verified.lean. Only that private program links Lean; production stays Lean-free.
//
// The export is compared with the handwritten guard on all ten inputs and with what
// block_text really answers for an existing block under the same availability and liveness.
package main

import "core:fmt"
import "core:os"
import lasso "emaki:lasso"
import host "emaki:editable_lasso"

VALUES := [4]u64{0, 1, 2, max(u64)}
FLAGS := [2]u64{0, max(u64)}

main :: proc() {
	if raven_initialize() != 1 {
		fmt.eprintln("cannot initialize the Lean runtime")
		os.exit(2)
	}
	// lifetime: main owns the block array; the attachment only borrows it.
	blocks := [1]lasso.Block{{id = 7, text = "text"}}
	compared, accepted := 0, 0
	for bits in 0 ..< 16 {
		fp, tp, fl, tl := FLAGS[bits & 1], FLAGS[bits >> 1 & 1], FLAGS[bits >> 2 & 1], FLAGS[bits >> 3 & 1]
		for n in 0 ..< 4096 {
			f_life, f_epoch, f_surf := VALUES[n & 3], VALUES[n >> 2 & 3], VALUES[n >> 4 & 3]
			t_life, t_epoch, t_surf := VALUES[n >> 6 & 3], VALUES[n >> 8 & 3], VALUES[n >> 10 & 3]
			proved := raven_editable_guard(fp, tp, fl, tl, f_life, f_epoch, f_surf, t_life, t_epoch, t_surf)
			written := host.guard(fp, tp, fl, tl, f_life, f_epoch, f_surf, t_life, t_epoch, t_surf)
			if proved != written {
				fail("guard", bits, n, proved, written)
			}
			// The attachment is the frame side and the issued stamp the text side. An absent
			// side is an unpublished owner, a dead one has changed inputs, and lifetime zero
			// is a detached owner, so for the export it is dead too.
			a := host.Attachment {
				lifetime  = f_life,
				epoch     = f_epoch,
				surface   = f_surf,
				published = fp != 0 && tp != 0,
				inputs    = {source = 1},
				blocks    = blocks[:],
			}
			now := a.inputs
			if fl == 0 || tl == 0 {now.source = 2}
			text, ok := host.block_text(&a, now, {t_life, t_epoch, t_surf}, 7)
			want := raven_editable_guard(fp, tp, fl if f_life != 0 else 0, tl, f_life, f_epoch, f_surf, t_life, t_epoch, t_surf)
			if ok != (want == 1) || text != ("text" if ok else "") {
				fail("block_text", bits, n, want, u64(ok))
			}
			compared += 1
			accepted += int(ok)
		}
	}
	// Both answers must occur, or the comparison would prove nothing.
	if compared != 65536 || accepted == 0 || accepted == compared {
		fmt.eprintln("incomplete comparison", compared, accepted)
		os.exit(1)
	}
	fmt.println("Lean guard agrees on", compared, "inputs;", accepted, "block reads accepted")
}

fail :: proc(what: string, bits, n: int, proved, got: u64) {
	fmt.eprintln("mismatch", what, "flags", bits, "identities", n, "Lean", proved, "Odin", got)
	os.exit(1)
}
