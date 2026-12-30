#+build darwin
package ffmpeg_source

// Common probes a bounded set of local video containers and seeks with preroll.
Input :: enum u8 {Matroska, Common}

@(private)
COMMON_VIDEO_LIMIT :: i64(8) << 30
@(private)
COMMON_MEMORY_LIMIT :: u64(1) << 30

@(private)
input_args :: proc(args: ^Args, input: Input) {
	args_push(args, "-protocol_whitelist", "file")
	if input == .Matroska {
		args_push(args, "-f", "matroska")
		return
	}
	args_push(args,
		"-format_whitelist", "matroska,avi,mov,mpegts,mpeg,flv,ogg,asf",
		"-max_alloc", "268435456",
		"-threads", "2",
		"-max_pixels", "16777216",
	)
}

// Caller has validated the rate. seconds * rate never exceeds slot.
@(private)
seek_plan :: proc(slot: u64, rate: u32) -> (seconds, skip: u64) {
	whole := slot / u64(rate)
	if whole < 20 {
		return 0, slot
	}
	offset := whole - 10
	return offset, slot - offset * u64(rate)
}
