#!/usr/bin/env python3
"""Summarize complete single-window reading trials from one benchmark session."""
import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import re
from statistics import median

from reading_fixture import BASE_SHA256, WORKING_SHA256, verify_loffo_git_model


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


def window_identity(state, pid):
    require(state["pid"] == pid and state["consoleAvailable"] is True and state["frontmost"] is True,
            "Target was not verified in the foreground")
    windows = state["windows"]
    require(len(windows) == 1, "Expected one target window")
    window = windows[0]
    require(not window["overlaps"] and len(window["displays"]) == 1, "Window overlaps or straddles displays")
    display = window["displays"][0]
    require(display["containsWindow"] is True and display["awake"] is True
            and positive_number(display["currentModeHz"]), "Display or current refresh rate was not verified")
    origin, size = window["bounds"]
    require(len(origin) == 2 and len(size) == 2 and all(positive_number(value) for value in size),
            "Window bounds are invalid")
    return window["number"], {
        "id": display["id"], "refreshHz": display["currentModeHz"], "bounds": [origin, size],
    }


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


def validate_interval(idle):
    require(idle["resourceMethod"] == RESOURCE_METHOD, "Different process-tree sampling method")
    pid = idle["pid"]
    initial, terminal = idle["initialFootprint"], idle["terminalFootprint"]
    require(initial["status"] == terminal["status"] == "sampled", "Footprint endpoint was incomplete")
    window = window_identity(initial["before"], pid)
    cohort, timebase = resource_identity(initial["resources"], pid)
    for endpoint in (initial, terminal):
        require(all(window_identity(endpoint[side], pid) == window for side in ("before", "after")),
                "Window or display changed around a footprint endpoint")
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
        require(window_identity(sample["window"], pid) == window, "Window or display changed during idle")
        require(resource_identity(sample["resources"], pid) == (cohort, timebase),
                "Process cohort changed during idle")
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
    return window[1], cohort[str(pid)], {
        "initialPhysicalFootprintBytes": initial["summedFootprintBytes"],
        "terminalPhysicalFootprintBytes": terminal["summedFootprintBytes"],
        "idleTreeCPUSeconds": cpu,
        "idleSingleCorePercent": single_core_percent,
    }


def app_identity(trial_path, trial, idle):
    editor = trial.get("editor", "loffo")
    require(editor in EDITORS, "Unknown editor")
    fixture = trial["fixture"]
    require(fixture["branch"] == "benchmark" and fixture["tracked"] == 10000 and fixture["changed"] == 100
            and fixture["bytes"] == 1120000 and fixture["lines"] == 20000, "Wrong standard reading workload")
    require(Path(fixture["root"]).is_absolute() and re.fullmatch(r"[0-9a-f]{40}", fixture["gitHead"])
            and fixture["sha256"] == WORKING_SHA256 and fixture["baseSHA256"] == BASE_SHA256,
            "Incomplete fixture identity")
    require(trial.get("fixtureRechecked") is True, "Fixture was not verified again after the trial")
    require(isinstance(trial.get("osBuild"), str) and bool(trial["osBuild"].strip()), "Missing macOS build")
    require(isinstance(trial.get("version"), str) and bool(trial["version"].strip()), "Missing editor version")
    require(re.fullmatch(r"[0-9a-f]{64}", trial["binarySHA256"]), "Missing editor binary hash")
    if editor == "loffo":
        native = read_json(trial_path.with_name("native.json"))
        require(native["pid"] == idle["pid"] and native["windowCount"] == 1 and len(native["models"]) == 1,
                "Loffo native readiness does not match the sampled window")
        model = native["models"][0]
        require(model["selected"] == "reading.ts" and model["mode"] == "reading" and model["updating"] is False
                and not model["error"] and model["bytes"] == fixture["bytes"]
                and model["listedFiles"] == fixture["tracked"] and model["syntaxSpans"] == 80000
                and model["textKit2"] is True and model["nativeTextMatches"] == 1
                and Path(model["project"]).resolve() == Path(fixture["root"]),
                "Loffo native reading workload was not verified")
        verify_loffo_git_model(model, fixture)
        require(trial["cacheCondition"] == "fresh application process; OS file cache not cleared",
                "Different Loffo process or file-cache condition")
    else:
        ui = read_json(trial_path.with_name("verified-ui.json"))
        require(trial["pid"] == idle["pid"] == ui["pid"] and ui["oneEditorWindow"] is True
                and ui["trust"] == "trusted" and ui["branch"] == fixture["branch"] and bool(ui["visibleCode"])
                and ui.get("changedFiles") == fixture["changed"]
                and Path(ui["document"]).resolve() == Path(fixture["root"]) / "reading.ts",
                "Trusted competitor reading workload was not verified")
        if editor == "vscode":
            require(all(trial["gitExtension"][phase].get("proof") and "reason" not in trial["gitExtension"][phase]
                        for phase in ("beforeSampling", "afterTrial")),
                    "VS Code did not verify Git status in the isolated profile")
        require(trial["profileRemoved"] is True, "Dedicated competitor profile cleanup was not verified")
        require(trial["cacheCondition"] == "fresh application process and isolated profile; OS file cache unchanged",
                "Different competitor process or file-cache condition")
    return editor


def read_trial(path):
    trial = read_json(path)
    require(trial["status"] == "sampled",
            trial.get("cleanupOrFixtureError") or trial.get("reason") or "Trial was incomplete")
    idle = read_json(path.with_name("idle.json"))
    require(idle["status"] == "sampled", idle.get("reason") or "Idle interval was incomplete")
    editor = app_identity(path, trial, idle)
    display, started_at, metrics = validate_interval(idle)
    require(all(value is None or value == display["id"]
                for value in (trial["requestedDisplayID"], idle["requestedDisplayID"])),
            "Observed display conflicts with requested display")
    return editor, trial, display, (idle["pid"], started_at), idle["durationSeconds"], metrics


def metric_comparison(runs, key):
    samples = {editor: [run["metrics"][key] for run in runs[editor]] for editor in EDITORS}
    values = {editor: median(measurements) for editor, measurements in samples.items()}
    reductions = {editor: 100 * (1 - values["loffo"] / values[editor]) if values[editor] else None
                  for editor in EDITORS[1:]}
    return {
        "median": values,
        "range": {editor: [min(measurements), max(measurements)] for editor, measurements in samples.items()},
        "loffoReductionPercent": reductions,
    }


def summarize(paths):
    scenarios = defaultdict(lambda: defaultdict(list))
    excluded = []
    launches = set()
    for path in sorted(set(paths)):
        try:
            editor, trial, display, launch, duration, metrics = read_trial(path)
            require((editor, launch) not in launches, "Duplicate test-process launch")
            launches.add((editor, launch))
            scenario = json.dumps({"fixture": trial["fixture"], "display": display}, sort_keys=True)
            scenarios[scenario][editor].append({
                "trial": str(path.parent), "binarySHA256": trial["binarySHA256"], "osBuild": trial["osBuild"],
                "version": trial["version"], "durationSeconds": duration, "metrics": metrics,
            })
        except (IndexError, KeyError, OSError, TypeError, ValueError) as error:
            excluded.append({"trial": str(path.parent), "reason": str(error)})

    groups = []
    for scenario, runs in scenarios.items():
        group = {**json.loads(scenario), "runs": dict(runs), "status": "insufficient"}
        counts = {editor: len(runs.get(editor, ())) for editor in EDITORS}
        builds = {run["osBuild"] for editor_runs in runs.values() for run in editor_runs}
        mixed_artifacts = [editor for editor, editor_runs in runs.items()
                           if len({(run["binarySHA256"], run["version"]) for run in editor_runs}) != 1]
        group["counts"] = counts
        if mixed_artifacts:
            group["reason"] = "Mixed editor versions or binary hashes: " + ", ".join(mixed_artifacts)
        elif len(builds) > 1:
            group["reason"] = "Mixed recorded macOS builds"
        elif any(count < MINIMUM_ROUNDS for count in counts.values()):
            group["reason"] = "Fewer than three independent complete trials per editor"
        else:
            group["status"] = "matched"
            group["metrics"] = {key: metric_comparison(runs, key) for key in METRICS}
        groups.append(group)
    return {
        "workload": "Visible single-window idle after opening the standard reading.ts Git fixture",
        "resourceMethod": RESOURCE_METHOD,
        "scope": ("Steady endpoint process-tree footprint sums and normalized 60-second idle CPU. "
                  "Assumes all inputs came from the same machine and matched power/background conditions. "
                  "Window evidence is sampled at checkpoints."),
        "groups": groups, "excluded": excluded,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="+", type=Path, help="trial.json files or directories scanned recursively")
    args = parser.parse_args()
    paths = set()
    for path in args.paths:
        if path.is_dir():
            paths.update(candidate.resolve() for candidate in path.rglob("trial.json"))
        elif path.is_file() and path.name == "trial.json":
            paths.add(path.resolve())
        else:
            parser.error(f"Expected a trial.json file or existing directory: {path}")
    report = summarize(paths)
    print(json.dumps(report, indent=2))
    return int(not any(group["status"] == "matched" for group in report["groups"]))


if __name__ == "__main__":
    raise SystemExit(main())
