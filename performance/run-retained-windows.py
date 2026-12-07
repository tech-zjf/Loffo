#!/usr/bin/env python3
"""Keep one or four workspace windows alive while closing and reopening the last project ten times."""
import argparse
import hashlib
import json
from pathlib import Path
import signal
import statistics
import subprocess
import time

from reading_fixture import (await_report, clean_environment, document_evidence, fixture_metadata,
                             measurement_environment, native_verification_args, owned_process,
                             verify_bundle_integrity)

QUIESCENT_RESOURCE_KEYS = (
    'processingJobs', 'processingBytes', 'processingQueue', 'readJobs', 'baselineJobs', 'baselineBytes',
    'activeThumbnailBytes', 'activeThumbnailEntries', 'thumbnailResidentBytes', 'thumbnailResidentLeases',
)
RETAINED_TEXT_BUDGET_BYTES = 32 * 1_024 * 1_024
RETAINED_TEXT_RESOURCE_KEYS = (
    'retainedSnapshotBytes', 'retainedBaselineBytes', 'retainedTextBytes',
)


def require_quiescent_resources(resources):
    missing = [key for key in QUIESCENT_RESOURCE_KEYS if key not in resources]
    if missing:
        raise ValueError(f'Native cycle report omits resource counters: {", ".join(missing)}')
    return [key for key in QUIESCENT_RESOURCE_KEYS
            if type(resources[key]) is not int or resources[key] != 0]


def validate_retained_text_budget(resources):
    missing = [key for key in RETAINED_TEXT_RESOURCE_KEYS if key not in resources]
    if missing:
        raise ValueError(f'Native cycle report omits retained text counters: {", ".join(missing)}')
    values = [resources[key] for key in RETAINED_TEXT_RESOURCE_KEYS]
    if any(type(value) is not int or value < 0 for value in values):
        raise ValueError('Native cycle report contains invalid retained text counters')
    snapshot, baseline, total = values
    if snapshot + baseline != total or total > RETAINED_TEXT_BUDGET_BYTES:
        raise ValueError('Native retained text totals disagree or exceed the shared byte budget')


def snapshot(recorder, pid, destination):
    with destination.open('x') as out:
        subprocess.run([recorder, str(pid), '5', '100'], stdout=out, timeout=3, check=True)
    header, *rows, footer = [json.loads(line) for line in destination.read_text().splitlines()]
    valid = [s for s in rows if 'members' in s]
    if (header['rootPid'] != pid or footer['rootLost'] or not valid or len(valid) != footer['valid']
            or len(rows) != len(valid) + footer['invalid']):
        raise ValueError('Incomplete resource snapshot')
    for s in valid:
        if (not any(m['pid'] == pid and m['startTicks'] == header['rootStartTicks'] for m in s['members'])
                or sum(m['footprintBytes'] for m in s['members']) != s['observedTreeBytes']):
            raise ValueError('Resource snapshot contains a different process cohort or footprint')
    return dict(medianTreeBytes=statistics.median(s['observedTreeBytes'] for s in valid),
                lastChildCount=len(valid[-1]['members']) - 1, rootStartTicks=header['rootStartTicks'])


def verified(path, process, fixtures, mode, display_id):
    report = await_report(path, process, 90)
    if report.get('nativePreflightVerified') is not True:
        raise ValueError(report.get('note', 'Native window preflight failed'))
    if display_id is not None and report.get('arrangementDisplayID') != display_id:
        raise ValueError('Native window placement differs from the requested display')
    return report, document_evidence(report, process.pid, fixtures, native=True, mode=mode)


def check_retained(retained, initial, windows, closed):
    if any(windows.get(w) != proof or initial.get(w) != proof for w, proof in retained.items()):
        raise ValueError('A retained window changed identity, document, layout or viewport')
    if closed and windows != retained:
        raise ValueError('Retained document windows differ after close')


def measure(args, fixtures, summary, env):
    output = args.output
    first = output / 'native.json'
    command = [args.app / 'Contents/MacOS/Loffo', '-ApplePersistenceIgnoreState', 'YES', '--file',
               'reading.ts', '--benchmark-arrange', '--benchmark-report', first, '--benchmark-retain-windows',
               '--benchmark-close-after-end-report', *native_verification_args(args.mode)]
    if args.display_id is not None:
        command.extend(['--benchmark-display', str(args.display_id)])
    for fixture in fixtures:
        command.extend(['--benchmark-project', fixture['root']])
    with (output / 'app.log').open('x') as log, owned_process(command, stdout=log, stderr=log, env=env) as app:
        initial, full = verified(first, app, fixtures, args.mode, args.display_id)
        retained = None
        baseline = None
        for step in range(21):
            closed = step % 2 == 0
            app.send_signal(signal.SIGUSR2)
            native, windows = verified(output / f'step-{step:02}.json', app,
                                       fixtures[:-1] if closed else fixtures, args.mode, args.display_id)
            metrics = snapshot(args.recorder, app.pid, output / f'tree-{step:02}.jsonl')
            state = json.loads(subprocess.check_output([args.probe, str(app.pid)], text=True, timeout=5))
            (output / f'windows-{step:02}.json').write_text(json.dumps(state) + '\n')
            current = native['cycleResources']
            validate_retained_text_budget(current)
            if retained is None:
                retained = windows
                baseline = current
            check_retained(retained, full, windows, closed)
            if current['repositorySubscriptions'] != len(windows) or current['fileSubscriptions'] < len(windows):
                summary['issues'].append(f'step {step}: watcher counts do not match live standard workspaces')
            counts = ['fileSubscriptions', 'repositorySubscriptions']
            if closed and any(current[k] != baseline[k] for k in counts):
                summary['issues'].append(f'step {step}: subscriptions differ from first retained baseline')
            if current['closedWindowsVisible']:
                summary['issues'].append(f'step {step}: a closed window remained visible')
            if closed:
                active = require_quiescent_resources(current)
                if active:
                    summary['issues'].append(
                        f'step {step}: transient resources remain at native checkpoint: {", ".join(active)}')
            summary['steps'].append(dict(step=step, retainedOnly=closed, documents=sorted(windows),
                                         consoleAvailable=state['consoleAvailable'], frontmost=state['frontmost'],
                                         resources=current, **metrics))
        # Give AppKit its normal animation and autorelease cycles before checking weak lifetimes.
        settle_started = time.monotonic()
        time.sleep(30)
        summary['finalSettleSeconds'] = time.monotonic() - settle_started
        summary['settledFootprint'] = snapshot(args.recorder, app.pid, output / 'tree-settled.jsonl')
        app.send_signal(signal.SIGUSR1)
        final_report, final = verified(output / 'native-end.json', app, fixtures[:-1], args.mode, args.display_id)
        settled = final_report['cycleResources']
        validate_retained_text_budget(settled)
        summary['settledResources'] = settled
        if any(settled[k] != baseline[k] for k in ('fileSubscriptions', 'repositorySubscriptions')):
            summary['issues'].append('Final subscriptions differ from the retained workspace baseline')
        active = require_quiescent_resources(settled)
        if active:
            summary['issues'].append(
                f'Transient resources remained at the final settled checkpoint: {", ".join(active)}')
        if summary['settledFootprint']['lastChildCount']:
            summary['issues'].append('Child process present at the final settled checkpoint')
        if any(settled[k] for k in ('closedModelsAlive', 'closedWindowsAlive')):
            summary['issues'].append('Closed models or native windows still alive after final settling interval')
        if retained != final or app.wait(timeout=15) != 0:
            raise ValueError('Remaining windows failed final document verification or normal exit')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    parser.add_argument('projects', type=Path, nargs='+', help='two or five ordered shared or distinct roots')
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--mode', choices=('reading', 'unified', 'side-by-side'), required=True)
    parser.add_argument('--recorder', type=Path, required=True)
    parser.add_argument('--probe', type=Path, required=True)
    parser.add_argument('--display-id', type=int, help='place the complete trial on this display')
    args = parser.parse_args()
    if args.display_id is not None and not 0 < args.display_id < 2**32:
        parser.error('Expected a positive UInt32 display ID')
    projects = [p.resolve(strict=True) for p in args.projects]
    if len(projects) not in (2, 5) or len(set(projects)) not in (1, len(projects)):
        parser.error('Choose two or five windows with one shared root or all distinct roots')
    env = clean_environment()
    fixtures = {p: fixture_metadata(p, env) for p in set(projects)}
    args.output = args.output.resolve()
    args.app = args.app.resolve(strict=True)
    code_integrity = verify_bundle_integrity(args.app, env)
    exe = args.app / 'Contents/MacOS/Loffo'
    summary = dict(status='incomplete', mode=args.mode, fixtures=[fixtures[p] for p in projects],
                   binarySHA256=hashlib.sha256(exe.read_bytes()).hexdigest(), environment=measurement_environment(),
                   codeIntegrity=code_integrity, requestedDisplayID=args.display_id, steps=[], issues=[])
    args.output.mkdir(mode=0o700, exist_ok=False)
    try:
        measure(args, summary['fixtures'], summary, env)
        if ({p: fixture_metadata(p, env) for p in set(projects)} != fixtures
                or measurement_environment() != summary['environment']
                or hashlib.sha256(exe.read_bytes()).hexdigest() != summary['binarySHA256']):
            raise ValueError('Workload, environment or binary changed during trial')
        summary['status'] = 'resource-discrepancy' if summary['issues'] else 'ten-retained-cycles'
    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        summary['reason'] = str(error)
    finally:
        (args.output / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(args.output.name, summary['status'], summary.get('reason', ''), flush=True)
    return int(summary['status'] != 'ten-retained-cycles')


if __name__ == '__main__':
    raise SystemExit(main())
