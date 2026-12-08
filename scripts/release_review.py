"""Exercise the extracted Release with an external save in a disposable Git worktree."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

from review_receipt import ReviewInterrupted, ReviewReceipt, saved_observation

PERFORMANCE = Path(__file__).resolve().parents[1] / 'performance'
sys.path.insert(0, str(PERFORMANCE))
from reading_fixture import (await_report, clean_environment, document_evidence, fixture_metadata,
                             native_verification_args, owned_process, unified_fixture_digest)


def unified_review_digest(project, env):
    # Loffo displays a blank heading and the old, new and context lines of each Git hunk.
    diff = subprocess.check_output(
        ['/usr/bin/git', '--no-optional-locks', '-C', project, 'diff', '--no-ext-diff', '--no-textconv',
         '--no-color', '--unified=3', 'HEAD', '--', 'reading.ts'], env=env, timeout=30)
    digest = hashlib.sha256()
    hunks = 0
    for line in diff.splitlines(keepends=True):
        if line.startswith(b'@@ '):
            hunks += 1
            digest.update(b'\n')
        elif hunks:
            if line[:1] not in (b' ', b'-', b'+') or not line.endswith(b'\n'):
                raise ValueError('Unexpected Git patch line in the text review fixture.')
            digest.update(line[1:])
    if hunks != 100:
        raise ValueError('Expected 100 Git hunks for the initial review.')
    return digest.hexdigest()


def built_in_display(probe):
    displays = json.loads(subprocess.check_output([probe, '--display-geometry'], text=True, timeout=5))
    ids = [d['id'] for d in displays if d.get('builtIn') is True and d.get('awake') is True
           and d.get('mirrored') is False]
    if len(ids) != 1:
        raise ValueError('The local review needs one awake, unmirrored built-in display.')
    return ids[0]


def check_review(app, *, built_in_only=False, receipt=None):
    with tempfile.TemporaryDirectory(prefix='loffo-release-review-') as work:
        directory = Path(work).resolve()
        env = clean_environment()
        env.update(TMPDIR=str(directory), GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null')
        generated = subprocess.check_output([sys.executable, PERFORMANCE / 'generate-standard.py'],
                                            env=env, text=True, timeout=120)
        project = Path(json.loads(generated)['root']).resolve(strict=True)
        if project.parent != directory:
            raise ValueError('Expected a disposable repository under the review directory.')
        fixture = fixture_metadata(project, env)
        source = project / 'reading.ts'
        original = source.read_bytes()
        # Change one existing hunk, preserving the independent first-visible-line proof.
        marker = b'Loffo updated 00204'
        if original.count(marker) != 1:
            raise ValueError('Expected one editable fixture line.')
        probe = directory / 'window-state'
        subprocess.run(['/usr/bin/xcrun', 'swiftc', PERFORMANCE / 'window-state.swift', '-o', probe],
                       check=True, timeout=90)
        session = subprocess.check_output([probe, '--session'], text=True, timeout=10).strip()
        if session not in ('available', 'unavailable'):
            raise ValueError('Unknown console state from the window probe.')
        if built_in_only and session != 'available':
            raise ValueError('A local foreground review requires an available desktop.')
        display_id = built_in_display(probe) if built_in_only else None
        first = original.replace(marker, b'Loffo initial 00204')
        first_digest = hashlib.sha256(first).hexdigest()
        source.write_bytes(first)
        index = project / '.git/index'
        refs_command = ['/usr/bin/git', '--no-optional-locks', '-C', project, 'show-ref', '--head']
        def git_state():
            return index.read_bytes(), subprocess.check_output(refs_command, env=env, timeout=10)

        initial_git = git_state()
        report_path = directory / 'review.json'
        mode = 'side-by-side' if session == 'available' else 'unified'
        first_unified = unified_review_digest(project, env) if mode == 'unified' else None
        command = [app / 'Contents/MacOS/Loffo', '-ApplePersistenceIgnoreState', 'YES',
                   '--benchmark-project', project, '--file', 'reading.ts', *native_verification_args(mode),
                   '--benchmark-mark-reviewed', '--benchmark-report', report_path]
        if display_id is not None:
            command.extend(['--benchmark-arrange', '--benchmark-display', str(display_id)])
        elif session == 'available':
            command.append('--benchmark-activate')
        with owned_process(command, cwd=directory, env=env, stdout=sys.stderr) as process:
            first_report = await_report(report_path, process, timeout=90)
            if receipt is not None:
                receipt.update(phase='initial', lastNativePhase='initial', lastNativeReport=first_report,
                               pid=process.pid, displayID=display_id)
            windows = document_evidence(first_report, process.pid, [dict(fixture, sha256=first_digest)],
                                        native=True, mode=mode, unified_sha256=first_unified)
            number, = windows
            if display_id is not None and first_report.get('arrangementDisplayID') != display_id:
                raise ValueError('The original window was not placed on the requested built-in display.')
            if not review_mark_matches(first_report['models'][0], reviewed=True):
                raise ValueError('The review shortcut did not mark the selected file in this window.')
            result = dict(path='reading.ts', mode=mode, pid=process.pid, windowNumber=number,
                          displayID=first_report.get('arrangementDisplayID'), changedFiles=fixture['changed'],
                          hunks=first_report['models'][0]['comparison']['hunks'],
                          baseSHA256=fixture['baseSHA256'], initialWorkingSHA256=first_digest,
                          markReviewed=dict(status='verified', input='window-key-equivalent',
                                            sidebarReviewed=True, unchangedVersionRevalidated=True))
            if receipt is not None:
                receipt.update(windowNumber=number, initialMarkReviewed=result['markReviewed'])
            if source.read_bytes() != first or git_state() != initial_git:
                raise ValueError('The initial review changed the selected file or Git metadata.')
            saved = directory / 'editor-save.ts'
            saved.write_bytes(original)
            foreground = session == 'available'
            if foreground:
                save_while_away(probe, process, number, saved, source, display_id=display_id)
            else:
                os.replace(saved, source)
            if foreground and receipt is not None:
                receipt.update(phase='returned', returnedToForeground=True,
                               focus=dict(source='windowServer', active=True, foregroundSource='target', windowVisible=True))

            def confirm_focus():
                require_window_phase(probe, process, number, hidden=False, display_id=display_id,
                                     after_return=True, receipt=receipt)

            update = verify_saved_window(directory / 'review-end.json', process, fixture, number, mode=mode,
                                         require_foreground=foreground, receipt=receipt,
                                         confirm_focus=confirm_focus if foreground else None)
            if foreground:
                confirm_focus()
            result['sameWindowUpdate'] = update
            result['externalSave'] = (dict(update, savedWhileAppHidden=True, returnedToForeground=True)
                                      if foreground else dict(status='unverified', reason='Console unavailable'))
        if fixture_metadata(project, env) != fixture or git_state() != initial_git:
            raise ValueError('The review changed the fixture or Git metadata.')
        result['refsAndIndexUnchanged'] = True
        return result


def review_mark_matches(row, *, reviewed):
    state = row.get('reviewMark')
    return (isinstance(state, dict) and state.get('shortcutHandled') is True and state.get('revalidationRequested') is True
            and state.get('canReview') is True
            and state.get('reviewed') is reviewed and state.get('sidebarReviewed') is reviewed)


def require_window_phase(probe, process, number, *, hidden, wait=False, display_id=None, require_frontmost=True,
                         after_return=False, receipt=None):
    deadline = time.monotonic() + 10
    state = {}
    while process.poll() is None:
        state = json.loads(subprocess.check_output([probe, str(process.pid)], text=True, timeout=5))
        if state['pid'] != process.pid or state['consoleAvailable'] is not True:
            raise ValueError('Console or target process changed during the external save check.')
        window = next((w for w in state['windows'] if w['number'] == number), None)
        if window is not None and display_id is not None:
            displays = window['displays']
            if (len(displays) != 1 or displays[0]['id'] != display_id or displays[0].get('mirrored') is not False
                    or not displays[0].get('containsWindow') or not displays[0]['awake']):
                raise ValueError('The review window left the awake, unmirrored built-in display.')
        if after_return:
            source = state.get('foregroundSource')
            active = state.get('frontmost') if source in (
                'target', 'automation-host', 'system', 'another-application') else None
            focus = dict(source='windowServer', active=active, foregroundSource=source, windowVisible=window is not None)
            if receipt is not None:
                receipt.update(focus=focus)
            if active is False:
                raise ReviewInterrupted(f'Window {number} lost focus after returning to the foreground.')
        if hidden:
            if state.get('applicationHidden') is True and state['frontmost'] is False and window is None:
                return
        elif (state.get('applicationHidden') is False and (state['frontmost'] is True or not require_frontmost) and window
              and any(d['awake'] for d in window['displays'])):
            return
        if not wait or time.monotonic() >= deadline:
            break
        time.sleep(0.1)
    phase = 'hidden during the save' if hidden else 'back in the foreground on an awake display'
    observed = {key: state.get(key) for key in ('applicationHidden', 'foregroundSource', 'mainDisplayAwake')}
    visible = [w['number'] for w in state.get('windows', [])]
    raise ValueError(f'Could not confirm window {number} was {phase}. Last observation: {observed}, windows={visible}.')


def save_while_away(probe, process, number, saved, source, *, display_id=None):
    def request(action, *, hidden):
        result = subprocess.check_output([probe, str(process.pid), action], text=True, timeout=5).strip()
        if result not in ('requested', 'declined'):
            raise ValueError(f'Unknown response to {action}: {result!r}.')
        try:
            require_window_phase(probe, process, number, hidden=hidden, wait=True, display_id=display_id)
        except ValueError as exc:
            raise ValueError(f'{exc} ({action} returned {result} for PID {process.pid}, window {number}.)') from exc

    if display_id is not None:
        require_window_phase(probe, process, number, hidden=False, display_id=display_id, require_frontmost=False)
    request('--activate-once', hidden=False)
    request('--hide-once', hidden=True)
    os.replace(saved, source)
    require_window_phase(probe, process, number, hidden=True)
    if display_id is not None and built_in_display(probe) != display_id:
        raise ValueError('Built-in display changed while the review app was hidden.')
    request('--restore-once', hidden=False)


def verify_saved_window(end_path, process, fixture, number, *, mode, require_foreground, receipt=None, confirm_focus=None):
    expected = ([unified_fixture_digest(fixture['brand'])] if mode == 'unified'
                else [fixture['baseSHA256'], fixture['sha256']])
    # Ask this process for a snapshot. The signal neither refreshes nor selects a file.
    # An event can still be in flight. Only the final exact native text passes.
    deadline = time.monotonic() + 30
    report = {}
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            if (not require_foreground and process.poll() is None
                    and observed_occluded_invalidation(report, process.pid, fixture, number, mode)):
                return dict(status='unverified', reason='Original window occluded; new native Diff not confirmed',
                            sameWindow=True, reviewMarkCleared=True)
            if confirm_focus and process.poll() is None:
                confirm_focus()
            rows = report.get('models', [])
            row = rows[0] if len(rows) == 1 else {}
            observed = dict(window=row.get('windowNumber'), appActive=report.get('appActive'),
                            unoccludedWindows=report.get('unoccludedWindows'),
                            nativePreflightVerified=report.get('nativePreflightVerified'),
                            textMatches=row.get('comparison', {}).get('nativeTextSHA256') == expected,
                            reviewMark=row.get('reviewMark'))
            raise ValueError(f'The selected Diff and review mark did not settle in window {number}. Last observation: {observed}.')
        process.send_signal(signal.SIGUSR1)
        try:
            report = await_report(end_path, process, timeout=max(1, remaining))
        except ValueError:
            if confirm_focus and not end_path.exists() and process.poll() is None:
                confirm_focus()
            raise
        if receipt is not None:
            receipt.update(phase='afterSave', lastNativePhase='afterSave', lastNativeReport=report,
                           **saved_observation(report, process.pid, number, fixture, mode, expected))
        end_path.unlink()
        if require_foreground and report.get('pid') == process.pid and report.get('appActive') is False:
            raise ReviewInterrupted(f'Window {number} lost focus after returning to the foreground.')
        rows = report.get('models', [])
        foreground = report.get('appActive') is True and report.get('unoccludedWindows') == 1
        if (report.get('nativePreflightVerified') and (foreground or not require_foreground)
                and len(rows) == 1):
            row = rows[0]
            if row.get('comparison', {}).get('nativeTextSHA256') == expected and review_mark_matches(row, reviewed=False):
                final = document_evidence(report, process.pid, [fixture], native=True, mode=mode)
                if set(final) != {number}:
                    raise ValueError('The review moved to a different window after the edit.')
                return dict(status='verified', sameWindow=True, workingSHA256=fixture['sha256'],
                            reviewMarkCleared=True, readyToReviewAgain=True)
        time.sleep(0.25)


def observed_occluded_invalidation(report, pid, fixture, number, mode):
    # Background work can wait for visibility. A partial receipt still needs evidence of
    # the original monitored selection, its invalidated mark, and an actual occluded window.
    rows = report.get('models', [])
    if (report.get('pid') != pid or report.get('windowCount') != 1
            or report.get('unoccludedWindows') != 0 or len(rows) != 1):
        return False
    row = rows[0]
    git = row.get('git', {})
    mark = row.get('reviewMark', {})
    project = row.get('project')
    return (row.get('windowNumber') == number and isinstance(project, str) and Path(project).is_absolute()
            and Path(project).resolve() == Path(fixture['root']).resolve()
            and row.get('selected') == 'reading.ts' and row.get('mode') == mode and row.get('error') == ''
            and git.get('monitoring') is True and git.get('changesError') == '' and git.get('listingWarning') == ''
            and all(mark.get(field) is False for field in ('canReview', 'reviewed', 'sidebarReviewed')))


def run_local_review(app, root):
    receipt = ReviewReceipt(root)
    try:
        result = check_review(app, built_in_only=True, receipt=receipt)
    except ReviewInterrupted as error:
        receipt.update(status='interrupted', reason=str(error))
        code = 3
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        receipt.update(status='failed', reason=str(error))
        code = 1
    else:
        status = result['externalSave']['status']
        receipt.update(status=status, result=result)
        code = 0 if status == 'verified' else 1
    print(json.dumps(dict(receiptPath=str(receipt.path), **(receipt.data.get('result') or {}),
                          status=receipt.data['status'], reason=receipt.data.get('reason')), indent=2))
    return code


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Verify a local Loffo app through a foreground review and a hidden save.')
    parser.add_argument('app', type=Path, help='Path to the installed Loffo.app')
    app = parser.parse_args().app.resolve()
    if not (app / 'Contents/MacOS/Loffo').is_file():
        parser.error('Expected a Loffo.app bundle containing Contents/MacOS/Loffo.')
    sys.exit(run_local_review(app, PERFORMANCE.parent / 'build' / 'review-receipts'))
