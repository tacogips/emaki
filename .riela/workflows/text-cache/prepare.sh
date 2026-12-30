set -eu
raven_output=$(bin/raven home --create)
mise run build:port-raven
mkdir -p "$raven_output/text-cache-reference"
git archive --format=tar --output="$raven_output/text-cache-reference.tar" 6937479572a8e8fa83aecd514469fa73a44d409d crates/emaki-gpui/src/kit/text_cache.rs crates/emaki-gpui/src/kit/layout.rs crates/emaki-gpui/src/kit/rich_editor/rich_text_element.rs crates/emaki-gpui/src/kit/text_element.rs
tar -xf "$raven_output/text-cache-reference.tar" -C "$raven_output/text-cache-reference"
