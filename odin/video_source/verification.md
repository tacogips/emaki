# Playback bridge verification, 16 December 2026

The video-source verification command passed on Apple M4 with the playback
and bridge sources in 730a53c, before enabling the separate region workflow.
Run `python3 -B .riela/workflows/video-source/verify.py` from the checkout
root with the pinned tools. Check that the returned JSON has `passed` set to
true and inspect the fresh evidence directory named in
`.raven/video-source-workflow.log`. The command also runs the existing
media-playback regression after feature verification.

| Check | Observed result |
| --- | --- |
| Lean 4.36.0 | 26 named theorems audited, 11,328 keyed outputs in each Odin build |
| Quint Rust backend | 205 traces, 8,296 states, 31 directed observations. Both replays completed without leaks or bad frees |
| Package tests | 32 per build across bridge, decisions and AVFoundation |
| Metal validation | 12 AVC cases and 96 readbacks per build. Both threaded runs reached slot 7 with eight frames shown |
| Existing playback suite | 52 steps, zero failures, 41 theorems, 2,020 vectors, 17 directed and 100 random traces |

## Cost of the direct path

Five alternating pairs of 60 measured 1280×720 frames per mode excluded
ten warmups per arm. Ratios of software to native total time were 5.987,
5.461, 3.118, 3.012 and 7.943. The machine was under concurrent build load.
These measurements describe the manual executor on this host and do not
predict a playback frame rate.

| Bytes observed | Software | Prefer native |
| --- | ---: | ---: |
| Peak logical RGBA | 7,372,800 | 0 |
| Peak scratch | 3,686,400 | 0 |
| Peak logical upload | 3,686,400 | 0 |
| Peak retained CoreVideo storage | 0 | 7,372,928 |
| Device allocation sampled during a run | 5,210,112 | 23,724,032–38,535,168 |
| Device allocation after drain | 1,212,416 | 1,212,416 |

The direct path avoided staging and upload but had higher sampled device
allocation. Each round returned to its starting device allocation. Device
samples are point observations, not a high-water mark. The logical and
device columns measure different resources and cannot be added together.
