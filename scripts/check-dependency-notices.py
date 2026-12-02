#!/usr/bin/env python3
"""Verify that shipped syntax notices follow the locked and vendored dependencies."""
import json
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
kit = root / 'Packages/LoffoKit'
syntax = kit / 'Sources/LoffoSyntax'
notices = (syntax / 'SyntaxQueries/ThirdPartyGrammars.txt').read_text()
errors = []
revisions = {}
for lockfile in (root / 'Apps/Loffo/Package.resolved', kit / 'Package.resolved'):
    for pin in json.loads(lockfile.read_text())['pins']:
        identity = pin['identity']
        revision = pin['state']['revision']
        if revisions.setdefault(identity, revision) != revision:
            errors.append(f'{identity} has different revisions in the app and library locks')
        if revision not in notices:
            errors.append(f'{lockfile.relative_to(root)}: missing notice for {identity} at {revision}')

for grammar in sorted((syntax / 'Vendor').glob('TreeSitter*')):
    attribution = (grammar / 'SOURCE.md').read_text()
    upstream = re.search(r'https://github\.com/[^)\s]+/tree/[0-9a-f]{40}', attribution)
    if not upstream or upstream.group() not in notices:
        errors.append(f'{grammar.name}: missing vendored source revision in the bundled notices')
    if (grammar / 'LICENSE').read_text().strip() not in notices:
        errors.append(f'{grammar.name}: missing vendored license text in the bundled notices')

if errors:
    sys.exit('\n'.join(errors))
print(f'Dependency notices cover {len(revisions)} locked packages and all vendored grammars.')
