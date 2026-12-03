#!/usr/bin/env python3
"""Create an isolated 10k tracked/100 changed Git fixture; no user repository is modified."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument('--variant', type=int, choices=range(5))
args = parser.parse_args()
brand = 'Loffo' if args.variant is None else f'Lof{args.variant:02d}'
root = Path(tempfile.mkdtemp(prefix='loffo-standard-'))
choices = ['/Applications/Xcode.app/Contents/Developer/usr/bin/git',
           '/Library/Developer/CommandLineTools/usr/bin/git', '/opt/homebrew/bin/git']
git = next((path for path in choices if os.access(path, os.X_OK)), None)
if not git:
    raise SystemExit('An installed Git executable is required.')
env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
env.update(GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null')
def run(*args):
    subprocess.run([git, '-C', str(root), '-c', 'core.hooksPath=/dev/null', *args],
                   env=env, check=True, stdout=subprocess.DEVNULL)
run('init', '-b', 'benchmark')
run('config', 'user.name', 'Loffo Benchmark')
run('config', 'user.email', 'benchmark@example.invalid')
# This throwaway repository is used as a filesystem fixture. Background auto-gc can
# outlive the Git command and race the caller when it removes the temporary tree.
run('config', 'gc.auto', '0')
lines = [f'export const item{i:05d}: string = "{brand} fixture {i:05d}";\n' for i in range(20000)]
(root / 'reading.ts').write_text(''.join(lines))
for i in range(9999):
    path = root / f'files/group{i//100:03d}/file{i:05d}.txt'
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f'fixture {i:05d}\n')
run('add', '.')
run('commit', '-m', 'standard benchmark baseline')
for i in range(100):
    index = i * 199 + 5
    lines[index] = lines[index].replace(f'{brand} fixture', f'{brand} updated')
(root / 'reading.ts').write_text(''.join(lines))
for i in range(99):
    (root / f'files/group{i//100:03d}/file{i:05d}.txt').write_text(f'updated {i:05d}\n')
print(json.dumps({'root': str(root), 'trackedFiles': 10000, 'changedFiles': 100,
                  'activeBytes': (root / 'reading.ts').stat().st_size, 'activeLines': len(lines),
                  'localEdits': 100, 'git': git, 'variant': args.variant,
                  'activeSHA256': hashlib.sha256((root / 'reading.ts').read_bytes()).hexdigest()}, indent=2))
