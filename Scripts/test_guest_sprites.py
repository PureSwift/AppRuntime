"""Tests for guest.py's resources: a `Sprites` folder is baked with
sprite-bake, and a `Scenes` folder with scene-convert, rather than
copied."""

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

    def test_scenes_models_are_baked_one_by_one(self):
        scenes = self.resources / "Scenes"
        (scenes / "ship_parts").mkdir(parents=True)
        for name in ("ship.glb", "Rock.OBJ", "rock.mtl", "rock.png", "notes.txt", "ship_parts/wing.glb"):
            (scenes / name).write_bytes(b"model")
        package = self.root / "Package"
        with mock.patch.object(guest, "run") as run, mock.patch("builtins.print"):
            guest.copy_resources(self.resources, self.bundle, package)
        commands = [[str(part) for part in call.args[0]] for call in run.call_args_list]
        output = (self.bundle / "Scenes").resolve()
        self.assertEqual(commands, [
            ["swift", "run", "--package-path", str(package), "scene-convert", "--baked", "--strict",
             str((scenes / name).resolve()), str(output / baked)]
            for name, baked in (("Rock.OBJ", "Rock.scene"), ("ship.glb", "ship.scene"))
        ])
        for call in run.call_args_list:
            self.assertNotIn(guest.EMBEDDED_VARIABLE, call.kwargs["environment"])
        # The sources aren't copied; the baked files go where they're baked.
        self.assertEqual(list((self.bundle / "Scenes").iterdir()), [])
        self.assertEqual((self.bundle / "Sounds/hit.wav").read_bytes(), b"RIFF")

    def test_sprites_and_scenes_are_both_baked(self):
        (self.resources / "Sprites").mkdir()
        (self.resources / "Scenes").mkdir()
        (self.resources / "Scenes/ship.glb").write_bytes(b"model")
        with mock.patch.object(guest, "run") as run, mock.patch("builtins.print"):
            guest.copy_resources(self.resources, self.bundle, self.root / "Package")
        tools = [str(call.args[0][4]) for call in run.call_args_list]
        self.assertEqual(tools, ["sprite-bake", "scene-convert"])
        self.assertFalse((self.bundle / "Sprites").exists())


if __name__ == "__main__":
    unittest.main()
