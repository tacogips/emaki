#+build darwin
package platform

import mp ".."
import av "../avfoundation"

@(private)
platform_source :: proc(mode: Mode) -> mp.Source {
	switch mode {
	case .Software:      return av.source_with_mode(.Software)
	case .Prefer_Native: return av.source_with_mode(.Prefer_Native)
	}
	return {}
}
