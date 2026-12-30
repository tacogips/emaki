set -eu
raven_output=$(bin/raven home --create)
mise run build:port-raven
mkdir -p "$raven_output/diagram-watch-reference"
git archive --format=tar --output="$raven_output/diagram-watch-reference.tar" 6937479572a8e8fa83aecd514469fa73a44d409d crates/emaki-diagram-core/src/shape.rs crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl crates/emaki-gpui/src/kit/diagram_canvas
tar -xf "$raven_output/diagram-watch-reference.tar" -C "$raven_output/diagram-watch-reference"
