"""Standard reading workload and shared validation for live and archived editor trials."""
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import time

MANIFEST = json.loads(Path(__file__).resolve().with_name("standard-fixtures.json").read_text())
BASE_SHA256 = MANIFEST["Loffo"]["baseSHA256"]
WORKING_SHA256 = MANIFEST["Loffo"]["sha256"]
SETTLE_SECONDS = 30
EXPECTED_CHANGES = {"reading.ts"} | {f"files/group000/file{i:05d}.txt" for i in range(99)}


def clean_environment():
    env = {key: os.environ[key] for key in ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG") if key in os.environ}
    env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    return env


def measurement_environment():
    def output(*command):
        return subprocess.check_output(command, text=True, timeout=10).strip()
    model, memory, chip, boot = output("/usr/sbin/sysctl", "-n", "hw.model", "hw.memsize",
                                      "machdep.cpu.brand_string", "kern.bootsessionuuid").splitlines()
    power = re.search(r"^Now drawing from '([^']+)'", output("/usr/bin/pmset", "-g", "batt"))
    if not power or not boot.strip():
        raise ValueError("Power source or boot session could not be verified")
    environment = dict(machine=model, chip=chip, memoryBytes=int(memory), powerSource=power[1],
                       osBuild=output("/usr/bin/sw_vers", "-buildVersion"),
                       bootSessionSHA256=hashlib.sha256(boot.encode()).hexdigest())
    validate_environment(environment)
    return environment


def validate_environment(environment):
    fields = ("machine", "chip", "osBuild", "powerSource")
    if not (all(isinstance(environment.get(k), str) and environment[k].strip() for k in fields)
            and type(environment.get("memoryBytes")) is int and environment["memoryBytes"] > 0
            and re.fullmatch(r"[0-9a-f]{64}", environment.get("bootSessionSHA256", ""))):
        raise ValueError("Incomplete machine, RAM, power or boot-session identity")


def activate_window(probe, process):
    """A covered macOS window can defer syntax/Git refinement. Bring it forward once before checking readiness."""
    deadline = time.monotonic() + 30
    while process.poll() is None and time.monotonic() < deadline:
        state = json.loads(subprocess.check_output([probe, str(process.pid)], text=True, timeout=5))
        if not state["consoleAvailable"]:
            raise ValueError("Console unavailable before activation")
        if state["windows"]:
            return subprocess.check_output([probe, str(process.pid), "--activate-once"], text=True, timeout=5).strip()
        time.sleep(0.25)
    raise ValueError("No visible test window available for the requested activation")


def settle(process):
    """Both launchers start the same clock after verifying document, Git and syntax readiness."""
    start = time.monotonic()
    try:
        process.wait(timeout=SETTLE_SECONDS)
    except subprocess.TimeoutExpired:
        return time.monotonic() - start
    raise ValueError("Editor exited during the post-readiness settling interval")


def validate_fixture(fixture):
    spec = MANIFEST.get(fixture.get("brand"))
    if not (spec and all(fixture.get(k) == v for k, v in spec.items())
            and fixture["branch"] == "benchmark" and fixture["tracked"] == 10000 and fixture["changed"] == 100
            and fixture["lines"] == 20000 and fixture["bytes"] == 1120000
            and Path(fixture["root"]).is_absolute() and re.fullmatch(r"[0-9a-f]{40}", fixture["gitHead"])):
        raise ValueError("Repository differs from the standard reading fixture")


def fixture_metadata(project, env):
    root = project.resolve(strict=True)

    def git(*args):
        return subprocess.check_output(["/usr/bin/git", "--no-optional-locks", "-C", root, *args],
                                       env=env, timeout=30)

    tree = git("rev-parse", "HEAD^{tree}").decode().strip()
    brand = next((name for name, spec in MANIFEST.items() if spec["baseTree"] == tree), None)
    if not brand:
        raise ValueError("Committed tree differs from the standard fixture")
    listing = git("ls-files", "-v", "-z").split(b"\0")[:-1]
    changes = git("status", "--porcelain=v1", "--ignored=matching", "--untracked-files=all", "-z").split(b"\0")[:-1]
    if (set(changes) != {b" M " + p.encode() for p in EXPECTED_CHANGES}
            or not all(row.startswith(b"H ") for row in listing)):
        raise ValueError("File status, ignore flags or untracked content differ from the standard fixture")

    changed_hash = hashlib.sha256()
    for name in sorted(EXPECTED_CHANGES):
        path = root / name
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_size != (1120000 if name == "reading.ts" else 14):
            raise ValueError(f"Changed file type or size differs from the standard fixture: {name}")
        data = path.read_bytes()
        digest = hashlib.sha256(data)
        changed_hash.update(name.encode() + b"\0" + digest.digest())
        if name == "reading.ts":
            working_sha, size, lines = digest.hexdigest(), len(data), data.count(b"\n")
    fixture = dict(root=str(root), brand=brand, gitHead=git("rev-parse", "HEAD").decode().strip(),
                   branch=git("branch", "--show-current").decode().strip(), tracked=len(listing), changed=len(changes),
                   baseTree=tree, baseSHA256=MANIFEST[brand]["baseSHA256"], bytes=size, lines=lines, sha256=working_sha,
                   changesSHA256=changed_hash.hexdigest())
    validate_fixture(fixture)
    return fixture


def read_fixtures(projects, env):
    if len(projects) not in (1, 5):
        raise ValueError("Use exactly one or five project windows")
    snapshots = {root: fixture_metadata(root, env) for root in {p.resolve() for p in projects}}
    if len(snapshots) not in (1, len(projects)):
        raise ValueError("Use one shared repository or a distinct repository for every window")
    return [snapshots[p.resolve()] for p in projects]


def expected_line(brand, index):
    version = "updated" if index >= 5 and (index - 5) % 199 == 0 and (index - 5) // 199 < 100 else "fixture"
    return f'export const item{index:05d}: string = "{brand} {version} {index:05d}";'


def verify_loffo_git_model(model, fixture):
    git = model.get("git")
    if not (isinstance(git, dict) and git.get("branch") == fixture["branch"]
            and git.get("usesGitListing") is True and git.get("monitoring") is True
            and type(git.get("changesCount")) is int and git["changesCount"] == fixture["changed"]
            and git.get("refreshing") is False and git.get("listingWarning") == ""
            and git.get("changesError") == ""):
        raise ValueError("Native Git listing, branch, monitoring or Changes did not reach the expected reading state")


def document_evidence(report, pid, fixtures, *, native):
    """Return WindowServer identities tied to actual fixture documents, one per requested window."""
    rows = report["models" if native else "documents"]
    if report["pid"] != pid or len(rows) != len(fixtures) or report["windowCount"] != len(rows):
        raise ValueError("Document count or process differs from the requested workload")
    remaining = Counter(f["root"] for f in fixtures)
    by_root = {f["root"]: f for f in fixtures}
    windows = {}
    for row in rows:
        path = Path(row["project"] if native else row["document"]).resolve()
        root = str(path if native else path.parent)
        if root not in by_root or remaining[root] == 0:
            raise ValueError("Unexpected or duplicated document project")
        fixture = by_root[root]
        remaining[root] -= 1
        number = row["windowNumber"]
        if type(number) is not int or number <= 0 or number in windows:
            raise ValueError("Missing or duplicate document window identity")
        if native:
            if not (row["selected"] == "reading.ts" and row["mode"] == "reading" and row["updating"] is False
                    and not row["error"] and row["bytes"] == fixture["bytes"] and row["listedFiles"] == fixture["tracked"]
                    and row["syntaxSpans"] == 80000 and row["textKit2"] is True and row["nativeTextMatches"] == 1):
                raise ValueError("Native document did not reach the expected reading state")
            verify_loffo_git_model(row, fixture)
        else:
            if type(row.get("changedFiles")) is not int or row["changedFiles"] != fixture["changed"]:
                raise ValueError("Expected changed-file count was not verified")
            if not (path.name == "reading.ts" and row["branch"] == fixture["branch"] and row["trust"] == "trusted"
                    and row.get("verificationMethod") in ("visual", "accessibility-and-pixels", "editor-inspection")):
                raise ValueError("Trusted competitor reading workload was not verified")
        index = row["visibleLineIndex"]
        if type(index) is not int or not 0 <= index < fixture["lines"] or row["highlightedSyntax"] is not True:
            raise ValueError("Visible highlighted source line was not verified")
        expected = expected_line(fixture["brand"], index)
        if native:
            matches = row["visibleLineSHA256"] == hashlib.sha256(expected.encode()).hexdigest()
        else:
            matches = row["visibleCode"] == expected
        if not matches:
            raise ValueError("Observed line does not match the requested document")
        windows[number] = {**fixture, "visibleLineIndex": index}
    return windows
