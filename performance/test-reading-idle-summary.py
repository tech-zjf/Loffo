"""Offline quality controls for the three-editor visible idle report."""
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import tempfile
import unittest


from reading_fixture import MANIFEST, expected_line, unified_fixture_digest

spec = importlib.util.spec_from_file_location(
    "reading_idle_summary", Path(__file__).with_name("summarize-reading-idle.py"))
summary = importlib.util.module_from_spec(spec)
spec.loader.exec_module(summary)

collector_spec = importlib.util.spec_from_file_location(
    "matrix_collector", Path(__file__).with_name("run-loffo-matrix.py"))
collector = importlib.util.module_from_spec(collector_spec)
collector_spec.loader.exec_module(collector)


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

    def test_five_window_matrix_checks_foreground_geometry_before_launch(self):
        self.assertFalse(collector.layout_fits(1512, 866, 5, 720, 540))
        self.assertFalse(collector.layout_fits(1920, 1050, 5, 720, 540))
        self.assertTrue(collector.layout_fits(3008, 1620, 5, 1041, 540))
        with self.assertRaisesRegex(ValueError, 'five unobstructed'):
            collector.require_five_window_capacity(1512, 866)
        with self.assertRaisesRegex(ValueError, 'no benchmark app was launched'):
            collector.require_five_window_capacity(1000, 500)

        geometry = json.dumps([dict(id=1, awake=True, visibleFrame=[0, 83, 1512, 866])])
        self.assertEqual(collector.selected_display_geometry(geometry, 1), (1512, 866))
        with self.assertRaisesRegex(ValueError, 'no usable visible frame'):
            collector.selected_display_geometry(
                json.dumps([dict(id=1, awake=False, visibleFrame=[0, 0, 1512, 982])]), 1)

    def test_matrix_geometry_minimums_match_the_native_workspace_layout(self):
        root = Path(__file__).resolve().parents[1]
        workspace = (root / 'Packages/LoffoKit/Sources/LoffoFeatures/Workspace/WorkspaceView.swift').read_text()
        palette = (root / 'Packages/LoffoKit/Sources/LoffoDesignSystem/Palette.swift').read_text()
        minimum = re.search(r'minimumWindowSize = CGSize\(width: (\d+), height: (\d+)\)', workspace)
        content = re.search(r'minimumSplitContentWidth: CGFloat = (\d+)', workspace)
        divider = re.search(r'sidebarDividerWidth: CGFloat = (\d+)', workspace)
        insets = re.search(r'comparisonInsets: CGFloat = (\d+)', workspace)
        rail = re.search(r'rail: CGFloat = (\d+)', palette)
        sidebar = re.search(r'sidebar: CGFloat = (\d+)', palette)
        self.assertIsNotNone(minimum)
        self.assertEqual(tuple(map(int, minimum.groups())), collector.MINIMUM_WINDOW_SIZE)
        self.assertEqual(
            sum(int(match.group(1)) for match in (content, divider, insets, rail, sidebar)),
            collector.MINIMUM_SPLIT_WINDOW_WIDTH)

    def trial(self, editor, *, footprint=None, cpu_ticks_per_sample=None, display_id=3,
              refresh=60, width=1280, binary=None, started_at=None, omit_sample=False,
              reuse_pid=False, incomplete=None, transformed=None, trial_fields=None,
              native_git_fields=None, changed_files=100, docs=1, ui_fields=None, visible_line_index=0,
              window_policy=None):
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
                    activationWatch=dict(status="verified", targetPID=pid,
                                         initialForegroundPID=pid, events=[]),
                    durationSeconds=60, treeCpuSeconds=12 * cpu_ticks_per_sample / 1e9,
                    singleCorePercent=20 * cpu_ticks_per_sample / 1e9, requestedDisplayID=display_id,
                    windowPolicy=window_policy or ("five-visible-unobstructed" if docs == 5
                                                   else "single-unobstructed"),
                    foregroundDocumentWindowNumber=pid + 20,
                    initialFootprint=endpoint(0, footprint + 20),
                    terminalFootprint=endpoint(cpu_ticks_per_sample * 12, footprint),
                    samples=[dict(elapsed=5*index, window=state,
                                  foregroundDocumentWindowNumber=pid + 20,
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

    def test_loffo_report_separates_candidates_and_window_configurations(self):
        for size in (100, 500, 250):
            self.trial("loffo", footprint=size)
        self.trial("loffo", binary="a")
        self.trial("loffo", docs=5)
        self.trial("loffo", omit_sample=True)
        self.trial("zed", incomplete="Competitor window was occluded")
        report = summary.summarize(self.paths, loffo_only=True)
        self.assertEqual([row["reason"] for row in report["excluded"]], ["Missing idle observations"])
        measured, = [group for group in report["groups"] if group["status"] == "measured"]
        self.assertEqual(measured["counts"], {"loffo": 3})
        self.assertEqual(len(measured["runs"]["loffo"]), 3)
        self.assertEqual(measured["metrics"]["terminalPhysicalFootprintBytes"],
                         {"median": {"loffo": 250}, "range": {"loffo": [100, 500]}})
        self.assertEqual(len([g for g in report["groups"] if g["status"] == "insufficient"]), 2)
        public = summary.public_report(report)
        self.assertNotIn(str(self.root), json.dumps(public))
        self.assertNotIn("loffoReductionPercent", json.dumps(public))
        self.assertFalse(any(g["status"] == "matched" for g in summary.summarize(self.paths)["groups"]))

    def diff_trial(self, mode, *, docs=1):
        path = self.trial("loffo", docs=docs, trial_fields={"mode": mode})
        start = path.with_name("native.json")
        native = json.loads(start.read_text())
        native.update(nativePreflightVerified=True, arrangementConfirmed=True)
        hashes = (["581e00f43907c42d46f21dc24fb0be0f11e55c172b167309ea3c1a6988654f17"]
                  if mode == "unified" else [self.fixture["baseSHA256"], self.fixture["sha256"]])
        for model in native["models"]:
            model.update(mode=mode, coarse=False, comparison={
                "added": 100, "removed": 100, "hunks": 100, "nativeTextSHA256": hashes,
                "visibleBeforeSHA256": "7f00f9c6c614036ae4a301ca58499d2a29b6c3fc6b676d60f78f9235b9f1da0a",
                "visibleAfterSHA256": "8ea8e7115b05dcbaa5ea0da6e8ff25829d97a8b2ced8a9c6be5654fc00618c20",
            })
        start.write_text(json.dumps(native))
        path.with_name("native-end.json").write_text(json.dumps(native))
        return path

    def test_diff_modes_stay_separate_from_legacy_reading_trials(self):
        for _ in range(3):
            self.trial("loffo")
            self.diff_trial("unified")
            self.diff_trial("side-by-side")
        report = summary.summarize(self.paths, loffo_only=True)
        self.assertFalse(report["excluded"])
        groups = summary.public_report(report)["groups"]
        self.assertEqual({g["windows"][0]["document"]["mode"]: g["status"] for g in groups},
                         {m: "measured" for m in ("reading", "unified", "side-by-side")})
        self.assertEqual(len(groups), 3)

    def test_every_diff_window_must_verify_hunks_sides_and_placement_at_both_endpoints(self):
        for filename, field in (("native.json", "nativeTextSHA256"), ("native-end.json", "hunks"),
                                ("native.json", "mode"), ("native-end.json", "visibleAfterSHA256"),
                                ("native.json", "arrangementConfirmed"), ("native-end.json", "windowNumber"),
                                ("native-end.json", "missing")):
            native_path = self.diff_trial("side-by-side", docs=5).with_name(filename)
            if field == "missing":
                native_path.unlink()
                continue
            native = json.loads(native_path.read_text())
            model = native["models"][-1]
            if field == "nativeTextSHA256":
                model["comparison"][field].reverse()
            elif field == "mode":
                model[field] = "unified"
            elif field == "arrangementConfirmed":
                native[field] = False
            elif field == "windowNumber":
                model[field] += 1000
            else:
                model["comparison"][field] = 0
            native_path.write_text(json.dumps(native))
        report = summary.summarize(self.paths, loffo_only=True)
        self.assertFalse(report["groups"])
        self.assertEqual(len(report["excluded"]), 7)

    def matrix_trial(self, config, mode, *, width=1280, viewport=940, boot="a", binary="0", old=False,
                     window_policy=None):
        docs = 1 if config == "single" else 5
        if mode == "reading":
            path = self.trial("loffo", docs=docs, width=width, binary=binary,
                              footprint=200 if docs == 1 else 600, window_policy=window_policy)
        else:
            path = self.diff_trial(mode, docs=docs)
            if window_policy:
                idle_path = path.with_name("idle.json")
                idle = json.loads(idle_path.read_text())
                idle["windowPolicy"] = window_policy
                idle_path.write_text(json.dumps(idle))
        trial = json.loads(path.read_text())
        trial.update(binarySHA256=binary * 64)
        for key in ("environment", "endEnvironment"):
            trial[key]["bootSessionSHA256"] = boot * 64
        native_path = path.with_name("native.json")
        report = json.loads(native_path.read_text())
        report.update(verifiesViewports=not old, nativePreflightVerified=True, arrangementConfirmed=True)
        for i, row in enumerate(report["models"]):
            row["editorViewports"] = [[viewport, 620]] * (2 if mode == "side-by-side" else 1)
            if config != "fiveDistinct":
                continue
            brand = f"Lof{i:02d}"
            fixture = trial["fixtures"][i]
            fixture.update(MANIFEST[brand], brand=brand, root=fixture["root"] + str(i))
            row["project"] = fixture["root"]
            if mode == "reading":
                row["visibleLineSHA256"] = hashlib.sha256(expected_line(brand, 0).encode()).hexdigest()
            else:
                after = expected_line(brand, 5) + "\n"
                row["comparison"].update(nativeTextSHA256=[unified_fixture_digest(brand)] if mode == "unified"
                                         else [fixture["baseSHA256"], fixture["sha256"]],
                                         visibleBeforeSHA256=hashlib.sha256(after.replace(" updated ", " fixture ").encode()).hexdigest(),
                                         visibleAfterSHA256=hashlib.sha256(after.encode()).hexdigest())
        path.write_text(json.dumps(trial))
        native_path.write_text(json.dumps(report))
        if mode != "reading" or not old:
            path.with_name("native-end.json").write_text(json.dumps(report))
        return path

    def matrix(self):
        report = summary.summarize(self.paths, loffo_only=True)
        self.assertFalse(report["excluded"])
        return summary.candidate_matrix(report["groups"], "0" * 64, 3)

    def test_collection_counts_only_bound_trials_in_the_requested_cell(self):
        archive = self.root / "attempts"
        archive.mkdir()
        path = self.matrix_trial("fiveDistinct", "reading")
        trial = archive / path.parent.name
        path.parent.rename(trial)
        fixtures = json.loads((trial / "trial.json").read_text())["fixtures"]
        def audit(conditions, requested="fiveDistinct", expected=fixtures):
            return collector.audit(archive, "0" * 64, expected, conditions, (trial, requested, "reading"))
        session = dict(displayID=3, environment=self.environment)
        matrix, counts = audit(session)
        self.assertEqual(counts["fiveDistinct", "reading"], 1)
        self.assertEqual(matrix["missingRounds"], 26)
        with self.assertRaisesRegex(ValueError, "requested cell"):
            audit(session, requested="single")
        for conditions in (None, dict(session, displayID=9)):
            with self.assertRaisesRegex(ValueError, "bound session"):
                audit(conditions)
        with self.assertRaisesRegex(ValueError, "bound session"):
            audit(session, expected=fixtures[1:])
        (trial / "native-end.json").unlink()
        with self.assertRaisesRegex(ValueError, "did not qualify"):
            audit(session)

    def test_collection_resumes_missing_cells_and_repairs_only_the_reading_control(self):
        calls = []
        counts = {}
        def state():
            missing = 27 - sum(min(n, 3) for n in counts.values())
            return dict(roundsPerCell=3, missingRounds=missing,
                        complete=missing == 0 and counts.get(("single", "reading"), 0) == 4)
        def launch(config, mode):
            calls.append((config, mode))
            counts[config, mode] = counts.get((config, mode), 0) + 1
            return state(), counts
        def interrupt(config, mode):
            if len(calls) == 4:
                raise ValueError("interrupted")
            return launch(config, mode)
        with self.assertRaisesRegex(ValueError, "interrupted"):
            collector.collect_missing(state(), counts, interrupt)
        self.assertEqual(calls[0], ("fiveDistinct", "side-by-side"))
        collector.collect_missing(state(), counts, launch)
        self.assertEqual(len(calls), 28)
        self.assertEqual(calls[-1], ("single", "reading"))
        self.assertEqual(len(counts), 9)
        self.assertEqual(min(counts.values()), 3)
        collector.collect_missing(state(), counts, launch)
        self.assertEqual(len(calls), 28)
        def unmatched(config, mode):
            calls.append((config, mode))
            return dict(state(), complete=False), counts
        with self.assertRaisesRegex(ValueError, "footprint control"):
            collector.collect_missing(dict(state(), complete=False), counts, unmatched)
        self.assertEqual(calls[28:], [("single", "reading"), ("fiveShared", "reading")] * 3)

    def test_candidate_requires_nine_cells_and_matched_reading_viewport(self):
        for config in ("single", "fiveShared", "fiveDistinct"):
            for mode in ("reading", "unified", "side-by-side"):
                for _ in range(3):
                    self.matrix_trial(config, mode, viewport=900 if config == "single" else 940)
        matrix = self.matrix()
        self.assertEqual(matrix["missingRounds"], 0)
        self.assertFalse(matrix["complete"])
        for _ in range(3):
            self.matrix_trial("single", "reading", width=1250)
            self.matrix_trial("single", "reading", old=True)
        self.assertFalse(self.matrix()["complete"])
        for _ in range(3):
            self.matrix_trial("single", "reading")
        matrix = self.matrix()
        self.assertTrue(matrix["complete"])
        self.assertNotIn(str(self.root), json.dumps(matrix))
        session, = matrix["sessions"]
        family, = session["singleAndSharedFixtures"]
        reading_pair, = [p for p in family["footprintControls"] if p["mode"] == "reading"]
        self.assertEqual(reading_pair["meanAdditionalWindowBytes"]["terminalPhysicalFootprintBytes"], 100)

    def test_small_screen_cohort_is_excluded_from_formal_five_window_gates(self):
        for _ in range(3):
            self.matrix_trial("fiveShared", "reading", window_policy="foreground-document-cohort")
        matrix = self.matrix()
        self.assertFalse(matrix["complete"])
        self.assertEqual(matrix["missingRounds"], 27)
        cohort_rows = [row for row in matrix["ineligibleGroups"]
                       if "cohort diagnostics are excluded" in row["reason"]]
        self.assertTrue(cohort_rows)

    def test_legacy_five_distinct_reading_cannot_complete_the_candidate_matrix(self):
        for config in ("single", "fiveShared", "fiveDistinct"):
            for mode in ("reading", "unified", "side-by-side"):
                for _ in range(3):
                    self.matrix_trial(config, mode, old=(config == "fiveDistinct" and mode == "reading"))
        matrix = self.matrix()
        self.assertFalse(matrix["complete"])
        self.assertEqual(matrix["missingRounds"], 3)
        excluded, = matrix["ineligibleGroups"]
        self.assertIn("viewport", excluded["reason"])
        family, = matrix["sessions"][0]["fiveDistinctFixtures"]
        missing, = [cell for cell in family["cells"] if cell["missingRounds"]]
        self.assertEqual((missing["mode"], missing["bestMatchingRounds"]), ("reading", 0))
        for _ in range(3):
            self.matrix_trial("fiveDistinct", "reading")
        self.assertTrue(self.matrix()["complete"])

    def test_battery_sample_is_measured_but_does_not_fill_a_candidate_cell(self):
        path = self.matrix_trial("single", "reading")
        trial = json.loads(path.read_text())
        for key in ("environment", "endEnvironment"):
            trial[key]["powerSource"] = "Battery Power"
        path.write_text(json.dumps(trial))
        matrix = self.matrix()
        self.assertEqual(matrix["missingRounds"], 27)
        excluded, = matrix["ineligibleGroups"]
        self.assertIn("AC power", excluded["reason"])
        self.matrix_trial("single", "reading")
        self.assertEqual(self.matrix()["missingRounds"], 26)

    def test_candidate_does_not_pool_partial_geometries_or_other_launch_sessions(self):
        for args in (dict(width=1100), dict(width=1100), dict(width=1200), dict(boot="b"), dict(binary="b")):
            self.matrix_trial("single", "reading", **args)
        matrix = self.matrix()
        self.assertEqual(len(matrix["sessions"]), 2)
        self.assertEqual(matrix["missingRounds"], 25)
        self.assertFalse(matrix["complete"])

    def test_distinct_roots_with_identical_contents_do_not_fill_the_variant_cell(self):
        path = self.matrix_trial("fiveShared", "reading")
        trial = json.loads(path.read_text())
        for index, f in enumerate(trial["fixtures"]):
            f["root"] += str(index)
        path.write_text(json.dumps(trial))
        for name in ("native.json", "native-end.json"):
            native_path = path.with_name(name)
            native = json.loads(native_path.read_text())
            for model, fixture in zip(native["models"], trial["fixtures"]):
                model["project"] = fixture["root"]
            native_path.write_text(json.dumps(native))
        result = self.matrix()
        self.assertEqual(result["missingRounds"], 27)
        self.assertEqual(len(result["unobservedCells"]), 9)
        self.assertEqual(result["ineligibleGroups"][0]["groupIndex"], 0)

    def test_archive_rejects_changed_native_viewport_at_end(self):
        p = self.matrix_trial("single", "reading").with_name("native-end.json")
        report = json.loads(p.read_text())
        report["models"][0]["editorViewports"][0][0] -= 20
        p.write_text(json.dumps(report))
        result = summary.summarize(self.paths, loffo_only=True)
        self.assertEqual(len(result["excluded"]), 1)
        self.assertFalse(result["groups"])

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

    def test_summary_rejects_unverified_foreground_activation_trace(self):
        self.populate()
        idle = json.loads(self.paths[0].with_name("idle.json").read_text())
        idle["activationWatch"]["events"] = [dict(pid=999, uptimeSeconds=10.0)]
        self.paths[0].with_name("idle.json").write_text(json.dumps(idle))
        report = summary.summarize(self.paths, loffo_only=True)
        self.assertEqual(len(report["excluded"]), 1)
        self.assertIn("Another application was activated", report["excluded"][0]["reason"])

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
        matched = [group for group in groups if group["status"] == "matched"]
        self.assertEqual(sorted(len(group["windows"]) for group in matched), [1, 1])
        self.assertEqual(sorted(group["windowCount"] for group in matched), [1, 5])

    def test_zero_competitor_cpu_has_no_percentage(self):
        for editor in summary.EDITORS:
            for _ in range(3):
                self.trial(editor, cpu_ticks_per_sample=0)
        metrics = summary.summarize(self.paths)["groups"][0]["metrics"]["idleSingleCorePercent"]
        self.assertEqual(metrics["loffoReductionPercent"], {"vscode": None, "zed": None})


if __name__ == "__main__":
    unittest.main()
