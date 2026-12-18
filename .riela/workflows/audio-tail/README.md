# Actual audio beyond the last video frame

Read AGENTS.md, odin/media_playback/{design.md,formats.md,check.py}, fixture_gen, native_smoke, avfoundation/provider.odin, and the workflow native.py. Inspect the historical test at 6937479 crates/emaki-gpui/src/kit/media/ffmpeg_extra_tests.rs. This job verifies the existing macOS video implementation. Audio output and new playback engines are outside this test. Keep all existing tests including the intentionally overestimated duration recovery case. No new non-system dependencies, FFmpeg commands, hosted media or checked-in movies. Use Odin and macOS native APIs. Do not alter the provider or timing policy to accommodate a fixture. If a production defect is found, reproduce and report it.

Only edit odin/media_playback/{audio_tail,fixture_gen,native_smoke}, formats.md, and the required named passes in check.py. All files referenced by step prompts under audio_tail are relative to odin/media_playback. Keep all proof artifacts and fixtures under Raven home and resolve scratch per AGENTS.md. Do not edit workflow files, commit, or use machine-specific paths. Approved design.md and proofs/Tail.lean in audio_tail are immutable after design review.

Build a local QuickTime audio-tail.mov in the caller's fixture directory. Use the existing A visual pattern, 10 real H.264 samples at 10 Hz, exactly 1 second of video, and a real audio track lasting 2.2 seconds (prefer linear PCM). Check actual track durations and payloads independently including decoding the audio, not just file extensions, empty edits or declared duration. Check all writer errors, ABI, CF ownership, bounded backpressure and failure cleanup. Do not change timing of video-only tests. The external verifier inspects movie and media durations, sample counts and track types from the actual file.

Exercise the unmodified AVFoundation source via the real session and rich.Video. Confirm the selected video duration is 1000 ms. Seeking to 2200 ms must return Ended on slot 9, at 900 ms with correct frame pixels, and a repeated seek must use the cached endpoint. Verify no audio-derived frame/late slot or spurious recovery. Inspect teardown and release of all resources. Add exactly these four labels via check() and require them in check.py
- audio tail: track durations
- audio tail: video probe
- audio tail: final pixels
- audio tail: cached seek

Write audio_tail/controls.py taking one fresh output directory. Require passing baseline, an isolated mutation that substitutes asset duration for selected video duration with the precise expected failed probe assertion, then restored pass. A compilation error, unrelated crash, or timeout cannot count. Include independent rejection of video-only, truncated and invalid timing inputs against native.py. Print AUDIO_TAIL_CONTROLS_OK on its own line only on full success. Test debug and optimized, require provider suite and preexisting lifecycle replay. Summarize the checked behavior and limitations accurately.
