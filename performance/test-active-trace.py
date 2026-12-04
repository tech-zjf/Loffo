"""Native process-tree recorder regressions. Run on the Mac that collects traces."""
import errno
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("close_cycles", Path(__file__).with_name("run-close-cycles.py"))
close_cycles = importlib.util.module_from_spec(spec)
spec.loader.exec_module(close_cycles)


class ActiveTraceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        cls.recorder = str(Path(folder.name) / 'trace')
        source = Path(__file__).with_name('trace-process-tree.c')
        subprocess.run(['xcrun', 'clang', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror', source,
                        '-o', cls.recorder], check=True, timeout=30)

    def test_invalid_arguments_and_missing_root(self):
        for args in (('1x', '5', '5'), ('1', '0', '5'), ('1', '5', '300001')):
            self.assertEqual(subprocess.run([self.recorder, *args], capture_output=True).returncode, 2)
        missing = subprocess.run([self.recorder, '2147483647', '10', '10'], capture_output=True)
        self.assertEqual(missing.returncode, 1)
        self.assertEqual(missing.stdout, b'')

    def test_nested_members_footprint_and_root_exit(self):
        worker = """
import subprocess, sys
with subprocess.Popen(['/bin/sleep', '10']) as leaf:
    print(leaf.pid, flush=True)
    try:
        sys.stdin.readline()
    finally:
        leaf.terminate()
"""
        root_code = """
import subprocess, sys
with subprocess.Popen([sys.executable, '-c', sys.argv[1]], stdin=subprocess.PIPE,
                      stdout=subprocess.PIPE, text=True) as worker:
    print(worker.pid, worker.stdout.readline().strip(), flush=True)
    sys.stdin.readline()
    worker.stdin.close()
"""
        with subprocess.Popen([sys.executable, '-c', root_code, worker], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True) as root:
            try:
                worker_pid, leaf_pid = map(int, root.stdout.readline().split())
                live = subprocess.run([self.recorder, str(root.pid), '5', '100'], capture_output=True,
                                      text=True, timeout=5, check=True)
                header, *samples, end = [json.loads(line) for line in live.stdout.splitlines()]
                self.assertGreater(end['valid'], 0)
                self.assertEqual(end['invalid'], 0)
                self.assertFalse(end['rootLost'])
                for s in samples:
                    members = {m['pid']: m for m in s['members']}
                    self.assertEqual(set(members), {root.pid, worker_pid, leaf_pid})
                    self.assertEqual(members[leaf_pid]['parent'], worker_pid)
                    self.assertEqual(members[worker_pid]['parent'], root.pid)
                    self.assertEqual(members[root.pid]['startTicks'], header['rootStartTicks'])
                    self.assertEqual(sum(m['footprintBytes'] for m in members.values()), s['observedTreeBytes'])
                    self.assertLessEqual(s['fromTicks'], s['toTicks'])
                with subprocess.Popen([self.recorder, str(root.pid), '20', '2000'], stdout=subprocess.PIPE,
                                      text=True) as trace:
                    self.assertEqual(json.loads(trace.stdout.readline())['type'], 'header')
                    self.assertIn('members', json.loads(trace.stdout.readline()))
                    root.stdin.close()
                    root.wait(timeout=3)
                    remaining = [json.loads(line) for line in trace.communicate(timeout=4)[0].splitlines()]
                    self.assertEqual(trace.returncode, 1)
                    self.assertTrue(remaining[-1]['rootLost'])
                    self.assertIn('error', remaining[-2])
                    self.assertNotIn('observedTreeBytes', remaining[-2])
            finally:
                if not root.stdin.closed:
                    root.stdin.close()
                root.wait(timeout=3)


class RetainedWindowEvidenceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location(
            'retained_windows', Path(__file__).with_name('run-retained-windows.py'))
        cls.runner = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.runner)

    def test_wrong_display_is_excluded_before_document_validation(self):
        report = dict(nativePreflightVerified=True, arrangementDisplayID=9)
        with patch.object(self.runner, 'await_report', return_value=report), self.assertRaisesRegex(ValueError, 'display'):
            self.runner.verified(None, None, [], 'reading', 3)

    def test_retained_windows_keep_their_own_document_and_viewport(self):
        runner = self.runner
        original = {10: ('project A', 920), 20: ('project B', 920)}
        retained = {10: original[10]}
        runner.check_retained(retained, original, retained, True)
        runner.check_retained(retained, original, {**retained, 30: original[20]}, False)
        for changed, closed in [({30: original[10]}, False), ({10: original[20]}, True),
                                ({10: ('project A', 900)}, False), (original, True)]:
            with self.assertRaises(ValueError):
                runner.check_retained(retained, original, changed, closed)


class CloseCycleEvidenceTests(unittest.TestCase):
    def test_requires_ready_sample_and_root_loss_after_the_close_request(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'tree.jsonl'
            root = dict(pid=11, startTicks=1, footprintBytes=100, lifetimePeakBytes=140)
            header = dict(type='header', version=1, rootPid=11, rootStartTicks=1)
            sample = dict(type='sample', fromTicks=10, toTicks=11, members=[root], observedTreeBytes=100)
            end = dict(type='end', rootLost=True, valid=1, invalid=1, skippedSlots=0)
            for root_loss, ready_tick, error, accepted in [
                (21, 9, 'root-exited', True), (19, 9, 'root-unreadable', False),
                (21, 12, 'root-exited', False), (21, 9, 'root-replaced', False),
            ]:
                last = dict(type='sample', error=error, fromTicks=root_loss, toTicks=root_loss + 1)
                path.write_text(''.join(json.dumps(row) + '\n' for row in [header, sample, last, end]))
                if accepted:
                    result, identities = close_cycles.trace_result(path, 11, ready_tick, 20, 25)
                    self.assertEqual(identities, {(11, 1)})
                    self.assertEqual(result['readyTreeBytes'], 100)
                    self.assertEqual(result['highestObservedRootLifetimePeakBytes'], 140)
                else:
                    with self.assertRaises(ValueError):
                        close_cycles.trace_result(path, 11, ready_tick, 20, 25)

    def test_survivors_use_pid_and_start_time_and_preserve_unreadable_status(self):
        observed = {(11, 1), (12, 2), (13, 3)}
        batch = dict(usage=[dict(pid=12, startedAt=2), dict(pid=13, startedAt=99)],
                     failures=[dict(pid=11, exited=False, error=errno.ESRCH)])
        with patch.object(subprocess, 'check_output', return_value=json.dumps(batch)):
            self.assertEqual(close_cycles.remaining_identities('probe', observed), [(12, 2)])
        batch['failures'][0]['error'] = errno.EPERM
        with patch.object(subprocess, 'check_output', return_value=json.dumps(batch)), self.assertRaises(ValueError):
            close_cycles.remaining_identities('probe', observed)


if __name__ == '__main__':
    unittest.main()
