#!/usr/bin/env python3
"""Foreground capture regression using a disposable local process tree."""
import os
import importlib.util
import io
import subprocess
import signal
import threading
import sys
import tempfile
import time
import unittest
from unittest import mock
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))


class CaptureTests(unittest.TestCase):
    def test_wrapper_failure_reporting(self):
        for path in (ROOT / 'odin/page_catalog/check.py', ROOT / 'tests/catalog-view/check.py'):
            with self.subTest(wrapper=str(path.relative_to(ROOT))):
                spec = importlib.util.spec_from_file_location('catalog_wrapper_test', path)
                module = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(module)
                with tempfile.TemporaryDirectory() as directory:
                    gate = module.Gate.__new__(module.Gate)
                    gate.evidence = Path(directory)
                    (gate.evidence / 'stages').mkdir()
                    gate.stages = []
                    gate.env = os.environ.copy()
                    gate.seed = 123
                    gate.combined = io.StringIO()
                    gate.say = lambda text: None
                    command = [sys.executable, '-c',
                               'import sys; print("out"); print("err", file=sys.stderr); sys.exit(7)']
                    with self.assertRaisesRegex(module.Fail, 'exit 7'):
                        gate.run('failure', command)
                    log = (gate.evidence / 'stages/000-failure.log').read_bytes()
                    self.assertIn(b'out', log)
                    self.assertIn(b'err', log)
                    self.assertEqual(gate.stages[-1]['status'], 'fail')
                    command = [sys.executable, '-c',
                               'import sys,time; print("out", flush=True); print("err", file=sys.stderr, flush=True); time.sleep(15)']
                    with self.assertRaisesRegex(module.Fail, 'timeout'):
                        gate.run('timeout', command, timeout=.5)
                    log = (gate.evidence / 'stages/001-timeout.log').read_bytes()
                    self.assertIn(b'TIMEOUT', log)
                    self.assertIn(b'out', log)
                    self.assertIn(b'err', log)
                    self.assertEqual(gate.stages[-1]['status'], 'timeout')

    def test_exit_and_streams(self):
        from catalog_capture import run_capture
        command = [sys.executable, '-c',
                   'import sys; print(sys.argv[1]); print("error", file=sys.stderr); sys.exit(7)',
                   'spaced argument']
        result = run_capture(command, cwd=ROOT, env=os.environ.copy(),
                             stdin=subprocess.DEVNULL, timeout=5)
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (7, b'spaced argument\n', b'error\n'))

    def test_cwd_environment_and_stdin(self):
        from catalog_capture import run_capture
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / 'input'
            source.write_bytes(b'input bytes')
            env = os.environ.copy()
            env['CATALOG_CAPTURE_TEST'] = 'value with spaces'
            with source.open('rb') as input_file:
                result = run_capture([sys.executable, '-c',
                    'import os,sys; print(os.getcwd()); print(os.environ["CATALOG_CAPTURE_TEST"]); sys.stdout.flush(); sys.stdout.buffer.write(sys.stdin.buffer.read())'],
                    cwd=directory, env=env, stdin=input_file, timeout=5)
            self.assertEqual(result.returncode, 0)
            self.assertEqual(result.stdout, (str(Path(directory).resolve()) + '\nvalue with spaces\n').encode() + b'input bytes')
            self.assertEqual(result.stderr, b'')

    @unittest.skipUnless(os.name == 'posix' and hasattr(os, 'waitid') and hasattr(os, 'WNOWAIT'), 'group capture required')
    def test_drain_failure_reaps_child_and_preserves_error(self):
        import catalog_capture
        real_popen = subprocess.Popen
        children = []
        def launch(*args, **kwargs):
            child = real_popen(*args, **kwargs)
            children.append(child)
            return child
        with mock.patch.object(catalog_capture.subprocess, 'Popen', side_effect=launch), \
             mock.patch.object(catalog_capture.selectors.DefaultSelector, 'select', side_effect=OSError('injected drain failure')):
            with self.assertRaisesRegex(OSError, 'injected drain failure'):
                catalog_capture.run_capture([sys.executable, '-c',
                    'import time; print("ready", flush=True); time.sleep(15)'],
                    cwd=ROOT, env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=5)
        self.assertEqual(len(children), 1)
        self.assertIsNotNone(children[0].returncode)
        with self.assertRaises(ChildProcessError):
            os.waitpid(children[0].pid, os.WNOHANG)

    @unittest.skipUnless(os.name == 'posix', 'signal handler required')
    def test_selector_setup_failure_restores_signal_handler(self):
        import catalog_capture
        previous = signal.getsignal(signal.SIGINT)
        with mock.patch.object(catalog_capture.selectors, 'DefaultSelector',
                               side_effect=OSError('selector failed')):
            with self.assertRaisesRegex(OSError, 'selector failed'):
                catalog_capture.run_capture([sys.executable, '-c', 'pass'], cwd=ROOT,
                    env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=5)
        self.assertEqual(signal.getsignal(signal.SIGINT), previous)

    @unittest.skipUnless(os.name == 'posix', 'POSIX signals required')
    def test_interrupt_during_selector_close_propagates(self):
        import catalog_capture
        original = catalog_capture.selectors.DefaultSelector.close
        def close_with_interrupt(selector):
            original(selector)
            os.kill(os.getpid(), signal.SIGINT)
        with mock.patch.object(catalog_capture.selectors.DefaultSelector, 'close', close_with_interrupt):
            with self.assertRaises(KeyboardInterrupt):
                catalog_capture.run_capture([sys.executable, '-c', 'pass'], cwd=ROOT,
                    env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=5)

    @unittest.skipUnless(os.name == 'posix', 'POSIX locks required')
    def test_interrupt_at_selector_close_releases_descendant_lock(self):
        import catalog_capture
        import fcntl
        fixture = """import fcntl, os, signal, sys, time
pid = os.fork()
if pid:
    while not os.path.exists(sys.argv[1]): time.sleep(.01)
    time.sleep(.1)
    os._exit(0)
signal.signal(signal.SIGTERM, signal.SIG_IGN)
with open(sys.argv[1], 'w') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    os.close(1); os.close(2)
    time.sleep(15)
"""
        original = catalog_capture.selectors.DefaultSelector.close
        def interrupted_close(selector):
            original(selector)
            os.kill(os.getpid(), signal.SIGINT)
        with tempfile.TemporaryDirectory() as directory:
            witness = Path(directory) / 'lock'
            with mock.patch.object(catalog_capture.selectors.DefaultSelector, 'close', interrupted_close):
                with self.assertRaises(KeyboardInterrupt):
                    catalog_capture.run_capture([sys.executable, '-c', fixture, str(witness)],
                        cwd=ROOT, env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=5)
            with witness.open() as lock:
                deadline = time.monotonic() + 2
                while True:
                    try:
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        if time.monotonic() >= deadline:
                            self.fail('descendant retained witness lock')
                        time.sleep(.02)

    @unittest.skipUnless(os.name == 'posix', 'POSIX signals required')
    def test_interrupt_immediately_before_handler_restoration(self):
        import catalog_capture
        previous = signal.getsignal(signal.SIGINT)
        original = signal.signal
        def restore_with_interrupt(signum, handler):
            if signum == signal.SIGINT and handler is previous:
                os.kill(os.getpid(), signal.SIGINT)
            return original(signum, handler)
        with mock.patch.object(catalog_capture.signal, 'signal', restore_with_interrupt), \
             mock.patch.object(catalog_capture.os, 'killpg') as killpg:
            with self.assertRaises(KeyboardInterrupt):
                catalog_capture.run_capture([sys.executable, '-c', 'pass'], cwd=None,
                                            env=None, stdin=None, timeout=5)
        killpg.assert_not_called()
        self.assertEqual(signal.getsignal(signal.SIGINT), previous)

    @unittest.skipUnless(os.name == 'posix' and hasattr(signal, 'pthread_sigmask'), 'POSIX signal masks required')
    def test_interrupt_after_reap_never_signals_group(self):
        import catalog_capture
        original = subprocess.Popen.wait
        def interrupt_after_wait(child, *args, **kwargs):
            result = original(child, *args, **kwargs)
            os.kill(os.getpid(), signal.SIGINT)
            return result
        with mock.patch.object(subprocess.Popen, 'wait', interrupt_after_wait), \
             mock.patch.object(catalog_capture.os, 'killpg') as killpg:
            with self.assertRaises(KeyboardInterrupt):
                catalog_capture.run_capture([sys.executable, '-c', 'pass'], cwd=ROOT,
                    env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=5)
            killpg.assert_not_called()

    @unittest.skipUnless(os.name == 'posix' and hasattr(signal, 'pthread_sigmask'), 'POSIX signal masks required')
    def test_interrupt_on_unmasked_thread_after_reap(self):
        import catalog_capture
        ready = threading.Event()
        done = threading.Event()
        def sender():
            signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGINT})
            ready.set()
            done.wait()
        thread = threading.Thread(target=sender)
        thread.start()
        ready.wait()
        original = subprocess.Popen.wait
        def interrupt_after_wait(child, *args, **kwargs):
            result = original(child, *args, **kwargs)
            signal.pthread_kill(thread.ident, signal.SIGINT)
            time.sleep(.05)
            return result
        try:
            with mock.patch.object(subprocess.Popen, 'wait', interrupt_after_wait), \
                 mock.patch.object(catalog_capture.os, 'killpg') as killpg:
                with self.assertRaises(KeyboardInterrupt):
                    catalog_capture.run_capture([sys.executable, '-c', 'pass'], cwd=ROOT,
                        env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=5)
                killpg.assert_not_called()
        finally:
            done.set()
            thread.join()

    def test_fallback_teardown_preserves_result(self):
        import catalog_capture
        original = tempfile.TemporaryDirectory.__exit__
        def failing_exit(directory, *args):
            original(directory, *args)
            raise PermissionError('capture still open')
        with mock.patch.object(catalog_capture.os, 'name', 'fallback'), \
             mock.patch.object(tempfile.TemporaryDirectory, '__exit__', failing_exit):
            result = catalog_capture.run_capture([sys.executable, '-c',
                'import sys; print("out"); print("err", file=sys.stderr); sys.exit(7)'],
                cwd=ROOT, env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=5)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (7, b'out\n', b'err\n'))

    def test_fallback_teardown_preserves_timeout(self):
        import catalog_capture
        original = tempfile.TemporaryDirectory.__exit__
        def failing_exit(directory, *args):
            original(directory, *args)
            raise PermissionError('capture still open')
        with mock.patch.object(catalog_capture.os, 'name', 'fallback'), \
             mock.patch.object(tempfile.TemporaryDirectory, '__exit__', failing_exit):
            with self.assertRaises(subprocess.TimeoutExpired) as caught:
                catalog_capture.run_capture([sys.executable, '-c',
                    'import time; print("diagnostic", flush=True); time.sleep(15)'],
                    cwd=ROOT, env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=.5)
        self.assertIn(b'diagnostic', caught.exception.stdout)

    @unittest.skipUnless(os.name == 'posix', 'POSIX signals required')
    def test_fallback_interrupt_reaps_direct_child(self):
        import catalog_capture
        children = []
        original = subprocess.Popen
        def launch(*args, **kwargs):
            child = original(*args, **kwargs)
            children.append(child)
            return child
        previous = signal.getsignal(signal.SIGINT)
        def interrupt():
            time.sleep(.3)
            os.kill(os.getpid(), signal.SIGINT)
        sender = threading.Thread(target=interrupt)
        with mock.patch.object(catalog_capture.os, 'name', 'fallback'), \
             mock.patch.object(catalog_capture.subprocess, 'Popen', side_effect=launch):
            sender.start()
            try:
                with self.assertRaises(KeyboardInterrupt):
                    catalog_capture.run_capture([sys.executable, '-c', 'import time; time.sleep(15)'],
                        cwd=ROOT, env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=5)
            finally:
                sender.join()
        self.assertEqual(signal.getsignal(signal.SIGINT), previous)
        self.assertEqual(len(children), 1)
        self.assertIsNotNone(children[0].returncode)

    def test_portable_fallback_preserves_timeout_output(self):
        import catalog_capture
        command = [sys.executable, '-c',
                   'import sys,time; print("out",flush=True); print("err",file=sys.stderr,flush=True); time.sleep(15)']
        with mock.patch.object(catalog_capture.os, 'name', 'fallback'):
            with self.assertRaises(subprocess.TimeoutExpired) as caught:
                catalog_capture.run_capture(command, cwd=ROOT, env=os.environ.copy(),
                                            stdin=subprocess.DEVNULL, timeout=1)
        self.assertEqual(caught.exception.cmd, command)
        self.assertEqual(caught.exception.stdout, b'out\n')
        self.assertEqual(caught.exception.stderr, b'err\n')

    @unittest.skipUnless(os.name == 'posix', 'POSIX signals required')
    def test_interrupt_cleans_group_and_restores_handler(self):
        import fcntl
        from catalog_capture import run_capture
        fixture = """import fcntl, os, signal, sys, time
pid = os.fork()
if pid:
    time.sleep(15)
    os._exit(0)
signal.signal(signal.SIGTERM, signal.SIG_IGN)
with open(sys.argv[1], 'w') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    print('ready', flush=True)
    time.sleep(15)
"""
        previous = signal.getsignal(signal.SIGINT)
        group = os.getpgrp()
        with tempfile.TemporaryDirectory() as directory:
            witness = Path(directory) / 'lock'
            def interrupt():
                deadline = time.monotonic() + 5
                while not witness.exists() and time.monotonic() < deadline:
                    time.sleep(.01)
                time.sleep(.1)
                os.kill(os.getpid(), signal.SIGINT)
                time.sleep(.05)
                os.kill(os.getpid(), signal.SIGINT)
            sender = threading.Thread(target=interrupt)
            sender.start()
            try:
                with self.assertRaises(KeyboardInterrupt):
                    run_capture([sys.executable, '-c', fixture, str(witness)], cwd=ROOT,
                                env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=8)
            finally:
                sender.join()
            self.assertEqual(signal.getsignal(signal.SIGINT), previous)
            self.assertEqual(os.getpgrp(), group)
            with witness.open() as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

    @unittest.skipUnless(os.name == 'posix', 'POSIX process groups and locks required')
    def test_timeout_kills_term_resistant_descendant(self):
        import fcntl
        from catalog_capture import run_capture
        fixture = '''import fcntl, os, signal, sys, time
path = sys.argv[1]
read_fd, write_fd = os.pipe()
pid = os.fork()
if pid:
    os.close(write_fd)
    os.read(read_fd, 1)
    os._exit(0)
os.close(read_fd)
signal.signal(signal.SIGTERM, signal.SIG_IGN)
with open(path, 'w') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    print('ready out', flush=True)
    print('ready err', file=sys.stderr, flush=True)
    os.write(write_fd, b'x')
    time.sleep(15)
'''
        with tempfile.TemporaryDirectory() as directory:
            witness = Path(directory) / 'lock'
            with self.assertRaises(subprocess.TimeoutExpired) as caught:
                run_capture([sys.executable, '-c', fixture, str(witness)], cwd=ROOT,
                            env=os.environ.copy(), stdin=subprocess.DEVNULL, timeout=2)
            self.assertIn(b'ready out', caught.exception.stdout)
            self.assertIn(b'ready err', caught.exception.stderr)
            deadline = time.monotonic() + 2
            with open(witness, 'r') as lock:
                while True:
                    try:
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        if time.monotonic() >= deadline:
                            self.fail('descendant retained witness lock')
                        time.sleep(.02)


if __name__ == '__main__':
    unittest.main()
