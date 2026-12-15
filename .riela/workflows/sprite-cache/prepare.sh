set -eu
test -x .raven/raven
mkdir -p .raven/sprite-cache-reference
git -C ../emaki archive --output="$PWD/.raven/sprite-cache-reference-emaki.tar" f233538373b485b1139ae235f12f8396a5bc8bf9 odin/strip_window
tar -xf .raven/sprite-cache-reference-emaki.tar -C .raven/sprite-cache-reference
git -C ../bukko archive --output="$PWD/.raven/sprite-cache-reference-bukko.tar" 427fa84c3c0223b0b6a2238e1920d985257fab20 odin/library_window
tar -xf .raven/sprite-cache-reference-bukko.tar -C .raven/sprite-cache-reference
