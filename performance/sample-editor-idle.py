#!/usr/bin/env python3
"""Measure an already verified foreground document in a one- or five-window cohort."""
import argparse
import datetime
import errno
import json
from pathlib import Path
import signal
import subprocess
import time

from reading_windows import foreground_document_number, window_layout


def run(*args):
    return subprocess.check_output(args, text=True, timeout=15, stderr=subprocess.PIPE)


def process_tree(root):
    children = {}
    seen = set()
    for line in run('/bin/ps', '-axo', 'pid=,ppid=').splitlines():
        pid, parent = map(int, line.split())
        seen.add(pid)
        children.setdefault(parent, []).append(pid)
    roots = {root} if isinstance(root, int) else set(root)
    if not roots <= seen:
        raise ValueError('Target PID exited')
    pending = list(roots)
    tree = set()
    while pending:
        pid = pending.pop()
        if pid not in tree:
            tree.add(pid)
            pending.extend(children.get(pid, ()))
    return tree


class ProcessCohortChanged(ValueError):
    pass


def activation_watch_result(events, target_pid):
    if not events or not isinstance(events[0], dict) or events[0].get("type") != "ready":
        raise ValueError("Foreground activation monitor did not become ready")
    initial_pid = events[0].get("frontmostPID")
    if (type(initial_pid) is not int or initial_pid != target_pid
            or not positive_finite(events[0].get("uptimeSeconds"))):
        raise ValueError("Target was not foreground when activation monitoring began")
    activations = []
    last_uptime = events[0]["uptimeSeconds"]
    for event in events[1:]:
        if not isinstance(event, dict) or event.get("type") != "activation" \
                or type(event.get("pid")) is not int:
            raise ValueError("Foreground activation monitor returned an invalid event")
        uptime = event.get("uptimeSeconds")
        if not positive_finite(uptime) or uptime < last_uptime:
            raise ValueError("Foreground activation monitor returned an invalid timestamp")
        last_uptime = uptime
        activations.append({"pid": event["pid"], "uptimeSeconds": event["uptimeSeconds"]})
    other_pids = sorted({event["pid"] for event in activations if event["pid"] != target_pid})
    return {
        "status": "verified" if not other_pids else "foreground-changed",
        "targetPID": target_pid,
        "initialForegroundPID": initial_pid,
        "events": activations,
        **({"otherForegroundPIDs": other_pids} if other_pids else {}),
    }


def positive_finite(value):
    return type(value) in (int, float) and value > 0 and value < float("inf")


def terminate_activation_watch(process):
    if process.poll() is None:
        process.terminate()
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
        raise ValueError("Foreground activation monitor required a forced stop")


def start_activation_watch(probe, output, target_pid):
    with output.open("x") as stream:
        process = subprocess.Popen([str(probe), "--watch-activations"], stdout=stream, stderr=subprocess.DEVNULL)
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise ValueError("Foreground activation monitor exited before becoming ready")
        try:
            raw = output.read_text(encoding="utf-8")
            lines = raw.splitlines()
        except OSError:
            raw = ""
            lines = []
        if lines and raw.endswith("\n"):
            try:
                ready = json.loads(lines[0])
            except json.JSONDecodeError as error:
                terminate_activation_watch(process)
                raise ValueError("Foreground activation monitor returned invalid readiness data") from error
            if (not isinstance(ready, dict) or ready.get("type") != "ready"
                    or ready.get("frontmostPID") != target_pid):
                terminate_activation_watch(process)
                raise ValueError("Target was not foreground when activation monitoring began")
            return process
        time.sleep(0.01)
    terminate_activation_watch(process)
    raise ValueError("Foreground activation monitor did not become ready")


def stop_activation_watch(process, output, target_pid):
    was_running = process.poll() is None
    terminate_activation_watch(process)
    if not was_running or process.returncode != -signal.SIGTERM:
        raise ValueError("Foreground activation monitor exited before the interval completed")
    try:
        events = [json.loads(line) for line in output.read_text(encoding="utf-8").splitlines()]
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError("Foreground activation monitor log is incomplete") from error
    return activation_watch_result(events, target_pid)


def resources(probe, pid):
    before = process_tree(pid)
    batch = json.loads(run(str(probe), '--process-usage', *(str(member) for member in sorted(before))))
    after = process_tree(pid)
    failures = batch['failures']
    exits = [failure['pid'] for failure in failures
             if failure['exited'] or failure.get('error') == errno.ESRCH]
    required = {pid} if isinstance(pid, int) else set(pid)
    if required.intersection(exits):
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


def visibility_issue(state, display_id=None, document_numbers=None, *, frontmost=True,
                     allow_document_cohort=False):
    try:
        window_layout(state, document_numbers, display_id, require_frontmost=frontmost,
                      allow_document_cohort=allow_document_cohort)
    except ValueError as error:
        return str(error)
    return None


def visible_window(probe, pid, display_id=None, document_numbers=None, companion=None,
                   allow_document_cohort=False):
    state = json.loads(run(str(probe), str(pid)))
    problem = visibility_issue(state, display_id, document_numbers,
                               allow_document_cohort=allow_document_cohort)
    if companion and not problem:
        side = json.loads(run(str(probe), str(companion[0])))
        state['companion'] = side
        problem = visibility_issue(side, display_id, [companion[1]], frontmost=False)
    return state, problem


def geometry(state):
    return state['windows'], state.get('companion', {}).get('windows', [])


def snapshot(probe, pid, display_id=None, document_numbers=None, companion=None,
             allow_document_cohort=False):
    before, reason = visible_window(probe, pid, display_id, document_numbers, companion,
                                    allow_document_cohort)
    result = {'before': before, 'status': 'incomplete'}
    if reason:
        return dict(result, reason=reason, retryable=before['consoleAvailable'])
    try:
        observed = resources(probe, (pid, companion[0]) if companion else pid)
    except ProcessCohortChanged as error:
        return dict(result, reason=str(error), retryable=True)
    after, reason = visible_window(probe, pid, display_id, document_numbers, companion,
                                   allow_document_cohort)
    result.update(after=after, resources=observed)
    if reason or geometry(before) != geometry(after):
        return dict(result, reason=reason or 'Window geometry changed during resource capture',
                    retryable=after['consoleAvailable'])
    return dict(result, status='sampled', summedFootprintBytes=observed['summedFootprintBytes'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('pid', type=int)
    parser.add_argument('window_probe', type=Path, help='compiled performance/window-state.swift')
    parser.add_argument('output', type=Path, help='new JSON file; includes incomplete trials')
    parser.add_argument('--document-window', action='append', type=int,
                        help='WindowServer number of each verified document, from native or operator evidence')
    parser.add_argument('--allow-document-cohort', action='store_true',
                        help='allow only the requested target document windows to overlap each other')
    parser.add_argument('--beside', metavar=('BACKGROUND_PID', 'DOCUMENT_WINDOW'), type=int, nargs=2,
                        help='also verify the existing IDE window and measure both complete process trees')
    parser.add_argument('--wait-foreground', type=int, default=0, metavar='SECONDS',
                        help='wait before sampling for one unobscured foreground window')
    parser.add_argument('--display-id', type=int, help='require the same named display for every observation')
    args = parser.parse_args()
    if args.wait_foreground < 0 or (args.display_id is not None and not 0 < args.display_id < 2**32):
        parser.error('Expected a nonnegative wait and positive UInt32 display ID')
    if args.beside and (min(args.beside) <= 0 or args.beside[0] == args.pid or not args.document_window):
        parser.error('--beside requires a distinct positive PID, its document window and --document-window')
    probe = args.window_probe.resolve()
    if args.allow_document_cohort and (not args.document_window or len(args.document_window) != 5):
        parser.error('--allow-document-cohort requires exactly five verified document windows')
    requested_count = len(args.document_window) if args.document_window else 1
    window_policy = ('foreground-document-cohort' if args.allow_document_cohort else
                     'five-visible-unobstructed' if requested_count == 5 else 'single-unobstructed')
    report = {'pid': args.pid, 'startedUTC': datetime.datetime.now(datetime.timezone.utc).isoformat(),
              'requestedDisplayID': args.display_id, 'resourceMethod': 'proc_pid_rusage-v4',
              'windowPolicy': window_policy,
              'samples': [], 'status': 'incomplete'}
    if args.beside:
        report['companionPID'], report['companionWindowNumber'] = args.beside
    activation_watcher = None
    with args.output.open('x') as output:
        try:
            # Only retry an initial point before the fixed idle interval starts.
            deadline = time.monotonic() + args.wait_foreground
            preflight = []
            report['preflight'] = preflight
            while True:
                initial = snapshot(probe, args.pid, args.display_id, args.document_window, args.beside,
                                   args.allow_document_cohort)
                reason = initial.get('reason')
                preflight.append({'utc': initial['before'].get('sampledAt'), 'reason': reason})
                report['initialFootprint'] = initial
                if initial['status'] == 'sampled':
                    break
                remaining = deadline - time.monotonic()
                if not initial.get('retryable') or remaining <= 0:
                    raise ValueError(reason)
                time.sleep(min(1, remaining))

            activation_watcher = start_activation_watch(
                probe, args.output.with_name('foreground-activations.jsonl'), args.pid)
            start = time.monotonic()
            observed_documents = args.document_window or [
                window['number'] for window in initial['after']['windows']]
            foreground_number = foreground_document_number(initial['after'], observed_documents)
            report['foregroundDocumentWindowNumber'] = foreground_number
            wall_start = time.time()
            for index in range(13):
                if index:
                    time.sleep(max(0, start + index * 5 - time.monotonic()))
                state, reason = visible_window(probe, args.pid, args.display_id, args.document_window,
                                               args.beside, args.allow_document_cohort)
                sample = {'window': state}
                report['samples'].append(sample)
                if reason:
                    raise ValueError(reason)
                if foreground_document_number(state, observed_documents) != foreground_number:
                    raise ValueError('Foreground document changed during the idle cohort')
                sample['foregroundDocumentWindowNumber'] = foreground_number
                measured = resources(probe, (args.pid, args.beside[0]) if args.beside else args.pid)
                sample.update(elapsed=time.monotonic() - start, resources=measured)
                if abs(time.time() - wall_start - index * 5) > 2.5:
                    raise ValueError('Observation missed its scheduled wall-clock interval')
                if geometry(state) != geometry(initial['after']) or cohort(measured) != cohort(initial['resources']):
                    raise ValueError('Window geometry, display or process identity changed during the idle cohort')
                if index == 0:
                    first = sample
            elapsed = sample['elapsed'] - first['elapsed']
            cpu = cpu_seconds(first['resources'], measured)
            report.update(durationSeconds=elapsed, treeCpuSeconds=cpu, singleCorePercent=100 * cpu / elapsed)
            terminal = snapshot(probe, args.pid, args.display_id, args.document_window, args.beside,
                                args.allow_document_cohort)
            report['terminalFootprint'] = terminal
            if terminal['status'] != 'sampled':
                raise ValueError(terminal['reason'])
            if geometry(terminal['before']) != geometry(state) or cohort(terminal['resources']) != cohort(measured):
                raise ValueError('Terminal footprint differs from the idle measurement cohort')
            if foreground_document_number(terminal['before'], observed_documents) != foreground_number:
                raise ValueError('Foreground document changed at the terminal footprint')
            activation = stop_activation_watch(
                activation_watcher, args.output.with_name('foreground-activations.jsonl'), args.pid)
            activation_watcher = None
            report['activationWatch'] = activation
            if activation['status'] != 'verified':
                raise ValueError('Another application became foreground during the idle cohort')
            report['status'] = 'sampled'
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            report['reason'] = str(error)
        finally:
            if activation_watcher is not None:
                try:
                    report['activationWatch'] = stop_activation_watch(
                        activation_watcher, args.output.with_name('foreground-activations.jsonl'), args.pid)
                    if report['activationWatch']['status'] != 'verified':
                        report['status'] = 'incomplete'
                        report.setdefault('reason', 'Another application became foreground during the idle cohort')
                except (ValueError, OSError, subprocess.SubprocessError) as error:
                    report['status'] = 'incomplete'
                    report.setdefault('reason', str(error))
            json.dump(report, output, indent=2)
    print(report['status'], report.get('reason', ''))
    return int(report['status'] != 'sampled')


if __name__ == '__main__':
    raise SystemExit(main())
