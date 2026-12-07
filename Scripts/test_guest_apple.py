"""Tests for guest.py's Apple slices: x18, Apple's platform register, stays
out of the code (Implementation.md, finding 13)."""

import unittest

import guest


def apple_arm64_slices():
    """Every slice compiled for the bare-metal arm64 Mach-O triple."""
    for name, target in guest.TARGETS.items():
        for config in target.get("slices", ()):
            if config["triple"] == guest.APPLE_ARM64:
                yield name, config


class AppleArm64Tests(unittest.TestCase):

    def test_every_slice_reserves_x18(self):
        slices = list(apple_arm64_slices())
        self.assertEqual({name for name, _ in slices},
                         {"ios-arm64", "ios-simulator", "macos", "tvos-arm64", "watchos-arm64", "visionos-arm64"})
        for name, config in slices:
            with self.subTest(target=name):
                self.assertIn("-ffixed-x18", config.get("cflags", ()))

    def test_clang_and_swiftc_are_told(self):
        _, config = next(apple_arm64_slices())
        compiler = guest.Compiler(None, None, "App", config["triple"], "objects", cflags=config["cflags"])
        self.assertIn("-ffixed-x18", compiler.common_c_flags())
        flags = compiler.swift_flags()
        self.assertTrue(any(flags[i] == "-Xcc" and flags[i + 1] == "-ffixed-x18" for i in range(len(flags) - 1)))


if __name__ == "__main__":
    unittest.main()
