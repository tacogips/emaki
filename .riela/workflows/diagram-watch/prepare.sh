set -eu
mise run build:port-raven
mkdir -p .raven/diagram-watch-reference
git archive --format=tar --output=.raven/diagram-watch-reference.tar 6937479572a8e8fa83aecd514469fa73a44d409d crates/emaki-diagram-core/src/shape.rs crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl crates/emaki-gpui/src/kit/diagram_canvas
tar -xf .raven/diagram-watch-reference.tar -C .raven/diagram-watch-reference
