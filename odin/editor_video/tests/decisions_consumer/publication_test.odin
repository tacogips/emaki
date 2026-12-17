#+test
package decisions_consumer

import "core:testing"
import decisions "../../decisions"

@(test)
external_publication_gates :: proc(t: ^testing.T) {
	// Exhaust the independent gates, including every single-gate failure.
	for bits in 0 ..< 16 {
		actual := decisions.publishable(bits & 1 != 0, bits & 2 != 0, bits & 4 != 0, bits & 8 != 0)
		testing.expect_value(t, actual, bits == 15)
	}
}
