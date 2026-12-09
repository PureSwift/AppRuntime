"""Tests for guest.py's experimental features: which of a target's
`enableExperimentalFeature` settings guest builds pass on."""

import unittest

import guest


def setting(feature, condition=None):
    """A `swift package dump-package` setting enabling an experimental feature."""
    entry = {"tool": "swift", "kind": {"enableExperimentalFeature": {"_0": feature}}}
    if condition is not None:
        entry["condition"] = condition
    return entry


class ExperimentalFeaturesTests(unittest.TestCase):

    def test_unconditional_features_are_passed_on(self):
        manifest = {"targets": [
            {"name": "BinaryParsing", "settings": [
                setting("Lifetimes"),
                {"tool": "swift", "kind": {"strictMemorySafety": {}}},
            ]},
            {"name": "Plain"},
        ]}
        self.assertEqual(guest.experimental_features(manifest), {"BinaryParsing": ["Lifetimes"]})

    def test_embedded_is_already_on(self):
        manifest = {"targets": [{"name": "Library", "settings": [setting("Embedded"), setting("Lifetimes")]}]}
        self.assertEqual(guest.experimental_features(manifest), {"Library": ["Lifetimes"]})

    def test_conditional_features_are_left_out(self):
        manifest = {"targets": [{"name": "Library", "settings": [
            setting("Lifetimes", condition={"platformNames": ["linux"]}),
            setting("Extern", condition={"config": "debug"}),
        ]}]}
        self.assertEqual(guest.experimental_features(manifest), {})

    def test_other_tools_settings_are_left_out(self):
        manifest = {"targets": [{"name": "Library", "settings": [
            {"tool": "c", "kind": {"enableExperimentalFeature": {"_0": "Lifetimes"}}},
        ]}]}
        self.assertEqual(guest.experimental_features(manifest), {})


if __name__ == "__main__":
    unittest.main()
