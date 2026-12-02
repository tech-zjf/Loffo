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

from reading_fixture import clean_environment, fixture_metadata, verify_loffo_git_model


def verify_native(native, process, fixture):
    if native['pid'] != process.pid or native['windowCount'] != 1 or len(native['models']) != 1:
        raise ValueError('Expected one target process, model and window')
    model = native['models'][0]
    if not (Path(model['project']).resolve() == Path(fixture['root']) and model['listedFiles'] == fixture['tracked']
            and model['selected'] == 'reading.ts' and model['bytes'] == fixture['bytes']
            and model['mode'] == 'reading' and not model['updating'] and not model['error']
            and model['textKit2'] and model['nativeTextMatches'] == 1 and model['syntaxSpans'] == 80000):
        raise ValueError('Native document or workspace did not reach the expected reading state')
    verify_loffo_git_model(model, fixture)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('project', type=Path, help='standard fixture, may be a directory symlink')
    parser.add_argument('output', type=Path, help='new, private trial directory')
    parser.add_argument('--window-probe', type=Path, required=True)
    parser.add_argument('--app', type=Path, default=Path(__file__).resolve().parents[1] / 'build/Loffo.app')
    parser.add_argument('--activate-once', action='store_true',
                        help='request focus once after native content and requested placement are verified')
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
    fixture = fixture_metadata(project, env)
    output = args.output.resolve()
    output.mkdir(mode=0o700, parents=False, exist_ok=False)
    native_path = output / 'native.json'
    summary = dict(fixture=fixture, requestedProject=str(project), status='incomplete',
                   version=info['CFBundleShortVersionString'],
                   binarySHA256=hashlib.sha256(executable.read_bytes()).hexdigest(),
                   osBuild=subprocess.check_output(['/usr/bin/sw_vers', '-buildVersion'], text=True).strip(),
                   requestedDisplayID=args.display_id, activation='not requested',
                   cacheCondition='fresh application process; OS file cache not cleared')
    layout = ['--benchmark-display', str(args.display_id)] if args.display_id else []
    display_check = ['--display-id', str(args.display_id)] if args.display_id else []
    try:
        with (output / 'app.log').open('w') as log, subprocess.Popen(
            [executable, '-ApplePersistenceIgnoreState', 'YES', '--benchmark-project', project,
             '--file', 'reading.ts', '--benchmark-arrange', '--benchmark-report', native_path, *layout],
            stdout=log, stderr=log, env=env) as process:
            try:
                deadline = time.monotonic() + (75 if layout else 65)
                while not native_path.exists():
                    if process.poll() is not None or time.monotonic() >= deadline:
                        raise ValueError('Native readiness report missing')
                    time.sleep(0.25)
                native = json.loads(native_path.read_text())
                verify_native(native, process, fixture)
                if args.display_id and (native.get('arrangementDisplayID') != args.display_id
                                        or native.get('arrangementConfirmed') is not True):
                    raise ValueError('Application did not verify placement on the requested display')
                if args.activate_once:
                    summary['activation'] = subprocess.check_output(
                        [probe, str(process.pid), '--activate-once'], text=True, timeout=5).strip()
                subprocess.run([sys.executable, Path(__file__).with_name('sample-editor-idle.py'), str(process.pid),
                                probe, output / 'idle.json', '--wait-foreground', str(args.wait_foreground),
                                *display_check],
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
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        summary['reason'] = str(error)
    finally:
        try:
            if fixture_metadata(project, env) != fixture:
                raise ValueError('Fixture changed during the trial')
            summary['fixtureRechecked'] = True
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            summary.update(status='incomplete', fixtureRechecked=False, cleanupOrFixtureError=str(error))
        (output / 'trial.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(output, summary['status'], summary.get('cleanupOrFixtureError') or summary.get('reason', ''), flush=True)
    return int(summary['status'] != 'sampled')


if __name__ == '__main__':
    raise SystemExit(main())
