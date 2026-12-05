#!/usr/bin/env python3
"""Run one fresh-process Release reading or Diff trial on the standard Git fixture."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import signal
import subprocess
import sys

from reading_fixture import (activate_window, await_report, clean_environment, document_evidence,
                             measurement_environment, native_verification_args, read_fixtures,
                             resolve_benchmark_display, settle,
                             verify_bundle_integrity)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('project', type=Path, help='standard fixture, may be a directory symlink')
    parser.add_argument('output', type=Path, help='new, private trial directory')
    parser.add_argument('--additional-project', type=Path, action='append', default=[],
                        help='repeat four times for five shared- or distinct-repository windows')
    parser.add_argument('--five-window-cell', action='store_true',
                        help='place one control window in the first cell of the five-window layout')
    parser.add_argument('--allow-document-cohort', action='store_true',
                        help='small-screen diagnostic: keep five project windows open and stack them at one frame')
    parser.add_argument('--mode', choices=('reading', 'unified', 'side-by-side'), default='reading')
    parser.add_argument('--window-probe', type=Path, required=True)
    parser.add_argument('--app', type=Path, default=Path(__file__).resolve().parents[1] / 'build/Loffo.app')
    parser.add_argument('--activate-once', action='store_true',
                        help='request focus once when the first test window appears')
    parser.add_argument('--wait-foreground', type=int, default=0,
                        help='allow this many seconds for the test window to become foreground before sampling')
    parser.add_argument('--display-id', type=int, help='place and verify the window on this display')
    args = parser.parse_args()
    if args.wait_foreground < 0 or (args.display_id is not None and not 0 < args.display_id < 2**32):
        parser.error('Expected a nonnegative wait and positive UInt32 display ID')
    if args.five_window_cell and args.additional_project:
        parser.error('--five-window-cell requires exactly one project window')
    if args.allow_document_cohort and len(args.additional_project) != 4:
        parser.error('--allow-document-cohort requires exactly five project windows')
    requested_display_id = args.display_id
    probe = args.window_probe.resolve(strict=True)
    try:
        args.display_id = resolve_benchmark_display(probe, args.display_id)
    except ValueError as error:
        parser.error(str(error))
    app = args.app.resolve(strict=True)
    executable = app / 'Contents/MacOS/Loffo'
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    env = clean_environment()
    code_integrity = verify_bundle_integrity(app, env)
    project = args.project.absolute()
    projects = [project, *[p.absolute() for p in args.additional_project]]
    fixtures = read_fixtures(projects, env)
    environment = measurement_environment()
    output = args.output.resolve()
    output.mkdir(mode=0o700, parents=False, exist_ok=False)
    native_path = output / 'native.json'
    summary = dict(mode=args.mode, fixtures=fixtures, environment=environment, status='incomplete',
                   version=info['CFBundleShortVersionString'],
                   binarySHA256=hashlib.sha256(executable.read_bytes()).hexdigest(),
                   codeIntegrity=code_integrity,
                   requestedDisplayID=requested_display_id, selectedDisplayID=args.display_id,
                   activation='not requested')
    layout = ['--benchmark-display', str(args.display_id)] if args.display_id else []
    if args.five_window_cell:
        layout.append('--benchmark-five-window-cell')
    if args.allow_document_cohort:
        layout.append('--benchmark-document-cohort')
    display_check = ['--display-id', str(args.display_id)] if args.display_id else []
    verification = native_verification_args(args.mode)
    try:
        if subprocess.check_output([probe, '--session'], text=True, timeout=5).strip() != 'available':
            raise ValueError('The console is unavailable or the main display is asleep')
        with (output / 'app.log').open('w') as log, subprocess.Popen(
            [executable, '-ApplePersistenceIgnoreState', 'YES', *[arg for p in projects for arg in ('--benchmark-project', p)],
             *verification, '--benchmark-activate',
             '--file', 'reading.ts', '--benchmark-arrange', '--benchmark-report', native_path, *layout],
            stdout=log, stderr=log, env=env) as process:
            try:
                summary['cacheCondition'] = 'fresh application process; OS file cache not cleared'
                if args.activate_once:
                    summary['activation'] = activate_window(probe, process)
                native = await_report(native_path, process, 90)
                if native.get('nativePreflightVerified') is False:
                    raise ValueError(f"{native.get('note', 'Native preflight incomplete')} ({native.get('arrangement')})")
                windows = document_evidence(native, process.pid, fixtures, native=True, mode=args.mode)
                if args.display_id and (native.get('arrangementDisplayID') != args.display_id
                                        or native.get('arrangementConfirmed') is not True):
                    raise ValueError('Application did not verify placement on the requested display')
                if args.five_window_cell and (native.get('layoutSlotCount') != 5
                                              or native.get('arrangementConfirmed') is not True):
                    raise ValueError('Application did not confirm the single-window control in five-window geometry')
                summary['settledSeconds'] = settle(process)
                subprocess.run([sys.executable, Path(__file__).with_name('sample-editor-idle.py'), str(process.pid),
                                probe, output / 'idle.json', '--wait-foreground', str(args.wait_foreground),
                                *display_check,
                                *(('--allow-document-cohort',) if args.allow_document_cohort else ()),
                                *[arg for wid in windows for arg in ("--document-window", str(wid))]],
                               env=env, timeout=180 + args.wait_foreground)
                idle = json.loads((output / 'idle.json').read_text())
                if idle['status'] == 'sampled' and (args.mode != 'reading' or native.get('verifiesViewports') is True):
                    process.send_signal(signal.SIGUSR1)
                    end = await_report(output / 'native-end.json', process, 10)
                    if document_evidence(end, process.pid, fixtures, native=True, mode=args.mode) != windows:
                        raise ValueError('Native documents or viewports changed during sampling')
                summary['status'] = idle['status']
                if 'reason' in idle:
                    summary['reason'] = idle['reason']
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
    except (KeyError, OSError, ValueError, subprocess.SubprocessError) as error:
        summary['reason'] = str(error)
    finally:
        try:
            summary['endEnvironment'] = measurement_environment()
            if summary['endEnvironment'] != environment:
                raise ValueError('Measurement environment changed during the trial')
            if read_fixtures(projects, env) != fixtures:
                raise ValueError('Fixture changed during the trial')
            summary['fixtureRechecked'] = True
        except (KeyError, OSError, ValueError, subprocess.SubprocessError) as error:
            summary.update(status='incomplete', fixtureRechecked=False, cleanupOrFixtureError=str(error))
        (output / 'trial.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(output, summary['status'], summary.get('cleanupOrFixtureError') or summary.get('reason', ''), flush=True)
    return int(summary['status'] != 'sampled')


if __name__ == '__main__':
    raise SystemExit(main())
