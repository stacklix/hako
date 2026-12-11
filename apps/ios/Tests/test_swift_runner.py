"""Exercise the shared runner's argument handling and failure propagation."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/test-swift.sh"


class SwiftRunnerTests(unittest.TestCase):
    def run_fixture(self, *, resources="", fail_compile=False, expansion_error=False):
        with tempfile.TemporaryDirectory(prefix="hako-swift-runner-") as directory:
            root = Path(directory)
            commands = root / "commands.jsonl"
            bin_dir = root / "bin"
            bin_dir.mkdir()
            compiler = bin_dir / "swiftc"
            compiler.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, pathlib, sys\n"
                "args = sys.argv[1:]\n"
                "with open(os.environ['HAKO_FIXTURE_COMMANDS'], 'a') as f:\n"
                "    f.write(json.dumps(args) + '\\n')\n"
                "if '-typecheck' in args and os.environ['HAKO_FIXTURE_FAIL'] == '1':\n"
                "    sys.exit(23)\n"
                "if '-o' in args:\n"
                "    output = pathlib.Path(args[args.index('-o') + 1])\n"
                "    output.write_text('#!/usr/bin/env bash\\nexit 0\\n')\n"
                "    output.chmod(0o755)\n",
                encoding="utf-8",
            )
            compiler.chmod(0o755)
            uname = bin_dir / "uname"
            uname.write_text("#!/usr/bin/env bash\nprintf 'Darwin\\n'\n", encoding="utf-8")
            uname.chmod(0o755)
            environment = dict(os.environ)
            environment.update(
                PATH=str(bin_dir) + os.pathsep + environment["PATH"],
                HAKO_IOS_SDK="/fixture/iOS SDK",
                HAKO_SWIFT_RESOURCES=resources,
                HAKO_FIXTURE_COMMANDS=str(commands),
                HAKO_FIXTURE_FAIL="1" if fail_compile else "0",
            )
            script = SCRIPT
            if expansion_error:
                # Reproduce a shell expansion error inside a group, before swiftc.
                script = root / "scripts/test-swift.sh"
                script.parent.mkdir()
                script.write_text(SCRIPT.read_text(encoding="utf-8").replace(
                    "ios_resource_flags=()",
                    'unset hako_fixture_missing; : "$hako_fixture_missing"',
                ), encoding="utf-8")
            result = subprocess.run(
                ["bash", str(script), "global-proxy"], env=environment,
                capture_output=True, text=True,
            )
            calls = [json.loads(line) for line in commands.read_text().splitlines()]
            return result, calls

    def test_optional_flags_preserve_arguments_and_run_all_typechecks(self):
        for resources in ("", "/fixture/Swift Resources"):
            with self.subTest(resources=resources):
                result, calls = self.run_fixture(resources=resources)
                self.assertEqual(result.returncode, 0, result.stderr)
                checks = [args for args in calls if "-typecheck" in args]
                self.assertEqual(len(checks), 3)
                for source in ("PacketTunnel/PacketTunnelProvider.swift",
                               "Hako/Features/GlobalProxy/GlobalProxyStore.swift",
                               "ProxyActivityWidget/ProxyActivityWidget.swift"):
                    self.assertEqual(sum(source in args for args in checks), 1)
                provider = next(args for args in checks if "PacketTunnel/PacketTunnelProvider.swift" in args)
                self.assertIn("PacketTunnel/ProxyCoreLifecycle.swift", provider)
                self.assertEqual(sum("Tests/ProxyCoreLifecycleTests.swift" in args for args in calls), 1)
                for args in checks:
                    self.assertNotIn("", args)
                    self.assertEqual(args[args.index("-sdk") + 1], "/fixture/iOS SDK")
                    if resources:
                        self.assertEqual(args[args.index("-resource-dir") + 1], resources)
                    else:
                        self.assertNotIn("-resource-dir", args)

    def test_compiler_failure_stops_before_the_next_check(self):
        result, calls = self.run_fixture(fail_compile=True)
        self.assertEqual(result.returncode, 23, result.stderr)
        self.assertEqual(len([args for args in calls if "-typecheck" in args]), 1)

    def test_shell_expansion_failure_cannot_report_success(self):
        result, calls = self.run_fixture(expansion_error=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("hako_fixture_missing", result.stderr)
        self.assertEqual(len(calls), 5)
        self.assertTrue(all("-typecheck" not in args for args in calls))


if __name__ == "__main__":
    unittest.main()
