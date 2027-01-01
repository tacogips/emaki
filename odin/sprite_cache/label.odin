package emaki_sprite_cache

import controls "../controls"

// lifetime: e is owned by the cache and must be protected for the call.
label_text :: proc "contextless" (e: ^Entry) -> controls.Text {
	return {e.advance, e.ascent, e.descent, e.cap, e.ink}
}
