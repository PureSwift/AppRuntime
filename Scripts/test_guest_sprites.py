"""Tests for guest.py's resources: a `Sprites` folder is baked with
sprite-bake rather than copied."""

import tempfile
import unittest
from pathlib import Path
from unittest import mock

import guest


class CopyResourcesTests(unittest.TestCase):

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)
        self.resources = self.root / "resources"
        (self.resources / "Sounds").mkdir(parents=True)
        (self.resources / "Sounds/hit.wav").write_bytes(b"RIFF")
        (self.resources / "en.lproj").mkdir()
        self.bundle = self.root / "App.app/resources"

    def tearDown(self):
        self.directory.cleanup()

    def test_resources_without_sprites_are_copied(self):
        with mock.patch.object(guest, "run") as run:
            guest.copy_resources(self.resources, self.bundle, self.root / "Package")
        run.assert_not_called()
        self.assertEqual((self.bundle / "Sounds/hit.wav").read_bytes(), b"RIFF")
        self.assertTrue((self.bundle / "en.lproj").is_dir())

    def test_sprites_are_baked_not_copied(self):
        sprites = self.resources / "Sprites"
        (sprites / "ships.atlas").mkdir(parents=True)
        (sprites / "ships.atlas/ship.png").write_bytes(b"PNG")
        # A Sprites folder deeper down is only a folder.
        (self.resources / "Sounds/Sprites").mkdir()
        package = self.root / "Package"
        with mock.patch.object(guest, "run") as run, mock.patch("builtins.print"):
            guest.copy_resources(self.resources, self.bundle, package)
        run.assert_called_once()
        command = [str(part) for part in run.call_args.args[0]]
        self.assertEqual(command[:5], ["swift", "run", "--package-path", str(package), "sprite-bake"])
        self.assertEqual(command[5:], [str(sprites.resolve()), str((self.bundle / "Sprites").resolve())])
        self.assertNotIn(guest.EMBEDDED_VARIABLE, run.call_args.kwargs["environment"])
        self.assertFalse((self.bundle / "Sprites").exists())
        self.assertTrue((self.bundle / "Sounds/Sprites").is_dir())
        self.assertEqual((self.bundle / "Sounds/hit.wav").read_bytes(), b"RIFF")


if __name__ == "__main__":
    unittest.main()
