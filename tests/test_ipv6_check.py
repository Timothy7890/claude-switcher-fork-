"""Exercise the shipped IPv6 command with fake sockets; never use real networks."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "core/claude-switch.sh"


class IPv6CheckTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)
        self.home = self.folder / "home"
        self.home.mkdir()
        self.bin = self.folder / "bin"
        self.bin.mkdir()
        self.python = self.bin / "python3"
        self.python.write_text("#!" + sys.executable + "\n" + r'''
import errno
import os
import socket
import ssl
import sys

class FakeSocket:
    def __init__(self, family, kind):
        assert family in (socket.AF_INET, socket.AF_INET6)
        assert kind == socket.SOCK_STREAM
        self.family = family
    def __enter__(self): return self
    def __exit__(self, *args): pass
    def settimeout(self, timeout): assert 0 < timeout <= 5
    def connect(self, target):
        address, port = target
        assert port == 443
        assert address in ('1.1.1.1', '8.8.8.8', '2606:4700:4700::1111', '2001:4860:4860::8888')
        assert (':' in address) == (self.family == socket.AF_INET6)
        family = 'V6' if ':' in address else 'V4'
        provider = 'GOOGLE' if address in ('8.8.8.8', '2001:4860:4860::8888') else 'CF'
        behavior = os.environ.get(family + '_' + provider, os.environ[family])
        self.behavior = behavior
        self.host = 'dns.google' if provider == 'GOOGLE' else 'one.one.one.one'
        if behavior == 'ok' or behavior.startswith('tls_'): return
        if behavior == 'timeout': raise socket.timeout()
        if behavior == 'crash': raise RuntimeError('private-network-detail')
        raise OSError(getattr(errno, behavior), 'private-network-detail')

class FakeTLS:
    def __init__(self, connection): self.connection = connection
    def __enter__(self): return self
    def __exit__(self, *args): pass
    def settimeout(self, timeout): assert 0 < timeout <= 5
    def do_handshake(self):
        behavior = self.connection.behavior
        if behavior == 'tls_eof': raise ssl.SSLEOFError('private-network-detail')
        if behavior == 'tls_close': raise ssl.SSLZeroReturnError('private-network-detail')
        if behavior == 'tls_cert': raise ssl.SSLCertVerificationError('private-network-detail')
        if behavior == 'tls_error': raise ssl.SSLError('private-network-detail')
        if behavior == 'tls_reset': raise ConnectionResetError(errno.ECONNRESET, 'private-network-detail')
        if behavior == 'tls_timeout': raise socket.timeout()
        assert behavior == 'ok'

class FakeContext:
    def wrap_socket(self, connection, server_hostname, do_handshake_on_connect):
        assert server_hostname == connection.host
        assert do_handshake_on_connect is False
        return FakeTLS(connection)

real_context = ssl.create_default_context
def fake_context():
    if os.environ.get('TLS_CONTEXT_FAIL'): raise RuntimeError('private-network-detail')
    context = real_context()
    assert context.check_hostname and context.verify_mode == ssl.CERT_REQUIRED
    return FakeContext()

ssl.create_default_context = fake_context
socket.socket = FakeSocket
exec(compile(sys.stdin.read(), '<ipv6-probe>', 'exec'))
''')
        self.python.chmod(0o755)
        self.env = dict(os.environ, HOME=str(self.home),
                        PATH=str(self.bin) + os.pathsep + os.defpath,
                        V4="ok", V6="ENETUNREACH",
                        HTTPS_PROXY="http://must-not-use.invalid:8080",
                        ALL_PROXY="socks5://must-not-use.invalid:8080")

    def run_probe(self, **scenario):
        result = subprocess.run(["/bin/bash", str(SCRIPT), "check-ipv6"],
                                env=dict(self.env, **scenario), capture_output=True,
                                text=True, timeout=10)
        self.assertFalse((self.home / ".claude-switcher").exists())
        self.assertNotIn("private-network-detail", result.stdout)
        self.assertNotIn("private-network-detail", result.stderr)
        self.assertEqual(len(result.stdout.splitlines()), 1)
        return result

    def test_ipv4_only_passes_without_reading_wifi_settings(self):
        result = self.run_probe()
        self.assertEqual(result.returncode, 0)
        self.assertIn("IPv6=ok:", result.stdout)

    def test_ipv6_timeouts_pass_only_with_ipv4_controls(self):
        self.assertEqual(self.run_probe(V6="timeout").returncode, 0)
        self.assertEqual(self.run_probe(V4="timeout", V6="timeout").returncode, 2)

    def test_each_ipv6_target_can_block_independently(self):
        for key in ("V6_CF", "V6_GOOGLE"):
            with self.subTest(key=key):
                result = self.run_probe(**{key: "ok"})
                self.assertEqual(result.returncode, 1)
                self.assertIn("IPv6=fail:检测到IPv6外网连接", result.stdout)

    def test_ipv6_connection_blocks_even_if_ipv4_is_broken(self):
        self.assertEqual(self.run_probe(V4="ENETUNREACH", V6="ok").returncode, 1)

    def test_tun_accepting_tcp_without_tls_does_not_claim_ipv6_connectivity(self):
        for behavior in ("tls_eof", "tls_close", "tls_reset", "tls_timeout"):
            with self.subTest(behavior=behavior):
                result = self.run_probe(V6=behavior)
                self.assertEqual(result.returncode, 0)
                self.assertIn("未检测到可用IPv6 TLS连接", result.stdout)

    def test_ipv4_controls_also_require_verified_tls(self):
        result = self.run_probe(V4="tls_eof", V6="tls_eof")
        self.assertEqual(result.returncode, 2)
        self.assertIn("检测不确定", result.stdout)

    def test_tls_verification_errors_never_pass(self):
        for behavior in ("tls_cert", "tls_error"):
            with self.subTest(behavior=behavior):
                self.assertEqual(self.run_probe(V6=behavior).returncode, 2)
        self.assertEqual(self.run_probe(TLS_CONTEXT_FAIL="1").returncode, 2)

    def test_one_real_tls_connection_blocks_despite_other_tun_false_positive(self):
        self.assertEqual(self.run_probe(V6_CF="tls_eof", V6_GOOGLE="ok").returncode, 1)

    def test_failed_ipv4_control_is_inconclusive(self):
        for key in ("V4_CF", "V4_GOOGLE"):
            with self.subTest(key=key):
                result = self.run_probe(**{key: "ENETUNREACH"})
                self.assertEqual(result.returncode, 2)
                self.assertIn("检测不确定", result.stdout)

    def test_refused_permissions_and_unexpected_errors_never_pass(self):
        for error in ("ECONNREFUSED", "EACCES", "EPERM", "crash"):
            with self.subTest(error=error):
                self.assertEqual(self.run_probe(V6=error).returncode, 2)

    def test_no_local_ipv6_support_can_pass_with_ipv4_controls(self):
        self.assertEqual(self.run_probe(V6="EAFNOSUPPORT").returncode, 0)

    def test_failed_python_process_is_inconclusive(self):
        self.python.write_text("#!/bin/sh\nexit 1\n")
        result = self.run_probe()
        self.assertEqual(result.returncode, 2)
        self.assertIn("探测程序异常", result.stdout)

    def audit_harness(self):
        # Load shipped functions, stub unrelated audit items, and exercise both
        # public audit functions. A Wi-Fi settings read would fail this test.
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
readlink() { echo /var/db/timezone/zoneinfo/America/New_York; }
defaults() {
    case "$*" in *AppleLocale*) echo en_US ;; *) echo en-US ;; esac
}
dig() { echo 198.18.0.1; }
networksetup() { echo unexpected-networksetup >&2; exit 99; }
curl() {
    case "$*" in
        *cdn-cgi/trace*) printf 'ip=192.0.2.1\nloc=US\n' ;;
        *ipinfo*) echo '{"org":"Comcast"}' ;;
        *) echo 200 ;;
    esac
}
sleep() { return 0; }
osascript() { cat > "$ADMIN_CAPTURE"; }
"$1"
''')
        return harness

    def test_check_and_checkdetail_use_the_same_connectivity_result(self):
        harness = self.audit_harness()
        for behavior, expected in (("ENETUNREACH", "ok"), ("ok", "fail"), ("EPERM", "fail")):
            for command in ("check", "checkdetail"):
                with self.subTest(behavior=behavior, command=command):
                    result = subprocess.run(["/bin/bash", str(harness), command],
                                            env=dict(self.env, V6=behavior),
                                            capture_output=True, text=True, timeout=10)
                    self.assertNotIn("unexpected-networksetup", result.stderr)
                    if command == "checkdetail":
                        self.assertIn("IPv6=" + expected + ":", result.stdout)
                    else:
                        self.assertEqual(result.returncode, 0 if expected == "ok" else 1)
                        self.assertTrue(result.stdout.startswith("OK:" if expected == "ok" else "FAIL:"))

    def test_fix_only_disables_wifi_when_ipv6_is_reachable(self):
        harness = self.audit_harness()
        for behavior in ("ENETUNREACH", "ok", "EPERM"):
            with self.subTest(behavior=behavior):
                capture = self.folder / (behavior + ".admin")
                result = subprocess.run(["/bin/bash", str(harness), "fix"],
                                        env=dict(self.env, V6=behavior, ADMIN_CAPTURE=str(capture)),
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("unexpected-networksetup", result.stderr)
                if behavior == "ok":
                    self.assertIn("networksetup -setv6off Wi-Fi", capture.read_text())
                    self.assertIn("FIX:IPv6=fail:", result.stdout)
                else:
                    self.assertFalse(capture.exists())


if __name__ == "__main__":
    unittest.main()
