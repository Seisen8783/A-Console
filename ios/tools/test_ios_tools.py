import json
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

from export_pairing import main as export_main
from generate_sidestore_source import build_source_manifest, main as sidestore_main


class IOSToolsTests(unittest.TestCase):
    def test_ddi_only_packaging_produces_restore_zip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            restore_dir = root / "Restore"
            restore_dir.mkdir()
            manifest = {
                "ProductBuildVersion": "21A329",
                "BuildIdentities": [{"Manifest": {"PersonalizedDMG": {"Info": {"Path": "Image.dmg"}}}}],
            }
            (restore_dir / "BuildManifest.plist").write_bytes(plistlib.dumps(manifest))
            (restore_dir / "Image.dmg").write_bytes(b"dmg-payload")
            (restore_dir / ".DS_Store").write_bytes(b"ignored")

            out_zip = root / "out" / "iOS-DDI-Restore.zip"
            rc = export_main(["--ddi-only", "--ddi-dir", str(restore_dir), "--ddi-output", str(out_zip)])
            self.assertEqual(rc, 0)
            self.assertTrue(out_zip.is_file())

            with zipfile.ZipFile(out_zip, "r") as zf:
                names = set(zf.namelist())
                self.assertEqual(names, {"Restore/BuildManifest.plist", "Restore/Image.dmg"})

    def test_sidestore_manifest_generation_and_https_validation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ipa = root / "A-Console-Mobile-0.1.0-unsigned.ipa"
            ipa.write_bytes(b"PK\x03\x04dummy-ipa-bytes")

            with self.assertRaises(ValueError):
                build_source_manifest(
                    ipa_path=ipa,
                    version="0.1.0",
                    download_url="http://insecure.example.com/app.ipa",
                )

            out_json = root / "apps.json"
            rc = sidestore_main([
                "--ipa", str(ipa),
                "--version", "0.1.0",
                "--download-url", "https://github.com/example/UnReal/releases/download/ios-v0.1.0/A-Console-Mobile-0.1.0-unsigned.ipa",
                "--date", "2026-12-02",
                "-o", str(out_json),
            ])
            self.assertEqual(rc, 0)
            payload = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(payload["identifier"], "com.unreal.console.source")
            app = payload["apps"][0]
            self.assertEqual(app["bundleIdentifier"], "com.unreal.console.mobile")
            ver = app["versions"][0]
            self.assertEqual(ver["version"], "0.1.0")
            self.assertEqual(ver["size"], ipa.stat().st_size)
            self.assertEqual(len(ver["sha256"]), 64)
            self.assertEqual(ver["minOSVersion"], "17.4")


if __name__ == "__main__":
    unittest.main()
