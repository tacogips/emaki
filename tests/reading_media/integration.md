# Embedded images in the integrated reader

The migration branch already supplies the optional image provider. This
integration imports the external consumer, proof checks and negative controls
from the reviewed provider branch without changing the production session.
It supersedes the earlier workaround that treated a presentation as evidence
of focus. The session waits for real activation and still interrupts on
subsequent focus loss.

The consumer runs as a supervised child. The same AppKit helper used in the
reading-session tests yields activation once. It cannot acknowledge a frame
or supply the child's exit status. Resize runs without a window. A timeout,
an interruption or a missing completion marker still fails verification.

Run `mise exec -- python -B .riela/workflows/reading-media/verify.py` and
require the JSON field `passed` to be true. The workflow prepares Raven
before reading its home directory. It checks a fresh manifest, a clean
staged build, a mutated build with the provider removed and the restored
build. Only the specific missing-provider failure counts as detection.
The regression step covers rich images, editor checks and package boundaries.
This test exercises embedded images. Video playback has its own checks.
