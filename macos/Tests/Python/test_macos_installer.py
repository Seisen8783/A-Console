import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time
import unittest


REPO_ROOT = Path(__file__).resolve().parents[3]
INSTALLER_SOURCE = REPO_ROOT / "macos" / "Tools" / "InstallerApp.swift"


def make_bundle(path: Path, bundle_id: str, version: str, sign: bool = True) -> Path:
    macos_dir = path / "Contents" / "MacOS"
    macos_dir.mkdir(parents=True, exist_ok=True)
    exe = macos_dir / "DummyExec"
    exe.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    os.chmod(exe, 0o755)
    info = {
        "CFBundleName": path.stem,
        "CFBundleDisplayName": path.stem,
        "CFBundleIdentifier": bundle_id,
        "CFBundleExecutable": "DummyExec",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": "1",
    }
    with (path / "Contents" / "Info.plist").open("wb") as fp:
        plistlib.dump(info, fp)
    if sign:
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(path)], check=True, capture_output=True)
    return path


class MacOSInstallerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory()
        cls.installer_bin = Path(cls._tmp.name) / "AConsoleInstaller"
        sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        subprocess.run(
            [
                "/usr/bin/xcrun", "swiftc", "-O", "-parse-as-library",
                "-sdk", sdk,
                str(INSTALLER_SOURCE),
                "-o", str(cls.installer_bin),
            ],
            check=True,
        )

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_removes_old_versions_keeps_unrelated_apps_and_installs_new(self):
        with tempfile.TemporaryDirectory() as root:
            base = Path(root)
            apps_dir = base / "Applications"
            user_apps_dir = base / "UserApplications"
            payload_dir = base / "Payload"
            apps_dir.mkdir()
            user_apps_dir.mkdir()
            payload_dir.mkdir()

            old_main = make_bundle(apps_dir / "A Console.app", "com.unreal.console", "2.0.65")
            old_dup = make_bundle(apps_dir / "A Console 2.app", "com.unreal.console", "2.0.59")
            old_legacy = make_bundle(user_apps_dir / "UnReal Console.app", "com.noreal.console", "2.0.37")
            unrelated = make_bundle(apps_dir / "SafariHelper.app", "com.example.other", "1.0.0")
            new_payload = make_bundle(payload_dir / "A Console.app", "com.unreal.console", "2.0.66")

            result = subprocess.run(
                [
                    str(self.installer_bin),
                    "--headless-install",
                    "--payload", str(new_payload),
                    "--applications-dir", str(apps_dir),
                    "--extra-search-dir", str(user_apps_dir),
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            summary = json.loads(result.stdout.strip())
            self.assertTrue(summary["ok"])
            self.assertEqual(summary["version"], "2.0.66")
            self.assertEqual(len(summary["removed"]), 3)

            # Old copies in both /Applications and ~/Applications are removed, main path replaced with 2.0.66
            self.assertFalse(old_dup.exists())
            self.assertFalse(old_legacy.exists())
            self.assertTrue(unrelated.exists(), "Unrelated apps must never be removed")
            self.assertTrue(old_main.exists())

            with (old_main / "Contents" / "Info.plist").open("rb") as fp:
                installed_plist = plistlib.load(fp)
            self.assertEqual(installed_plist["CFBundleShortVersionString"], "2.0.66")
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(old_main)], check=True)

    def test_temporary_install_keeps_same_bundle_running_elsewhere(self):
        with tempfile.TemporaryDirectory() as root:
            base = Path(root)
            apps = base / "Applications"
            apps.mkdir()
            running = make_bundle(base / "Running" / "A Console.app", "com.unreal.console", "2.0.65", sign=False)
            source = base / "Running.swift"
            source.write_text("import AppKit\nlet app = NSApplication.shared\napp.setActivationPolicy(.prohibited)\napp.run()\n")
            executable = running / "Contents/MacOS/DummyExec"
            subprocess.run(["/usr/bin/xcrun", "swiftc", str(source), "-o", str(executable)], check=True)
            subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(running)], check=True, capture_output=True)
            # Launch Services registers this process with NSWorkspace, as a normal installed app.
            watcher = subprocess.Popen(["/usr/bin/open", "-W", "-n", "-g", str(running)])
            try:
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    check = subprocess.run(["/usr/bin/pgrep", "-f", str(executable)], capture_output=True)
                    if check.returncode == 0:
                        break
                    time.sleep(0.1)
                self.assertEqual(check.returncode, 0, "Fixture app must be running before installation")
                make_bundle(apps / "Old.app", "com.unreal.console", "2.0.65")
                payload = make_bundle(base / "Payload/A Console.app", "com.unreal.console", "2.0.72")
                subprocess.run([str(self.installer_bin), "--headless-install", "--payload", str(payload),
                                "--applications-dir", str(apps), "--extra-search-dir", str(apps)],
                               check=True, capture_output=True)
                self.assertIsNone(watcher.poll(), "Updating a temporary directory must not close an app elsewhere")
                self.assertEqual(subprocess.run(["/usr/bin/pgrep", "-f", str(executable)], capture_output=True).returncode, 0)
            finally:
                subprocess.run(["/usr/bin/pkill", "-f", str(executable)], capture_output=True)
                watcher.wait(timeout=10)

    def test_tampered_payload_aborts_before_deleting_existing_version(self):
        with tempfile.TemporaryDirectory() as root:
            base = Path(root)
            apps_dir = base / "Applications"
            payload_dir = base / "Payload"
            apps_dir.mkdir()
            payload_dir.mkdir()

            existing = make_bundle(apps_dir / "A Console.app", "com.unreal.console", "2.0.65", sign=True)
            bad_payload = make_bundle(payload_dir / "A Console.app", "com.unreal.console", "2.0.66", sign=False)

            result = subprocess.run(
                [
                    str(self.installer_bin),
                    "--headless-install",
                    "--payload", str(bad_payload),
                    "--applications-dir", str(apps_dir),
                    "--extra-search-dir", str(apps_dir),
                ],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue(existing.exists(), "Existing version must stay intact when payload verification fails")
            with (existing / "Contents" / "Info.plist").open("rb") as fp:
                plist = plistlib.load(fp)
            self.assertEqual(plist["CFBundleShortVersionString"], "2.0.65")


if __name__ == "__main__":
    unittest.main()
