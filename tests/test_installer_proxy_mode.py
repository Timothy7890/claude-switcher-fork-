"""Exercise installer selection in an isolated HOME, stopping before installation."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
INSTALLER = ROOT / "installer/安装.command"


class InstallerProxyModeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)
        self.home = self.folder / "home"
        clash = self.home / "Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
        clash.mkdir(parents=True)
        self.bin = self.folder / "bin"
        self.bin.mkdir()
        self.detected = self.folder / "detected"
        for name, body in {
            "clear": "exit 0",
            "scutil": 'touch "$DETECTION_MARKER"\necho "(Connected) com.liguangming.Shadowrocket"',
        }.items():
            command = self.bin / name
            command.write_text("#!/bin/sh\n" + body + "\n")
            command.chmod(0o755)
        # Run the actual selection block, excluding every system/install action.
        source = INSTALLER.read_text().split('if [ ! -d /Applications/Claude.app ]; then', 1)[0]
        self.script = self.folder / "selection.command"
        self.script.write_text(source)
        self.env = dict(os.environ, HOME=str(self.home),
                        PATH=str(self.bin) + os.pathsep + os.defpath,
                        DETECTION_MARKER=str(self.detected))

    def run_selection(self, *args, choice=""):
        return subprocess.run(["/bin/bash", str(self.script), *args],
                              input=choice, env=self.env, text=True,
                              capture_output=True, timeout=5)

    def test_explicit_shadowrocket_ignores_other_installed_clients(self):
        result = self.run_selection("--proxy-mode", "shadowrocket")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("✓ 代理客户端: shadowrocket", result.stdout)
        self.assertFalse(self.detected.exists())

    def test_interactive_choice_overrides_clash_with_both_installed(self):
        result = self.run_selection(choice="2\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("检测到 Clash Verge", result.stdout)
        self.assertIn("检测到 Shadowrocket", result.stdout)
        self.assertIn("✓ 代理客户端: shadowrocket", result.stdout)

    def test_all_supported_modes(self):
        for mode in ("clash-verge", "shadowrocket", "sing-box", "clashx", "surge", "auto"):
            with self.subTest(mode=mode):
                result = self.run_selection("--proxy-mode", mode)
                self.assertEqual(result.returncode, 0)
                self.assertIn("✓ 代理客户端: " + mode, result.stdout)

    def test_invalid_arguments_exit_before_detection(self):
        for args in (("--proxy-mode",), ("--proxy-mode", "unknown"), ("--unknown",)):
            with self.subTest(args=args):
                result = self.run_selection(*args)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.detected.exists())

    def test_empty_or_invalid_choice_does_not_silently_pick_clash(self):
        for choice in ("", "\n", "invalid\n"):
            with self.subTest(choice=choice):
                result = self.run_selection(choice=choice)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("✓ 代理客户端:", result.stdout)

    def test_help_on_full_installer_has_no_side_effects(self):
        result = subprocess.run(["/bin/bash", str(INSTALLER), "--help"],
                                env=self.env, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertIn("--proxy-mode shadowrocket", result.stdout)
        self.assertFalse(self.detected.exists())
        self.assertFalse((self.home / ".local").exists())
        self.assertFalse((self.home / ".claude-switcher").exists())


if __name__ == "__main__":
    unittest.main()
