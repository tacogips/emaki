# Card route differential test

Run `mise run parity:router` from an Emaki checkout with baseline
`6937479572a8e8fa83aecd514469fa73a44d409d` in its Git history. This
optional migration test uses Rust 1.100.1 via mise and the local Cargo
cache for serde 1.0.230 and serde_json 1.0.157. It builds the archived Rust
diagram core offline in a scratch directory. Rust is a reference here and
is not linked into either application.

The Odin program creates 64 pairs of fractional card rectangles, including
overlap and coincident geometry. For every ordered pair of the four named
ports it prints inputs and route observations. The Rust program resolves
the same attached ports through the original shape catalogue. It requires
identical point counts and checks each point, both arrow directions,
label position and bounding box with absolute tolerance 1e-9. The scope
is orthogonal routing with the automatic axis and no obstacles, as used
by Bukko.
