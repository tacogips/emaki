#+build darwin
package avfoundation

@(private)
Decoder_Fault :: enum { Settings, State, Shared, Cell, Read, Backing, Retain, Pixels, Lock, Base, Convert, Unlock }

when ODIN_TEST {
	@(private)
	decoder_faults: [Decoder_Fault]int
}

@(private)
fail_decoder :: #force_inline proc(point: Decoder_Fault) -> bool {
	when ODIN_TEST {
		if decoder_faults[point] > 0 {
			decoder_faults[point] -= 1
			return decoder_faults[point] == 0
		}
	}
	return false
}
