#!/usr/bin/env python3
"""Check the downloaded Loffo release assets against the reviewed tag and commit on macOS."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile


class ArtifactMismatch(ValueError):
    pass


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def archive_quarantine_status(archive):
    """Inspect the received ZIP before extraction, without storing personal download metadata."""
    try:
        names = subprocess.check_output(['/usr/bin/xattr', archive], stderr=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return 'unverified'
    return 'present' if b'com.apple.quarantine' in names.splitlines() else 'absent'


def release_version(tag, commit, expected_archive_hash):
    version_part = r'(?:0|[1-9][0-9]*)'
    match = re.fullmatch(rf'v({version_part}\.{version_part}\.{version_part})(?:-preview\.[1-9][0-9]*)?', tag)
    if not match or not re.fullmatch(r'[0-9a-f]{40}', commit):
        raise ArtifactMismatch('Supply the reviewed version tag and full Git commit ID.')
    if not re.fullmatch(r'[0-9a-f]{64}', expected_archive_hash):
        raise ArtifactMismatch('Supply the complete archive SHA-256 from the distribution job.')
    return match[1]


def read_release(directory, tag, commit, expected_archive_hash):
    version = release_version(tag, commit, expected_archive_hash)
    info = {}
    for line in (directory / 'BUILD-INFO.txt').read_text(encoding='utf-8').splitlines():
        key, sep, value = line.partition(': ')
        if not sep or not value or key in info:
            raise ArtifactMismatch('Malformed or duplicate entry in BUILD-INFO.txt.')
        info[key] = value
    if (info.get('Tag'), info.get('Commit'), info.get('Architecture')) != (tag, commit, 'arm64'):
        raise ArtifactMismatch('Build information differs from the reviewed tag, commit or arm64 target.')
    if not re.fullmatch(r'[1-9][0-9]*', info.get('Bundle build', '')):
        raise ArtifactMismatch('Missing or invalid bundle build.')
    if not re.fullmatch(r'[0-9a-f]{64}', info.get('Executable SHA-256', '')):
        raise ArtifactMismatch('Missing or invalid executable SHA-256.')
    archive = directory / f'Loffo-{tag[1:]}-arm64.zip'
    checksum = (directory / 'SHA256SUMS').read_text(encoding='utf-8').splitlines()
    archive_hash = sha256(archive)
    if checksum != [f'{archive_hash}  {archive.name}']:
        raise ArtifactMismatch('Archive name or SHA-256 differs from SHA256SUMS.')
    if archive_hash != expected_archive_hash:
        raise ArtifactMismatch('Archive differs from the SHA-256 recorded by the distribution job.')
    return archive, archive_hash, version, info


def check_identity(app, version, info):
    executable = app / 'Contents/MacOS/Loffo'
    plist = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    expected = {'CFBundleExecutable': 'Loffo', 'CFBundleIdentifier': 'app.loffo.prototype',
                'CFBundleShortVersionString': version, 'CFBundleVersion': info['Bundle build']}
    if any(plist.get(key) != value for key, value in expected.items()):
        raise ArtifactMismatch('Extracted application identity or version differs from the release.')
    if sha256(executable) != info['Executable SHA-256']:
        raise ArtifactMismatch('Extracted executable SHA-256 differs from BUILD-INFO.txt.')
    arch = subprocess.check_output(['/usr/bin/lipo', '-archs', executable], text=True).strip()
    if arch != info['Architecture']:
        raise ArtifactMismatch('Extracted executable architecture differs from BUILD-INFO.txt.')


def verify(directory, tag, commit, expected_archive_hash, *, check_review=False):
    archive, archive_hash, version, info = read_release(directory, tag, commit, expected_archive_hash)
    quarantine = archive_quarantine_status(archive)
    with tempfile.TemporaryDirectory(prefix='loffo-release-verify-') as tmp:
        app = Path(tmp) / 'Loffo.app'
        subprocess.run(['/usr/bin/ditto', '-x', '-k', archive, tmp], check=True)
        check_identity(app, version, info)
        subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', app], check=True)
        subprocess.run(['/usr/bin/xcrun', 'stapler', 'validate', app], check=True, stdout=sys.stderr)
        subprocess.run(['/usr/bin/syspolicy_check', 'distribution', app], check=True, stdout=sys.stderr)
        receipt = dict(tag=tag, commit=commit, build=info['Bundle build'], architecture=info['Architecture'],
                       archive=archive.name, archiveSHA256=archive_hash, archiveQuarantine=quarantine,
                       executableSHA256=info['Executable SHA-256'])
        if check_review:
            from release_review import check_review as exercise_review
            receipt['gitReview'] = exercise_review(app)
        return receipt


def download_anonymously(url, destination, *, accept='*/*'):
    # Use the system trust store. Ignore personal curl settings, including credentials and cookies.
    subprocess.run(['/usr/bin/curl', '--disable', '--fail', '--silent', '--show-error', '--location',
                    '--proto', '=https', '--proto-redir', '=https', '--max-time', '180',
                    '--header', f'Accept: {accept}', '--output', destination, url], check=True)


def verify_public_preview(tag, commit, expected_archive_hash, *, check_review=False):
    release_version(tag, commit, expected_archive_hash)
    if '-preview.' not in tag:
        raise ArtifactMismatch('The public preview check requires a preview tag.')
    repository = 'tech-zjf/Loffo'
    api = f'https://api.github.com/repos/{repository}'
    releases = f'https://github.com/{repository}/releases'
    page = f'{releases}/tag/{tag}'
    archive = f'Loffo-{tag[1:]}-arm64.zip'
    with tempfile.TemporaryDirectory(prefix='loffo-public-preview-') as tmp:
        folder = Path(tmp)
        metadata = folder / 'release.json'
        download_anonymously(f'{api}/releases/tags/{tag}', metadata)
        release = json.loads(metadata.read_bytes())
        if (not isinstance(release, dict) or release.get('tag_name') != tag or release.get('draft') is not False
                or release.get('prerelease') is not True or release.get('html_url') != page):
            raise ArtifactMismatch('The release is not the requested published Loffo preview.')
        resolved = folder / 'commit.txt'
        download_anonymously(f'{api}/commits/{tag}', resolved, accept='application/vnd.github.sha')
        if resolved.read_text(encoding='ascii').strip() != commit:
            raise ArtifactMismatch('The public preview tag points to a different commit.')
        assets = release.get('assets')
        if not isinstance(assets, list):
            raise ArtifactMismatch('The public release did not list its assets.')
        for name in ('BUILD-INFO.txt', 'SHA256SUMS', archive):
            url = f'{releases}/download/{tag}/{name}'
            matches = [a for a in assets if isinstance(a, dict) and a.get('name') == name]
            if (len(matches) != 1 or matches[0].get('state') != 'uploaded'
                    or matches[0].get('browser_download_url') != url):
                raise ArtifactMismatch(f'Missing, ambiguous or incorrect public download for {name}.')
            download_anonymously(url, folder / name)
            if (folder / name).stat().st_size != matches[0].get('size'):
                raise ArtifactMismatch(f'Public download size differs from the release page for {name}.')
        receipt = verify(folder, tag, commit, expected_archive_hash, check_review=check_review)
        receipt['publicDownload'] = dict(releaseURL=page, tagCommit=commit, archiveURL=f'{releases}/download/{tag}/{archive}',
                                         archiveBytes=(folder / archive).stat().st_size)
        return receipt


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument('directory', nargs='?', type=Path, help='directory containing the ZIP and both manifests')
    source.add_argument('--public-preview', action='store_true', help='download the published preview assets anonymously')
    parser.add_argument('tag')
    parser.add_argument('commit')
    parser.add_argument('--expected-archive-sha256', required=True,
                        help='ZIP digest from the trusted distribution job output')
    parser.add_argument('--check-review', action='store_true',
                        help='open a native Diff and, with an available console, verify an external save')
    args = parser.parse_args()
    try:
        if args.public_preview:
            receipt = verify_public_preview(args.tag, args.commit, args.expected_archive_sha256, check_review=args.check_review)
        else:
            receipt = verify(args.directory.resolve(strict=True), args.tag, args.commit, args.expected_archive_sha256,
                             check_review=args.check_review)
    except (ValueError, OSError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        sys.exit(f'Release archive verification failed: {error}')
    print(json.dumps(receipt, indent=2))
