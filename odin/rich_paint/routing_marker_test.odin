#+build darwin
#+test
package rich_paint

import "core:testing"
import gpu "../../vendor/gekko/gpu"

other_routing_draw :: proc(user: rawptr, enc: ^gpu.Encoder, request: ^Media_Draw) -> bool {
	return false
}

@(test)
routing_marker_requires_exact_identity :: proc(t: ^testing.T) {
	provider := routing_provider()
	testing.expect(t, is_routing_provider(provider))
	testing.expect(t, !is_routing_provider({}))
	testing.expect(t, !is_routing_provider({nil, other_routing_draw}))
	ctx := 1
	provider.user = &ctx
	testing.expect(t, !is_routing_provider(provider))
}

@(test)
routing_marker_refuses_ordinary_callback :: proc(t: ^testing.T) {
	provider := routing_provider()
	testing.expect(t, provider.user == nil)
	testing.expect(t, provider.draw != nil)
	if provider.draw != nil {
		request := Media_Draw{request = Media_Request{id = 42}}
		testing.expect(t, !provider.draw(provider.user, nil, &request))
		testing.expect_value(t, request.id, u64(42))
	}
}
