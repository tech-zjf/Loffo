#!/usr/bin/env python3
"""Regression coverage for the production source-module scanner."""
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
import unittest

violations = run_path(str(Path(__file__).with_name('check-module-boundaries.py')))['violations']


class ModuleBoundaryTests(unittest.TestCase):
    def test_nested_sources_and_all_conditional_imports(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            nested = root / 'Reader' / 'Nested'
            nested.mkdir(parents=True)
            (nested / 'View.swift').write_text('''import Foundation
/* outer /* import NotCode */ import StillNotCode */
let text = #"""
import AlsoNotCode
"""#
#if NEVER_ENABLED
    @testable import HiddenDependency
#else
    private import struct OtherDependency.View
#endif
import
    LineWrapped
import `Foundation`
''')
            self.assertEqual(violations(root, {'Reader': {'Foundation'}}), [
                'Reader/Nested/View.swift:7: forbidden import HiddenDependency',
                'Reader/Nested/View.swift:9: forbidden import OtherDependency',
                'Reader/Nested/View.swift:11: forbidden import LineWrapped',
            ])

    def test_missing_source_module_is_reported(self):
        with TemporaryDirectory() as directory:
            self.assertEqual(violations(Path(directory), {'Missing': set()}),
                             ['Missing: no Swift source files found'])


if __name__ == '__main__':
    unittest.main()
