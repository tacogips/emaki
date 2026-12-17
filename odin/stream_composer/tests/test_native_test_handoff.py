import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('native_test_handoff_checker', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class NativeTestHandoffTests(unittest.TestCase):
    def test_handoff_controls(self):
        for fault in ('none', 'stale', 'binary', 'symlink', 'status', 'changed'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as tmp:
                base = Path(tmp)
                worker, stage = base / 'worker', base / 'device'
                worker.mkdir()
                stage.mkdir()
                binary = worker / 'composer-native-tests'
                binary.write_text('binary')
                binary.chmod(0o755)
                inventory = worker / 'handoff.json'
                record = {'sources': {'source': 'original'}, 'binary': hashlib.sha256(binary.read_bytes()).hexdigest()}
                inventory.write_text(json.dumps(record))
                if fault == 'stale':
                    record['sources']['source'] = 'stale'
                    inventory.write_text(json.dumps(record))
                if fault == 'binary':
                    binary.write_text('substituted')
                if fault == 'symlink':
                    inventory.unlink()
                    inventory.symlink_to(binary)
                def execute(stage, binary):
                    (stage.parent / 'native-tests.log').write_text('device result\n')
                    if fault == 'changed':
                        binary.write_text('changed during run')
                    return fault != 'status'
                with mock.patch.object(checker, 'native_mutation_fingerprint', return_value={'source': 'original'}), \
                     mock.patch.object(checker, 'native_test_stage', side_effect=execute) as run:
                    self.assertEqual(checker.native_test_handoff_stage(stage, worker), fault == 'none')
                    self.assertEqual(run.call_count, 0 if fault in ('stale', 'binary', 'symlink') else 1)

if __name__ == '__main__':
    unittest.main()
