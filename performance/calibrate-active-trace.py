"""Measure sampling blind spots using known, individually awaited Git children on the standard fixture."""
import argparse
from collections import Counter
from contextlib import contextmanager
import ctypes
import hashlib
import json
import math
from pathlib import Path
import selectors
import statistics
import subprocess
import sys
import time

from reading_fixture import clean_environment, fixture_metadata, measurement_environment

GIT = '/usr/bin/git'
OPERATIONS = {'head': ('rev-parse', '--verify', 'HEAD'), 'status': ('status', '--porcelain=v1', '-uno')}


def run_workload(fixture):
    ticks = ctypes.CDLL('/usr/lib/libSystem.B.dylib').mach_absolute_time
    ticks.restype = ctypes.c_uint64
    env = clean_environment()
    if sys.stdin.readline() != 'run\n':
        raise ValueError('missing start signal')
    events = []
    for _ in range(12):
        for name, args in OPERATIONS.items():
            start = ticks()
            with subprocess.Popen([GIT, '--no-optional-locks', '-C', fixture, *args], env=env,
                                  stdout=subprocess.DEVNULL) as git:
                if git.wait() != 0:
                    raise ValueError(f'Git operation failed: {name}')
            events.append(dict(operation=name, pid=git.pid, fromTicks=start, toTicks=ticks()))
    print(json.dumps(events), flush=True)
    sys.stdin.readline()  # Hold the root until the independent recorder has closed its bracket.


@contextmanager
def managed_process(args, **options):
    with subprocess.Popen(args, **options) as child:
        try:
            yield child
        finally:
            if child.poll() is None:
                child.kill()
            child.wait(timeout=5)


def distribution(values):
    return {'median': statistics.median(values), 'p95': sorted(values)[math.ceil(len(values) * .95) - 1],
            'max': max(values)}


def analyze(raw, events, pid):
    header, *samples, end = [json.loads(line) for line in raw.read_text().splitlines()]
    if (header['type'] != 'header' or header['version'] != 1 or header['rootPid'] != pid
            or end['type'] != 'end' or end['rootLost'] or end['valid'] + end['invalid'] != len(samples)):
        raise ValueError('incomplete trace')
    scale = header['numer'] / header['denom']
    valid = [s for s in samples if 'error' not in s]
    if (len(valid) != end['valid'] or not valid or valid[0]['toTicks'] > events[0]['fromTicks']
            or valid[-1]['fromTicks'] < events[-1]['toTicks']):
        raise ValueError('trace did not bracket the complete workload')
    for s in valid:
        members = s['members']
        if (sum(m['footprintBytes'] for m in members) != s['observedTreeBytes']
                or not any(m['pid'] == pid and m['startTicks'] == header['rootStartTicks'] for m in members)):
            raise ValueError('inconsistent tree footprint or root')
    if len({e['pid'] for e in events}) != len(events):
        raise ValueError('reused workload PID within calibration round')
    by_pid = {e['pid']: e for e in events}
    seen = set()
    for s in valid:
        for m in s['members']:
            e = by_pid.get(m['pid'])
            if (e and m['parent'] == pid and e['fromTicks'] <= s['fromTicks']
                    and s['toTicks'] <= e['toTicks']):
                seen.add(m['pid'])
    return dict(seenPids=sorted(seen), valid=end['valid'], invalid=end['invalid'],
                errors=dict(Counter(s['error'] for s in samples if 'error' in s)), skippedSlots=end['skippedSlots'],
                startGapMs=distribution([(b['fromTicks'] - a['fromTicks']) * scale / 1e6
                                         for a, b in zip(samples, samples[1:])]),
                recorderCorePercent=100 * end['recorderCpuNs'] / ((end['toTicks'] - end['fromTicks']) * scale))


def trial(recorder, fixture, output, interval):
    with managed_process([sys.executable, __file__, '--workload', str(fixture)], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, text=True) as root:
        def workload():
            root.stdin.write('run\n')
            root.stdin.flush()
            with selectors.DefaultSelector() as ready:
                ready.register(root.stdout, selectors.EVENT_READ)
                if not ready.select(15):
                    raise ValueError('Git workload timed out')
            return json.loads(root.stdout.readline())

        if interval == 0:
            events = workload()
            trace = None
        else:
            raw = output.with_suffix('.jsonl')
            with raw.open('x') as sink, managed_process([recorder, str(root.pid), str(interval), '4000'],
                                                        stdout=sink) as probe:
                deadline = time.monotonic() + 3
                while True:
                    with raw.open() as stream:
                        if any('"observedTreeBytes"' in line for line in stream):
                            break
                    if probe.poll() is not None or time.monotonic() >= deadline:
                        raise ValueError('no valid initial snapshot')
                    time.sleep(.01)
                events = workload()
                if probe.wait(timeout=6) != 0:
                    raise ValueError('resource recorder failed')
            trace = analyze(raw, events, root.pid)
        root.stdin.close()
        if root.wait(timeout=3) != 0:
            raise ValueError('workload root failed')
        output.write_text(json.dumps(events) + '\n')
        return events, trace


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('recorder', type=Path)
    parser.add_argument('fixture', type=Path)
    parser.add_argument('new_directory', type=Path)
    args = parser.parse_args()
    recorder = args.recorder.resolve(strict=True)
    fixture = fixture_metadata(args.fixture, clean_environment())
    fixture.pop('root')
    env = measurement_environment()
    args.new_directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    rounds = []
    for i, interval in enumerate([0, 5, 20, 5, 20, 0, 20, 0, 5]):
        run = f'round-{i+1:02d}-{interval}ms'
        events, trace = trial(recorder, args.fixture.resolve(), args.new_directory / (run + '.json'), interval)
        rounds.append((run, interval, events, trace))
    with (args.new_directory / 'round-02-5ms.jsonl').open() as raw:
        header = json.loads(raw.readline())
    scale_ms = header['numer'] / header['denom'] / 1e6
    result = dict(fixture=fixture, environment=env, gitVersion=subprocess.check_output([GIT, '--version'], text=True).strip(),
                  recorderSHA256=hashlib.sha256(recorder.read_bytes()).hexdigest(), tickNumer=header['numer'],
                  tickDenom=header['denom'], measures='recorder calibration on Git commands', rounds=[], byInterval={})
    for interval in (0, 5, 20):
        group = [(events, trace) for _, ms, events, trace in rounds if ms == interval]
        group_result = {}
        for name in OPERATIONS:
            records = [(e, trace) for events, trace in group for e in events if e['operation'] == name]
            seen = sum(e['pid'] in t['seenPids'] for e, t in records) if interval else None
            group_result[name] = dict(launched=len(records), observed=seen, launchToWaitMs=distribution(
                [(e['toTicks'] - e['fromTicks']) * scale_ms for e, _ in records]))
        result['byInterval'][interval] = group_result
    for run, interval, _, trace in rounds:
        if trace:
            trace.pop('seenPids')
        result['rounds'].append(dict(run=run, intervalMs=interval, trace=trace))
    report = json.dumps(result, indent=2) + '\n'
    (args.new_directory / 'summary.json').write_text(report)
    print(report, end='')


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--workload':
        run_workload(sys.argv[2])
    else:
        main()
