# Design revision

Read .riela/workflows/audio-tail/README.md before acting. Revise the existing design after a failed proof or a rejected review. Inspect .raven/audio-tail-prove.log and design-review.md under odin/media_playback/audio_tail, address each actual finding and preserve the fixes from earlier rounds.

Edit only design.md and proofs/Tail.lean under odin/media_playback/audio_tail. Author either file if it does not exist yet. Keep concrete rational bounds and last-slot arithmetic proofs, mapped to production, independent track evidence and the failure controls. Do not edit implementation, tests or verification code. Do not implement yet. This is an editing step. Never approve the design; the proof command and the separate design-review step decide.
