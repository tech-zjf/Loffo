#!/usr/bin/env python3
"""Summarize complete one- or five-window reading trials from one benchmark session."""
import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import re
from statistics import median
import tempfile

from reading_fixture import SETTLE_SECONDS, document_evidence, validate_environment, validate_fixture
from reading_windows import foreground_document_number, window_layout
from reading_matrix import candidate_matrix


EDITORS = ("loffo", "vscode", "zed")
RESOURCE_METHOD = "proc_pid_rusage-v4"
MINIMUM_ROUNDS = 3
INTERVAL_SECONDS = 60
OBSERVATION_SECONDS = 5
TIMING_TOLERANCE_SECONDS = 2.5
METRICS = ("initialPhysicalFootprintBytes", "terminalPhysicalFootprintBytes", "idleTreeCPUSeconds",
           "idleSingleCorePercent")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def positive_number(value):
    return type(value) in (int, float) and math.isfinite(value) and value > 0


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def window_identity(state, pid, windows, *, allow_document_cohort=False):
    require(state["pid"] == pid, "Wrong editor process")
    return window_layout(state, windows, allow_document_cohort=allow_document_cohort)


def resource_identity(resources, pid):
    usage = resources["usage"]
    cohort = {member: row["startedAt"] for member, row in usage.items()}
    require(str(pid) in cohort and all(type(value) is int and value > 0 for value in cohort.values()),
            "Missing process identity")
    require(all(str(row["pid"]) == member for member, row in usage.items()), "PID does not match resource identity")
    footprints = [row["physicalFootprintBytes"] for row in usage.values()]
    require(all(type(value) is int and value >= 0 for value in footprints)
            and sum(footprints) > 0 and sum(footprints) == resources["summedFootprintBytes"],
            "Invalid process-tree footprint")
    timebase = resources["timebase"]
    require(len(timebase) == 2 and all(type(value) is int and value > 0 for value in timebase),
            "Invalid Mach timebase")
    return cohort, timebase


def cpu_ticks(resources):
    return {(pid, counter): row[counter] for pid, row in resources["usage"].items()
            for counter in ("ownCPUTicks", "reapedChildCPUTicks")}


def validate_interval(idle, documents):
    require("companionPID" not in idle, "Combined-session resources require their own baseline")
    require(idle["resourceMethod"] == RESOURCE_METHOD, "Different process-tree sampling method")
    pid = idle["pid"]
    activation = idle.get("activationWatch")
    require(isinstance(activation, dict) and activation.get("status") == "verified",
            "Foreground activation interval was not verified")
    require(activation.get("targetPID") == pid and activation.get("initialForegroundPID") == pid,
            "Foreground activation monitor belongs to another process")
    activation_events = activation.get("events")
    require(isinstance(activation_events, list)
            and all(isinstance(event, dict) and type(event.get("pid")) is int and event["pid"] == pid
                    and type(event.get("uptimeSeconds")) in (int, float)
                    and math.isfinite(event["uptimeSeconds"]) and event["uptimeSeconds"] > 0
                    for event in activation_events),
            "Another application was activated during the idle cohort")
    is_cohort = len(documents) == 5
    policy = idle.get("windowPolicy")
    expected_policies = ({"foreground-document-cohort", "five-visible-unobstructed"}
                         if is_cohort else {"single-unobstructed"})
    require(policy in expected_policies, "Window cohort policy does not match document count")
    allow_document_cohort = policy == "foreground-document-cohort"
    initial, terminal = idle["initialFootprint"], idle["terminalFootprint"]
    require(initial["status"] == terminal["status"] == "sampled", "Footprint endpoint was incomplete")
    window = window_identity(initial["before"], pid, documents, allow_document_cohort=allow_document_cohort)
    foreground_number = idle.get("foregroundDocumentWindowNumber")
    require(type(foreground_number) is int and foreground_number in window,
            "Missing foreground document identity")
    require(foreground_document_number(initial["before"], documents) == foreground_number,
            "Foreground document does not match the WindowServer order")
    cohort, timebase = resource_identity(initial["resources"], pid)
    for endpoint in (initial, terminal):
        require(all(window_identity(endpoint[side], pid, documents,
                                    allow_document_cohort=allow_document_cohort) == window
                    for side in ("before", "after")),
                "Window or display changed around a footprint endpoint")
        require(all(foreground_document_number(endpoint[side], documents) == foreground_number
                    for side in ("before", "after")),
                "Foreground document changed around a footprint endpoint")
        require(resource_identity(endpoint["resources"], pid) == (cohort, timebase),
                "Process cohort changed around a footprint endpoint")
        require(endpoint["summedFootprintBytes"] == endpoint["resources"]["summedFootprintBytes"],
                "Footprint endpoint conflicts with per-process counters")

    samples = idle["samples"]
    require(len(samples) == INTERVAL_SECONDS // OBSERVATION_SECONDS + 1, "Missing idle observations")
    first_elapsed = samples[0]["elapsed"]
    previous = cpu_ticks(initial["resources"])
    require(all(type(value) is int and value >= 0 for value in previous.values()), "Invalid CPU counters")
    for index, sample in enumerate(samples):
        require(window_identity(sample["window"], pid, documents,
                                allow_document_cohort=allow_document_cohort) == window,
                "Window or display changed during idle")
        require(foreground_document_number(sample["window"], documents) == foreground_number,
                "Foreground document differs from the WindowServer order")
        require(resource_identity(sample["resources"], pid) == (cohort, timebase),
                "Process cohort changed during idle")
        require(sample.get("foregroundDocumentWindowNumber") == idle.get("foregroundDocumentWindowNumber"),
                "Foreground document changed during idle")
        require(abs(sample["elapsed"] - first_elapsed - index * OBSERVATION_SECONDS) <= TIMING_TOLERANCE_SECONDS,
                "Idle observation skipped its timing window")
        ticks = cpu_ticks(sample["resources"])
        require(all(type(value) is int and value >= previous[key] for key, value in ticks.items()),
                "CPU counter went backwards during idle")
        previous = ticks
    require(all(value >= previous[key] for key, value in cpu_ticks(terminal["resources"]).items()),
            "CPU counter went backwards by the terminal endpoint")
    duration = samples[-1]["elapsed"] - first_elapsed
    require(math.isclose(idle["durationSeconds"], duration), "Reported idle duration conflicts with observations")
    first_ticks = cpu_ticks(samples[0]["resources"])
    cpu = sum(ticks[key] - first_ticks[key] for key in ticks) * timebase[0] / timebase[1] / 1e9
    single_core_percent = 100 * cpu / duration
    require(math.isclose(idle["treeCpuSeconds"], cpu) and math.isclose(idle["singleCorePercent"], single_core_percent),
            "Reported idle CPU conflicts with process-tree counters")
    return window, foreground_number, cohort[str(pid)], {
        "initialPhysicalFootprintBytes": initial["summedFootprintBytes"],
        "terminalPhysicalFootprintBytes": terminal["summedFootprintBytes"],
        "idleTreeCPUSeconds": cpu,
        "idleSingleCorePercent": single_core_percent,
    }


def app_identity(trial_path, trial, idle, *, viewport_aware=False):
    editor = trial.get("editor", "loffo")
    require(editor in EDITORS, "Unknown editor")
    fixtures = trial["fixtures"]
    require(len(fixtures) in (1, 5) and len({f["root"] for f in fixtures}) in (1, len(fixtures)),
            "Expected one window, five shared windows, or five distinct repositories")
    for fixture in fixtures:
        validate_fixture(fixture)
    require(trial.get("fixtureRechecked") is True, "Fixture was not verified again after the trial")
    validate_environment(trial["environment"])
    require(trial["environment"] == trial["endEnvironment"], "Machine or power state changed during trial")
    require(positive_number(trial["settledSeconds"]) and trial["settledSeconds"] >= SETTLE_SECONDS,
            "Missing common post-readiness settling period")
    require(isinstance(trial.get("version"), str) and bool(trial["version"].strip()), "Missing editor version")
    require(re.fullmatch(r"[0-9a-f]{64}", trial["binarySHA256"]), "Missing editor binary hash")
    if editor == "loffo":
        native = read_json(trial_path.with_name("native.json"))
        mode = trial.get("mode", "reading")
        documents = document_evidence(native, idle["pid"], fixtures, native=True, mode=mode)
        if mode != "reading" or native.get("verifiesViewports") is True:
            end = read_json(trial_path.with_name("native-end.json"))
            require(document_evidence(end, idle["pid"], fixtures, native=True, mode=mode) == documents,
                    "Native Diff document identities changed during sampling")
        if not viewport_aware:
            # Competitor readiness records use window bounds and a verified source line.
            for doc in documents.values():
                doc.pop("editorViewports", None)
        require(trial["cacheCondition"] == "fresh application process; OS file cache not cleared",
                "Different Loffo process or file-cache condition")
    else:
        ui = read_json(trial_path.with_name("verified-ui.json"))
        require(trial["pid"] == idle["pid"], "Wrong dedicated editor process")
        documents = document_evidence(ui, idle["pid"], fixtures, native=False, mode=trial.get("mode", "reading"))
        profile = Path(trial["profile"]).resolve()
        data_directory = Path(trial["userDataDirectory"]).resolve()
        temporary_root = Path(trial["temporaryDirectory"]).resolve()
        require(profile.parent == temporary_root and profile.name.startswith(f"loffo-{editor}-trial-"),
                "Editor profile is not a trial-owned temporary directory")
        require(data_directory == profile or profile in data_directory.parents,
                "Editor data directory is outside its temporary profile")
        if editor == "vscode":
            require(data_directory == profile and trial.get("configDirectory") is None,
                    "VS Code user data is not isolated in its trial profile")
        else:
            require(data_directory == profile / "data"
                    and Path(trial["configDirectory"]).resolve() == profile / "config",
                    "Zed config and user data are not isolated in its trial profile")
        if editor == "vscode":
            require(all(trial["gitExtension"][phase][f["root"]].get("proof")
                        and "reason" not in trial["gitExtension"][phase][f["root"]]
                        for phase in ("beforeSampling", "afterTrial") for f in fixtures),
                    "VS Code did not verify Git status in the isolated profile")
        require(trial["profileRemoved"] is True, "Dedicated competitor profile cleanup was not verified")
        require(trial["cacheCondition"] == "fresh application process and isolated profile; OS file cache unchanged",
                "Different competitor process or file-cache condition")
    return editor, documents


def read_trial(path, trial, *, viewport_aware=False):
    require(trial["status"] == "sampled",
            trial.get("cleanupOrFixtureError") or trial.get("reason") or "Trial was incomplete")
    idle = read_json(path.with_name("idle.json"))
    require(idle["status"] == "sampled", idle.get("reason") or "Idle interval was incomplete")
    editor, documents = app_identity(path, trial, idle, viewport_aware=viewport_aware)
    displays, foreground_number, started_at, metrics = validate_interval(idle, documents)
    require(all(value is None or all(value == display["id"] for display in displays.values())
                for value in (trial["requestedDisplayID"], idle["requestedDisplayID"])),
            "Observed display conflicts with requested display")
    active = {"document": documents[foreground_number], **displays[foreground_number]}
    layout = [active]
    document_cohort = sorted(documents.values(), key=lambda doc: (doc["brand"], doc["root"]))
    return editor, trial, layout, document_cohort, (idle["pid"], started_at), idle["durationSeconds"], metrics


def metric_summary(runs, key):
    samples = {editor: [run["metrics"][key] for run in editor_runs] for editor, editor_runs in runs.items()}
    return {
        "median": {editor: median(values) for editor, values in samples.items()},
        "range": {editor: [min(values), max(values)] for editor, values in samples.items()},
    }


def metric_comparison(runs, key):
    stats = metric_summary(runs, key)
    values = stats["median"]
    reductions = {editor: 100 * (1 - values["loffo"] / values[editor]) if values[editor] else None
                  for editor in EDITORS[1:]}
    return {
        **stats,
        "loffoReductionPercent": reductions,
        "atLeast60PercentAgainstBoth": (
            all(values["loffo"] <= 0.4 * values[editor] for editor in EDITORS[1:])
            if all(values[editor] > 0 for editor in EDITORS[1:]) else None
        ),
    }


def summarize(paths, *, loffo_only=False):
    editors = ("loffo",) if loffo_only else EDITORS
    scenarios = defaultdict(lambda: defaultdict(list))
    excluded = []
    launches = set()
    for path in sorted(set(paths)):
        try:
            trial = read_json(path)
            require(isinstance(trial, dict), "Invalid trial metadata")
            if loffo_only and trial.get("editor") in EDITORS[1:]:
                continue
            editor, trial, layout, document_cohort, launch, duration, metrics = read_trial(
                path, trial, viewport_aware=loffo_only)
            identity = (editor, trial["environment"]["bootSessionSHA256"], launch)
            require(identity not in launches, "Duplicate test-process launch")
            launches.add(identity)
            conditions = {"environment": trial["environment"], "windows": layout,
                          "windowCount": len(document_cohort), "documents": document_cohort,
                          "windowPolicy": read_json(path.with_name("idle.json"))["windowPolicy"]}
            if loffo_only:
                conditions.update(binarySHA256=trial["binarySHA256"], version=trial["version"])
            scenario = json.dumps(conditions, sort_keys=True)
            scenarios[scenario][editor].append({
                "trial": str(path.parent), "binarySHA256": trial["binarySHA256"],
                "version": trial["version"], "durationSeconds": duration, "metrics": metrics,
            })
        except (IndexError, KeyError, OSError, TypeError, ValueError) as error:
            excluded.append({"trial": str(path.parent), "reason": str(error)})

    groups = []
    for scenario, runs in scenarios.items():
        group = {**json.loads(scenario), "runs": dict(runs), "status": "insufficient"}
        counts = {editor: len(runs.get(editor, ())) for editor in editors}
        mixed_artifacts = [editor for editor, editor_runs in runs.items()
                           if len({(run["binarySHA256"], run["version"]) for run in editor_runs}) != 1]
        group["counts"] = counts
        if mixed_artifacts:
            group["reason"] = "Mixed editor versions or binary hashes: " + ", ".join(mixed_artifacts)
        elif any(count < MINIMUM_ROUNDS for count in counts.values()):
            group["reason"] = "Fewer than three independent complete trials per editor"
        elif loffo_only:
            group["status"] = "measured"
            group["metrics"] = {key: metric_summary(runs, key) for key in METRICS}
        else:
            group["status"] = "matched"
            group["metrics"] = {key: metric_comparison(runs, key) for key in METRICS}
        groups.append(group)
    return {
        "workload": "One or five open project windows with a verified foreground reading.ts document, grouped by mode",
        "resourceMethod": RESOURCE_METHOD,
        "scope": ("Steady endpoint process-tree footprint sums and normalized 60-second idle CPU. "
                  "Same boot session, hardware, endpoint power, fixture contents and document layout are enforced. "
                  "Window evidence is sampled at checkpoints."),
        "groups": groups, "excluded": excluded,
    }


def public_report(report):
    """Export validated measurements without machine, fixture or trial identifiers local to the host."""
    groups = []
    for group in report["groups"]:
        fixtures, displays = {}, {}
        windows = []
        for window in group["windows"]:
            doc = window["document"]
            windows.append({
                "fixture": fixtures.setdefault(doc["root"], len(fixtures) + 1),
                "display": displays.setdefault(window["id"], len(displays) + 1),
                **({"editorViewports": doc["editorViewports"]} if "editorViewports" in doc else {}),
                "refreshHz": window["refreshHz"], "bounds": window["bounds"],
                "document": {key: doc[key] for key in ("brand", "branch", "tracked", "changed", "bytes", "lines",
                                                      "mode", "visibleLineIndex",
                                                      "baseTree", "baseSHA256", "sha256", "changesSHA256")},
            })
        exported = {
            "environment": {key: group["environment"][key] for key in
                            ("machine", "chip", "memoryBytes", "osBuild", "powerSource")},
            "windows": windows,
            "windowCount": group["windowCount"],
            "windowPolicy": group["windowPolicy"],
            "documents": [{key: doc[key] for key in ("brand", "branch", "tracked", "changed", "bytes", "lines",
                                                        "mode", "visibleLineIndex", "baseTree", "baseSHA256",
                                                        "sha256", "changesSHA256")}
                          for doc in group["documents"]],
            "status": group["status"],
            "counts": group["counts"],
            "runs": {editor: [{key: run[key] for key in ("binarySHA256", "version", "durationSeconds", "metrics")}
                              for run in runs] for editor, runs in group["runs"].items()},
        }
        for key in ("metrics", "reason"):
            if key in group:
                exported[key] = group[key]
        groups.append(exported)
    return {"schemaVersion": 1, "workload": report["workload"], "resourceMethod": report["resourceMethod"],
            "scope": report["scope"], "groups": groups, "excludedTrialCount": len(report["excluded"])}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="+", type=Path, help="trial.json files or directories scanned recursively")
    parser.add_argument("--public", action="store_true", help="omit local paths and identifiers from the report")
    parser.add_argument("--loffo-only", action="store_true",
                        help="report Loffo endpoint footprint and idle CPU by binary and layout")
    parser.add_argument("--candidate-matrix", metavar="SHA256",
                        help="audit all nine Loffo idle cells and the matched reading control for one binary")
    args = parser.parse_args()
    if args.candidate_matrix and not re.fullmatch(r"[0-9a-fA-F]{64}", args.candidate_matrix):
        parser.error("--candidate-matrix requires a full executable SHA-256")
    paths = set()
    for path in args.paths:
        if path.is_dir():
            paths.update(candidate.resolve() for candidate in path.rglob("trial.json"))
        elif path.is_file() and path.name == "trial.json":
            paths.add(path.resolve())
        else:
            parser.error(f"Expected a trial.json file or existing directory: {path}")
    report = summarize(paths, loffo_only=args.loffo_only or bool(args.candidate_matrix))
    output = public_report(report) if args.public else report
    if args.candidate_matrix:
        matrix = candidate_matrix(report["groups"], args.candidate_matrix.lower(), MINIMUM_ROUNDS)
        output["candidateMatrix"] = matrix
        print(json.dumps(output, indent=2))
        return int(not matrix["complete"])
    print(json.dumps(output, indent=2))
    complete_status = "measured" if args.loffo_only else "matched"
    return int(not any(group["status"] == complete_status for group in report["groups"]))


if __name__ == "__main__":
    raise SystemExit(main())
