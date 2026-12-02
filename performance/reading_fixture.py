"""Shared workload identity for single-window reading benchmarks."""
import hashlib
import os
import subprocess

BASE_SHA256 = "d6d994ba0996499f520b7a216047c9c56cfe2ac5860306d4fdd13e554ba266b6"
WORKING_SHA256 = "9dc67989cb17387a86c95e7f397db69570dce961489f54f81f5cd26f49fc840d"


def clean_environment():
    env = {key: os.environ[key] for key in ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG") if key in os.environ}
    env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    return env


def verify_loffo_git_model(model, fixture):
    git = model.get("git")
    if not (isinstance(git, dict) and git.get("branch") == fixture["branch"]
            and git.get("usesGitListing") is True and git.get("monitoring") is True
            and type(git.get("changesCount")) is int and git["changesCount"] == fixture["changed"]
            and git.get("refreshing") is False and git.get("listingWarning") == ""
            and git.get("changesError") == ""):
        raise ValueError("Native Git listing, branch, monitoring or Changes did not reach the expected reading state")


def fixture_metadata(project, env):
    root = project.resolve(strict=True)
    def git(*args):
        return subprocess.check_output(
            ["/usr/bin/git", "--no-optional-locks", "-C", root, *args], env=env, timeout=30)

    if any((root / name).exists() or (root / name).is_symlink() for name in (".vscode", ".zed")):
        raise ValueError("Fixture contains editor-specific workspace configuration")
    working = (root / "reading.ts").read_bytes()
    changes = git("status", "--porcelain=v1", "-z", "--untracked-files=all").split(b"\0")[:-1]
    expected = {b" M reading.ts"} | {f" M files/group000/file{i:05d}.txt".encode() for i in range(99)}
    metadata = dict(root=str(root), gitHead=git("rev-parse", "HEAD").decode().strip(),
                    branch=git("branch", "--show-current").decode().strip(), tracked=git("ls-files", "-z").count(b"\0"),
                    changed=len(changes), baseSHA256=hashlib.sha256(git("show", "HEAD:reading.ts")).hexdigest(),
                    bytes=len(working), lines=working.count(b"\n"), sha256=hashlib.sha256(working).hexdigest())
    if (set(changes) != expected or metadata["changed"] != len(expected) or metadata["branch"] != "benchmark"
            or metadata["tracked"] != 10000 or metadata["baseSHA256"] != BASE_SHA256
            or metadata["sha256"] != WORKING_SHA256 or len(working) != 1120000 or metadata["lines"] != 20000):
        raise ValueError("Repository differs from the standard single-window reading fixture")
    return metadata
