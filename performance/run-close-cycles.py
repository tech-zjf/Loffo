#!/usr/bin/env python3
"""Measure ten fresh launches through a normal last-window close on the standard fixture."""
import argparse
from contextlib import ExitStack
import ctypes
import errno
import hashlib
import json
from pathlib import Path
import signal
import subprocess

from reading_fixture import (await_report, clean_environment, document_evidence, measurement_environment,
                             native_verification_args, owned_process, read_fixtures)


def trace_result(path, pid, ready, close_request, exited):
    with path.open() as source:
        header = json.loads(next(source))
        if header['type'] != 'header' or header['version'] != 1 or header['rootPid'] != pid:
            raise ValueError('Unexpected recorder or root process')
        valid = invalid = peak = root_peak = 0
        loss = None
        endpoint = None
        observed = set()
        terminal = None
        for line in source:
            row = json.loads(line)
            if terminal is not None:
                raise ValueError('Trace contains rows after its footer')
            if row['type'] == 'end':
                terminal = row
                continue
            if loss is not None:
                raise ValueError('Recorder continued after root loss')
            if row['type'] != 'sample':
                raise ValueError('Unknown trace record')
            if 'error' in row:
                invalid += 1
                if row['error'].startswith('root-'):
                    loss = row
                continue
            members = row['members']
            identities = {(m['pid'], m['startTicks']) for m in members}
            if ((pid, header['rootStartTicks']) not in identities
                    or sum(m['footprintBytes'] for m in members) != row['observedTreeBytes']):
                raise ValueError('Inconsistent process identity or footprint')
            root = next(m for m in members if m['pid'] == pid)
            root_peak = max(root_peak, root['lifetimePeakBytes'])
            valid += 1
            observed.update(identities)
            peak = max(peak, row['observedTreeBytes'])
            if ready <= row['fromTicks'] <= row['toTicks'] <= close_request:
                endpoint = row
        if not (terminal and terminal['rootLost'] and terminal['valid'] == valid
                and terminal['invalid'] == invalid and endpoint and ready < close_request <= exited
                and loss and loss['fromTicks'] >= close_request and loss['error'] != 'root-replaced'):
            raise ValueError('Trace did not cover a ready document, close request and root loss')
    return dict(closeRequestTicks=close_request, readyTicks=ready, exitObservedTicks=exited,
                readySampleTicks=endpoint['toTicks'], readyTreeBytes=endpoint['observedTreeBytes'],
                sampledTreePeakBytes=peak, highestObservedRootLifetimePeakBytes=root_peak,
                rootLossTicks=loss['toTicks'], validSamples=valid, invalidSamples=invalid,
                skippedSlots=terminal['skippedSlots']), observed


def remaining_identities(probe, observed):
    pids = {pid for pid, _ in observed}
    batch = json.loads(subprocess.check_output(
        [probe, '--process-usage', *map(str, sorted(pids))], text=True, timeout=5))
    live = {(u['pid'], u['startedAt']) for u in batch['usage']}
    gone = {u['pid'] for u in batch['failures'] if u['exited'] or u.get('error') == errno.ESRCH}
    if gone | {pid for pid, _ in live} != pids:
        raise ValueError('Could not establish status for all observed process identities after exit')
    return sorted(observed & live)


def cycle(directory, args, fixtures, ticks, env):
    directory.mkdir(mode=0o700)
    start = directory / 'native.json'
    trace = directory / 'tree.jsonl'
    command = [args.executable, '-ApplePersistenceIgnoreState', 'YES', '--file', 'reading.ts',
               '--benchmark-arrange', '--benchmark-report', start, '--benchmark-close-after-end-report',
               *native_verification_args(args.mode)]
    for fixture in fixtures:
        command.extend(['--benchmark-project', fixture['root']])
    if args.display_id is not None:
        command.extend(['--benchmark-display', str(args.display_id)])
    with ExitStack() as stack:
        log = stack.enter_context((directory / 'app.log').open('x'))
        sink = stack.enter_context(trace.open('x'))
        app = stack.enter_context(owned_process(command, stdout=log, stderr=log, env=env))
        recorder = stack.enter_context(owned_process(
            [args.recorder, str(app.pid), '5', '120000'], stdout=sink, env=env))
        first = await_report(start, app, 90)
        if not first.get('nativePreflightVerified'):
            raise ValueError(first.get('note', 'Native preflight failed'))
        windows = document_evidence(first, app.pid, fixtures, native=True, mode=args.mode)
        ready = ticks()
        observation = json.loads(subprocess.check_output([args.probe, str(app.pid)], text=True, timeout=5))
        (directory / 'window-state.json').write_text(json.dumps(observation) + '\n')
        close_request = ticks()
        app.send_signal(signal.SIGUSR1)
        end = await_report(directory / 'native-end.json', app, 10)
        if document_evidence(end, app.pid, fixtures, native=True, mode=args.mode) != windows:
            raise ValueError('Native document identity or viewport changed before close')
        if app.wait(timeout=15) != 0:
            raise ValueError('Application did not exit normally on final window close')
        exited = ticks()
        # The recorder returns 1 on root loss. The footer and process exit are checked independently.
        if recorder.wait(timeout=3) != 1:
            raise ValueError('Recorder did not terminate on loss of the application root')
    result, observed = trace_result(trace, app.pid, ready, close_request, exited)
    result.update(pid=app.pid, documentWindows=sorted(windows), observedIdentities=len(observed),
                  survivingObservedIdentities=remaining_identities(args.probe, observed),
                  consoleAvailable=observation['consoleAvailable'], frontmost=observation['frontmost'])
    (directory / 'cycle.json').write_text(json.dumps(result, indent=2) + '\n')
    if result['survivingObservedIdentities']:
        raise ValueError('A process observed in the application tree remained alive after normal exit')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('project', type=Path)
    parser.add_argument('new_directory', type=Path)
    parser.add_argument('--additional-project', type=Path, action='append', default=[])
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--recorder', type=Path, required=True)
    parser.add_argument('--probe', type=Path, required=True)
    parser.add_argument('--mode', choices=('reading', 'unified', 'side-by-side'), default='reading')
    parser.add_argument('--display-id', type=int)
    args = parser.parse_args()
    args.executable = args.app.resolve(strict=True) / 'Contents/MacOS/Loffo'
    build_identity = args.executable.stat()
    args.recorder = args.recorder.resolve(strict=True)
    args.probe = args.probe.resolve(strict=True)
    env = clean_environment()
    subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', args.app], check=True, env=env)
    projects = [args.project, *args.additional_project]
    fixtures = read_fixtures(projects, env)
    directory = args.new_directory.resolve()
    directory.mkdir(mode=0o700, exist_ok=False)
    ticks = ctypes.CDLL('/usr/lib/libSystem.B.dylib').mach_absolute_time
    ticks.restype = ctypes.c_uint64
    summary = dict(workload='fresh process to final window close', status='incomplete', mode=args.mode,
                   fixtures=fixtures, environment=measurement_environment(), cycles=[],
                   requestedDisplayID=args.display_id, intervalMs=5,
                   cacheCondition='fresh application process per cycle; OS file cache not cleared',
                   binarySHA256=hashlib.sha256(args.executable.read_bytes()).hexdigest(),
                   recorderSHA256=hashlib.sha256(args.recorder.read_bytes()).hexdigest(),
                   probeSHA256=hashlib.sha256(args.probe.read_bytes()).hexdigest())
    try:
        for i in range(1, 11):
            result = cycle(directory / f'cycle-{i:02}', args, fixtures, ticks, env)
            current = args.executable.stat()
            if ((current.st_dev, current.st_ino, current.st_mtime_ns, current.st_size)
                    != (build_identity.st_dev, build_identity.st_ino, build_identity.st_mtime_ns, build_identity.st_size)
                    or hashlib.sha256(args.executable.read_bytes()).hexdigest() != summary['binarySHA256']):
                raise ValueError('Application binary changed during the close cycles')
            if read_fixtures(projects, env) != fixtures:
                raise ValueError('Standard fixture changed during the close cycles')
            summary['cycles'].append(result)
            print(f'{args.mode}: {i}/10 completed', flush=True)
        if measurement_environment() != summary['environment']:
            raise ValueError('Environment changed across the ten launches')
        summary['status'] = 'ten-normal-exits'
    except (KeyError, OSError, StopIteration, ValueError, subprocess.SubprocessError) as error:
        summary['reason'] = str(error)
    finally:
        (directory / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')
    if 'reason' in summary:
        print(summary['reason'], flush=True)
    return int(summary['status'] != 'ten-normal-exits')


if __name__ == '__main__':
    raise SystemExit(main())
