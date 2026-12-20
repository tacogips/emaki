"""Capture a foreground command while retaining ownership of its process group."""
import errno
import os
import selectors
import signal
import subprocess
import tempfile
import time
import sys
import select


def snapshots(paths):
    """Read fixed-length snapshots without sharing the child's file offsets."""
    result = []
    for path in paths:
        with open(path, 'rb') as stream:
            length = os.fstat(stream.fileno()).st_size
            result.append(stream.read(length))
    return result


class CaptureDirectory(tempfile.TemporaryDirectory):
    def __exit__(self, exc_type, exc, traceback):
        try:
            return super().__exit__(exc_type, exc, traceback)
        except OSError:
            return False


def run_capture(argv, *, cwd, env, stdin, timeout):
    # Without non-reaping exit observation, use files and direct-child cleanup.
    grouped = (os.name == 'posix' and hasattr(os, 'killpg') and
               (hasattr(os, 'waitid') and hasattr(os, 'WNOWAIT') or hasattr(select, 'kqueue')))
    if not grouped:
        interrupted = [False]
        def on_int(signum, frame):
            interrupted[0] = True
        previous = signal.signal(signal.SIGINT, on_int)
        p = None
        try:
            with CaptureDirectory() as directory:
                paths = [os.path.join(directory, name) for name in ('stdout', 'stderr')]
                with open(paths[0], 'wb') as out, open(paths[1], 'wb') as err:
                    try:
                        p = subprocess.Popen(argv, cwd=cwd, env=env, stdin=stdin, stdout=out, stderr=err)
                        deadline = time.monotonic() + timeout
                        while True:
                            if interrupted[0]:
                                raise KeyboardInterrupt
                            if p.poll() is not None:
                                break
                            if time.monotonic() >= deadline:
                                raise subprocess.TimeoutExpired(argv, timeout)
                            time.sleep(.02)
                        signal.signal(signal.SIGINT, previous)
                        if interrupted[0]:
                            raise KeyboardInterrupt
                    except BaseException as exc:
                        # Keep recording interrupts until the direct child is reaped.
                        try:
                            signal.signal(signal.SIGINT, on_int)
                        except BaseException:
                            pass
                        if p is not None:
                            try:
                                p.kill()
                            except BaseException:
                                pass
                            try:
                                p.wait()
                            except BaseException:
                                pass
                        if isinstance(exc, subprocess.TimeoutExpired):
                            try:
                                exc.output, exc.stderr = snapshots(paths)
                            except BaseException:
                                pass
                        raise
                    stdout, stderr = snapshots(paths)
                    return subprocess.CompletedProcess(argv, p.returncode, stdout, stderr)
        finally:
            signal.signal(signal.SIGINT, previous)

    interrupted = [False]
    def on_int(signum, frame):
        interrupted[0] = True
    previous = signal.signal(signal.SIGINT, on_int)
    p = None
    selector = None
    watch = None
    buffers = {1: bytearray(), 2: bytearray()}
    committed = False
    mask = None
    try:
        selector = selectors.DefaultSelector()
        p = subprocess.Popen(argv, cwd=cwd, env=env, stdin=stdin, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, start_new_session=True)
        for stream, key in ((p.stdout, 1), (p.stderr, 2)):
            os.set_blocking(stream.fileno(), False)
            selector.register(stream, selectors.EVENT_READ, key)
        if not (hasattr(os, 'waitid') and hasattr(os, 'WNOWAIT')):
            watch = select.kqueue()
            try:
                watch.control([select.kevent(p.pid, filter=select.KQ_FILTER_PROC,
                              flags=select.KQ_EV_ADD | select.KQ_EV_ENABLE,
                              fflags=select.KQ_NOTE_EXIT)], 0, 0)
            except OSError as exc:
                if exc.errno != errno.ESRCH:
                    raise
                watch.close()
                watch = None
                already_exited = True
            else:
                already_exited = False
        def exited():
            if not (hasattr(os, 'waitid') and hasattr(os, 'WNOWAIT')):
                return already_exited or bool(watch.control(None, 1, 0))
            return os.waitid(os.P_PID, p.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None
        def drain(delay, best_effort=False):
            for key, _ in selector.select(delay):
                try:
                    data = os.read(key.fd, 65536)
                except BlockingIOError:
                    continue
                except OSError:
                    if not best_effort:
                        raise
                    selector.unregister(key.fileobj)
                    continue
                if data:
                    buffers[key.data].extend(data)
                else:
                    selector.unregister(key.fileobj)
        deadline = time.monotonic() + timeout
        seen_exit = False
        while True:
            if interrupted[0]:
                raise KeyboardInterrupt
            if time.monotonic() >= deadline:
                raise subprocess.TimeoutExpired(argv, timeout)
            seen_exit = seen_exit or exited()
            if seen_exit and not selector.get_map():
                # Retain the unreaped leader until all interruptible teardown is
                # complete, so a late interrupt can still clean up its group.
                p.stdout.close()
                p.stderr.close()
                selector.close()
                selector = None
                if watch is not None:
                    watch.close()
                    watch = None
                if interrupted[0]:
                    raise KeyboardInterrupt
                mask = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT})
                if interrupted[0] or signal.SIGINT in signal.sigpending():
                    signal.signal(signal.SIGINT, on_int)
                    signal.pthread_sigmask(signal.SIG_SETMASK, mask)
                    mask = None
                    raise KeyboardInterrupt
                # The leader must remain reserved until cleanup is no longer
                # possible. Deliver pending SIGINT only after that handoff.
                p.wait()
                committed = True
                signal.pthread_sigmask(signal.SIG_SETMASK, mask)
                mask = None
                if interrupted[0]:
                    raise KeyboardInterrupt
                return subprocess.CompletedProcess(argv, p.returncode, bytes(buffers[1]), bytes(buffers[2]))
            drain(min(.05, max(0, deadline - time.monotonic())))
    except BaseException as exc:
        # Cleanup is best effort; no cleanup error may replace the cause.
        def attempt(fn):
            try:
                fn()
            except BaseException:
                pass
        attempt(lambda: signal.signal(signal.SIGINT, on_int))
        if mask is not None:
            attempt(lambda: signal.pthread_sigmask(signal.SIG_SETMASK, mask))
            mask = None
        if p is not None and not committed:
            attempt(lambda: os.killpg(p.pid, signal.SIGTERM))
            def cleanup_drain():
                end = time.monotonic() + .25
                while 'drain' in locals_unused and time.monotonic() < end:
                    drain(min(.05, max(0, end - time.monotonic())), True)
            # Capture setup may have failed before drain was defined.
            locals_unused = locals()
            attempt(cleanup_drain)
            attempt(lambda: os.killpg(p.pid, signal.SIGKILL))
            attempt(cleanup_drain)
            attempt(p.wait)
        if isinstance(exc, subprocess.TimeoutExpired):
            exc.output, exc.stderr = bytes(buffers[1]), bytes(buffers[2])
        raise
    finally:
        # Each resource and signal restoration is independent.
        preserving_error = sys.exc_info()[0] is not None
        def close_safely(fn):
            try:
                fn()
            except BaseException as exc:
                if not preserving_error and not isinstance(exc, Exception):
                    raise
        if p is not None:
            for stream in (p.stdout, p.stderr):
                if stream is not None:
                    close_safely(stream.close)
        if selector is not None:
            close_safely(selector.close)
        if watch is not None:
            close_safely(watch.close)
        close_safely(lambda: signal.signal(signal.SIGINT, previous))
        if not preserving_error and interrupted[0]:
            raise KeyboardInterrupt
        if mask is not None:
            close_safely(lambda: signal.pthread_sigmask(signal.SIG_SETMASK, mask))
