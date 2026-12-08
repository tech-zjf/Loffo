"""Regressions for binding downloaded assets to the binary used for release evidence."""
from contextlib import redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

import release_review
import reading_fixture

spec = importlib.util.spec_from_file_location('release_archive', Path(__file__).with_name('verify-release-archive.py'))
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleaseArchiveTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.tag = 'v0.1.0-preview.1'
        self.commit = 'a' * 40
        self.archive = self.folder / 'Loffo-0.1.0-preview.1-arm64.zip'
        self.archive.write_bytes(b'archive contents')
        self.trusted_digest = release.sha256(self.archive)
        self.checksum = self.folder / 'SHA256SUMS'
        self.checksum.write_text(f'{release.sha256(self.archive)}  {self.archive.name}\n')
        self.app = self.folder / 'Loffo.app'
        self.contents = self.app / 'Contents'
        (self.contents / 'MacOS').mkdir(parents=True)
        self.executable = self.contents / 'MacOS/Loffo'
        self.executable.write_bytes(b'executable contents')
        self.plist = self.contents / 'Info.plist'
        self.plist.write_bytes(plistlib.dumps(dict(CFBundleExecutable='Loffo', CFBundleShortVersionString='0.1.0',
                                                   CFBundleVersion='7', CFBundleIdentifier='app.loffo.prototype')))
        self.info = self.folder / 'BUILD-INFO.txt'
        self.info.write_text(f'Tag: {self.tag}\nCommit: {self.commit}\nBundle build: 7\nArchitecture: arm64\n'
                             f'Notarization: 00000000-0000-0000-0000-000000000001\n'
                             f'Executable SHA-256: {release.sha256(self.executable)}\n')

    def read(self):
        return release.read_release(self.folder, self.tag, self.commit, self.trusted_digest)

    def test_binds_tag_commit_version_and_executable(self):
        archive, checksum, version, info = self.read()
        self.assertEqual((archive, checksum, version), (self.archive, release.sha256(self.archive), '0.1.0'))
        with patch.object(subprocess, 'check_output', return_value='arm64\n'):
            release.check_identity(self.app, version, info)
        self.executable.write_bytes(b'another build of the same version')
        with self.assertRaisesRegex(release.ArtifactMismatch, 'executable SHA-256'):
            release.check_identity(self.app, version, info)

    def test_checks_version_build_identifier_and_native_architecture(self):
        _, _, version, info = self.read()
        plist = plistlib.loads(self.plist.read_bytes())
        for field, value in plist.items():
            self.plist.write_bytes(plistlib.dumps(dict(plist, **{field: value + 'x'})))
            with self.subTest(field=field), self.assertRaisesRegex(release.ArtifactMismatch, 'identity or version'):
                release.check_identity(self.app, version, info)
        self.plist.write_bytes(plistlib.dumps(plist))
        with patch.object(subprocess, 'check_output', return_value='x86_64\n'), self.assertRaisesRegex(
                release.ArtifactMismatch, 'architecture'):
            release.check_identity(self.app, version, info)

    def test_mixed_downloads_and_changed_bytes_fail_before_extraction(self):
        with self.assertRaisesRegex(release.ArtifactMismatch, 'reviewed tag'):
            release.verify(self.folder, self.tag, 'b' * 40, self.trusted_digest)
        with self.assertRaisesRegex(release.ArtifactMismatch, 'reviewed tag'):
            release.verify(self.folder, 'v0.1.0-preview.2', self.commit, self.trusted_digest)
        checksum = self.checksum.read_text()
        self.checksum.write_text(checksum.replace('preview.1', 'preview.2'))
        with self.assertRaisesRegex(release.ArtifactMismatch, 'SHA256SUMS'):
            self.read()
        self.checksum.write_text(checksum)
        self.archive.write_bytes(b'different archive')
        with self.assertRaisesRegex(release.ArtifactMismatch, 'SHA256SUMS'):
            self.read()
        self.checksum.write_text(f'{release.sha256(self.archive)}  {self.archive.name}\n')
        with self.assertRaisesRegex(release.ArtifactMismatch, 'distribution job'):
            release.read_release(self.folder, self.tag, self.commit, checksum.split()[0])

    def test_incomplete_or_ambiguous_manifest_fails(self):
        manifest = self.info.read_text()
        for content in (manifest + f'Tag: {self.tag}\n', manifest.split('Executable SHA-256:')[0],
                        manifest.replace('Architecture: arm64', 'Architecture: x86_64')):
            self.info.write_text(content)
            with self.assertRaises(release.ArtifactMismatch):
                self.read()

    def test_receiver_observes_quarantine_on_the_original_zip(self):
        self.assertEqual(release.archive_quarantine_status(self.archive), 'absent')
        subprocess.run(['/usr/bin/xattr', '-w', 'com.apple.quarantine', '0081;0;Chrome;', self.archive], check=True)
        self.assertEqual(release.archive_quarantine_status(self.archive), 'present')
        self.assertEqual(release.sha256(self.archive), self.trusted_digest)
        self.assertEqual(release.archive_quarantine_status(self.folder / 'missing.zip'), 'unverified')

    def test_downloaded_code_only_runs_after_all_distribution_checks(self):
        for fails_at in ('codesign', 'xcrun', 'syspolicy_check', None):
            calls = []

            def tool(arguments, **kwargs):
                name = Path(arguments[0]).name
                calls.append(name)
                if name == fails_at:
                    raise subprocess.CalledProcessError(1, arguments)

            def exercise(app):
                self.assertTrue(app.parent.is_dir())
                self.assertEqual(app.name, 'Loffo.app')
                calls.append('review')
                return {'externalSave': {'status': 'unverified'}}

            with self.subTest(fails_at=fails_at), patch.object(subprocess, 'run', side_effect=tool), \
                    patch.object(release, 'archive_quarantine_status', return_value='present') as quarantine, \
                    patch.object(release, 'check_identity'), patch.object(release_review, 'check_review', side_effect=exercise):
                if fails_at:
                    with self.assertRaises(subprocess.CalledProcessError):
                        release.verify(self.folder, self.tag, self.commit, self.trusted_digest, check_review=True)
                    self.assertNotIn('review', calls)
                else:
                    result = release.verify(self.folder, self.tag, self.commit, self.trusted_digest, check_review=True)
                    self.assertEqual(calls, ['ditto', 'codesign', 'xcrun', 'syspolicy_check', 'review'])
                    self.assertEqual(result['archiveSHA256'], self.trusted_digest)
                    self.assertEqual(result['archiveQuarantine'], 'present')
                    quarantine.assert_called_once_with(self.archive)
                    self.assertEqual(result['gitReview']['externalSave']['status'], 'unverified')

    def public_listing(self):
        releases = 'https://github.com/tech-zjf/Loffo/releases'
        return dict(tag_name=self.tag, html_url=f'{releases}/tag/{self.tag}', draft=False, prerelease=True, assets=[
            dict(name=p.name, browser_download_url=f'{releases}/download/{self.tag}/{p.name}',
                 state='uploaded', size=p.stat().st_size) for p in (self.info, self.checksum, self.archive)])

    def serve_preview(self, listing, commit=None):
        def download(url, destination, *, accept='*/*'):
            if destination.name == 'commit.txt':
                self.assertEqual(url, f'https://api.github.com/repos/tech-zjf/Loffo/commits/{self.tag}')
                self.assertEqual(accept, 'application/vnd.github.sha')
                destination.write_text(commit or self.commit)
                return
            if destination.name == 'release.json':
                self.assertEqual(url, f'https://api.github.com/repos/tech-zjf/Loffo/releases/tags/{self.tag}')
                destination.write_text(json.dumps(listing))
            else:
                self.assertEqual(url, f'https://github.com/tech-zjf/Loffo/releases/download/{self.tag}/{destination.name}')
                shutil.copyfile(self.folder / destination.name, destination)
        return download

    def test_public_preview_uses_listed_urls_and_verifies_transferred_bytes(self):
        with patch.object(release, 'download_anonymously', side_effect=self.serve_preview(self.public_listing())), \
                patch.object(release, 'check_identity'), patch.object(subprocess, 'run'), \
                patch.object(release_review, 'check_review', return_value={'hunks': 100}) as review:
            result = release.verify_public_preview(self.tag, self.commit, self.trusted_digest, check_review=True)
            self.assertEqual(result['archiveSHA256'], self.trusted_digest)
            self.assertEqual(result['publicDownload']['archiveBytes'], self.archive.stat().st_size)
            self.assertTrue(result['publicDownload']['archiveURL'].endswith('/' + self.archive.name))
            self.assertEqual(result['gitReview']['hunks'], 100)
            review.assert_called_once()
            self.assertFalse(review.call_args.args[0].exists())
            old = self.archive.read_bytes()
            self.archive.write_bytes(b'?' * len(old))
            self.checksum.write_text(f'{release.sha256(self.archive)}  {self.archive.name}\n')
            with self.assertRaisesRegex(release.ArtifactMismatch, 'distribution job'):
                release.verify_public_preview(self.tag, self.commit, self.trusted_digest, check_review=True)
            review.assert_called_once()

    def test_public_preview_requires_the_published_tag_and_complete_asset_listing(self):
        def rejected(listing):
            with patch.object(release, 'download_anonymously', side_effect=self.serve_preview(listing)), \
                    patch.object(release, 'verify') as verify:
                with self.assertRaises(release.ArtifactMismatch):
                    release.verify_public_preview(self.tag, self.commit, self.trusted_digest)
                verify.assert_not_called()

        for field, value in [('draft', True), ('prerelease', False), ('tag_name', self.tag + '0'),
                             ('html_url', 'https://github.com/tech-zjf/Loffo/releases/latest')]:
            with self.subTest(field=field):
                listing = self.public_listing()
                listing[field] = value
                rejected(listing)
        assets = self.public_listing()['assets']
        for invalid_assets in (assets[:-1], [*assets, assets[-1]]):
            with self.subTest(asset_count=len(invalid_assets)):
                rejected(dict(self.public_listing(), assets=invalid_assets))
        for field, value in [('state', 'starter'), ('browser_download_url', 'wrong URL'), ('size', 0)]:
            with self.subTest(field=field):
                listing = self.public_listing()
                listing['assets'][-1][field] = value
                rejected(listing)

    def test_moved_public_tag_stops_before_asset_download(self):
        download = self.serve_preview(self.public_listing(), 'b' * 40)
        with patch.object(release, 'download_anonymously', side_effect=download) as fetch:
            with self.assertRaisesRegex(release.ArtifactMismatch, 'different commit'):
                release.verify_public_preview(self.tag, self.commit, self.trusted_digest)
            self.assertEqual(fetch.call_count, 2)

    def test_missing_public_asset_stops_before_verification_and_cleans_partial_download(self):
        paths = []
        serve = self.serve_preview(self.public_listing())
        def download(url, destination, **kwargs):
            paths.append(destination)
            if destination.name == self.archive.name:
                destination.write_bytes(b'partial')
                raise subprocess.CalledProcessError(18, 'curl')
            serve(url, destination, **kwargs)
        with patch.object(release, 'download_anonymously', side_effect=download), patch.object(release, 'verify') as verify:
            with self.assertRaises(subprocess.CalledProcessError):
                release.verify_public_preview(self.tag, self.commit, self.trusted_digest)
            verify.assert_not_called()
            self.assertFalse(paths[-1].parent.exists())

    def test_built_in_display_requires_an_awake_unmirrored_panel(self):
        panel = dict(id=1, builtIn=True, awake=True, mirrored=False)
        external = dict(id=3, builtIn=False, awake=True, mirrored=False)
        for screens, expected in (([external, panel], 1), ([external], None), ([dict(panel, awake=False)], None),
                                  ([dict(panel, mirrored=True)], None)):
            with self.subTest(screens=screens), patch.object(subprocess, 'check_output', return_value=json.dumps(screens)):
                if expected is None:
                    with self.assertRaises(ValueError):
                        release_review.built_in_display('probe')
                else:
                    self.assertEqual(release_review.built_in_display('probe'), expected)

    def test_wrong_display_stops_before_activation_or_edit(self):
        process = Mock(pid=123)
        process.poll.return_value = None
        panel = dict(id=1, awake=True, containsWindow=True, mirrored=False)
        for screens in ([dict(panel, id=3)], [dict(panel, containsWindow=False)], [dict(panel, mirrored=True)],
                        [panel, dict(panel, id=3)]):
            state = dict(pid=123, consoleAvailable=True, frontmost=False, applicationHidden=False,
                         windows=[dict(number=7, displays=screens)])
            with self.subTest(screens=screens), patch.object(subprocess, 'check_output', return_value=json.dumps(state)) as probe:
                with self.assertRaisesRegex(ValueError, 'built-in display'):
                    release_review.save_while_away('probe', process, 7, self.folder/'saved', self.folder/'source', display_id=1)
                probe.assert_called_once_with(['probe', '123'], text=True, timeout=5)

    def test_external_save_observes_the_window_before_during_and_after_the_edit(self):
        source = self.folder / 'reading.ts'
        saved = self.folder / 'editor-save.ts'
        process = Mock(pid=123)
        process.poll.return_value = None
        for scenario in ('requested', 'declined but applied', 'never hidden', 'visible after save',
                         'restored different window', 'locked after save'):
            source.write_text('first edit')
            saved.write_text('second edit')
            actions = []
            def probe(args, **kwargs):
                self.assertEqual(args[:2], ['probe', '123'])
                if len(args) == 3:
                    actions.append(args[-1])
                    return 'declined' if scenario == 'declined but applied' else 'requested'
                hidden = actions == ['--activate-once', '--hide-once'] and scenario != 'never hidden'
                new_text = source.read_text() == 'second edit'
                if scenario == 'visible after save' and new_text:
                    hidden = False
                number = 8 if scenario == 'restored different window' and actions[-1:] == ['--restore-once'] else 7
                return json.dumps(dict(pid=123, consoleAvailable=not (scenario == 'locked after save' and new_text),
                                       applicationHidden=hidden, frontmost=not hidden,
                                       windows=[] if hidden else [dict(number=number, displays=[dict(awake=True)])]))
            with self.subTest(scenario=scenario), patch.object(subprocess, 'check_output', side_effect=probe), \
                    patch.object(release_review.time, 'monotonic', side_effect=range(0, 200, 12)):
                if scenario not in ('requested', 'declined but applied'):
                    with self.assertRaises(ValueError):
                        release_review.save_while_away('probe', process, 7, saved, source)
                else:
                    release_review.save_while_away('probe', process, 7, saved, source)
                    self.assertEqual(actions, ['--activate-once', '--hide-once', '--restore-once'])
                self.assertEqual(source.read_text(), 'first edit' if scenario == 'never hidden' else 'second edit')

    def test_external_save_waits_for_new_text_and_checks_the_original_window(self):
        fixture = {'baseSHA256': 'base', 'sha256': 'saved'}
        def snapshot(working, *, reviewed=False, sidebar=False, ready=True):
            return {'pid': 123, 'nativePreflightVerified': True, 'appActive': True, 'unoccludedWindows': 1, 'models': [
                {'comparison': {'nativeTextSHA256': ['base', working]},
                 'reviewMark': {'shortcutHandled': True, 'revalidationRequested': True, 'canReview': ready, 'reviewed': reviewed,
                                'sidebarReviewed': sidebar}}]}
        for final_number in (7, 8):
            stale, fresh = snapshot('previous'), snapshot('saved')
            process = Mock(pid=123)
            with self.subTest(final_number=final_number), patch.object(release_review.time, 'sleep'), \
                    patch.object(release_review, 'await_report', side_effect=[
                        stale, snapshot('saved', reviewed=True, sidebar=True), snapshot('saved', sidebar=True),
                        snapshot('saved', ready=False), dict(fresh, appActive=None),
                        dict(fresh, unoccludedWindows=0), fresh]), \
                    patch.object(release_review, 'document_evidence', return_value={final_number: fixture}) as check:
                if final_number == 7:
                    release_review.verify_saved_window(Mock(), process, fixture, 7, mode='side-by-side',
                                                          require_foreground=True)
                else:
                    with self.assertRaisesRegex(ValueError, 'different window'):
                        release_review.verify_saved_window(Mock(), process, fixture, 7, mode='side-by-side',
                                                          require_foreground=True)
                self.assertEqual(process.send_signal.call_count, 7)
                check.assert_called_once_with(fresh, 123, [fixture], native=True, mode='side-by-side')

    def saved_report(self, *, active, working='saved', reviewed=False, sidebar=False, window=7):
        return dict(pid=123, appActive=active, unoccludedWindows=1, nativePreflightVerified=True, models=[
            dict(windowNumber=window, project=str(self.folder), selected='reading.ts', mode='side-by-side',
                 comparison=dict(nativeTextSHA256=['base', working]),
                 reviewMark=dict(canReview=True, reviewed=reviewed, sidebarReviewed=sidebar,
                                 shortcutHandled=True, revalidationRequested=True))])

    def test_native_focus_loss_stops_on_first_report_and_preserves_independent_observations(self):
        fixture = dict(root=str(self.folder), baseSHA256='base', sha256='saved')
        for working, toolbar, sidebar, window, matches, cleared in (
                ('saved', False, False, 7, True, True), ('old', False, False, 7, False, True),
                ('saved', False, True, 7, True, False), ('old', True, True, 7, False, False),
                ('saved', False, False, 8, None, None)):
            report = self.saved_report(active=False, working=working, reviewed=toolbar, sidebar=sidebar, window=window)
            process = Mock(pid=123)
            end = self.folder / 'review-end.json'
            end.write_text(json.dumps(report))
            receipt = release_review.ReviewReceipt(self.folder)
            with self.subTest(working=working, sidebar=sidebar, window=window), patch.object(release_review.time, 'sleep') as wait:
                with self.assertRaises(release_review.ReviewInterrupted):
                    release_review.verify_saved_window(end, process, fixture, 7, mode='side-by-side',
                                                       require_foreground=True, receipt=receipt)
                process.send_signal.assert_called_once()
                wait.assert_not_called()
                self.assertFalse(end.exists())
                data = json.loads(receipt.path.read_text())
                self.assertEqual(data['lastNativeReport'], report)
                self.assertIs(data['focus']['active'], False)
                self.assertIs(data['diffUpdate']['matchesSavedText'], matches)
                self.assertIs(data['reviewMark']['cleared'], cleared)
                self.assertIs(data['reviewMark']['toolbarReviewed'], toolbar if window == 7 else None)
                self.assertIs(data['reviewMark']['sidebarReviewed'], sidebar if window == 7 else None)

    def test_missing_next_report_retains_last_sample_and_checks_focus_without_activation(self):
        fixture = dict(root=str(self.folder), baseSHA256='base', sha256='saved')
        report = self.saved_report(active=True, working='old', reviewed=True, sidebar=True)
        process = Mock(pid=123)
        process.poll.return_value = None
        def missing(path, process, timeout):
            if path.exists():
                return json.loads(path.read_text())
            raise ValueError('Native report missing')
        for source, expected in (('automation-host', release_review.ReviewInterrupted),
                                 ('target', ValueError), ('unavailable', ValueError)):
            end = self.folder / 'review-end.json'
            end.write_text(json.dumps(report))
            receipt = release_review.ReviewReceipt(self.folder)
            state = dict(pid=123, consoleAvailable=True, applicationHidden=False, frontmost=source == 'target',
                         foregroundSource=source, windows=[dict(number=7, displays=[dict(awake=True)])])
            def confirm_focus():
                release_review.require_window_phase('probe', process, 7, hidden=False, after_return=True, receipt=receipt)
            with self.subTest(source=source), patch.object(release_review, 'await_report', side_effect=missing), \
                    patch.object(release_review.time, 'sleep'), patch.object(subprocess, 'check_output', return_value=json.dumps(state)) as probe:
                with self.assertRaises(ValueError) as error:
                    release_review.verify_saved_window(end, process, fixture, 7, mode='side-by-side',
                                                       require_foreground=True, receipt=receipt, confirm_focus=confirm_focus)
                self.assertIs(type(error.exception), expected)
                probe.assert_called_once_with(['probe', '123'], text=True, timeout=5)
                data = json.loads(receipt.path.read_text())
                self.assertEqual(data['lastNativeReport'], report)
                self.assertEqual(data['focus']['source'], 'windowServer')
                self.assertIs(data['focus']['active'], None if source == 'unavailable' else source == 'target')
                self.assertIs(data['diffUpdate']['matchesSavedText'], False)
                self.assertIs(data['reviewMark']['cleared'], False)

    def test_final_focus_check_preserves_verified_text_and_marks(self):
        fixture = dict(root=str(self.folder), baseSHA256='base', sha256='saved')
        process = Mock(pid=123)
        process.poll.return_value = None
        sample = self.saved_report(active=True)
        end = self.folder / 'review-end.json'
        end.write_text(json.dumps(sample))
        receipt = release_review.ReviewReceipt(self.folder)
        with patch.object(release_review, 'document_evidence', return_value={7: fixture}):
            update = release_review.verify_saved_window(end, process, fixture, 7, mode='side-by-side',
                                                        require_foreground=True, receipt=receipt)
        self.assertEqual(update['status'], 'verified')
        state = dict(pid=123, consoleAvailable=True, frontmost=False, foregroundSource='another-application',
                     windows=[dict(number=7, displays=[dict(id=1, awake=True, containsWindow=True, mirrored=False)])])
        with patch.object(subprocess, 'check_output', return_value=json.dumps(state)) as probe:
            with self.assertRaises(release_review.ReviewInterrupted):
                release_review.require_window_phase('probe', process, 7, hidden=False, display_id=1,
                                                    after_return=True, receipt=receipt)
            probe.assert_called_once_with(['probe', '123'], text=True, timeout=5)
        data = json.loads(receipt.path.read_text())
        self.assertEqual(data['lastNativeReport'], sample)
        self.assertIs(data['focus']['active'], False)
        self.assertIs(data['diffUpdate']['matchesSavedText'], True)
        self.assertIs(data['reviewMark']['cleared'], True)

    def test_local_runner_keeps_separate_receipts_and_exit_codes(self):
        reports = []
        for status, code in (('verified', 0), ('interrupted', 3), ('failed', 1)):
            def exercise(app, *, built_in_only, receipt):
                self.assertTrue(built_in_only)
                if status == 'failed':
                    raise ValueError('Original window never returned')
                sample = self.saved_report(active=status == 'verified')
                receipt.update(lastNativeReport=sample)
                if status == 'interrupted':
                    raise release_review.ReviewInterrupted('Original window lost focus')
                return dict(externalSave=dict(status='verified'))
            output = io.StringIO()
            with patch.object(release_review, 'check_review', side_effect=exercise), redirect_stdout(output):
                self.assertEqual(release_review.run_local_review(self.app, self.folder), code)
            summary = json.loads(output.getvalue())
            path = Path(summary['receiptPath'])
            data = json.loads(path.read_text())
            self.assertEqual((summary['status'], data['status']), (status, status))
            self.assertEqual(data['lastNativeReport'], None if status == 'failed' else self.saved_report(active=code == 0))
            reports.append((path, data))
        self.assertEqual(len({path for path, _ in reports}), 3)
        for path, data in reports:
            self.assertEqual(json.loads(path.read_text()), data)

    def test_background_save_requires_new_unified_text_and_cleared_marks_in_original_window(self):
        fixture = {'brand': 'Loffo', 'sha256': 'saved'}
        expected = release_review.unified_fixture_digest('Loffo')
        def report(digest, *, marked):
            return dict(appActive=False, unoccludedWindows=0, nativePreflightVerified=True, models=[
                dict(comparison=dict(nativeTextSHA256=[digest]),
                     reviewMark=dict(shortcutHandled=True, revalidationRequested=True, canReview=True,
                                     reviewed=marked, sidebarReviewed=marked))])
        fresh = report(expected, marked=False)
        for final_window in (7, 8):
            process = Mock(pid=137)
            with self.subTest(final_window=final_window), patch.object(release_review.time, 'sleep'), \
                    patch.object(release_review, 'await_report', side_effect=[
                        report('old', marked=False), report(expected, marked=True), fresh]), \
                    patch.object(release_review, 'document_evidence', return_value={final_window: fixture}) as check:
                if final_window == 7:
                    release_review.verify_saved_window(Mock(), process, fixture, 7, mode='unified',
                                                       require_foreground=False)
                else:
                    with self.assertRaisesRegex(ValueError, 'different window'):
                        release_review.verify_saved_window(Mock(), process, fixture, 7, mode='unified',
                                                           require_foreground=False)
                self.assertEqual(process.send_signal.call_count, 3)
                check.assert_called_once_with(fresh, 137, [fixture], native=True, mode='unified')

    def test_only_observed_invalidation_can_be_reported_from_an_occluded_window(self):
        root = self.folder / 'fixture'
        root.mkdir()
        alias = self.folder / 'alias'
        alias.symlink_to(root, target_is_directory=True)
        fixture = dict(brand='Loffo', root=str(root.resolve()), sha256='saved')
        def check(override, *, foreground=False):
            row = dict(project=str(alias), windowNumber=7, selected='reading.ts', mode='unified', error='',
                       git=dict(monitoring=True, changesError='', listingWarning=''),
                       reviewMark=dict(canReview=False, reviewed=False, sidebarReviewed=False))
            row.update(override)
            report = dict(models=[row], pid=123, windowCount=1, unoccludedWindows=0)
            process = Mock(pid=123)
            process.poll.return_value = None
            with patch.object(release_review.time, 'monotonic', side_effect=[0, 1, 31]), \
                    patch.object(release_review.time, 'sleep'), patch.object(release_review, 'await_report', return_value=report):
                return release_review.verify_saved_window(Mock(), process, fixture, 7, mode='unified',
                                                          require_foreground=foreground)

        self.assertEqual(check({}), dict(status='unverified', sameWindow=True, reviewMarkCleared=True,
                                         reason='Original window occluded; new native Diff not confirmed'))
        for change in (dict(windowNumber=8), dict(selected='other.ts'), dict(project='/other'),
                       dict(error='failed'), dict(reviewMark=dict(canReview=True, reviewed=True, sidebarReviewed=True))):
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, 'did not settle'):
                check(change)
        with self.assertRaisesRegex(ValueError, 'did not settle'):
            check({}, foreground=True)

    def test_initial_unified_digest_matches_git_and_detects_a_changed_hunk(self):
        brand = 'Loffo'
        source = self.folder / 'reading.ts'
        env = reading_fixture.clean_environment()
        env.update(GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null')
        def git(*args):
            subprocess.run(['/usr/bin/git', '-C', self.folder, *args], env=env, check=True)
        lines = [reading_fixture.expected_line(brand, i) + '\n' for i in range(20000)]
        current = ''.join(lines)
        source.write_text(current.replace('Loffo updated', 'Loffo fixture'))
        git('init', '-q')
        git('add', 'reading.ts')
        git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'base')
        source.write_text(current)
        digest = release_review.unified_review_digest(self.folder, env)
        self.assertEqual(digest, reading_fixture.unified_fixture_digest(brand))
        source.write_text(current.replace('Loffo updated 00204', 'Loffo initial 00204'))
        self.assertNotEqual(release_review.unified_review_digest(self.folder, env), digest)


if __name__ == '__main__':
    unittest.main()
