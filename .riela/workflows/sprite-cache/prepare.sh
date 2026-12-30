set -eu
raven_output=$(bin/raven home --create)
test -x bin/raven
mkdir -p "$raven_output/sprite-cache-reference"
git -C ../emaki archive --output="$raven_output/sprite-cache-reference-emaki.tar" f233538373b485b1139ae235f12f8396a5bc8bf9 odin/strip_window
tar -xf "$raven_output/sprite-cache-reference-emaki.tar" -C "$raven_output/sprite-cache-reference"
git -C ../bukko archive --output="$raven_output/sprite-cache-reference-bukko.tar" 427fa84c3c0223b0b6a2238e1920d985257fab20 odin/library_window
tar -xf "$raven_output/sprite-cache-reference-bukko.tar" -C "$raven_output/sprite-cache-reference"
