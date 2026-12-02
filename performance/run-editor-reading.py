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

from reading_fixture import clean_environment, fixture_metadata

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


def await_ui(output, process, fixture, probe):
    deadline = time.monotonic() + 180
    next_session_check = time.monotonic()
    while True:
        if time.monotonic() >= next_session_check:
            if subprocess.check_output([probe, "--session"], text=True, timeout=5).strip() != "available":
                raise ValueError("Skipped: console locked or screen asleep during UI verification")
            next_session_check = time.monotonic() + 5
        if process.poll() is not None:
            raise ValueError("Dedicated editor process exited before UI confirmation")
        path = output / "verified-ui.json"
        if path.exists():
            evidence = json.loads(path.read_text())
            if (evidence["pid"] != process.pid or Path(evidence.get("document") or "").resolve() !=
                    Path(fixture["root"]) / "reading.ts" or evidence["branch"] != "benchmark"
                    or evidence["trust"] != "trusted" or not evidence["visibleCode"]
                    or evidence["oneEditorWindow"] is not True):
                raise ValueError("UI evidence differs from the trusted single-window reading workload")
            if evidence.get("changedFiles") != fixture["changed"]:
                raise ValueError("The editor did not show the fixture's expected changed-file count")
            return
        if time.monotonic() >= deadline:
            raise ValueError("Trusted workspace, branch and active code were not confirmed in time")
        time.sleep(0.5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("editor", choices=APPS)
    parser.add_argument("project", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--window-probe", required=True, type=Path)
    parser.add_argument("--display-id", type=int, help="require the verified editor to be on this display")
    parser.add_argument("--activate-once", action="store_true",
                        help="request foreground once after the verified editor finishes settling")
    args = parser.parse_args()
    if args.display_id is not None and not 0 < args.display_id < 2**32:
        parser.error("Expected a positive UInt32 display ID")
    probe = args.window_probe.resolve(strict=True)
    if subprocess.check_output([probe, "--session"], text=True).strip() != "available":
        raise SystemExit("Skipped: the console is unavailable or the display is asleep")
    exe = APPS[args.editor]
    env = clean_environment()
    root = args.project.resolve()
    fixture = fixture_metadata(root, env)
    output = args.output.resolve()
    output.mkdir(mode=0o700, exist_ok=False)
    info = plistlib.loads((exe.parents[1]/"Info.plist").read_bytes())
    profile_dir = tempfile.TemporaryDirectory(prefix=f"loffo-{args.editor}-trial-")
    profile = Path(profile_dir.name)
    report = dict(editor=args.editor, profile=str(profile), fixture=fixture, status="incomplete",
                  version=info.get("CFBundleShortVersionString"), binarySHA256=hashlib.sha256(exe.read_bytes()).hexdigest(),
                  requestedDisplayID=args.display_id, activation="not requested", fixtureRechecked=False,
                  osBuild=subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], text=True).strip(),
                  cacheCondition="fresh application process and isolated profile; OS file cache unchanged")
    launch = [str(exe), "--user-data-dir", str(profile)]
    is_vscode = args.editor == "vscode"
    if is_vscode:
        # Workspace trust and recent folders are stored outside --user-data-dir.
        launch += ["--extensions-dir", str(profile/"extensions"),
                   "--shared-data-dir", str(profile/"shared"),
                   "--agent-plugins-dir", str(profile/"agent-plugins"),
                   "--agents-user-data-dir", str(profile/"agents-data"),
                   "--agents-extensions-dir", str(profile/"agents-extensions"),
                   "--new-window", "--disable-updates"]
        report["gitExtension"] = {}
    else:
        env["XDG_CONFIG_HOME"] = str(profile/"config")
    try:
        with (output/"app.log").open("w") as log:
            process = subprocess.Popen(launch+[str(root), str(root/"reading.ts")], env=env, stdout=log, stderr=log)
            report["pid"] = process.pid
            try:
                (output/"instance.json").write_text(json.dumps(report, indent=2))
                await_ui(output, process, fixture, probe)
                # Allow normal post-trust Git and language services to warm up.
                try:
                    process.wait(timeout=30)
                    raise ValueError("Editor exited while settling")
                except subprocess.TimeoutExpired:
                    pass
                if is_vscode:
                    git = git_diagnostics(profile, root)
                    report["gitExtension"]["beforeSampling"] = git
                    if "reason" in git:
                        raise ValueError(git["reason"])
                if args.activate_once:
                    report["activation"] = subprocess.check_output(
                        [probe, str(process.pid), "--activate-once"], text=True, timeout=5).strip()
                display_check = ["--display-id", str(args.display_id)] if args.display_id else []
                subprocess.run([sys.executable, Path(__file__).with_name("sample-editor-idle.py"),
                                str(process.pid), probe, output/"idle.json", "--wait-foreground", "5", *display_check],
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
                git = git_diagnostics(profile, root)
            except OSError as error:
                git = {"reason": str(error)}
            report["gitExtension"]["afterTrial"] = git
            if report["status"] == "sampled" and "reason" in git:
                report.update(status="incomplete", reason=git["reason"])
        try:
            profile_dir.cleanup()
            report["profileRemoved"] = True
            if fixture_metadata(root, env) != fixture:
                raise ValueError("Fixture changed during the trial")
            report["fixtureRechecked"] = True
        except (ValueError, OSError, subprocess.SubprocessError) as err:
            report.update(status="incomplete", cleanupOrFixtureError=str(err))
        (output/"trial.json").write_text(json.dumps(report, indent=2)+"\n")
    print(report["status"], report.get("reason", ""))
    return int(report["status"] != "sampled")


if __name__ == "__main__":
    raise SystemExit(main())
