"""Read tool pins from the checkout's mise configuration."""

from pathlib import Path
import tomllib

ROOT = Path(__file__).resolve().parents[1]


def tool_versions(root=ROOT):
    with (root / "mise.toml").open("rb") as stream:
        return tomllib.load(stream)["tools"]


def quint_version(root=ROOT):
    return tool_versions(root)["github:quint-co/quint"]["version"]
