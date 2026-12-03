"""Offline quality controls for the three-editor visible idle report."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest


from reading_fixture import MANIFEST, expected_line

spec = importlib.util.spec_from_file_location(
    "reading_idle_summary", Path(__file__).with_name("summarize-reading-idle.py"))
summary = importlib.util.module_from_spec(spec)
spec.loader.exec_module(summary)


class ReadingIdleSummaryTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.fixture = dict(root=str(self.root / "fixture"), brand="Loffo", **MANIFEST["Loffo"], gitHead="0" * 40,
                            branch="benchmark", tracked=10000, changed=100, bytes=1120000, lines=20000)
        self.environment = dict(machine="Mac17,1", chip="M5", memoryBytes=16 * 1024**3, osBuild="25G241",
                                powerSource="AC Power", bootSessionSHA256="a" * 64)
        self.paths = []

    def trial(self, editor, *, footprint=None, cpu_ticks_per_sample=None, display_id=3,
              refresh=60, width=1280, binary=None, started_at=None, omit_sample=False,
              reuse_pid=False, incomplete=None, transformed=None, trial_fields=None,
              native_git_fields=None, changed_files=100, docs=1, ui_fields=None, visible_line_index=0):
        editor_index = summary.EDITORS.index(editor)
        if footprint is None:
            footprint = (100, 500, 250)[editor_index]
        if cpu_ticks_per_sample is None:
            cpu_ticks_per_sample = (10, 100, 20)[editor_index]
        pid = len(self.paths) + 100 if not reuse_pid else 100
        started_at = started_at if started_at is not None else 100 + pid
        directory = self.root / f"{editor}-{len(self.paths)}"
        directory.mkdir()
        path = directory / "trial.json"
        self.paths.append(path)
        byte = str(editor_index) if binary is None else binary
        trial = dict(fixtures=[self.fixture.copy() for _ in range(docs)], status="sampled", binarySHA256=byte * 64,
                     settledSeconds=30.001, environment=self.environment.copy(), endEnvironment=self.environment.copy(),
                     requestedDisplayID=display_id, fixtureRechecked=True, version="known")
        if editor == "loffo":
            trial.update(cacheCondition="fresh application process; OS file cache not cleared")
            model = dict(project=self.fixture["root"], selected="reading.ts", mode="reading", updating=False,
                         error=None, bytes=1120000, listedFiles=10000, syntaxSpans=80000,
                         textKit2=True, nativeTextMatches=1, visibleLineIndex=visible_line_index,
                         highlightedSyntax=True,
                         visibleLineSHA256=hashlib.sha256(
                             expected_line("Loffo", visible_line_index).encode()).hexdigest())
            model["git"] = dict(branch="benchmark", usesGitListing=True, monitoring=True, changesCount=100,
                                refreshing=False, listingWarning="", changesError="")
            model["git"].update(native_git_fields or {})
            (directory / "native.json").write_text(json.dumps(dict(pid=pid, windowCount=docs, models=[dict(model, windowNumber=pid+20+i) for i in range(docs)])))
        else:
            profile = Path(tempfile.gettempdir()) / f"loffo-{editor}-trial-{self.root.name}-{len(self.paths)}"
            data_directory = profile if editor == "vscode" else profile / "data"
            config_directory = None if editor == "vscode" else profile / "config"
            trial.update(editor=editor, pid=pid, version="known", profile=str(profile),
                         temporaryDirectory=str(Path(tempfile.gettempdir()).resolve()),
                         userDataDirectory=str(data_directory),
                         configDirectory=str(config_directory) if config_directory else None,
                         profileRemoved=True,
                         cacheCondition="fresh application process and isolated profile; OS file cache unchanged")
            ui = dict(branch="benchmark", trust="trusted",
                      visibleCode=expected_line("Loffo", visible_line_index),
                      visibleLineIndex=visible_line_index,
                      verificationMethod="visual", highlightedSyntax=True,
                      document=self.fixture["root"] + "/reading.ts", changedFiles=changed_files)
            ui.update(ui_fields or {})
            (directory / "verified-ui.json").write_text(json.dumps(dict(pid=pid, windowCount=docs,
                documents=[dict(ui, windowNumber=pid+20+i) for i in range(docs)])))
            if editor == "vscode":
                trial["gitExtension"] = {phase: {self.fixture["root"]: {"proof": ["valid status"]}} for phase in ("beforeSampling", "afterTrial")}
        if incomplete:
            trial.update(status="incomplete", reason=incomplete)
        trial.update(trial_fields or {})
        path.write_text(json.dumps(trial))

        window = dict(number=pid + 20, bounds=[[1832, 284], [width, 720]], overlaps=[],
                      displays=[dict(id=display_id, currentModeHz=refresh, awake=True, containsWindow=True)])
        windows = [dict(window, number=pid+20+i, bounds=[[1832+i*width, 284], [width, 720]]) for i in range(docs)]
        state = dict(pid=pid, consoleAvailable=True, frontmost=True, windows=windows)
        def resources(ticks, memory):
            return dict(timebase=[1, 1], summedFootprintBytes=memory,
                        usage={str(pid): dict(pid=pid, startedAt=started_at, physicalFootprintBytes=memory,
                                              ownCPUTicks=ticks, reapedChildCPUTicks=2)})
        def endpoint(ticks, memory):
            return dict(before=state, after=state, status="sampled", resources=resources(ticks, memory),
                        summedFootprintBytes=memory)
        idle = dict(pid=pid, status="sampled", resourceMethod=summary.RESOURCE_METHOD,
                    durationSeconds=60, treeCpuSeconds=12 * cpu_ticks_per_sample / 1e9,
                    singleCorePercent=20 * cpu_ticks_per_sample / 1e9, requestedDisplayID=display_id,
                    initialFootprint=endpoint(0, footprint + 20),
                    terminalFootprint=endpoint(cpu_ticks_per_sample * 12, footprint),
                    samples=[dict(elapsed=5*index, window=state,
                                  resources=resources(cpu_ticks_per_sample * index, footprint))
                             for index in range(12 if omit_sample else 13)])
        if transformed:
            transformed(idle)
        (directory / "idle.json").write_text(json.dumps(idle))
        return path

    def populate(self):
        for editor in summary.EDITORS:
            for _ in range(3):
                self.trial(editor)

    def test_matched_runs_compare_each_metric_against_each_editor(self):
        self.populate()
        report = summary.summarize(self.paths)
        self.assertEqual(report["excluded"], [])
        group, = report["groups"]
        self.assertEqual(group["status"], "matched")
        self.assertEqual(group["counts"], {"loffo": 3, "vscode": 3, "zed": 3})
        metrics = group["metrics"]
        terminal = metrics["terminalPhysicalFootprintBytes"]
        self.assertEqual(terminal["median"], {"loffo": 100, "vscode": 500, "zed": 250})
        self.assertEqual(terminal["range"], {"loffo": [100, 100], "vscode": [500, 500], "zed": [250, 250]})
        self.assertEqual(terminal["loffoReductionPercent"], {"vscode": 80.0, "zed": 60.0})
        self.assertTrue(terminal["atLeast60PercentAgainstBoth"])
        self.assertAlmostEqual(metrics["idleTreeCPUSeconds"]["median"]["loffo"], 120 / 1e9)

    def test_higher_footprint_reports_a_negative_reduction(self):
        runs = {editor: [{"metrics": {"bytes": size}}] for editor, size in
                (("loffo", 250), ("vscode", 200), ("zed", 500))}
        change = summary.metric_comparison(runs, "bytes")["loffoReductionPercent"]
        self.assertEqual(change, {"vscode": -25, "zed": 50})

    def test_insufficient_includes_rejection_reasons(self):
        self.trial("loffo")
        self.trial("zed", incomplete="Lost foreground at 15 seconds")
        self.trial("zed", omit_sample=True)
        report = summary.summarize(self.paths)
        self.assertEqual([trial["reason"] for trial in report["excluded"]],
                         ["Lost foreground at 15 seconds", "Missing idle observations"])
        self.assertNotIn("metrics", report["groups"][0])

    def test_public_report_preserves_measurements_without_local_identifiers(self):
        self.populate()
        self.trial("zed", incomplete=f"Failed to open {self.root / 'personal-profile'}")
        local = summary.summarize(self.paths)
        public = summary.public_report(local)
        encoded = json.dumps(public)
        self.assertNotIn(str(self.root), encoded)
        self.assertNotIn("personal-profile", encoded)
        self.assertNotIn("bootSessionSHA256", encoded)
        self.assertNotIn("gitHead", encoded)
        self.assertEqual(public["excludedTrialCount"], 1)
        self.assertEqual(public["groups"][0]["metrics"], local["groups"][0]["metrics"])
        published_window, = public["groups"][0]["windows"]
        self.assertEqual(published_window["document"]["sha256"], self.fixture["sha256"])
        self.assertEqual((published_window["fixture"], published_window["display"]), (1, 1))

    def test_display_id_refresh_and_geometry_must_all_match(self):
        self.populate()
        for mismatch in (dict(display_id=4), dict(refresh=120), dict(width=1281)):
            self.trial("zed", **mismatch)
        report = summary.summarize(self.paths)
        self.assertEqual(len(report["groups"]), 4)
        self.assertEqual([group["status"] for group in report["groups"]].count("matched"), 1)

    def test_visible_starting_line_is_part_of_the_matched_workload(self):
        self.populate()
        for editor in summary.EDITORS:
            for _ in range(3):
                self.trial(editor, visible_line_index=1200)
        groups = summary.summarize(self.paths)["groups"]
        matched = [group for group in groups if group["status"] == "matched"]
        self.assertEqual(len(matched), 2)
        self.assertEqual(
            {group["windows"][0]["document"]["visibleLineIndex"] for group in matched}, {0, 1200})
        public = summary.public_report({"workload": "test", "resourceMethod": summary.RESOURCE_METHOD,
                                        "scope": "test", "groups": matched, "excluded": []})
        self.assertEqual(
            {group["windows"][0]["document"]["visibleLineIndex"] for group in public["groups"]}, {0, 1200})

    def test_mixing_binary_builds_prevents_a_valid_baseline(self):
        self.populate()
        self.trial("loffo", binary="f")
        group, = summary.summarize(self.paths)["groups"]
        self.assertEqual(group["status"], "insufficient")
        self.assertIn("Mixed editor versions or binary hashes: loffo", group["reason"])
        self.assertNotIn("metrics", group)

    def test_requires_matching_git_workload_and_rechecked_fixture(self):
        self.trial("loffo", native_git_fields={"usesGitListing": False})
        self.trial("vscode", trial_fields={"fixtureRechecked": False})
        self.trial("zed", changed_files=None)
        report = summary.summarize(self.paths)
        self.assertEqual(report["groups"], [])
        self.assertIn("Git", report["excluded"][0]["reason"])
        self.assertIn("Fixture was not verified", report["excluded"][1]["reason"])
        self.assertIn("changed-file count", report["excluded"][2]["reason"])

    def test_competitor_user_data_must_remain_inside_the_temporary_profile(self):
        self.trial("zed", trial_fields={
            "userDataDirectory": "/Users/test/Library/Application Support/Zed"})
        report = summary.summarize(self.paths)
        self.assertIn("Editor data directory is outside its temporary profile", report["excluded"][0]["reason"])

    def test_competitor_profile_must_be_owned_by_the_trial_temp_directory(self):
        profile = "/Users/test/Library/Application Support/Zed"
        self.trial("zed", trial_fields={"profile": profile, "userDataDirectory": f"{profile}/data",
                                        "configDirectory": f"{profile}/config"})
        report = summary.summarize(self.paths)
        self.assertIn("Editor profile is not a trial-owned temporary directory",
                      report["excluded"][0]["reason"])

    def test_missing_editor_version_and_macos_build_are_excluded(self):
        self.trial("loffo", trial_fields={"version": None})
        self.trial("zed", trial_fields={"environment": dict(self.environment, osBuild=None)})
        report = summary.summarize(self.paths)
        self.assertEqual([run["reason"] for run in report["excluded"]],
                         ["Missing editor version", "Incomplete machine, RAM, power or boot-session identity"])

    def test_process_identity_change_and_duplicate_launch_are_excluded(self):
        self.trial("loffo")
        self.trial("loffo", reuse_pid=True)
        def replace_member(idle):
            idle["samples"][5]["resources"]["usage"][str(idle["pid"])]["startedAt"] += 1
        self.trial("vscode", transformed=replace_member)
        report = summary.summarize(self.paths)
        self.assertEqual([trial["reason"] for trial in report["excluded"]],
                         ["Duplicate test-process launch", "Process cohort changed during idle"])

    def test_hardware_and_power_are_part_of_the_scenario(self):
        for i, editor in enumerate(summary.EDITORS):
            env = dict(self.environment, machine=f"Mac{i}", powerSource="AC Power" if i == 0 else "Battery Power")
            for _ in range(3):
                self.trial(editor, trial_fields=dict(environment=env, endEnvironment=env))
        self.assertTrue(all(group["status"] == "insufficient" for group in summary.summarize(self.paths)["groups"]))

    def test_false_highlight_boolean_text_wrong_line_or_unrelated_window_fail(self):
        for fields in (dict(highlightedSyntax=False), dict(visibleCode=True),
                       dict(visibleLineIndex=1), dict(verificationMethod="assumed")):
            self.trial("zed", ui_fields=fields)
        self.trial("zed", transformed=lambda data: data["samples"][3]["window"]["windows"][0].update(number=999))
        report = summary.summarize(self.paths)
        self.assertFalse(report["groups"])
        self.assertEqual(len(report["excluded"]), 5)

    def test_post_readiness_delay_and_environment_boundary(self):
        self.trial("loffo", trial_fields={"settledSeconds": 29.99})
        self.trial("vscode", trial_fields={"endEnvironment": dict(self.environment, powerSource="Battery Power")})
        self.assertEqual(len(summary.summarize(self.paths)["excluded"]), 2)

    def test_five_shared_views_have_separate_matched_group(self):
        self.populate()
        for editor in summary.EDITORS:
            for _ in range(3):
                self.trial(editor, docs=5)
        groups = summary.summarize(self.paths)["groups"]
        self.assertEqual(sorted(len(group["windows"]) for group in groups if group["status"] == "matched"), [1, 5])

    def test_zero_competitor_cpu_has_no_percentage(self):
        for editor in summary.EDITORS:
            for _ in range(3):
                self.trial(editor, cpu_ticks_per_sample=0)
        metrics = summary.summarize(self.paths)["groups"][0]["metrics"]["idleSingleCorePercent"]
        self.assertEqual(metrics["loffoReductionPercent"], {"vscode": None, "zed": None})


if __name__ == "__main__":
    unittest.main()
