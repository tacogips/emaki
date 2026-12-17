Read .riela/workflows/editor-video/README.md in full first. Implement the reviewed design, including proofs, model and replay adapter. Fix underlying failures and review findings on retries. Write odin/editor_video/implementation.md.

The coordinator runs native validation separately on an unlocked desktop.
An unavailable GPU in a worker is still a failed check. Record it once,
then continue the next independent implementation task in this same visit.
Do not repeat a failed parent suite on unchanged code or spend the visit
only updating reports. Every visit must deliver a real production change
or a missing proof or model obligation. Start with the host that binds
visible IDs to the real panel and retires replaced sources. Then integrate
playback and input, frame ownership and native handoff. Use the existing
decisions and regression fixtures. Inspect git diff and the untracked
files first so partial implementations survive subsequent visits. Leave
the integrated gate closed while any required evidence is missing.
