#!/usr/bin/env python3
"""Keep concrete infrastructure and UI dependencies out of lower layers."""
from pathlib import Path
import json
import subprocess
import sys
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1]
allowed = {
    'LoffoDomain': {'Foundation'},
    'LoffoProcessing': {'Foundation', 'LoffoDomain'},
    'LoffoDocument': {'Darwin', 'Foundation', 'OSLog', 'os', 'LoffoDomain', 'LoffoProcessing'},
    'LoffoSyntax': {
        'Dispatch', 'Foundation', 'OSLog', 'LoffoDomain', 'LoffoProcessing', 'TreeSitter', 'TreeSitterCSS', 'TreeSitterGo',
        'TreeSitterHTML', 'TreeSitterJSON', 'TreeSitterJava', 'TreeSitterLESS', 'TreeSitterMarkdown',
        'TreeSitterPHP', 'TreeSitterPython', 'TreeSitterRust', 'TreeSitterSCSS', 'TreeSitterSwift',
        'TreeSitterTOML', 'TreeSitterTSX', 'TreeSitterTypeScript', 'TreeSitterVue', 'TreeSitterYAML',
    },
    'LoffoDiff': {'Foundation', 'OSLog', 'LoffoDomain', 'LoffoProcessing'},
    'LoffoInfrastructure': {
        'Foundation', 'CoreGraphics', 'CoreServices', 'Darwin', 'AVFoundation', 'ImageIO', 'os',
        'UniformTypeIdentifiers', 'LoffoDomain', 'LoffoDocument', 'LoffoProcessing',
    },
    'LoffoDesignSystem': {'AppKit', 'Foundation', 'SwiftUI'},
    'LoffoEditorUI': {'AppKit', 'CoreText', 'ImageIO', 'OSLog', 'SwiftUI', 'Foundation', 'LoffoDomain', 'LoffoProcessing', 'LoffoDesignSystem'},
    'LoffoFeatures': {
        'Foundation', 'Combine', 'SwiftUI', 'AppKit', 'AVKit', 'OSLog', 'UniformTypeIdentifiers', 'LoffoDomain', 'LoffoProcessing',
        'LoffoEditorUI', 'LoffoDesignSystem',
    },
}


def violations(sources, policy):
    files = {}
    errors = []
    for module, imports in policy.items():
        paths = sorted((sources / module).rglob('*.swift'))
        if not paths:
            errors.append(f'{module}: no Swift source files found')
        for path in paths:
            files[str(path)] = imports
    if files:
        info = json.loads(subprocess.check_output(['swiftc', '-print-target-info']))
        host = Path(info['paths']['runtimeResourcePath']) / 'host'
        scanner = root / 'scripts/list-swift-imports.swift'
        with TemporaryDirectory(prefix='loffo-swift-module-cache-') as module_cache:
            declarations = json.loads(subprocess.check_output([
                'swift', '-module-cache-path', module_cache,
                '-I', str(host), '-L', str(host), '-Xlinker', '-rpath', '-Xlinker', str(host),
                str(scanner), *files,
            ]))
        for item in declarations:
            if item['module'] not in files[item['file']]:
                path = Path(item['file']).relative_to(sources)
                errors.append(f"{path}:{item['line']}: forbidden import {item['module']}")
    return errors


if __name__ == '__main__':
    errors = violations(root / 'Packages/LoffoKit/Sources', allowed)
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        sys.exit(1)
    print(f'Module import boundaries passed ({len(allowed)} targets).')
