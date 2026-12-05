#!/usr/bin/env python3
"""Start an isolated macOS competitor trial. Confirm its actual UI before sampling."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time

from reading_fixture import (activate_window, clean_environment, document_evidence, measurement_environment,
                             read_fixtures, resolve_benchmark_display, settle)

APPS = {
    "zed": Path("/Applications/Zed.app/Contents/MacOS/zed"),
    "vscode": Path("/Applications/Visual Studio Code.app/Contents/MacOS/Code"),
}
LOG_PREFIX = r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3} \[info\] "
GIT_OPENED = re.compile(LOG_PREFIX + r"\[Model\]\[openRepository\] Opened repository \((?:real )?path\): (/.+)$")
GIT_STATUS_COMPLETED = re.compile(LOG_PREFIX + r"> git status -z(?: [^\s\[]+)* \[\d+ms\]$")


def git_diagnostics(profile, root):
    logs = sorted(profile.glob("logs/*/window*/exthost/vscode.git/Git.log"))
    report = dict(logs=len(logs), repositoryOpened=False, completedStatusCommands=0, fatalLines=0, proof=[])
    for log in logs:
        repositories = set()
        opened_line = None
        completed_statuses = 0
        status_line = None
        with log.open(encoding="utf-8", errors="replace") as stream:
            for raw in stream:
                report["fatalLines"] += "fatal:" in raw
                if not raw.endswith("\n"):
                    continue
                line = raw.rstrip("\n")
                opened = GIT_OPENED.fullmatch(line)
                if opened:
                    opened_root = Path(opened[1]).resolve()
                    repositories.add(opened_root)
                    if opened_root == root:
                        opened_line = line
                elif opened_line and GIT_STATUS_COMPLETED.fullmatch(line):
                    completed_statuses += 1
                    status_line = line
        if opened_line:
            report["repositoryOpened"] = True
        # The command line omits the working directory. Its log must identify only the fixture.
        if repositories == {root} and status_line:
            report["completedStatusCommands"] += completed_statuses
            report["proof"].append(dict(log=str(log.relative_to(profile)), repository=opened_line, status=status_line))
    if not logs:
        report["reason"] = "VS Code's isolated profile has no built-in Git log"
    elif not report["repositoryOpened"]:
        report["reason"] = "VS Code's Git log does not show the exact standard fixture repository open"
    elif not report["completedStatusCommands"]:
        report["reason"] = "No completed git status could be attributed to the standard fixture in VS Code's Git log"
    return report


def verify_profiles(profile, projects):
    results = {str(root): git_diagnostics(profile, root) for root in set(projects)}
    for result in results.values():
        if "reason" in result:
            raise ValueError(result["reason"])
    return results


def build_editor_launch(editor, executable, profile):
    """Construct a dedicated launch without reading or modifying the user's editor data."""
    env = clean_environment()
    profile = Path(profile)
    isolated_home = profile / "home"
    isolated_paths = {
        "HOME": isolated_home,
        "TMPDIR": profile / "tmp",
        "XDG_CONFIG_HOME": profile / "config",
        "XDG_DATA_HOME": profile / "xdg-data",
        "XDG_CACHE_HOME": profile / "xdg-cache",
        "XDG_STATE_HOME": profile / "xdg-state",
    }
    for path in isolated_paths.values():
        path.mkdir(parents=True, exist_ok=True)
    env.update({key: str(path) for key, path in isolated_paths.items()})
    launch = [str(executable)]
    if editor == "vscode":
        data_directory = profile
        config_directory = None
        launch += ["--user-data-dir", str(data_directory),
                   "--extensions-dir", str(profile/"extensions"),
                   "--shared-data-dir", str(profile/"shared"),
                   "--agent-plugins-dir", str(profile/"agent-plugins"),
                   "--agents-user-data-dir", str(profile/"agents-data"),
                   "--agents-extensions-dir", str(profile/"agents-extensions"),
                   "--new-window", "--disable-updates"]
    else:
        data_directory = profile/"data"
        config_directory = profile/"config"
        launch += ["--user-data-dir", str(data_directory)]
    return launch, env, data_directory, config_directory


def build_window_launches(editor, launch, projects):
    if editor not in APPS or len(projects) not in (1, 5):
        raise ValueError("Use one or five project windows for a supported editor")
    if editor == "zed":
        prefix = [*launch, "--new"]
    else:
        if "--new-window" not in launch:
            raise ValueError("VS Code launch must request a new window")
        prefix = launch
    return [[*prefix, str(project), str(project / "reading.ts")] for project in projects]


def request_additional_windows(launches, window_reports, output, env, run=subprocess.run):
    for index, command in enumerate(launches[1:], start=1):
        report = window_reports[index]
        try:
            with (output/f"window-{index + 1}-launch.log").open("w") as launch_log:
                result = run(command, env=env, stdout=launch_log, stderr=launch_log,
                             timeout=30, check=False)
        except subprocess.TimeoutExpired as error:
            report["status"] = "timed-out"
            raise ValueError(f"Editor did not finish the window {index + 1} launch request in 30 seconds") \
                from error
        report["exitCode"] = result.returncode
        report["status"] = "requested" if result.returncode == 0 else "failed"
        if result.returncode != 0:
            raise ValueError(f"Editor rejected window {index + 1} launch (exit {result.returncode})")


def await_ui(output, process, fixtures, probe):
    deadline = time.monotonic() + 180
    next_session_check = time.monotonic()
    while True:
        if time.monotonic() >= next_session_check:
            if subprocess.check_output([probe, "--session"], text=True, timeout=5).strip() != "available":
                raise ValueError("Skipped: console session unavailable or display asleep during UI verification")
            next_session_check = time.monotonic() + 5
        if process.poll() is not None:
            raise ValueError("Dedicated editor process exited before UI confirmation")
        path = output / "verified-ui.json"
        if path.exists():
            return document_evidence(json.loads(path.read_text()), process.pid, fixtures, native=False)
        if time.monotonic() >= deadline:
            raise ValueError("Trusted workspace, branch and active code were not confirmed in time")
        time.sleep(0.5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("editor", choices=APPS)
    parser.add_argument("project", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--additional-project", type=Path, action="append", default=[],
                        help="repeat four times and open each requested folder in its own dedicated editor window")
    parser.add_argument("--window-probe", required=True, type=Path)
    parser.add_argument("--display-id", type=int, help="require the verified editor to be on this display")
    parser.add_argument("--allow-document-cohort", action="store_true",
                        help="small-screen diagnostic: keep five project windows open, allowing them to overlap")
    parser.add_argument("--activate-once", action="store_true",
                        help="request foreground once when the first test window appears")
    args = parser.parse_args()
    if args.display_id is not None and not 0 < args.display_id < 2**32:
        parser.error("Expected a positive UInt32 display ID")
    if len(args.additional_project) not in (0, 4):
        parser.error("Pass --additional-project exactly four times for a five-window trial")
    if args.allow_document_cohort and len(args.additional_project) != 4:
        parser.error("--allow-document-cohort requires exactly five project windows")
    requested_display_id = args.display_id
    probe = args.window_probe.resolve(strict=True)
    try:
        args.display_id = resolve_benchmark_display(probe, args.display_id)
    except ValueError as error:
        parser.error(str(error))
    if subprocess.check_output([probe, "--session"], text=True).strip() != "available":
        raise SystemExit("Skipped: the console is unavailable or the display is asleep")
    exe = APPS[args.editor]
    env = clean_environment()
    root = args.project.resolve()
    projects = [root, *[p.resolve() for p in args.additional_project]]
    fixtures = read_fixtures(projects, env)
    environment = measurement_environment()
    output = args.output.resolve()
    output.mkdir(mode=0o700, exist_ok=False)
    info = plistlib.loads((exe.parents[1]/"Info.plist").read_bytes())
    profile_dir = tempfile.TemporaryDirectory(prefix=f"loffo-{args.editor}-trial-")
    profile = Path(profile_dir.name)
    launch, env, data_directory, config_directory = build_editor_launch(args.editor, exe, profile)
    launches = build_window_launches(args.editor, launch, projects)
    report = dict(editor=args.editor, profile=str(profile),
                  temporaryDirectory=str(profile.parent.resolve()), userDataDirectory=str(data_directory),
                  isolatedHomeDirectory=env["HOME"], isolatedTemporaryDirectory=env["TMPDIR"],
                  xdgDirectories={key: env[key] for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME",
                                                            "XDG_CACHE_HOME", "XDG_STATE_HOME")},
                  configDirectory=str(config_directory) if config_directory else None,
                  fixtures=fixtures, environment=environment, status="incomplete",
                  version=info.get("CFBundleShortVersionString"), binarySHA256=hashlib.sha256(exe.read_bytes()).hexdigest(),
                  requestedDisplayID=requested_display_id, selectedDisplayID=args.display_id,
                  activation="not requested", fixtureRechecked=False,
                  windowLaunches=[dict(project=str(project), document=str(project / "reading.ts"),
                                       status="pending") for project in projects],
                  cacheCondition="fresh application process and isolated profile; OS file cache unchanged")
    is_vscode = args.editor == "vscode"
    if is_vscode:
        report["gitExtension"] = {}
    try:
        with (output/"app.log").open("w") as log:
            process = subprocess.Popen(launches[0], env=env, stdout=log, stderr=log)
            report["windowLaunches"][0]["status"] = "primary-process"
            report["pid"] = process.pid
            try:
                request_additional_windows(launches, report["windowLaunches"], output, env)
                (output/"instance.json").write_text(json.dumps(report, indent=2))
                if args.activate_once:
                    report["activation"] = activate_window(probe, process)
                windows = await_ui(output, process, fixtures, probe)
                if is_vscode:
                    report["gitExtension"]["beforeSampling"] = verify_profiles(profile, projects)
                report["settledSeconds"] = settle(process)
                display_check = ["--display-id", str(args.display_id)] if args.display_id else []
                subprocess.run([sys.executable, Path(__file__).with_name("sample-editor-idle.py"),
                                str(process.pid), probe, output/"idle.json", "--wait-foreground", "5", *display_check,
                                *(('--allow-document-cohort',) if args.allow_document_cohort else ()),
                                *[arg for wid in windows for arg in ("--document-window", str(wid))]],
                               env=env, timeout=150, check=False)
                idle = json.loads((output/"idle.json").read_text())
                report["status"] = idle["status"]
                if "reason" in idle:
                    report["reason"] = idle["reason"]
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=12)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
                report["exitCode"] = process.returncode
    except (KeyError, OSError, ValueError, subprocess.SubprocessError) as err:
        report["reason"] = str(err)
    finally:
        if is_vscode:
            try:
                report["gitExtension"]["afterTrial"] = verify_profiles(profile, projects)
            except (ValueError, OSError) as error:
                report.update(status="incomplete", reason=str(error))
        try:
            profile_dir.cleanup()
            report["profileRemoved"] = True
            report['endEnvironment'] = measurement_environment()
            if report['endEnvironment'] != environment:
                raise ValueError('Measurement environment changed during the trial')
            if read_fixtures(projects, env) != fixtures:
                raise ValueError("Fixture changed during the trial")
            report["fixtureRechecked"] = True
        except (ValueError, OSError, subprocess.SubprocessError) as err:
            report.update(status="incomplete", cleanupOrFixtureError=str(err))
        (output/"trial.json").write_text(json.dumps(report, indent=2)+"\n")
    print(report["status"], report.get("reason", ""))
    return int(report["status"] != "sampled")


if __name__ == "__main__":
    raise SystemExit(main())
