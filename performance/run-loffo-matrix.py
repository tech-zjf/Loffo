#!/usr/bin/env python3
"""Collect the nine Loffo foreground idle workloads for one extracted Release on one Mac."""
import argparse
import fcntl
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from reading_fixture import clean_environment, fixture_metadata, measurement_environment, verify_bundle_integrity
from reading_matrix import MODES, fixture_identity

HERE = Path(__file__).resolve().parent
CONFIGURATIONS = ('single', 'fiveShared', 'fiveDistinct')
# Keep these in sync with WorkspaceView's product minimum and default split width.
MINIMUM_WINDOW_SIZE = (720, 540)
MINIMUM_SPLIT_WINDOW_WIDTH = 1041


def write_json(path, value):
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(value, indent=2) + '\n')
    temporary.replace(path)


def layout_fits(width, height, count, minimum_width, minimum_height):
    for columns in range(1, count + 1):
        rows = (count + columns - 1) // columns
        if width / columns >= minimum_width and height / rows >= minimum_height:
            return True
    return False


def selected_display_geometry(output, display_id):
    try:
        displays = json.loads(output)
    except (TypeError, json.JSONDecodeError) as error:
        raise ValueError('Window probe returned invalid display geometry') from error
    if not isinstance(displays, list):
        raise ValueError('Window probe returned invalid display geometry')
    matches = [item for item in displays if isinstance(item, dict) and item.get('id') == display_id]
    if len(matches) != 1:
        raise ValueError(f'Requested display {display_id} is unavailable')
    display = matches[0]
    visible = display.get('visibleFrame')
    if (display.get('awake') is not True or not isinstance(visible, list) or len(visible) != 4
            or not all(isinstance(value, (int, float)) for value in visible)
            or visible[2] <= 0 or visible[3] <= 0):
        raise ValueError(f'Requested display {display_id} has no usable visible frame')
    return visible[2], visible[3]


def require_five_window_capacity(width, height):
    for mode in MODES:
        minimum_width = (MINIMUM_SPLIT_WINDOW_WIDTH if mode == 'side-by-side'
                         else MINIMUM_WINDOW_SIZE[0])
        if not layout_fits(width, height, 5, minimum_width, MINIMUM_WINDOW_SIZE[1]):
            raise ValueError(
                f'The selected display visible area ({width:g} × {height:g} pt) cannot fit five unobstructed '
                f'{mode} windows at minimum size ({minimum_width} × {MINIMUM_WINDOW_SIZE[1]} pt); '
                'no benchmark app was launched. Use the separate cohort diagnostic for small-screen resource data.')


def fixtures_for(output, env):
    directory = output / 'fixtures'
    directory.mkdir(exist_ok=True)
    roots = []
    for i in range(5):
        root = directory / f'variant-{i}'
        if not root.exists():
            result = subprocess.check_output(
                [sys.executable, HERE / 'generate-standard.py', '--variant', str(i)],
                env=dict(env, TMPDIR=str(directory)), text=True, timeout=120)
            generated = Path(json.loads(result)['root']).resolve(strict=True)
            if generated.parent != directory or not generated.name.startswith('loffo-standard-'):
                raise ValueError('Fixture generator returned an unexpected directory')
            generated.rename(root)
        fixture = fixture_metadata(root, env)
        if fixture['brand'] != f'Lof{i:02d}':
            raise ValueError(f'Fixture {i} has unexpected contents')
        roots.append(fixture)
    return roots


def audit(attempts, candidate, fixtures, conditions, required=None):
    result = subprocess.run([sys.executable, HERE / 'summarize-reading-idle.py', attempts,
                             '--candidate-matrix', candidate], text=True, stdout=subprocess.PIPE)
    if result.returncode not in (0, 1):
        raise ValueError('Candidate audit failed')
    report = json.loads(result.stdout)
    matrix = report['candidateMatrix']
    if matrix['binarySHA256'] != candidate or (result.returncode == 0) != matrix['complete']:
        raise ValueError('Candidate audit returned an inconsistent result')
    write_json(attempts.parent / 'matrix.json', report)
    # A private run directory is bound to a single environment and five fixture identities.
    sessions = matrix['sessions']
    if len(sessions) > 1 or any(len(s[key]) > 1 for s in sessions for key in
                                 ('singleAndSharedFixtures', 'fiveDistinctFixtures')):
        raise ValueError('The archive contains multiple sessions or fixture families. Inspect matrix.json.')
    cells = {}
    found = False
    for session in sessions:
        for family in session['singleAndSharedFixtures'] + session['fiveDistinctFixtures']:
            for cell in family['cells']:
                config, mode = cell['configuration'], cell['mode']
                cells[config, mode] = cell['bestMatchingRounds']
                expected = fixtures if config == 'fiveDistinct' else fixtures[:1]
                for index in cell['groupIndices']:
                    group = report['groups'][index]
                    windows = group['windows']
                    documents = group.get('documents', [window['document'] for window in windows])
                    if (not conditions or group['environment'] != conditions['environment']
                            or any(w['id'] != conditions['displayID'] for w in windows)
                            or {fixture_identity(document) for document in documents} !=
                            {fixture_identity(f) for f in expected}):
                        raise ValueError('Existing trials differ from the bound session or fixtures. Inspect matrix.json.')
                    if required:
                        trial, requested_config, requested_mode = required
                        if (config, mode) == (requested_config, requested_mode):
                            found |= any(r['trial'] == str(trial) for r in group['runs']['loffo'])
    if required and not found:
        raise ValueError(f'Trial did not qualify for its requested cell: {required[0]}. Inspect matrix.json.')
    return matrix, cells


def collect_missing(matrix, counts, launch):
    rounds = matrix['roundsPerCell']
    # Exercise the most demanding layout first and keep previously accepted rounds.
    for repeat in range(1, rounds + 1):
        for mode in reversed(MODES):
            for config in reversed(CONFIGURATIONS):
                if counts.get((config, mode), 0) < repeat:
                    matrix, counts = launch(config, mode)
    if matrix['missingRounds'] == 0 and not matrix['complete']:
        for _ in range(rounds):
            for config in ('single', 'fiveShared'):
                matrix, counts = launch(config, 'reading')
                if matrix['complete']:
                    return
    if not matrix['complete']:
        raise ValueError('Read matrix.json for missing matching rounds or a missing reading footprint control.')


def collect(args):
    exe = args.app / 'Contents/MacOS/Loffo'
    env = clean_environment()
    def verify_candidate():
        if hashlib.sha256(exe.read_bytes()).hexdigest() != args.sha256:
            raise ValueError('The executable differs from the SHA-256 of the accepted archive')
    verify_candidate()
    verify_bundle_integrity(args.app, env)
    attempts = args.output / 'attempts'
    attempts.mkdir(exist_ok=True)
    binding = args.output / 'candidate.json'
    bound = json.loads(binding.read_text()) if binding.exists() else None
    if bound and bound['binarySHA256'] != args.sha256:
        raise ValueError('Candidate changed. Use a new output directory.')
    fixtures = fixtures_for(args.output, env)
    roots = [f['root'] for f in fixtures]
    identity = dict(binarySHA256=args.sha256, fixtures=fixtures)
    if bound is not None and bound != identity:
        raise ValueError('Candidate or fixtures changed. Use a new output directory.')
    if bound is None:
        write_json(binding, identity)
    session = args.output / 'session.json'
    stored = json.loads(session.read_text()) if session.exists() else None
    if stored and args.display_id is not None and args.display_id != stored['displayID']:
        raise ValueError('Display differs from the recorded session. Use a new output directory.')
    matrix, counts = audit(attempts, args.sha256, fixtures, stored)
    if matrix['complete']:
        return
    environment = measurement_environment()
    if environment['powerSource'] != 'AC Power':
        raise ValueError('Prepared fixtures. Connect AC power to collect foreground measurements.')
    def check_console():
        if subprocess.check_output([args.window_probe, '--session'], text=True, timeout=5).strip() != 'available':
            raise ValueError('Foreground console unavailable. Prepared fixtures and prior trials are retained.')
    check_console()
    displays = json.loads(subprocess.check_output(
        [args.window_probe, '--display-geometry'], text=True, timeout=5))
    if not isinstance(displays, list):
        raise ValueError('Window probe returned invalid display geometry')
    awake = [item['id'] for item in displays
             if isinstance(item, dict) and item.get('awake') is True and isinstance(item.get('id'), int)]
    display = stored['displayID'] if stored else args.display_id
    if display is None and len(awake) == 1:
        display = awake[0]
    if display not in awake:
        raise ValueError(f'Select an awake display with --display-id. Available IDs: {awake}')
    width, height = selected_display_geometry(json.dumps(displays), display)
    require_five_window_capacity(width, height)
    conditions = dict(environment=environment, displayID=display)
    if stored and stored != conditions:
        raise ValueError('Boot session, hardware, power or display changed. Use a new output directory.')
    if stored is None:
        write_json(session, conditions)

    def launch(config, mode):
        verify_candidate()
        check_console()
        if measurement_environment() != environment:
            raise ValueError('Measurement conditions changed between launches')
        trial = Path(tempfile.mkdtemp(prefix=f'{config}-{mode}-', dir=attempts)) / 'run'
        projects = roots if config == 'fiveDistinct' else [roots[0]] * (5 if config == 'fiveShared' else 1)
        command = [sys.executable, HERE / 'run-loffo-reading.py', projects[0], trial,
                   '--mode', mode, '--window-probe', args.window_probe, '--app', args.app,
                   '--display-id', str(display), '--activate-once']
        if config == 'single':
            command.append('--five-window-cell')
        for project in projects[1:]:
            command.extend(['--additional-project', project])
        result = subprocess.run(command)
        verify_candidate()
        if result.returncode:
            audit(attempts, args.sha256, fixtures, conditions)
            raise ValueError(f'Trial incomplete. Inspect {trial} and resume using the same command.')
        return audit(attempts, args.sha256, fixtures, conditions, (trial, config, mode))

    collect_missing(matrix, counts, launch)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='private directory for the five fixtures, raw trials and matrix.json')
    parser.add_argument('--app', type=Path, required=True, help='extracted Release bundle')
    parser.add_argument('--sha256', required=True, help='executable SHA-256 from the archive receipt')
    parser.add_argument('--window-probe', type=Path, required=True)
    parser.add_argument('--display-id', type=int, help='required when multiple displays are awake')
    args = parser.parse_args()
    args.output = args.output.resolve()
    args.app = args.app.resolve(strict=True)
    args.window_probe = args.window_probe.resolve(strict=True)
    if args.output == args.app or args.app in args.output.parents:
        parser.error('Choose an output directory outside the received app bundle')
    args.output.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (args.output / '.matrix.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.exit(1, 'Another collection is using this output directory.\n')
        try:
            collect(args)
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            parser.exit(1, f'{error}\n')
    print(f'Foreground idle matrix complete. See {args.output / "matrix.json"}')


if __name__ == '__main__':
    main()
