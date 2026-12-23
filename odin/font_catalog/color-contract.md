# Public color projection

Keep `font_catalog.to_hsla` pure and allocation-free with no new imports.
Painting keeps the original straight RGBA, including RGB at zero alpha.
Accept exactly four finite f32 channels in [0, 1]. Otherwise return
`.Invalid_Color` and a zero HSLA. On success return `.Ok`, finite hue in
[0, 1), saturation and lightness in [0, 1], and the original alpha bits
including negative zero.

## Numerical review

Widen RGB to f64. Let M and m be the largest and smallest channels,
d = M − m and L = (M + m) / 2. For d = 0 return H = S = 0.
Otherwise use S = d / D even if narrowing L rounds it to black or white.

| Condition | D | Exact D − d |
| --- | --- | --- |
| M + m ≤ 1 | M + m | 2m |
| M + m > 1 | (1 − M) + (1 − m) | 2(1 − M) |

Both branches give D ≥ d > 0 and agree at the midpoint. The same
identities hold in integer units with one replaced by the full scale.
This bounds mathematical saturation and forces S = 1 when m = 0 or
M = 1 for chromatic inputs. It does not prove floating-point rounding.
Near black, summing channels keeps tiny values that the old
`1 − |2L − 1|` can erase. Near white, sum each channel's distance
from one before rounding L.
Even the smallest positive f32 difference is normal in f64.

For the first maximum in R, G, B order use (G − B)/d, 2 + (B − R)/d
or 4 + (R − G)/d respectively. Divide by six and wrap negative turns
by adding one. Narrow to f32 and map a rounded one to zero. Checking
only the wider hue misses this wrap. Narrow S and L only at output.

## Acceptance plan

Retain existing coverage. Exercise the public API from `tests/font_catalog`
in checked and speed builds. Check status, strict ranges and alpha bits
before comparing values. Include transparent RGB, both signed zeros,
fractional and opaque alpha. Require refusal and zero output for NaN,
both infinities and adjacent out-of-range values in each channel.

Use independent literal expectations. Let t = 2⁻¹⁴⁹ and u = 2⁻²⁴.
Require exact f32 S and L below and exact zero for wrapped red.
Compare other hues within 10⁻⁶ turns.

| RGB | H | S | L |
| --- | --- | --- | --- |
| (t, 0, 0) | 0 | 1 | 0 |
| (t, t, 0) | 1/6 | 1 | 0 |
| (1, 0, t) or (1, 0, 2⁻²⁵) | 0 | 1 | 1/2 |
| (1 − u, 1, 1) | 1/2 | 1 | 1 |
| (1/2, 1/2 + u, 1/2) | 1/3 | f32(u / (1 − u)) | 1/2 |

For descending values (a, b, c) use (3t, 2t, t) and
(1 − u, 1 − 2u, 1 − 3u). Both have chroma two units and denominator
four units. Require S = 1/2 and L = b exactly. In RGB order abc, bac,
cab, cba, bca, acb expect 1, 3, 5, 7, 9, 11 twelfths of a turn.
These cases distinguish partial saturation from endpoint clamping.

## Historical comparison

At `6937479572a8e8fa83aecd514469fa73a44d409d`, `color.rs` copies RGBA
and delegates to GPUI. The coordinator ran the unmodified conversion
from locked gpui-pre 0.3.14, archive SHA-256
`ab22c23c1304a0b3f34f64568f59a4ce2abbfab3727273a90c66b37924d31089`.

Compare all 517 inputs for success, strict output ranges and exact input
alpha bits. The first 512 form the RGB product of {0, 1, 51, 127, 128,
204, 254, 255}/255 with alpha cycling through 0, 1/2, 1. Require absolute
error ≤ 10⁻⁶ for L and in-range reference S. For hue use the same limit
on min(|ΔH|, 1 − |ΔH|). Require exactly S = 1 for all 72 mathematical
maxima where GPUI overshoots by one f32 ulp (66) or 0.0000152587890625
(six). Never normalize candidate output in the comparison.

The final five inputs are the first four table rows including both red
wraps. The comparison reports their HSL without scoring agreement.
Public tests must enforce the table because GPUI can lose saturation
at rounded endpoints or return hue one. Invalid input refusal is also
Odin-specific. This plan claims neither bit identity nor exhaustive
coverage. Record observed errors and remaining gaps after verification.
