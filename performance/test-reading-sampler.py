"""Offline regressions for foreground sampling, with no editor or display needed."""
import contextlib
import errno
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

from reading_fixture import clean_environment


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


sampler = load("sample-editor-idle")
editor = load("run-editor-reading")
loffo = load("run-loffo-reading")


def visible():
    return dict(consoleAvailable=True, frontmost=True,
                windows=[dict(displays=[dict(id=3, awake=True, containsWindow=True)], overlaps=[])])


def reading(own_ticks=0, reaped_ticks=0, pid=123, start=100):
    return dict(usage={pid: dict(startedAt=start, ownCPUTicks=own_ticks, reapedChildCPUTicks=reaped_ticks,
                                physicalFootprintBytes=500)}, timebase=(125, 3), summedFootprintBytes=500)


class ReadingSamplerTests(unittest.TestCase):
    def test_visibility(self):
        for field, value in (("frontmost", False), ("consoleAvailable", False), ("windows", [])):
            state = visible()
            state[field] = value
            self.assertIsNotNone(sampler.visibility_issue(state))
        for field, value in (("awake", False), ("containsWindow", False)):
            state = visible()
            state["windows"][0]["displays"][0][field] = value
            self.assertIsNotNone(sampler.visibility_issue(state))
        state = visible()
        state["windows"][0]["overlaps"].append(dict(layer=20))
        self.assertIsNotNone(sampler.visibility_issue(state))
        self.assertIsNone(sampler.visibility_issue(visible()))

    def test_requested_display_is_required_even_if_the_window_is_otherwise_visible(self):
        self.assertIsNone(sampler.visibility_issue(visible(), 3))
        self.assertIn("expected display 2", sampler.visibility_issue(visible(), 2))

    def trial(self, *, endpoint="ok", wall_gap=0, transient_start=False, replaced_pid=False):
        clock = [0.]
        def sleep(seconds):
            clock[0] += seconds
        def point():
            return dict(status="sampled", before=visible(), after=visible(), resources=reading())
        start, end = point(), point()
        if endpoint == "shifted":
            start["resources"] = reading(pid=124)
        elif endpoint == "exited":
            end.update(status="incomplete", reason="Target PID exited")
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "idle.json"
            snapshots = [start, end]
            if transient_start:
                snapshots.insert(0, dict(status="incomplete", before=visible(), retryable=True,
                                         reason="Process membership changed around resource read"))
            with contextlib.ExitStack() as stack:
                for obj, attr, options in [
                    (sys, "argv", {"new": ["sample", "123", "probe", str(output), "--wait-foreground", "2"]}),
                    (sampler, "snapshot", {"side_effect": snapshots}),
                    (sampler, "visible_window", {"return_value": (visible(), None)}),
                    (sampler, "resources", {"side_effect": lambda _, pid: reading(
                        own_ticks=int(clock[0] * 120000), reaped_ticks=int(clock[0] * 120000), pid=pid,
                        start=200 if replaced_pid and clock[0] >= 5 else 100)}),
                    (sampler.time, "monotonic", {"side_effect": lambda: clock[0]}),
                    (sampler.time, "time", {"side_effect": lambda: clock[0] + (wall_gap if clock[0] >= 5 else 0)}),
                    (sampler.time, "sleep", {"side_effect": sleep}),
                ]:
                    stack.enter_context(patch.object(obj, attr, **options))
                stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
                sampler.main()
            return json.loads(output.read_text())

    def test_complete_interval(self):
        report = self.trial()
        self.assertEqual(report["status"], "sampled")
        self.assertEqual(len(report["samples"]), 13)
        self.assertAlmostEqual(report["singleCorePercent"], 1.0)

    def test_discontinuous_wall_time(self):
        report = self.trial(wall_gap=30)
        self.assertEqual(report["status"], "incomplete")
        self.assertIn("wall-clock", report["reason"])

    def test_shifted_initial_process_membership(self):
        self.assertIn("cohort", self.trial(endpoint="shifted")["reason"])

    def test_transient_point_is_retried_before_the_idle_interval(self):
        report = self.trial(transient_start=True)
        self.assertIn("membership changed", report["preflight"][0]["reason"])
        self.assertEqual(report["status"], "sampled")
        self.assertEqual(report["durationSeconds"], 60)

    def test_reused_pid_is_a_different_process(self):
        self.assertIn("identity changed", self.trial(replaced_pid=True)["reason"])

    def test_reaped_descendant_cpu_is_added_once(self):
        # 24 million Mach ticks equal one second on this simulated host.
        self.assertEqual(sampler.cpu_seconds(reading(500, 1000), reading(500, 24001000)), 1)

    def test_disappearing_child_invalidates_its_point(self):
        batch = dict(failures=[dict(pid=124, exited=False, error=errno.ESRCH)], usage=[])
        with patch.object(sampler, "process_tree", side_effect=[{123, 124}, {123}]), \
                patch.object(sampler, "run", return_value=json.dumps(batch)):
            with self.assertRaisesRegex(sampler.ProcessCohortChanged, "unreadable"):
                sampler.resources("probe", 123)

    def test_unreadable_stable_process_is_a_probe_error(self):
        batch = dict(failures=[dict(pid=124, exited=False, error=errno.EPERM)], usage=[])
        with patch.object(sampler, "process_tree", return_value={123, 124}), \
                patch.object(sampler, "run", return_value=json.dumps(batch)):
            with self.assertRaisesRegex(ValueError, "verify every live process") as error:
                sampler.resources("probe", 123)
            self.assertNotIsInstance(error.exception, sampler.ProcessCohortChanged)

    def test_terminal_failure(self):
        self.assertEqual(self.trial(endpoint="exited")["status"], "incomplete")

    def test_skip_ui_when_locked(self):
        with patch.object(editor.subprocess, "check_output", return_value="unavailable"):
            with self.assertRaisesRegex(ValueError, "console locked"):
                editor.await_ui(None, Mock(), {}, "probe")

    def test_dedicated_environment(self):
        with patch.dict("os.environ", {"GIT_CONFIG_COUNT": "1", "VSCODE_IPC_HOOK_CLI": "personal"}):
            env = clean_environment()
        self.assertNotIn("GIT_CONFIG_COUNT", env)
        self.assertNotIn("VSCODE_IPC_HOOK_CLI", env)

    @unittest.skipUnless(os.environ.get("LOFFO_USAGE_PROBE"), "requires compiled macOS resource probe")
    def test_live_reaped_child_cpu_matches_getrusage(self):
        target = r"""import json, resource, subprocess, sys
print('ready', flush=True)
sys.stdin.readline()
subprocess.run([sys.executable, '-c',
                'import time\nend = time.process_time() + 0.18\nwhile time.process_time() < end: pass'],
               check=True)
r = resource.getrusage(resource.RUSAGE_CHILDREN)
print(json.dumps(r.ru_utime + r.ru_stime), flush=True)
sys.stdin.readline()
"""
        command = os.environ["LOFFO_USAGE_PROBE"]
        with subprocess.Popen([sys.executable, "-c", target], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True) as process:
            try:
                self.assertEqual(process.stdout.readline().strip(), "ready")
                def query():
                    batch = json.loads(subprocess.check_output(
                        [command, "--process-usage", str(process.pid)], timeout=10))
                    self.assertEqual(batch["failures"], [])
                    return batch, batch["usage"][0]
                initial_batch, initial = query()
                self.assertGreater(initial["physicalFootprintBytes"], 0)
                process.stdin.write("\n")
                process.stdin.flush()
                expected = float(process.stdout.readline())
                final_batch, final = query()
                self.assertEqual(initial["startedAt"], final["startedAt"])
                self.assertEqual(initial_batch["timebaseDenominator"], final_batch["timebaseDenominator"])
                seconds = (final["reapedChildCPUTicks"] - initial["reapedChildCPUTicks"]) \
                    * final_batch["timebaseNumerator"] / final_batch["timebaseDenominator"] / 1e9
                self.assertGreater(expected, 0.15)
                self.assertAlmostEqual(seconds, expected, delta=0.02)
                process.stdin.write("\n")
                process.stdin.flush()
                process.wait(timeout=10)
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()


class VSCodeGitEvidenceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.profile = Path(temporary.name).resolve()
        self.root = self.profile / "standard fixture"
        self.root.mkdir()

    def write_log(self, *messages, window=1):
        log = self.profile / f"logs/session/window{window}/exthost/vscode.git/Git.log"
        log.parent.mkdir(parents=True, exist_ok=True)
        log.write_text("".join(f"2026-12-02 13:14:00.123 [info] {message}\n" for message in messages))

    def test_exact_root_and_completed_status_with_incidental_fatal(self):
        alias = self.profile / "fixture alias"
        alias.symlink_to(self.root)
        self.write_log(
            f"[Model][openRepository] Opened repository (path): {alias}",
            f"[Model][openRepository] Opened repository (real path): {self.root}",
            "> git config --get branch.benchmark.remote [3ms]\nfatal: unrelated probe",
            "> git status -z -uall [22ms]",
        )
        report = editor.git_diagnostics(self.profile, self.root)
        self.assertNotIn("reason", report)
        self.assertEqual(report["fatalLines"], 1)
        self.assertEqual(report["completedStatusCommands"], 1)
        self.assertIn("Opened repository (real path):", report["proof"][0]["repository"])
        self.assertIn("git status -z -uall [22ms]", report["proof"][0]["status"])

    def test_missing_profile_log_or_similar_root_is_rejected(self):
        self.assertIn("no built-in Git log", editor.git_diagnostics(self.profile, self.root)["reason"])
        self.write_log(f"[Model][openRepository] Opened repository (path): {self.root}-other",
                       "> git status -z -uall [22ms]")
        self.assertIn("exact standard fixture", editor.git_diagnostics(self.profile, self.root)["reason"])

    def test_status_before_open_cancelled_or_in_another_window_is_rejected(self):
        self.write_log(
            "> git status -z -uall [22ms]",
            f"[Model][openRepository] Opened repository (path): {self.root}",
            "> git status -z -uall [22ms] (cancelled)",
        )
        self.write_log("> git status -z -uall [22ms]", window=2)
        self.assertIn("No completed git status", editor.git_diagnostics(self.profile, self.root)["reason"])

    def test_multiple_repositories_in_the_same_log_are_ambiguous(self):
        self.write_log(
            f"[Model][openRepository] Opened repository (path): {self.root}",
            f"[Model][openRepository] Opened repository (path): {self.profile / 'other'}",
            "> git status -z -uall [22ms]",
        )
        self.assertIn("No completed git status", editor.git_diagnostics(self.profile, self.root)["reason"])

    def test_competitor_readiness_requires_the_expected_changed_file_count(self):
        fixture = dict(root=str(self.root), changed=100)
        evidence = dict(pid=123, document=str(self.root / "reading.ts"), branch="benchmark", trust="trusted",
                        visibleCode=True, oneEditorWindow=True)
        process = Mock(pid=123)
        process.poll.return_value = None
        path = self.profile / "verified-ui.json"
        with patch.object(editor.subprocess, "check_output", return_value="available"):
            for count in (None, 99, 100):
                with self.subTest(changedFiles=count):
                    path.write_text(json.dumps(dict(evidence, changedFiles=count)))
                    if count == 100:
                        editor.await_ui(self.profile, process, fixture, "probe")
                    else:
                        with self.assertRaisesRegex(ValueError, "expected changed-file count"):
                            editor.await_ui(self.profile, process, fixture, "probe")

    def test_trial_status_requires_git_evidence_at_both_boundaries(self):
        probe = self.profile / "window-state"
        probe.touch()
        binary = self.profile / "Code.app/Contents/MacOS/Code"
        binary.parent.mkdir(parents=True)
        binary.touch()
        (binary.parents[1] / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleShortVersionString="test")))
        good, missing = {"proof": ["fixture status"]}, {"reason": "git evidence missing"}
        for index, (before, after, fixture_rechecked, status, starts_sampling) in enumerate([
            (missing, good, True, "incomplete", False),
            (good, missing, True, "incomplete", True),
            (good, good, True, "sampled", True),
            (good, good, False, "incomplete", True),
        ]):
            with self.subTest(before=before, after=after):
                output = self.profile / f"trial-{index}"
                events = []
                profile = Mock()
                profile.name = str(self.profile)
                process = Mock(pid=123, returncode=0)
                process.poll.return_value = None
                process.wait.side_effect = [subprocess.TimeoutExpired("Code", 30), 0]

                def run_sample(*args, **kwargs):
                    events.append("sample")
                    (output / "idle.json").write_text(json.dumps(dict(status="sampled")))

                def read_command(args, **kwargs):
                    if args == ["/usr/bin/sw_vers", "-buildVersion"]:
                        return "25G241"
                    if args == [probe, "--session"]:
                        return "available"
                    self.assertEqual(args, [probe, "123", "--activate-once"])
                    events.append("activate")
                    return "requested"

                commands = Mock(Popen=Mock(return_value=process), run=Mock(side_effect=run_sample),
                                check_output=Mock(side_effect=read_command), TimeoutExpired=subprocess.TimeoutExpired,
                                SubprocessError=subprocess.SubprocessError)
                argv = ["run-editor-reading", "vscode", str(self.root), str(output), "--window-probe", str(probe),
                        "--activate-once"]
                with patch.object(sys, "argv", argv), patch.dict(editor.APPS, {"vscode": binary}), \
                        patch.object(editor, "subprocess", commands), patch.object(editor, "await_ui"), \
                        patch.object(editor, "fixture_metadata",
                                     side_effect=[{}, {} if fixture_rechecked else {"changed": True}]), \
                        patch.object(editor.tempfile, "TemporaryDirectory", return_value=profile), \
                        patch.object(editor, "git_diagnostics", side_effect=[before, after]), \
                        contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(editor.main(), int(status != "sampled"))
                report = json.loads((output / "trial.json").read_text())
                self.assertEqual(report["status"], status)
                self.assertEqual(report["fixtureRechecked"], fixture_rechecked)
                self.assertEqual(report["gitExtension"], {"beforeSampling": before, "afterTrial": after})
                self.assertEqual((output / "idle.json").exists(), starts_sampling)
                self.assertEqual(events, ["activate", "sample"] if starts_sampling else [])
                launch_args = commands.Popen.call_args.args[0]
                for flag in ("--user-data-dir", "--extensions-dir", "--shared-data-dir", "--agent-plugins-dir",
                             "--agents-user-data-dir", "--agents-extensions-dir"):
                    self.assertTrue(Path(launch_args[launch_args.index(flag) + 1]).is_relative_to(self.profile))


class LoffoLaunchOrderTests(unittest.TestCase):
    def trial(self, *, activate=False, placement_confirmed=True, final_fixture_changed=False):
        events = []
        with tempfile.TemporaryDirectory() as tmp:
            fixture = Path(tmp).resolve()
            app = fixture / "Loffo.app"
            executable = app / "Contents/MacOS/Loffo"
            executable.parent.mkdir(parents=True)
            executable.write_bytes(b"test executable")
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(CFBundleShortVersionString="test")))
            probe = fixture / "window-state"
            probe.touch()
            output = fixture / "trial"
            process = Mock(pid=123)
            process.poll.return_value = None

            @contextlib.contextmanager
            def launch(*args, **kwargs):
                (output / "native.json").write_text(json.dumps(dict(
                    arrangementDisplayID=3, arrangementConfirmed=placement_confirmed)))
                yield process

            def read_command(args, **kwargs):
                if args == ["/usr/bin/sw_vers", "-buildVersion"]:
                    return "25G241"
                if args == [probe, "--session"]:
                    return "available"
                self.assertEqual(args, [probe, str(process.pid), "--activate-once"])
                events.append("activate")
                return "requested"

            def run_command(args, **kwargs):
                if args[0] == sys.executable:
                    events.append("sample")
                    (output / "idle.json").write_text(json.dumps(dict(status="sampled")))

            initial_metadata = {"gitHead": "expected"}
            metadata_reads = []

            def verify_fixture(project, env):
                metadata_reads.append(project)
                if len(metadata_reads) == 1:
                    self.assertFalse(process.terminate.called)
                    return initial_metadata
                process.terminate.assert_called_once_with()
                process.wait.assert_called_once_with(timeout=15)
                return {"gitHead": "changed"} if final_fixture_changed else initial_metadata

            commands = Mock(Popen=launch, check_output=read_command, run=run_command,
                            TimeoutExpired=subprocess.TimeoutExpired, SubprocessError=subprocess.SubprocessError)
            args = ["run-loffo-reading", str(fixture), str(output), "--app", str(app),
                    "--window-probe", str(probe), "--display-id", "3"]
            if activate:
                args.append("--activate-once")
            with patch.object(sys, "argv", args), patch.object(loffo, "subprocess", commands), \
                    patch.object(loffo, "fixture_metadata", side_effect=verify_fixture), \
                    patch.object(loffo, "verify_native", side_effect=lambda *_: events.append("ready")), \
                    contextlib.redirect_stdout(io.StringIO()):
                exit_code = loffo.main()
            process.terminate.assert_called_once_with()
            self.assertEqual(metadata_reads, [fixture, fixture])
            return exit_code, events, json.loads((output / "trial.json").read_text())

    def test_default_does_not_request_activation(self):
        exit_code, events, report = self.trial()
        self.assertEqual((exit_code, events), (0, ["ready", "sample"]))
        self.assertEqual(report["activation"], "not requested")
        self.assertEqual(report["version"], "test")
        self.assertIs(report["fixtureRechecked"], True)

    def test_requests_activation_once_after_readiness(self):
        exit_code, events, report = self.trial(activate=True)
        self.assertEqual((exit_code, events), (0, ["ready", "activate", "sample"]))
        self.assertEqual(report["activation"], "requested")

    def test_unconfirmed_placement_prevents_activation_and_sampling(self):
        exit_code, events, report = self.trial(activate=True, placement_confirmed=False)
        self.assertEqual((exit_code, events), (1, ["ready"]))
        self.assertIn("did not verify placement", report["reason"])

    def test_changed_fixture_invalidates_a_sampled_interval(self):
        exit_code, events, report = self.trial(final_fixture_changed=True)
        self.assertEqual((exit_code, events), (1, ["ready", "sample"]))
        self.assertEqual(report["status"], "incomplete")
        self.assertIs(report["fixtureRechecked"], False)
        self.assertIn("Fixture changed", report["cleanupOrFixtureError"])


class LoffoReadinessTests(unittest.TestCase):
    def test_document_match_requires_settled_git_listing_and_changes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            fixture = dict(root=str(root), tracked=10000, bytes=1120000, branch="benchmark", changed=100)
            git = dict(branch="benchmark", usesGitListing=True, monitoring=True, changesCount=100,
                       refreshing=False, listingWarning="", changesError="")
            model = dict(project=str(root), listedFiles=10000, selected="reading.ts", bytes=1120000,
                         mode="reading", updating=False, error="", textKit2=True, nativeTextMatches=1,
                         syntaxSpans=80000, git=git)
            native = dict(pid=123, windowCount=1, models=[model])
            process = Mock(pid=123)
            loffo.verify_native(native, process, fixture)

            for key, value in (("branch", "main"), ("usesGitListing", False), ("monitoring", False),
                               ("changesCount", None), ("changesCount", 99), ("changesCount", 100.0),
                               ("refreshing", True),
                               ("listingWarning", "fallback listing"), ("changesError", "incomplete")):
                with self.subTest(key=key, value=value), self.assertRaisesRegex(ValueError, "Native Git"):
                    model["git"] = {**git, key: value}
                    loffo.verify_native(native, process, fixture)
            del model["git"]
            with self.assertRaisesRegex(ValueError, "Native Git"):
                loffo.verify_native(native, process, fixture)


if __name__ == "__main__":
    unittest.main()
