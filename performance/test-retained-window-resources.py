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


if __name__ == '__main__':
    unittest.main()
