set -eu
raven_output=$(bin/raven home --create)
mkdir -p "$raven_output/page-images-reference"
git archive --format=tar --output="$raven_output/page-images-reference.tar" 6937479572a8e8fa83aecd514469fa73a44d409d crates/emaki-page-images crates/emaki-page-core
tar -xf "$raven_output/page-images-reference.tar" -C "$raven_output/page-images-reference"
