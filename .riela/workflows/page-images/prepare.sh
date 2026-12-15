set -eu
mkdir -p .raven/page-images-reference
git archive --format=tar --output=.raven/page-images-reference.tar 6937479572a8e8fa83aecd514469fa73a44d409d crates/emaki-page-images crates/emaki-page-core
tar -xf .raven/page-images-reference.tar -C .raven/page-images-reference
