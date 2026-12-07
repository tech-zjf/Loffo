"""Verify that retained-window trials fail closed on omitted or live resources."""
import importlib.util
from pathlib import Path
import unittest


def load_runner():
    path = Path(__file__).with_name('run-retained-windows.py')
    spec = importlib.util.spec_from_file_location('retained_window_runner', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


runner = load_runner()


class RetainedWindowResourceTests(unittest.TestCase):
    def test_quiescent_resource_sample_requires_all_counters_to_be_zero(self):
        resources = {key: 0 for key in runner.QUIESCENT_RESOURCE_KEYS}
        self.assertEqual(runner.require_quiescent_resources(resources), [])

    def test_each_live_transient_or_thumbnail_resource_is_reported(self):
        for key in runner.QUIESCENT_RESOURCE_KEYS:
            with self.subTest(key=key):
                resources = {name: 0 for name in runner.QUIESCENT_RESOURCE_KEYS}
                resources[key] = 1
                self.assertEqual(runner.require_quiescent_resources(resources), [key])

    def test_missing_resource_counters_fail_closed(self):
        resources = {key: 0 for key in runner.QUIESCENT_RESOURCE_KEYS[:-1]}
        with self.assertRaisesRegex(ValueError, 'thumbnailResidentLeases'):
            runner.require_quiescent_resources(resources)

    def test_non_integer_resource_counter_fails_closed(self):
        resources = {key: 0 for key in runner.QUIESCENT_RESOURCE_KEYS}
        resources['baselineBytes'] = False
        self.assertEqual(runner.require_quiescent_resources(resources), ['baselineBytes'])

    def test_retained_text_budget_accepts_consistent_categories(self):
        resources = dict(retainedSnapshotBytes=80, retainedBaselineBytes=40, retainedTextBytes=120)
        runner.validate_retained_text_budget(resources)

    def test_retained_text_budget_rejects_missing_or_invalid_categories(self):
        with self.assertRaisesRegex(ValueError, 'omits retained text counters'):
            runner.validate_retained_text_budget({'retainedSnapshotBytes': 1})
        with self.assertRaisesRegex(ValueError, 'invalid retained text counters'):
            runner.validate_retained_text_budget(
                dict(retainedSnapshotBytes=False, retainedBaselineBytes=0, retainedTextBytes=0))

    def test_retained_text_budget_rejects_inconsistent_or_over_budget_totals(self):
        with self.assertRaisesRegex(ValueError, 'totals disagree or exceed'):
            runner.validate_retained_text_budget(
                dict(retainedSnapshotBytes=80, retainedBaselineBytes=40, retainedTextBytes=100))
        over = runner.RETAINED_TEXT_BUDGET_BYTES + 1
        with self.assertRaisesRegex(ValueError, 'totals disagree or exceed'):
            runner.validate_retained_text_budget(
                dict(retainedSnapshotBytes=over, retainedBaselineBytes=0, retainedTextBytes=over))


if __name__ == '__main__':
    unittest.main()
