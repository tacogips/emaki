import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home

from raven_workflow import prepare_storage

root = Path(__file__).resolve().parents[3]
os.chdir(root)
sys.path.insert(0, str(root / "tests"))
import gpu_boundary

required = {'odin/sprite_cache': ['emaki_sprite_cache.frame_sprites_match_the_independent_model_and_warm_frames_reuse_textures',
                       'emaki_sprite_cache.eviction_after_completion_releases_real_textures',
                       'emaki_sprite_cache.slot_mode_holds_textures_until_release_with_real_sprites',
                       'emaki_sprite_cache.native_make_needs_a_ready_painter_and_maps_stages'],
 'odin/sprite_cache/consumer': ['main.the_consumer_scenario_balances_its_fake_ledger',
                                'main.a_real_painter_serves_the_single_frame_pattern'],
 'odin/strip_window': ['emaki_strip_window.offscreen_readback_at_1x',
                       'emaki_strip_window.offscreen_readback_at_2x'],
 'odin/strip_window/example': ['emaki_strip_window_example.offscreen_example_panes_render_real_content']}
areas = ['odin/sprite_cache', 'odin/strip_window']
commands = [['mise', 'run', 'test:strip-window']]
log = (raven_home.output_dir() / 'strip-fixtures-check.log')
prepare_storage()
passed = False
with log.open("w") as out, tempfile.TemporaryDirectory(dir=raven_home.output_dir()) as temp:
    try:
        for mode in ('none', 'speed'):
            for area in ('odin/sprite_cache', 'odin/sprite_cache/consumer'):
                commands.append(['odin', 'test', area, '-vet', '-o:' + mode,
                                 '-define:ODIN_TEST_TRACK_MEMORY=true',
                                 '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
                                 '-out:' + temp + '/' + Path(area).name])
        # A deleted test must not turn a package-level exit 0 into a pass.
        for area, names in required.items():
            commands.append(["odin", "test", area, "-vet", "-debug",
                             "-define:ODIN_TEST_NAMES=" + ",".join(names) + ",",
                             "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                             "-out:" + temp + "/named"])
        for cmd in commands:
            argv = cmd if cmd[0] == "mise" else ["mise", "exec", "--", *cmd]
            print("$", *argv, file=out, flush=True)
            result = subprocess.run(argv, env=dict(os.environ, MTL_DEBUG_LAYER="1",
                                    MTL_DEBUG_LAYER_ERROR_MODE="assert", MISE_JOBS="1"),
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            print(result.stdout, "exit", result.returncode, file=out, flush=True)
            if result.returncode:
                break
            if cmd[-1].endswith("/named"):
                count = len(required[cmd[2]])
                if not re.search(rf"Finished {count} tests? in ", result.stdout):
                    print("Missing required test results", required[cmd[2]], file=out)
                    break
        else:
            bad = [p for p, _ in gpu_boundary.references()
                   if any(p.startswith(a + "/") for a in areas)]
            print("Remaining native references", bad, file=out)
            passed = not bad
    except OSError as exc:
        print(exc, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
