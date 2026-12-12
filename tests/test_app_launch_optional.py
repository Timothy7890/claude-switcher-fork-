"""Isolated tests for optional Claude/Antigravity installation, Antigravity launch, and bodyguard."""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "core/claude-switch.sh"
BODYGUARD = ROOT / "daemons/claude-bodyguard.sh"
INSTALLER = ROOT / "installer/安装.command"


class OptionalAppAndAntigravityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)
        self.home = self.folder / "home"
        self.home.mkdir()
        (self.home / "Library/Logs").mkdir(parents=True)
        self.bin = self.folder / "bin"
        self.bin.mkdir()
        self.open_log = self.folder / "open.log"
        fake_open = self.bin / "open"
        fake_open.write_text(
            "#!/bin/sh\nprintf '%s\\n' \"$*\" >> " + shlex.quote(str(self.open_log)) + "\n"
        )
        fake_open.chmod(0o755)
        self.missing_claude = str(self.folder / "missing/Claude.app")
        self.missing_ag = str(self.folder / "missing/Antigravity.app")
        self.present_claude = self.folder / "present/Claude.app"
        self.present_ag = self.folder / "present/Antigravity.app"
        self.present_claude.mkdir(parents=True)
        self.present_ag.mkdir(parents=True)
        self.env = dict(
            os.environ,
            HOME=str(self.home),
            PATH=str(self.bin) + os.pathsep + os.defpath,
        )

    def test_apps_subcommand_reports_all_install_combinations(self):
        cases = [
            (self.missing_claude, self.missing_ag, "hasClaude=0 hasAntigravity=0"),
            (str(self.present_claude), self.missing_ag, "hasClaude=1 hasAntigravity=0"),
            (self.missing_claude, str(self.present_ag), "hasClaude=0 hasAntigravity=1"),
            (str(self.present_claude), str(self.present_ag), "hasClaude=1 hasAntigravity=1"),
        ]
        for claude_path, ag_path, expected in cases:
            with self.subTest(expected=expected):
                env = dict(self.env, CLAUDE_APP_PATH=claude_path, ANTIGRAVITY_APP_PATH=ag_path)
                result = subprocess.run(
                    ["/bin/bash", str(SCRIPT), "apps"],
                    env=env, capture_output=True, text=True, timeout=5,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), expected)

    def test_missing_claude_does_not_fail_language_audit_even_on_chinese_system(self):
        source = SCRIPT.read_text().rsplit('case "${1:-}" in', 1)[0]
        harness = self.folder / "audit.sh"
        harness.write_text(source + r'''
proxy_alive() { return 0; }
tun_up() { return 0; }
merge_ok() { return 0; }
route_ok() { return 0; }
launchctl() { return 0; }
iphist_count() { echo 0; }
webrtc_test() { echo RESULT:NONE; }
ipv6_check() { echo 'IPv6=ok:test'; return 0; }
readlink() { echo /var/db/timezone/zoneinfo/America/New_York; }
defaults() {
    case "$*" in
        *AppleLocale*) echo en_US ;;
        *com.anthropic.claudefordesktop*) return 1 ;;
        *AppleLanguages*) printf '(\n    "zh-Hans-CN"\n)\n' ;;
    esac
}
dig() { echo 198.18.0.1; }
curl() {
    case "$*" in
        *cdn-cgi/trace*) printf 'ip=192.0.2.1\nloc=US\n' ;;
        *ipinfo*) echo '{"org":"Comcast"}' ;;
        *) echo 200 ;;
    esac
}
"$1"
''')
        env = dict(
            self.env,
            CLAUDE_APP_PATH=self.missing_claude,
            ANTIGRAVITY_APP_PATH=str(self.present_ag),
        )
        chk = subprocess.run(
            ["/bin/bash", str(harness), "check"],
            env=env, capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(chk.returncode, 0, chk.stdout + chk.stderr)
        self.assertTrue(chk.stdout.startswith("OK:"))

        detail = subprocess.run(
            ["/bin/bash", str(harness), "checkdetail"],
            env=env, capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(detail.returncode, 0, detail.stderr)
        self.assertIn("客户端语言=ok:未安装Claude", detail.stdout)

    def test_launch_antigravity_respects_install_and_fail_closed_check(self):
        # Missing app -> fail immediately without calling open
        env_missing = dict(self.env, ANTIGRAVITY_APP_PATH=self.missing_ag)
        res_missing = subprocess.run(
            ["/bin/bash", str(SCRIPT), "launch-antigravity", "--skip-check"],
            env=env_missing, capture_output=True, text=True, timeout=5,
        )
        self.assertNotEqual(res_missing.returncode, 0)
        self.assertIn("FAIL:未检测到 Antigravity", res_missing.stdout)
        self.assertFalse(self.open_log.exists())

        # Present app + failing check -> Fail-Closed without calling open
        source = SCRIPT.read_text().rsplit('case "${1:-}" in', 1)[0]
        harness = self.folder / "launch.sh"
        harness.write_text(source + '\ncheck() { echo "FAIL:测试环境异常"; return 1; }\nlaunch_antigravity "$@"\n')
        env_present = dict(self.env, ANTIGRAVITY_APP_PATH=str(self.present_ag))
        res_blocked = subprocess.run(
            ["/bin/bash", str(harness)],
            env=env_present, capture_output=True, text=True, timeout=5,
        )
        self.assertNotEqual(res_blocked.returncode, 0)
        self.assertIn("FAIL:测试环境异常", res_blocked.stdout)
        self.assertFalse(self.open_log.exists())

        # Present app + --skip-check -> opens Antigravity
        res_ok = subprocess.run(
            ["/bin/bash", str(SCRIPT), "launch-antigravity", "--skip-check"],
            env=env_present, capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(res_ok.returncode, 0, res_ok.stdout + res_ok.stderr)
        self.assertIn("OK:已启动 Antigravity", res_ok.stdout)
        self.assertIn("-a " + str(self.present_ag), self.open_log.read_text())

    def test_switch_claude_fails_cleanly_when_claude_missing(self):
        env = dict(self.env, CLAUDE_APP_PATH=self.missing_claude)
        result = subprocess.run(
            ["/bin/bash", str(SCRIPT), "switch", "A"],
            env=env, capture_output=True, text=True, timeout=5,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("FAIL:未检测到 Claude 桌面版", result.stdout)
        self.assertFalse(self.open_log.exists())

    def test_installer_preflight_allows_neither_app_installed(self):
        source = INSTALLER.read_text().split("# ---- 准备界面应用 ----", 1)[0]
        preflight = self.folder / "preflight.command"
        preflight.write_text(source)
        for name in ("clear", "python3", "swiftc"):
            tool = self.bin / name
            tool.write_text("#!/bin/sh\nexit 0\n")
            tool.chmod(0o755)
        env = dict(
            self.env,
            CLAUDE_APP_PATH=self.missing_claude,
            ANTIGRAVITY_APP_PATH=self.missing_ag,
            CHATGPT_APP_PATH=str(self.folder / "missing/ChatGPT.app"),
        )
        result = subprocess.run(
            ["/bin/bash", str(preflight), "--proxy-mode", "auto"],
            env=env, capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("未检测到 Claude 桌面版", result.stdout)
        self.assertIn("未检测到 Antigravity", result.stdout)
        self.assertIn("未检测到 ChatGPT", result.stdout)
        self.assertIn("前置检查通过(auto / 应用:无 / python3 / swiftc)", result.stdout)

    def test_bodyguard_kills_both_claude_and_antigravity_when_offline(self):
        bg = self.folder / "bodyguard.sh"
        bg.write_text(
            BODYGUARD.read_text()
            .replace("__HOME__", str(self.home))
            .replace("__PROXY_MODE__", "auto")
        )
        bg.chmod(0o755)

        killed = self.folder / "killed.log"
        # Fake ifconfig (no TUN) + fake pgrep/pkill
        (self.bin / "ifconfig").write_text("#!/bin/sh\necho 'lo0: inet 127.0.0.1'\n")
        (self.bin / "ifconfig").chmod(0o755)
        (self.bin / "pgrep").write_text(
            "#!/bin/sh\n"
            "case \"$2\" in\n"
            "  *Claude*) [ \"${RUN_CLAUDE:-0}\" = 1 ] ;;\n"
            "  *Antigravity*) [ \"${RUN_AG:-0}\" = 1 ] ;;\n"
            "  *) exit 1 ;;\n"
            "esac\n"
        )
        (self.bin / "pgrep").chmod(0o755)
        (self.bin / "pkill").write_text(
            "#!/bin/sh\nprintf '%s\\n' \"$2\" >> " + shlex.quote(str(killed)) + "\n"
        )
        (self.bin / "pkill").chmod(0o755)

        # Case 1: Only Antigravity running -> kills only Antigravity
        res1 = subprocess.run(
            ["/bin/bash", str(bg)],
            env=dict(self.env, RUN_CLAUDE="0", RUN_AG="1"),
            capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(res1.returncode, 0)
        lines1 = killed.read_text().splitlines()
        self.assertEqual(lines1, ["/Applications/Antigravity.app/Contents/MacOS/Antigravity"])

        # Case 2: Both running -> kills both
        killed.unlink()
        res2 = subprocess.run(
            ["/bin/bash", str(bg)],
            env=dict(self.env, RUN_CLAUDE="1", RUN_AG="1"),
            capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(res2.returncode, 0)
        lines2 = killed.read_text().splitlines()
        self.assertEqual(
            lines2,
            [
                "/Applications/Claude.app/Contents/MacOS/Claude",
                "/Applications/Antigravity.app/Contents/MacOS/Antigravity",
            ],
        )
        log_text = (self.home / "Library/Logs/claude-bodyguard.log").read_text()
        self.assertIn("已自动关闭 Antigravity", log_text)
        self.assertIn("已自动关闭 Claude", log_text)


if __name__ == "__main__":
    unittest.main()
