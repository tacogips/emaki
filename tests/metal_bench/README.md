# Editor sprite benchmark

Run `mise run bench:sprites` on macOS with the Gekko submodule history
available. For an unpublished candidate, use
`sh tests/metal_bench/compare.sh ../gekko`. The benchmark stages the editor test and links
its dependencies inside a disposable directory under Raven's active build
directory. The selected checkout supplies Gekko's GPU test fixture for target
allocation, command submission, exact BGRA readback and GPU timestamps. It loads the baseline text package
from Gekko 1aec62e alongside the candidate and shares the candidate's Metal
quad renderer, editor scene, queue and sprite textures across both paths.

The first pair compares every BGRA byte at 1× and 2×. For each scale there
are 20 additional warmup pairs and 181 measured pairs with alternating
order. The editor frames contain 30 to 65 distinct lines with Japanese text and emoji,
plus their line numbers. This exercises 60, 64, 66, 126, 128 and 130 sprites around the 64 and 127 record boundaries. Two additional frames use 260
overlapping draws with repeated textures, scissor changes and three culled
records spanning two batch boundaries. The CPU sample covers composite encoding. GPU
timestamps cover one command buffer. Shaping, upload, readback and waiting
are outside the measurements. The shell check requires both timing rows
for each scale and sprite count, including when Odin reports success. With the same revision on both sides the
result estimates run-to-run noise.

## Apple M4 acceptance run

Three repetitions against 1aec62e compared every BGRA byte successfully.
Each cell shows the smallest and largest percentage change across the
three runs. Negative values mean less time. Other processes were active
during the runs, so p95 and the size of the improvement varied. The last
two rows use overlapping textures. All earlier rows use distinct lines.

| Scale | Draws | CPU p50 | CPU p95 | GPU p50 | GPU p95 |
|---|---|---|---|---|---|
| 1× | 60 | -23.6% to +34.1% | -38.6% to +7.4% | -51.3% to -0.1% | -6.4% to -2.9% |
| 2× | 60 | -22.9% to -1.0% | -19.7% to +29.5% | -3.0% to -0.7% | -10.1% to +2.6% |
| 1× | 64 | -24.3% to -7.1% | -40.5% to +4.5% | -2.5% to -2.5% | -3.4% to -2.2% |
| 2× | 64 | -24.5% to -23.0% | -22.1% to +13.2% | -3.0% to +1.6% | -2.6% to +3.6% |
| 1× | 66 | -25.7% to -23.5% | -18.0% to +7.3% | -2.6% to -0.8% | -7.3% to -2.0% |
| 2× | 66 | -24.7% to -22.5% | -30.8% to +12.0% | -3.4% to +4.9% | +1.1% to +18.8% |
| 1× | 126 | -27.5% to -19.1% | -22.3% to +0.4% | -8.4% to +3.3% | -48.7% to +1.0% |
| 2× | 126 | -30.4% to -9.8% | -23.3% to +17.3% | -3.4% to +8.3% | -4.6% to +82.4% |
| 1× | 128 | -27.5% to -6.5% | -26.8% to +5.8% | -2.7% to +2.5% | -20.7% to +20.8% |
| 2× | 128 | -27.9% to -1.7% | -25.9% to +9.5% | -3.8% to +0.0% | -17.5% to +2.3% |
| 1× | 130 | -26.9% to -25.1% | -21.5% to +1.1% | -0.9% to +8.2% | -2.7% to +0.6% |
| 2× | 130 | -27.4% to -4.3% | -27.6% to +1.5% | -4.2% to -1.2% | -17.2% to +7.8% |
| 1× | 260 | -64.1% to -63.5% | -59.7% to -44.6% | -47.5% to +54.4% | +1.6% to +15.4% |
| 2× | 260 | -64.9% to -63.1% | -51.0% to -36.0% | -21.3% to -7.5% | -10.1% to +3.1% |
