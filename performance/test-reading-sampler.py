"""Offline regressions for foreground sampling, with no editor or display needed."""
import contextlib
import errno
import hashlib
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

from reading_fixture import (clean_environment, document_evidence, expected_line, fixture_metadata,
                             resolve_benchmark_display)


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


sampler = load("sample-editor-idle")
editor = load("run-editor-reading")
loffo = load("run-loffo-reading")
editor.resolve_benchmark_display = lambda _probe, requested=None: requested or 3
loffo.resolve_benchmark_display = lambda _probe, requested=None: requested or 3


def visible():
    return dict(consoleAvailable=True, frontmost=True,
                windows=[dict(number=1, bounds=[[0, 0], [1280, 720]],
                              displays=[dict(id=3, currentModeHz=60, awake=True, containsWindow=True)], overlaps=[])])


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
        state["windows"][0]["overlaps"].append(dict(
            layer=20, windowNumber=31, ownerPID=100, ownerName="Dock", alpha=1.0, sharingState=0))
        issue = sampler.visibility_issue(state)
        self.assertIn("window 31", issue)
        self.assertIn("owner Dock", issue)
        self.assertIn("alpha 1.0", issue)
        self.assertIsNone(sampler.visibility_issue(visible()))

    def test_display_selection_auto_pins_a_single_awake_display(self):
        displays = [dict(id=1, awake=True, visibleFrame=[0, 0, 1280, 720])]
        with patch("reading_fixture.subprocess.check_output", return_value=json.dumps(displays)) as probe:
            self.assertEqual(resolve_benchmark_display("window-probe"), 1)
        probe.assert_called_once_with(["window-probe", "--display-geometry"], text=True, timeout=5)

    def test_display_selection_requires_explicit_id_when_multiple_displays_are_awake(self):
        displays = [dict(id=1, awake=True, visibleFrame=[0, 0, 1280, 720]),
                    dict(id=3, awake=True, visibleFrame=[1280, 0, 1920, 1080])]
        with patch("reading_fixture.subprocess.check_output", return_value=json.dumps(displays)):
            with self.assertRaisesRegex(ValueError, r"--display-id.*\[1, 3\]"):
                resolve_benchmark_display("window-probe")

    def test_display_selection_honors_only_the_requested_awake_display(self):
        displays = [dict(id=1, awake=True, visibleFrame=[0, 0, 1280, 720]),
                    dict(id=3, awake=True, visibleFrame=[1280, 0, 1920, 1080])]
        with patch("reading_fixture.subprocess.check_output", return_value=json.dumps(displays)):
            self.assertEqual(resolve_benchmark_display("window-probe", 1), 1)
            with self.assertRaisesRegex(ValueError, "Requested display 2"):
                resolve_benchmark_display("window-probe", 2)

    def test_display_selection_fails_closed_for_asleep_or_invalid_geometry(self):
        for displays in ([dict(id=1, awake=False, visibleFrame=[0, 0, 1280, 720])],
                         [dict(id=1, awake=True, visibleFrame=[0, 0, 0, 720])],
                         [dict(id=1, awake=True, visibleFrame=[0, 0, float("nan"), 720])],
                         [dict(id=1, awake=True, visibleFrame=[0, 0, 1280, float("inf")])],
                         {"id": 1}):
            with self.subTest(displays=displays), patch(
                    "reading_fixture.subprocess.check_output", return_value=json.dumps(displays)):
                with self.assertRaises(ValueError):
                    resolve_benchmark_display("window-probe", 1)

    def test_display_selection_reports_unknown_console_state_without_claiming_screen_is_locked(self):
        failure = subprocess.CalledProcessError(2, ["window-probe", "--display-geometry"])
        with patch("reading_fixture.subprocess.check_output", side_effect=failure):
            with self.assertRaisesRegex(ValueError,
                                        "interactive console session; lock state is unknown and no trial was started"):
                resolve_benchmark_display("window-probe", 1)

    def test_competitor_cli_refuses_ambiguous_display_before_creating_trial_or_launching(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            probe = root / "window-probe"
            probe.touch()
            output = root / "trial"
            displays = [dict(id=1, awake=True, visibleFrame=[0, 0, 1280, 720]),
                        dict(id=3, awake=True, visibleFrame=[1280, 0, 1920, 1080])]
            arguments = ["run-editor-reading.py", "zed", str(root / "project"), str(output),
                         "--window-probe", str(probe)]
            saved_resolver = editor.resolve_benchmark_display
            editor.resolve_benchmark_display = resolve_benchmark_display
            try:
                with patch.object(sys, "argv", arguments), \
                        patch("reading_fixture.subprocess.check_output", return_value=json.dumps(displays)), \
                        contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as error:
                        editor.main()
            finally:
                editor.resolve_benchmark_display = saved_resolver
            self.assertEqual(error.exception.code, 2)
            self.assertFalse(output.exists())

    def test_loffo_cli_refuses_ambiguous_display_before_creating_trial_or_launching(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            probe = root / "window-probe"
            probe.touch()
            output = root / "trial"
            displays = [dict(id=1, awake=True, visibleFrame=[0, 0, 1280, 720]),
                        dict(id=3, awake=True, visibleFrame=[1280, 0, 1920, 1080])]
            arguments = ["run-loffo-reading.py", str(root / "project"), str(output),
                         "--window-probe", str(probe)]
            saved_resolver = loffo.resolve_benchmark_display
            loffo.resolve_benchmark_display = resolve_benchmark_display
            try:
                with patch.object(sys, "argv", arguments), \
                        patch("reading_fixture.subprocess.check_output", return_value=json.dumps(displays)), \
                        contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as error:
                        loffo.main()
            finally:
                loffo.resolve_benchmark_display = saved_resolver
            self.assertEqual(error.exception.code, 2)
            self.assertFalse(output.exists())

    def test_full_display_dock_backdrop_is_ignored_only_outside_its_visible_frame(self):
        state = visible()
        state["dockPID"] = 100
        display = state["windows"][0]["displays"][0]
        display["frame"] = [[0, 0], [1280, 800]]
        display["visibleFrame"] = [[0, 0], [1280, 760]]
        state["windows"][0]["overlaps"].append(dict(
            layer=20, windowNumber=31, ownerPID=100, ownerName="Dock", alpha=1.0, sharingState=0,
            bounds=[[0, 0], [1280, 800]]))
        self.assertIsNone(sampler.visibility_issue(state))

        overlap = state["windows"][0]["overlaps"][0]
        overlap["ownerPID"] = 101
        self.assertIn("window 31", sampler.visibility_issue(state))
        overlap["ownerPID"] = 100
        overlap["layer"] = 21
        self.assertIn("window 31", sampler.visibility_issue(state))
        overlap["layer"] = 20
        display["visibleFrame"] = display["frame"]
        self.assertIn("window 31", sampler.visibility_issue(state))
        display["visibleFrame"] = [[0, 0], [1280, 760]]
        state["windows"][0]["bounds"] = [[0, 40], [1280, 740]]
        self.assertIn("window 31", sampler.visibility_issue(state))

    def test_foreground_document_cohort_allows_only_same_process_document_overlap(self):
        state = visible()
        state["windows"] = []
        for number in range(1, 6):
            state["windows"].append(dict(number=number, bounds=[[0, 0], [1280, 720]],
                displays=[dict(id=3, currentModeHz=60, awake=True, containsWindow=True)],
                overlaps=[] if number == 1 else [dict(ownedByTarget=True, windowNumber=1)]))
        self.assertIsNone(sampler.visibility_issue(state, 3, [1, 2, 3, 4, 5],
                                                   allow_document_cohort=True))
        state["windows"][2]["overlaps"].append(dict(ownedByTarget=False, ownerName="Dock", windowNumber=99))
        self.assertIn("Dock", sampler.visibility_issue(
            state, 3, [1, 2, 3, 4, 5], allow_document_cohort=True))

    def test_activation_trace_rejects_a_transient_foreground_change(self):
        trace = [dict(type="ready", frontmostPID=123, uptimeSeconds=10.0),
                 dict(type="activation", pid=456, uptimeSeconds=20.0),
                 dict(type="activation", pid=123, uptimeSeconds=20.2)]
        result = sampler.activation_watch_result(trace, 123)
        self.assertEqual(result["status"], "foreground-changed")
        self.assertEqual(result["otherForegroundPIDs"], [456])

    def test_activation_trace_rejects_an_unbound_or_incomplete_event(self):
        for trace in ([], [dict(type="ready", frontmostPID=456, uptimeSeconds=10.0)],
                      [dict(type="ready", frontmostPID=123, uptimeSeconds=10.0),
                       dict(type="activation", pid=456)]):
            with self.subTest(trace=trace), self.assertRaises(ValueError):
                sampler.activation_watch_result(trace, 123)

    def test_activation_trace_rejects_non_object_and_out_of_order_events(self):
        for trace in (["ready"],
                      [dict(type="ready", frontmostPID=123, uptimeSeconds=10.0), ["activation"]],
                      [dict(type="ready", frontmostPID=123, uptimeSeconds=10.0),
                       dict(type="activation", pid=123, uptimeSeconds=9.0)]):
            with self.subTest(trace=trace), self.assertRaises(ValueError):
                sampler.activation_watch_result(trace, 123)

    def test_activation_watch_start_failure_reaps_the_monitor(self):
        process = Mock()
        process.poll.return_value = None

        for index, readiness in enumerate(("{invalid json}\n", '["ready"]\n', '"ready"\n')):
            process.reset_mock()
            process.poll.return_value = None

            def launch(_command, *, stdout, **_kwargs):
                stdout.write(readiness)
                stdout.flush()
                return process

            with tempfile.TemporaryDirectory() as temporary:
                output = Path(temporary) / f"activation-{index}.jsonl"
                expected = "invalid readiness data" if index == 0 else "Target was not foreground"
                with patch.object(sampler.subprocess, "Popen", side_effect=launch), \
                        self.assertRaisesRegex(ValueError, expected):
                    sampler.start_activation_watch("probe", output, 123)
            process.terminate.assert_called_once()
            process.wait.assert_called_once_with(timeout=3)

    def test_activation_watch_timeout_kills_and_reaps_the_monitor(self):
        process = Mock()
        process.poll.return_value = None
        process.wait.side_effect = [subprocess.TimeoutExpired("probe", 3), None]
        with self.assertRaisesRegex(ValueError, "forced stop"):
            sampler.stop_activation_watch(process, Path("unused"), 123)
        process.terminate.assert_called_once()
        process.kill.assert_called_once()
        self.assertEqual(process.wait.call_count, 2)

    def test_titlebar_control_requires_matching_ax_buttons_and_preserves_occlusion(self):
        state = visible()
        document = state["windows"][0]
        document["number"] = 17
        control = dict(document, number=18, bounds=[[6, 6], [66, 20]])
        state["windows"].insert(0, control)
        document["overlaps"] = [dict(layer=0, ownedByTarget=True, windowNumber=18)]
        self.assertIsNotNone(sampler.visibility_issue(state, 3, [17]))
        state["documentTitlebars"] = [dict(documentNumber=17, buttonBounds=[
            [[9, 8], [15, 15]], [[32, 8], [15, 15]], [[55, 8], [15, 15]]])]
        self.assertIsNone(sampler.visibility_issue(state, 3, [17]))
        document["overlaps"].append(dict(layer=0, ownedByTarget=False, windowNumber=55))
        self.assertIsNotNone(sampler.visibility_issue(state, 3, [17]))
        document["overlaps"].pop()
        control["bounds"] = [[4, 6], [90, 20]]
        self.assertIsNotNone(sampler.visibility_issue(state, 3, [17]))

    def test_companion_process_tree_is_measured_as_a_union(self):
        process_rows = '10 1\n11 10\n20 1\n21 20\n22 21\n99 1'
        with patch.object(sampler, "run", return_value=process_rows):
            self.assertEqual(sampler.process_tree((10, 20)), {10, 11, 20, 21, 22})
            with self.assertRaisesRegex(ValueError, "exited"):
                sampler.process_tree((10, 200))

    def test_both_companion_windows_must_remain_visible(self):
        main = visible()
        side = visible()
        side["frontmost"] = False
        side["windows"][0]["number"] = 2
        with patch.object(sampler, "run", side_effect=[json.dumps(main), json.dumps(side)]):
            state, reason = sampler.visible_window("probe", 123, 3, [1], (124, 2))
            self.assertIsNone(reason)
            self.assertEqual(sampler.geometry(state)[1], side["windows"])
        side["windows"][0]["overlaps"].append({"ownedByTarget": False})
        with patch.object(sampler, "run", side_effect=[json.dumps(main), json.dumps(side)]):
            self.assertIn("overlap", sampler.visible_window("probe", 123, 3, [1], (124, 2))[1])

    def test_requested_display_is_required_even_if_the_window_is_otherwise_visible(self):
        self.assertIsNone(sampler.visibility_issue(visible(), 3))
        self.assertIn("expected display 2", sampler.visibility_issue(visible(), 2))

    def trial(self, *, endpoint="ok", wall_gap=0, transient_start=False, replaced_pid=False,
              activation_result=None):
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
                    (sampler, "start_activation_watch", {"return_value": object()}),
                    (sampler, "stop_activation_watch", {"return_value": dict(
                        status="verified", targetPID=123, initialForegroundPID=123, events=[])
                        if activation_result is None else activation_result}),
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
        self.assertEqual(report["activationWatch"]["status"], "verified")
        self.assertAlmostEqual(report["singleCorePercent"], 1.0)

    def test_transient_foreground_change_invalidates_the_interval(self):
        report = self.trial(activation_result=dict(
            status="foreground-changed", targetPID=123, initialForegroundPID=123,
            events=[dict(pid=456, uptimeSeconds=20.0)], otherForegroundPIDs=[456]))
        self.assertEqual(report["status"], "incomplete")
        self.assertIn("became foreground", report["reason"])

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

    def test_skip_ui_when_console_is_unavailable(self):
        with patch.object(editor.subprocess, "check_output", return_value="unavailable"):
            with self.assertRaisesRegex(ValueError, "console session unavailable"):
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


class EditorLaunchIsolationTests(unittest.TestCase):
    def test_competitor_profiles_and_user_data_paths_are_confined_to_trial(self):
        for name, executable in (
            ("vscode", Path("/Applications/Visual Studio Code.app/Contents/MacOS/Code")),
            ("zed", Path("/Applications/Zed.app/Contents/MacOS/zed")),
        ):
            with self.subTest(editor=name), tempfile.TemporaryDirectory() as temporary:
                profile = Path(temporary).resolve()
                launch, env, data_directory, config_directory = editor.build_editor_launch(
                    name, executable, profile)
                isolated = [
                    Path(env[key]) for key in (
                        "HOME", "TMPDIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
                        "XDG_CACHE_HOME", "XDG_STATE_HOME",
                    )
                ]
                isolated.extend(path for path in (data_directory, config_directory) if path is not None)
                self.assertTrue(all(path.is_relative_to(profile) for path in isolated))
                for flag in ("--user-data-dir", "--extensions-dir", "--shared-data-dir",
                             "--agent-plugins-dir", "--agents-user-data-dir", "--agents-extensions-dir"):
                    if flag in launch:
                        value = Path(launch[launch.index(flag) + 1])
                        self.assertTrue(value.is_relative_to(profile), (name, flag, value))
                self.assertNotIn("VSCODE_IPC_HOOK_CLI", env)
                self.assertNotIn("GIT_CONFIG_GLOBAL", env)

    def test_competitor_launchers_request_each_project_in_its_own_window(self):
        with tempfile.TemporaryDirectory() as temporary:
            profile = Path(temporary).resolve()
            projects = [profile / f"project-{index}" for index in range(5)]
            for name, executable, window_flag in (
                ("vscode", Path("/Applications/Visual Studio Code.app/Contents/MacOS/Code"),
                 "--new-window"),
                ("zed", Path("/Applications/Zed.app/Contents/MacOS/zed"), None),
            ):
                launch, _, _, _ = editor.build_editor_launch(name, executable, profile)
                commands = editor.build_window_launches(name, launch, projects)
                self.assertEqual(len(commands), 5)
                for command, project in zip(commands, projects):
                    self.assertEqual(command[0], str(executable))
                    if window_flag is not None:
                        self.assertIn(window_flag, command)
                        self.assertEqual(command.count(window_flag), 1)
                    else:
                        self.assertNotIn("--new", command)
                    self.assertEqual(command[-2:], [str(project), str(project / "reading.ts")])

    def test_competitor_launcher_rejects_partial_multiwindow_fixture(self):
        with self.assertRaisesRegex(ValueError, "one or five"):
            editor.build_window_launches("zed", ["zed"], [Path("one"), Path("two")])

    def test_competitor_cli_rejects_partial_window_count_before_creating_trial_output(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            output = root / "partial trial"
            arguments = ["run-editor-reading.py", "zed", str(root / "project"), str(output),
                         "--additional-project", str(root / "second"), "--window-probe", str(root / "probe")]
            with patch.object(sys, "argv", arguments), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as error:
                    editor.main()
            self.assertEqual(error.exception.code, 2)
            self.assertFalse(output.exists())

    def test_competitor_launcher_requests_all_additional_windows_and_records_logs(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            projects = [output / f"project-{index}" for index in range(5)]
            launch, env, _, _ = editor.build_editor_launch(
                "zed", Path("/Applications/Zed.app/Contents/MacOS/zed"), output / "profile")
            commands = editor.build_window_launches("zed", launch, projects)
            reports = [dict(project=str(project), status="pending") for project in projects]
            observed = []

            def request(command, **kwargs):
                observed.append((command, kwargs["timeout"]))
                return subprocess.CompletedProcess(command, 0)

            editor.request_additional_windows(commands, reports, output, env, run=request)
            self.assertEqual([command for command, _ in observed], commands[1:])
            self.assertEqual([timeout for _, timeout in observed], [30] * 4)
            self.assertEqual([item["status"] for item in reports[1:]], ["requested"] * 4)
            self.assertEqual([item["exitCode"] for item in reports[1:]], [0] * 4)
            self.assertTrue(all((output / f"window-{index}-launch.log").exists()
                                for index in range(2, 6)))

    def test_competitor_launcher_records_failed_and_timed_out_window_requests(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            projects = [output / f"project-{index}" for index in range(5)]
            launch, env, _, _ = editor.build_editor_launch(
                "vscode", Path("/Applications/Visual Studio Code.app/Contents/MacOS/Code"), output / "profile")
            commands = editor.build_window_launches("vscode", launch, projects)
            reports = [dict(project=str(project), status="pending") for project in projects]
            calls = []

            def reject(command, **_):
                calls.append(command)
                return subprocess.CompletedProcess(command, 9)

            with self.assertRaisesRegex(ValueError, "rejected window 2"):
                editor.request_additional_windows(commands, reports, output, env, run=reject)
            self.assertEqual(calls, [commands[1]])
            self.assertEqual(reports[1]["status"], "failed")
            self.assertEqual(reports[1]["exitCode"], 9)

            def timeout(*_, **__):
                raise subprocess.TimeoutExpired(commands[1], 30)

            with self.assertRaisesRegex(ValueError, "did not finish.*30 seconds"):
                editor.request_additional_windows(commands, reports, output, env, run=timeout)
            self.assertEqual(reports[1]["status"], "timed-out")

    def test_zed_config_and_user_data_are_both_isolated(self):
        with tempfile.TemporaryDirectory() as temporary:
            profile = Path(temporary) / "zed trial"
            command, env, data_directory, config_directory = editor.build_editor_launch(
                "zed", Path("/Applications/Zed.app/Contents/MacOS/zed"), profile)
            self.assertIn("--user-data-dir", command)
            self.assertEqual(command[command.index("--user-data-dir") + 1], str(profile / "data"))
            self.assertEqual(data_directory, profile / "data")
            self.assertEqual(config_directory, profile / "config")
            self.assertEqual(env["XDG_CONFIG_HOME"], str(profile / "config"))
            self.assertEqual(Path(env["HOME"]), profile / "home")
            self.assertEqual(Path(env["TMPDIR"]), profile / "tmp")
            for key in ("XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME"):
                self.assertEqual(Path(env[key]).parent, profile)

    def test_vscode_settings_extensions_and_home_scoped_storage_are_isolated(self):
        with tempfile.TemporaryDirectory() as temporary:
            profile = Path(temporary) / "vscode trial"
            command, env, data_directory, config_directory = editor.build_editor_launch(
                "vscode", Path("/Applications/Visual Studio Code.app/Contents/MacOS/Code"), profile)
            self.assertEqual(data_directory, profile)
            self.assertIsNone(config_directory)
            self.assertEqual(Path(env["HOME"]), profile / "home")
            self.assertEqual(Path(env["TMPDIR"]), profile / "tmp")
            for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME"):
                self.assertEqual(Path(env[key]).parent, profile)
            for option in ("--user-data-dir", "--extensions-dir", "--shared-data-dir",
                           "--agent-plugins-dir", "--agents-user-data-dir", "--agents-extensions-dir"):
                path = Path(command[command.index(option) + 1])
                if option == "--user-data-dir":
                    self.assertEqual(path, profile)
                else:
                    self.assertEqual(path.parent, profile)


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
        fixture = dict(root=str(self.root), changed=100, brand="Loffo", branch="benchmark", lines=20000)
        evidence = dict(pid=123, document=str(self.root / "reading.ts"), branch="benchmark", trust="trusted",
                        visibleCode=expected_line("Loffo", 0), visibleLineIndex=0, windowNumber=11,
                        highlightedSyntax=True, verificationMethod="visual")
        process = Mock(pid=123)
        process.poll.return_value = None
        path = self.profile / "verified-ui.json"
        with patch.object(editor.subprocess, "check_output", return_value="available"):
            for count in (None, 99, 100):
                with self.subTest(changedFiles=count):
                    path.write_text(json.dumps(dict(pid=123, windowCount=1, documents=[dict(evidence, changedFiles=count)])))
                    if count == 100:
                        editor.await_ui(self.profile, process, [fixture], "probe")
                    else:
                        with self.assertRaisesRegex(ValueError, "changed-file count"):
                            editor.await_ui(self.profile, process, [fixture], "probe")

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
                process.wait.return_value = 0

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
                        patch.object(editor, "activate_window", side_effect=lambda *_: events.append("activate") or "requested"), \
                        patch.object(editor, "subprocess", commands), patch.object(editor, "await_ui", return_value=[11]), patch.object(editor, "settle", return_value=30), \
                        patch.object(editor, "measurement_environment", return_value={}), patch.object(editor, "read_fixtures",
                                     side_effect=[{}, {} if fixture_rechecked else {"changed": True}]), \
                        patch.object(editor.tempfile, "TemporaryDirectory", return_value=profile), \
                        patch.object(editor, "git_diagnostics", side_effect=[before, after]), \
                        contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(editor.main(), int(status != "sampled"))
                report = json.loads((output / "trial.json").read_text())
                self.assertEqual(report["status"], status)
                self.assertEqual(report["fixtureRechecked"], fixture_rechecked)
                self.assertEqual(Path(report["temporaryDirectory"]), Path(profile.name).parent.resolve())
                self.assertEqual("beforeSampling" in report["gitExtension"], "reason" not in before)
                self.assertEqual("afterTrial" in report["gitExtension"], "reason" not in after)
                self.assertEqual((output / "idle.json").exists(), starts_sampling)
                self.assertEqual(events, ["activate", "sample"] if starts_sampling else ["activate"])
                launch_args = commands.Popen.call_args.args[0]
                for flag in ("--user-data-dir", "--extensions-dir", "--shared-data-dir", "--agent-plugins-dir",
                             "--agents-user-data-dir", "--agents-extensions-dir"):
                    self.assertTrue(Path(launch_args[launch_args.index(flag) + 1]).is_relative_to(self.profile))
                launch_env = commands.Popen.call_args.kwargs["env"]
                self.assertEqual(Path(launch_env["HOME"]), self.profile / "home")
                self.assertEqual(Path(launch_env["TMPDIR"]), self.profile / "tmp")


class LoffoLaunchOrderTests(unittest.TestCase):
    def trial(self, *, activate=False, placement_confirmed=True, final_fixture_changed=False,
              mode="reading", changed_end=False, five_cell=False, slots=None, viewport_proof=False,
              console_available=True):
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
                self.assertIn("--benchmark-activate", args[0])
                self.assertEqual("--benchmark-five-window-cell" in args[0], five_cell)
                if mode != "reading":
                    argv = args[0]
                    self.assertIn("--diff", argv)
                    self.assertEqual(argv[argv.index("--benchmark-verify-diff") + 1], mode)
                    self.assertEqual(argv[argv.index("-Loffo.diffDisplayMode.sideBySide") + 1],
                                     "YES" if mode == "side-by-side" else "NO")
                (output / "native.json").write_text(json.dumps(dict(
                    arrangementDisplayID=3, arrangementConfirmed=placement_confirmed,
                    layoutSlotCount=slots, verifiesViewports=viewport_proof)))
                yield process

            def read_command(args, **kwargs):
                if args == ["/usr/bin/sw_vers", "-buildVersion"]:
                    return "25G241"
                if args == [probe, "--session"]:
                    return "available" if console_available else "unavailable"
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
                if console_available:
                    process.terminate.assert_called_once_with()
                    process.wait.assert_called_once_with(timeout=15)
                return {"gitHead": "changed"} if final_fixture_changed else initial_metadata

            def end_request(sig):
                self.assertEqual(sig, loffo.signal.SIGUSR1)
                events.append("end-request")
                (output / "native-end.json").write_text(json.dumps({"end": True}))

            process.send_signal.side_effect = end_request

            def inspect(report, pid, fixtures, *, native, mode):
                events.append("end-ready" if report.get("end") else "ready")
                return [12] if report.get("end") and changed_end else [11]

            commands = Mock(Popen=launch, check_output=read_command, run=run_command,
                            TimeoutExpired=subprocess.TimeoutExpired, SubprocessError=subprocess.SubprocessError)
            args = ["run-loffo-reading", str(fixture), str(output), "--app", str(app),
                    "--window-probe", str(probe), "--display-id", "3"]
            if five_cell:
                args.append("--five-window-cell")
            if mode != "reading":
                args += ["--mode", mode]
            if activate:
                args.append("--activate-once")
            with patch.object(sys, "argv", args), patch.object(loffo, "subprocess", commands), \
                    patch.object(loffo, "activate_window", side_effect=lambda *_: events.append("activate") or "requested"), \
                    patch.object(loffo, "verify_bundle_integrity", return_value={
                        "status": "valid", "trustEvaluated": False, "checks": ["strict-seal"]}), \
                    patch.object(loffo, "measurement_environment", return_value={}), patch.object(loffo, "settle", side_effect=lambda _: events.append("settle") or 30), \
                    patch.object(loffo, "read_fixtures", side_effect=verify_fixture), \
                    patch.object(loffo, "document_evidence", side_effect=inspect), \
                    contextlib.redirect_stdout(io.StringIO()):
                exit_code = loffo.main()
            if console_available:
                process.terminate.assert_called_once_with()
            else:
                process.terminate.assert_not_called()
                self.assertFalse((output / "app.log").exists())
            self.assertEqual(metadata_reads, [[fixture], [fixture]])
            return exit_code, events, json.loads((output / "trial.json").read_text())

    def test_default_does_not_request_activation(self):
        exit_code, events, report = self.trial()
        self.assertEqual((exit_code, events), (0, ["ready", "settle", "sample"]))
        self.assertEqual(report["activation"], "not requested")
        self.assertEqual(report["version"], "test")
        self.assertIs(report["fixtureRechecked"], True)

    def test_requests_activation_once_before_readiness(self):
        exit_code, events, report = self.trial(activate=True)
        self.assertEqual((exit_code, events), (0, ["activate", "ready", "settle", "sample"]))
        self.assertEqual(report["activation"], "requested")

    def test_unavailable_console_records_exclusion_without_launch(self):
        code, events, report = self.trial(console_available=False, mode="unified")
        self.assertEqual((code, events, report["status"]), (1, [], "incomplete"))
        self.assertIn("console is unavailable", report["reason"])
        self.assertNotIn("cacheCondition", report)
        self.assertEqual(report["mode"], "unified")
        self.assertEqual(report["binarySHA256"], hashlib.sha256(b"test executable").hexdigest())

    def test_unconfirmed_placement_prevents_sampling(self):
        exit_code, events, report = self.trial(activate=True, placement_confirmed=False)
        self.assertEqual((exit_code, events), (1, ["activate", "ready"]))
        self.assertIn("did not verify placement", report["reason"])

    def test_changed_fixture_invalidates_a_sampled_interval(self):
        exit_code, events, report = self.trial(final_fixture_changed=True)
        self.assertEqual((exit_code, events), (1, ["ready", "settle", "sample"]))
        self.assertEqual(report["status"], "incomplete")
        self.assertIs(report["fixtureRechecked"], False)
        self.assertIn("Fixture changed", report["cleanupOrFixtureError"])


    def test_diff_requires_a_matching_second_snapshot_after_resource_sampling(self):
        for mode in ("unified", "side-by-side"):
            for changed in (False, True):
                with self.subTest(mode=mode, changed=changed):
                    code, events, report = self.trial(mode=mode, changed_end=changed)
                    self.assertEqual(events, ["ready", "settle", "sample", "end-request", "end-ready"])
                    self.assertEqual(code, int(changed))
                    self.assertEqual(report["mode"], mode)
                    self.assertEqual(report["status"], "incomplete" if changed else "sampled")


    def test_control_geometry_requires_native_confirmation_and_reading_recheck(self):
        for slots in (None, 1, 5):
            code, events, _ = self.trial(five_cell=True, slots=slots, viewport_proof=True)
            self.assertEqual(code, int(slots != 5))
            self.assertEqual(events, ["ready", "settle", "sample", "end-request", "end-ready"]
                             if slots == 5 else ["ready"])


class StandardFixtureTests(unittest.TestCase):
    def test_committed_tree_and_every_modified_file_are_part_of_workload(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, TMPDIR=tmp)
            generator = Path(__file__).with_name("generate-standard.py")
            managed = json.loads(subprocess.check_output([sys.executable, generator], env=env))
            root = Path(managed["root"])
            self.assertTrue(root.resolve().is_relative_to(Path(tmp).resolve()))
            fixture_metadata(root, clean_environment())
            secondary = root / "files/group000/file00000.txt"
            original = secondary.read_bytes()
            for altered in (original.upper(), original + b"x" * 65536):
                secondary.write_bytes(altered)
                with self.assertRaisesRegex(ValueError, "standard"):
                    fixture_metadata(root, clean_environment())
            secondary.write_bytes(original)
            untouched = root / "files/group010/file01000.txt"
            untouched.write_text("changed baseline\n")
            cmds = [["add", str(untouched)], ["-c", "core.hooksPath=/dev/null", "-c", "gc.auto=0",
                     "commit", "-m", "baseline changed"]]
            for args in cmds:
                subprocess.run(["git", "-C", root, *args], check=True, stdout=subprocess.DEVNULL)
            with self.assertRaisesRegex(ValueError, "Committed tree"):
                fixture_metadata(root, clean_environment())


class LoffoReadinessTests(unittest.TestCase):
    def test_document_match_requires_settled_git_listing_and_changes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            fixture = dict(root=str(root), tracked=10000, bytes=1120000, branch="benchmark", changed=100, brand="Loffo", lines=20000)
            git = dict(branch="benchmark", usesGitListing=True, monitoring=True, changesCount=100,
                       refreshing=False, listingWarning="", changesError="")
            model = dict(project=str(root), listedFiles=10000, selected="reading.ts", bytes=1120000,
                         mode="reading", updating=False, error="", textKit2=True, nativeTextMatches=1,
                         syntaxSpans=80000, git=git, windowNumber=11, highlightedSyntax=True, visibleLineIndex=0,
                         visibleLineSHA256=hashlib.sha256(expected_line("Loffo", 0).encode()).hexdigest())
            native = dict(pid=123, windowCount=1, models=[model])
            process = Mock(pid=123)
            document_evidence(native, process.pid, [fixture], native=True)

            for key, value in (("branch", "main"), ("usesGitListing", False), ("monitoring", False),
                               ("changesCount", None), ("changesCount", 99), ("changesCount", 100.0),
                               ("refreshing", True),
                               ("listingWarning", "fallback listing"), ("changesError", "incomplete")):
                with self.subTest(key=key, value=value), self.assertRaisesRegex(ValueError, "Native Git"):
                    model["git"] = {**git, key: value}
                    document_evidence(native, process.pid, [fixture], native=True)
            del model["git"]
            with self.assertRaisesRegex(ValueError, "Native Git"):
                document_evidence(native, process.pid, [fixture], native=True)


if __name__ == "__main__":
    unittest.main()
