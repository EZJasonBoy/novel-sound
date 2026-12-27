"""Check the PR plugin handoff at the real macOS packaging boundary."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"


class MacPluginStaging(unittest.TestCase):
    def test_plugin_status_gates_packaging_even_when_library_exists(self):
        for status in (0, 23):
            with self.subTest(status=status), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root / "scripts").mkdir()
                for script in ("build_macos.sh", "ci_plugin_host.sh"):
                    shutil.copy(SCRIPTS / script, root / "scripts")
                plugin = root / "ci-plugin-host/libfq_plugin_host.dylib"
                plugin.parent.mkdir()
                plugin.write_text("plugin")
                (plugin.parent / "build.log").write_text("joined plugin build\n")
                (plugin.parent / "status").write_text(str(status))
                app = root / "build/macos/Build/Products/Release/fqapp.app"
                (app / "Contents/Frameworks").mkdir(parents=True)
                # Stop at install_name_tool, before any real Apple tools are needed.
                for name, command in {
                    "uname": "echo Darwin",
                    "xcrun": "echo 26.2",
                    "xcodebuild": "exit 0",
                    "flutter": 'echo "flutter $1"',
                    "ditto": 'cp -R "$1" "$2"',
                    "install_name_tool": 'echo "staging plugin"; exit 42',
                }.items():
                    tool = root / name
                    tool.write_text("#!/bin/sh\n" + command + "\n")
                    tool.chmod(0o755)
                result = subprocess.run(
                    ["bash", "scripts/build_macos.sh", "universal"],
                    cwd=root, text=True, capture_output=True, timeout=10,
                    env=dict(os.environ, RUNNER_TEMP=directory,
                             PATH=directory + ":" + os.environ["PATH"],
                             FQAPP_MACOS_PLUGIN_PENDING="1",
                             FQAPP_MACOS_PLUGIN_HOST=str(plugin)),
                )
                self.assertIn("flutter build\njoined plugin build", result.stdout)
                self.assertEqual(result.returncode, 1 if status else 42, result.stderr)
                target = root / "dist/fqapp-macos-universal.app/Contents/Frameworks"
                self.assertEqual((target / plugin.name).exists(), status == 0)
                self.assertFalse((root / "dist/fqapp-macos-universal.zip").exists())


class DesktopGate(unittest.TestCase):
    def test_parallel_checks_must_succeed_before_smoke_tests(self):
        import textwrap

        workflow = (SCRIPTS.parent / ".github/workflows/macos.yml").read_text()
        step = workflow.split("      - name: Build universal app,", 1)[1]
        # Run the real orchestration through the join, stopping before Apple tools.
        command = textwrap.dedent(step.split("        run: |\n", 1)[1].split("          app='dist/", 1)[0])
        for failure in ("none", "build", "pub", "analyze", "test"):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / "scripts").mkdir()
                shutil.copy(SCRIPTS / "test_macos_desktop.sh", root / "scripts")
                (root / "scripts/test_verify_macos_bundle.py").write_text("")
                (root / "scripts/build_macos.sh").write_text(
                    'test "$FQAPP_MACOS_PLUGIN_PENDING" = 1 && test "$FAIL" != build\n'
                )
                flutter = root / "flutter"
                flutter.write_text(
                    '#!/bin/sh\nset -e\ntest "$PWD" = "$RUNNER_TEMP/desktop-checks"\n'
                    'echo "$1" >> "$RUNNER_TEMP/invoked"\ntest "$FAIL" != "$1"\n'
                )
                flutter.chmod(0o755)
                for args in (["init", "-q"], ["add", "scripts"],
                             ["-c", "user.name=CI", "-c", "user.email=ci@example.invalid",
                              "commit", "-qm", "fixture"]):
                    subprocess.run(["git", *args], cwd=root, check=True)
                result = subprocess.run(
                    ["bash", "-e", "-c", command], cwd=root,
                    capture_output=True, text=True, timeout=15,
                    env=dict(os.environ, GITHUB_EVENT_NAME="pull_request",
                             PATH=tmp + ":" + os.environ["PATH"], FAIL=failure,
                             RUNNER_TEMP=tmp),
                )
                self.assertEqual(result.returncode == 0, failure == "none", result.stderr)
                if failure == "none":
                    self.assertEqual((root / "invoked").read_text().split(), ["pub", "analyze", "test"])
