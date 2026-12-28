#!/usr/bin/env python3
"""Check statically declared UI/error keys against their owning String Catalog.

Dynamic filenames, Git subjects and OS diagnostics stay verbatim. Conditional UI keys
are reviewed in the catalog; this check does not claim Swift parser-level extraction.
"""
import json
from pathlib import Path
import re
import sys

REQUIRED_LANGUAGES = ['en', 'zh-Hans']
root = Path(__file__).resolve().parents[1] / 'Packages/LoffoKit/Sources'
catalogs = {
    name: json.loads((root / name / 'Localization/Localizable.xcstrings').read_text())['strings']
    for name in ['LoffoFeatures', 'LoffoDomain']
}
keys = {name: set(entries.keys()) for name, entries in catalogs.items()}
errors = []

for module, entries in catalogs.items():
    for key, entry in sorted(entries.items()):
        locs = entry.get('localizations', {})
        for lang in REQUIRED_LANGUAGES:
            val = locs.get(lang, {}).get('stringUnit', {}).get('value')
            if not val:
                errors.append(f'{module}/Localizable.xcstrings: missing {lang} translation for {key!r}')

def first_arg_string_literals(source: str, call_prefix: str) -> list[str]:
    """Extract all string literals inside the first argument of call_prefix(arg0, ...).

    This catches direct literals as well as ternary/conditional expressions like
    L10n.format(cond ? "a" : "b", count).
    """
    found: list[str] = []
    pattern = re.compile(rf'{re.escape(call_prefix)}\.(?:text|format)\(')
    for match in pattern.finditer(source):
        i = match.end()
        depth = 1
        in_str = False
        escape = False
        buf: list[str] = []
        arg0_chars: list[str] = []
        while i < len(source) and depth > 0:
            ch = source[i]
            if in_str:
                if escape:
                    escape = False
                elif ch == '\\':
                    escape = True
                elif ch == '"':
                    in_str = False
                    found.append(''.join(buf))
                    buf = []
                else:
                    buf.append(ch)
                i += 1
                continue
            if ch == '"':
                in_str = True
                buf = []
            elif ch == '(':
                depth += 1
            elif ch == ')':
                depth -= 1
            elif ch == ',' and depth == 1:
                break
            arg0_chars.append(ch)
            i += 1
    return found


for path in sorted(root.rglob('*.swift')):
    source = path.read_text()
    for prefix, module in [('L10n', 'LoffoFeatures'), ('DomainStrings', 'LoffoDomain')]:
        for key in first_arg_string_literals(source, prefix):
            if key not in keys[module]:
                errors.append(f'{path.name}: missing {module} key: {key}')
    for match in re.finditer(r'WorkspaceFailure\.(?:unavailable|unsupportedComparison)\(\s*"([^"\\]*)"', source):
        if match.group(1) not in keys['LoffoDomain']:
            errors.append(f'{path.name}: missing error key: {match.group(1)}')
    if 'LoffoFeatures' in path.parts:
        for match in re.finditer(r'\b(?:Text|Button|Label|accessibilityLabel|help)\(\s*"([A-Za-z][^"\\]*)"', source):
            if match.group(1) not in ['Loffo', 'HEAD']:
                errors.append(f'{path.name}: raw product text needs L10n: {match.group(1)}')

if errors:
    print('\n'.join(errors), file=sys.stderr)
    sys.exit(1)
print('Static UI and error localization keys passed (en + zh-Hans).')
