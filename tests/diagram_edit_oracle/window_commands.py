"""Exercise the public command dispatcher on its main thread over JSONL."""
import json
from pathlib import Path
from subprocess import run
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

original = ('{"k":"doc","v":1,"id":"d","title":"図","libraries":["flowchart"]}\n'
            '{"k":"el","id":"box","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a"}\n').encode()
query = '{"cmd":"get_element","id":"box"}'
move = '{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["box"],"dx":5,"dy":0}]}'
lines = ["", '{"cmd":"x"}', query, move, query, '{"cmd":"undo"}', query,
         '{"cmd":"redo"}', query, '{"cmd":"export_jsonl"}']
with TemporaryDirectory(dir=raven_home.output_dir()) as directory:
    doc = Path(directory) / "図.jsonl"
    doc.write_bytes(original)
    for readonly in [False, True]:
        args = [sys.argv[1]] + (["--read-only"] if readonly else []) + [str(doc)]
        completed = run(args, input="\r\n".join(lines).encode(), stdout=-1, timeout=15, check=True)
        replies = [json.loads(row) for row in completed.stdout.splitlines()]
        assert len(replies) == len(lines)
        for row, code in zip(replies[:2], ["invalid_json", "unknown_command"], strict=True):
            assert row["ok"] is False and row["reason"] == "decode_error" and row["error"]["code"] == code
        for i in (3, 5, 7):
            assert replies[i]["ok"] == (not readonly), replies[i]
            if readonly:
                assert replies[i]["reason"] == "denied_read_only"
        after = 40 if readonly else 45
        assert [replies[i]["result"]["x"] for i in (2, 4, 6, 8)] == [40, after, 40, after]
        exported = [json.loads(line) for line in replies[9]["result"]["jsonl"].splitlines()]
        assert exported[0]["title"] == "図" and [r["x"] for r in exported if r["k"] == "el" and r["id"] == "box"] == [after]
        assert doc.read_bytes() == original
print("Window JSONL: 20 replies checked, source unchanged in both modes")
