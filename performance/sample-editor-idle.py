#!/usr/bin/env python3
"""Measure one already verified visible editor session. Run separately for each trial."""
import argparse
import datetime
import errno
import json
from pathlib import Path
import subprocess
import time


def run(*args):
    return subprocess.check_output(args, text=True, timeout=15, stderr=subprocess.PIPE)


def process_tree(root):
    children = {}
    seen = set()
    for line in run('/bin/ps', '-axo', 'pid=,ppid=').splitlines():
        pid, parent = map(int, line.split())
        seen.add(pid)
        children.setdefault(parent, []).append(pid)
    if root not in seen:
        raise ValueError('Target PID exited')
    pending = [root]
    tree = set()
    while pending:
        pid = pending.pop()
        if pid not in tree:
            tree.add(pid)
            pending.extend(children.get(pid, ()))
    return tree


class ProcessCohortChanged(ValueError):
    pass


def resources(probe, pid):
    before = process_tree(pid)
    batch = json.loads(run(str(probe), '--process-usage', *(str(member) for member in sorted(before))))
    after = process_tree(pid)
    failures = batch['failures']
    exits = [failure['pid'] for failure in failures
             if failure['exited'] or failure.get('error') == errno.ESRCH]
    if pid in exits:
        raise ValueError('Target PID exited during resource read')
    if before != after or exits:
        raise ProcessCohortChanged(
            f"Process membership changed around resource read (before {sorted(before)}, "
            f"after {sorted(after)}, unreadable {failures})")
    usage = {item['pid']: item for item in batch['usage']}
    if failures or usage.keys() != before or not all(item['startedAt'] > 0 for item in usage.values()):
        raise ValueError(f'Resource probe could not verify every live process: {failures}')
    timebase = (batch['timebaseNumerator'], batch['timebaseDenominator'])
    if not all(value > 0 for value in timebase):
        raise ValueError('Invalid Mach timebase')
    return dict(usage=usage, timebase=timebase,
                summedFootprintBytes=sum(item['physicalFootprintBytes'] for item in usage.values()))


def cohort(observation):
    return {pid: usage['startedAt'] for pid, usage in observation['usage'].items()}


def cpu_seconds(first, last):
    if cohort(first) != cohort(last) or first['timebase'] != last['timebase']:
        raise ValueError('Resource identity changed during the CPU interval')
    delta = 0
    for pid, prior in first['usage'].items():
        current = last['usage'][pid]
        for key in ('ownCPUTicks', 'reapedChildCPUTicks'):
            if current[key] < prior[key]:
                raise ValueError(f'CPU counter went backwards for PID {pid}')
            delta += current[key] - prior[key]
    numerator, denominator = last['timebase']
    return delta * numerator / denominator / 1e9


def visibility_issue(state, display_id=None):
    windows = state['windows']
    if not state['consoleAvailable']:
        return 'Console locked or unavailable'
    if not state['frontmost'] or len(windows) != 1 or len(windows[0]['displays']) != 1:
        return 'Target must be foreground with one window on one display'
    display = windows[0]['displays'][0]
    if display_id is not None and display['id'] != display_id:
        return f"Target window is on display {display['id']}, expected display {display_id}"
    if not display['awake'] or not display['containsWindow']:
        return 'Window is partly offscreen or display asleep'
    if windows[0]['overlaps']:
        return 'Window overlapped at the observation time'
    return None


def visible_window(probe, pid, display_id=None):
    state = json.loads(run(str(probe), str(pid)))
    return state, visibility_issue(state, display_id)


def snapshot(probe, pid, display_id=None):
    before, reason = visible_window(probe, pid, display_id)
    result = {'before': before, 'status': 'incomplete'}
    if reason:
        return dict(result, reason=reason, retryable=before['consoleAvailable'])
    try:
        observed = resources(probe, pid)
    except ProcessCohortChanged as error:
        return dict(result, reason=str(error), retryable=True)
    after, reason = visible_window(probe, pid, display_id)
    result.update(after=after, resources=observed)
    if reason or before['windows'] != after['windows']:
        return dict(result, reason=reason or 'Window geometry changed during resource capture',
                    retryable=after['consoleAvailable'])
    return dict(result, status='sampled', summedFootprintBytes=observed['summedFootprintBytes'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('pid', type=int)
    parser.add_argument('window_probe', type=Path, help='compiled Benchmarks/window-state.swift')
    parser.add_argument('output', type=Path, help='new JSON file; includes incomplete trials')
    parser.add_argument('--wait-foreground', type=int, default=0, metavar='SECONDS',
                        help='wait before sampling for one unobscured foreground window')
    parser.add_argument('--display-id', type=int, help='require the same named display for every observation')
    args = parser.parse_args()
    if args.wait_foreground < 0 or (args.display_id is not None and not 0 < args.display_id < 2**32):
        parser.error('Expected a nonnegative wait and positive UInt32 display ID')
    probe = args.window_probe.resolve()
    report = {'pid': args.pid, 'startedUTC': datetime.datetime.now(datetime.timezone.utc).isoformat(),
              'requestedDisplayID': args.display_id, 'resourceMethod': 'proc_pid_rusage-v4',
              'samples': [], 'status': 'incomplete'}
    with args.output.open('x') as output:
        try:
            # Only retry an initial point before the fixed idle interval starts.
            deadline = time.monotonic() + args.wait_foreground
            preflight = []
            report['preflight'] = preflight
            while True:
                initial = snapshot(probe, args.pid, args.display_id)
                reason = initial.get('reason')
                preflight.append({'utc': initial['before'].get('sampledAt'), 'reason': reason})
                report['initialFootprint'] = initial
                if initial['status'] == 'sampled':
                    break
                remaining = deadline - time.monotonic()
                if not initial.get('retryable') or remaining <= 0:
                    raise ValueError(reason)
                time.sleep(min(1, remaining))

            start = time.monotonic()
            wall_start = time.time()
            for index in range(13):
                if index:
                    time.sleep(max(0, start + index * 5 - time.monotonic()))
                state, reason = visible_window(probe, args.pid, args.display_id)
                sample = {'window': state}
                report['samples'].append(sample)
                if reason:
                    raise ValueError(reason)
                measured = resources(probe, args.pid)
                sample.update(elapsed=time.monotonic() - start, resources=measured)
                if abs(time.time() - wall_start - index * 5) > 2.5:
                    raise ValueError('Observation missed its scheduled wall-clock interval')
                if state['windows'] != initial['after']['windows'] or cohort(measured) != cohort(initial['resources']):
                    raise ValueError('Window geometry, display or process identity changed during the idle cohort')
                if index == 0:
                    first = sample
            elapsed = sample['elapsed'] - first['elapsed']
            cpu = cpu_seconds(first['resources'], measured)
            report.update(durationSeconds=elapsed, treeCpuSeconds=cpu, singleCorePercent=100 * cpu / elapsed)
            terminal = snapshot(probe, args.pid, args.display_id)
            report['terminalFootprint'] = terminal
            if terminal['status'] != 'sampled':
                raise ValueError(terminal['reason'])
            if terminal['before']['windows'] != state['windows'] or cohort(terminal['resources']) != cohort(measured):
                raise ValueError('Terminal footprint differs from the idle measurement cohort')
            report['status'] = 'sampled'
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            report['reason'] = str(error)
        finally:
            json.dump(report, output, indent=2)
    print(report['status'], report.get('reason', ''))
    return int(report['status'] != 'sampled')


if __name__ == '__main__':
    raise SystemExit(main())
