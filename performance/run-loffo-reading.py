#!/usr/bin/env python3
"""Run one fresh-process Release reading trial on the standard Git fixture."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import time

from reading_fixture import activate_window, clean_environment, document_evidence, measurement_environment, read_fixtures, settle


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('project', type=Path, help='standard fixture, may be a directory symlink')
    parser.add_argument('output', type=Path, help='new, private trial directory')
    parser.add_argument('--additional-project', type=Path, action='append', default=[],
                        help='repeat four times for five shared- or distinct-repository windows')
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
    probe = args.window_probe.resolve(strict=True)
    if subprocess.check_output([probe, '--session'], text=True).strip() != 'available':
        raise SystemExit('Skipped: the console is unavailable or the main display is asleep')
    app = args.app.resolve(strict=True)
    executable = app / 'Contents/MacOS/Loffo'
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    env = clean_environment()
    subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', app], check=True, env=env)
    project = args.project.absolute()
    projects = [project, *[p.absolute() for p in args.additional_project]]
    fixtures = read_fixtures(projects, env)
    environment = measurement_environment()
    output = args.output.resolve()
    output.mkdir(mode=0o700, parents=False, exist_ok=False)
    native_path = output / 'native.json'
    summary = dict(fixtures=fixtures, environment=environment, status='incomplete',
                   version=info['CFBundleShortVersionString'],
                   binarySHA256=hashlib.sha256(executable.read_bytes()).hexdigest(),
                   requestedDisplayID=args.display_id, activation='not requested',
                   cacheCondition='fresh application process; OS file cache not cleared')
    layout = ['--benchmark-display', str(args.display_id)] if args.display_id else []
    display_check = ['--display-id', str(args.display_id)] if args.display_id else []
    try:
        with (output / 'app.log').open('w') as log, subprocess.Popen(
            [executable, '-ApplePersistenceIgnoreState', 'YES', *[arg for p in projects for arg in ('--benchmark-project', p)],
             '--benchmark-verify-reading',
             '--file', 'reading.ts', '--benchmark-arrange', '--benchmark-report', native_path, *layout],
            stdout=log, stderr=log, env=env) as process:
            try:
                if args.activate_once:
                    summary['activation'] = activate_window(probe, process)
                deadline = time.monotonic() + 90
                while not native_path.exists():
                    if process.poll() is not None or time.monotonic() >= deadline:
                        raise ValueError('Native readiness report missing')
                    time.sleep(0.25)
                native = json.loads(native_path.read_text())
                windows = document_evidence(native, process.pid, fixtures, native=True)
                if args.display_id and (native.get('arrangementDisplayID') != args.display_id
                                        or native.get('arrangementConfirmed') is not True):
                    raise ValueError('Application did not verify placement on the requested display')
                summary['settledSeconds'] = settle(process)
                subprocess.run([sys.executable, Path(__file__).with_name('sample-editor-idle.py'), str(process.pid),
                                probe, output / 'idle.json', '--wait-foreground', str(args.wait_foreground),
                                *display_check, *[arg for wid in windows for arg in ("--document-window", str(wid))]],
                               env=env, timeout=180 + args.wait_foreground)
                idle = json.loads((output / 'idle.json').read_text())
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
