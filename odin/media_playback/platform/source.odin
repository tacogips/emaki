// The composition root selects the decoder. Sessions accept an injected
// media_playback.Source and never depend on this package.
package platform

import mp ".."

Mode :: enum u8 {
	Software,      // require RGBA bytes
	Prefer_Native, // allow direct import, with a software fallback
}

// Choose once per session. No OS checks or decoder dispatch in the frame loop.
// Native images must be paired with a compatible Gekko importer on this OS.
source :: proc(mode: Mode = .Prefer_Native) -> mp.Source {
	return platform_source(mode)
}
