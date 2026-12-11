import asyncio
from datetime import datetime, timedelta, timezone
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import AsyncMock, MagicMock, patch

spec = importlib.util.spec_from_file_location("backend", Path(__file__).with_name("backend.py"))
backend = importlib.util.module_from_spec(spec)
spec.loader.exec_module(backend)


class PairingExportTests(unittest.IsolatedAsyncioTestCase):
    async def test_legacy_record_is_saved_for_selected_device_with_private_permissions(self):
        client = MagicMock(product_version="26.3.1")
        client.all_values = {"DeviceClass": "iPhone"}
        client.pair_record = {
            "HostID": "example",
            "SystemBUID": "example",
            "HostCertificate": b"test",
            "HostPrivateKey": b"test",
            "RootCertificate": b"test",
            "DeviceCertificate": b"test",
        }
        client.close = AsyncMock()
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(backend, "connect", new=AsyncMock(return_value=client)) as connect, \
                patch.object(backend, "progress"), patch.object(backend, "run") as run:
            destination = Path(tmp) / "iPhone.mobiledevicepairing"
            await backend.export_pairing("selected-phone", destination)
            self.assertEqual(plistlib.loads(destination.read_bytes()), client.pair_record)
            self.assertEqual(destination.stat().st_mode & 0o777, 0o600)
            connect.assert_awaited_once_with("selected-phone")
            client.close.assert_awaited_once()
            run.assert_not_called()

    async def test_remote_export_uses_selected_device_and_preserves_previous_file_on_failure(self):
        client = MagicMock(product_version="26.4")
        client.all_values = {"DeviceClass": "iPhone"}
        client.close = AsyncMock()
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(backend, "ROOT", Path(tmp)), \
                patch.object(backend, "connect", new=AsyncMock(return_value=client)), \
                patch.object(backend, "progress"):
            helper = Path(tmp) / "bin/ac_bridge_cli"
            helper.parent.mkdir()
            helper.touch()
            destination = Path(tmp) / "iPhone.mobiledevicepairing"
            destination.write_bytes(b"previous backup")

            def failed_remote(args, timeout):
                args[3].write_bytes(b"unfinished")
                raise RuntimeError("pairing failed")

            with patch.object(backend, "run", side_effect=failed_remote):
                with self.assertRaisesRegex(RuntimeError, "Remote Pairing 未完成"):
                    await backend.export_pairing("selected-phone", destination)
            self.assertEqual(destination.read_bytes(), b"previous backup")
            self.assertEqual(list(Path(tmp).glob(".aconsole-pairing-*")), [])

            def successful_remote(args, timeout):
                executable, action, udid, output, identity = args
                self.assertEqual((executable, action, udid), (helper, "pair-remote", "selected-phone"))
                self.assertEqual(len(identity), 32)
                self.assertNotEqual(output, destination)
                args[3].write_bytes(b"new pairing")

            with patch.object(backend, "run", side_effect=successful_remote):
                await backend.export_pairing("selected-phone", destination)
            self.assertEqual(destination.read_bytes(), b"new pairing")
            self.assertEqual(destination.stat().st_mode & 0o777, 0o600)
            self.assertEqual(list(Path(tmp).glob(".aconsole-pairing-*")), [])


class PairingImportTests(unittest.IsolatedAsyncioTestCase):
    async def test_import_validates_the_selected_file_and_forwards_it_to_the_selected_phone(self):
        record = {key: "test-fixture" for key in (
            "HostID", "SystemBUID", "HostCertificate", "HostPrivateKey", "RootCertificate", "DeviceCertificate"
        )}
        data = plistlib.dumps(record, fmt=plistlib.FMT_BINARY)
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(backend, "transfer_pairing", new=AsyncMock()) as transfer:
            path = Path(tmp) / "iPhone.plist"
            path.write_bytes(data)
            await backend.import_pairing("selected-phone", path, "TEAM000001")
            transfer.assert_awaited_once_with("selected-phone", data, "TEAM000001")

    async def test_invalid_file_never_starts_a_device_transfer(self):
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(backend, "transfer_pairing", new=AsyncMock()) as transfer:
            path = Path(tmp) / "iPhone.mobiledevicepairing"
            path.write_bytes(plistlib.dumps({"private_key": b"invalid-test-key"}))
            with self.assertRaisesRegex(RuntimeError, "校验失败") as error:
                await backend.import_pairing("selected-phone", path)
            self.assertNotIn("invalid-test-key", str(error.exception))
            transfer.assert_not_awaited()


class AutomaticSigningTests(unittest.TestCase):
    def setUp(self):
        cache = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.object(backend, "CACHE", Path(cache)))
        self.original = backend.CONFIG["bundleID"]
        self.certificate = b"available signing certificate"
        self.enterContext(patch.object(backend, "local_development_identities", return_value={
            hashlib.sha1(self.certificate).hexdigest().upper(),
        }))

    def profile(self, team, bundle, devices, days=7, certificate=None):
        return {
            "UUID": team + "-profile", "TeamIdentifier": [team], "Platform": ["iOS"],
            "DeveloperCertificates": [certificate or self.certificate],
            "ProvisionedDevices": devices,
            "ExpirationDate": datetime.now(timezone.utc) + timedelta(days=days),
            "Entitlements": {"application-identifier": f"{team}.{bundle}",
                             "com.apple.developer.team-identifier": team, "get-task-allow": True},
        }

    def test_device_match_wins_over_saved_team_and_previous_build(self):
        old, current = "TEAM000001", "TEAM000002"
        alternate = self.original + ".dev.team000002"
        backend.write_record(backend.CACHE / "signing-teams.json", {old: self.original})
        backend.write_record(backend.CACHE / "build.json", {"team": old, "bundleID": self.original})
        profiles = [self.profile(old, self.original, ["other-phone"]),
                    self.profile(current, alternate, ["TARGET-PHONE"])]
        with patch.object(backend, "provisioning_profiles", return_value=profiles):
            choice = backend.automatic_signing("target-phone", [alternate])
        self.assertEqual(choice[:2], (current, alternate))
        self.assertTrue(choice.expires)

    def test_installed_bundle_is_renewed_instead_of_creating_a_second_app(self):
        old, current = "TEAM000001", "TEAM000002"
        profiles = [self.profile(old, self.original, ["phone"], days=-1),
                    self.profile(current, self.original + ".tteam000002", ["phone"])]
        with patch.object(backend, "provisioning_profiles", return_value=profiles):
            choice = backend.automatic_signing("phone", [self.original])
        self.assertEqual(choice, backend.SigningChoice(old, self.original))

    def test_wrong_key_or_known_owner_cannot_replace_existing_app(self):
        old, current = "TEAM000001", "TEAM000002"
        backend.write_record(backend.CACHE / "installations.json", {"phone": {old: self.original}})
        profiles = [self.profile(old, self.original, ["phone"], certificate=b"other key"),
                    self.profile(current, self.original, ["phone"])]
        with patch.object(backend, "provisioning_profiles", return_value=profiles):
            with self.assertRaisesRegex(RuntimeError, "已有的 A Console"):
                backend.automatic_signing("phone", [self.original])

    def test_can_use_the_only_development_team_to_sign_a_new_device(self):
        team = "TEAM000001"
        with patch.object(backend, "provisioning_profiles", return_value=[]), \
                patch.object(backend, "certificate_teams", return_value={team}):
            choice = backend.automatic_signing("new-phone")
        self.assertEqual(choice, backend.SigningChoice(team, self.original + ".tteam000001"))


class BackendTests(unittest.TestCase):
    def test_team_uses_profile_team_not_certificate_common_name(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            profiles = home / "Library/Developer/Xcode/UserData/Provisioning Profiles"
            profiles.mkdir(parents=True)
            (profiles / "test.mobileprovision").touch()
            profile = plistlib.dumps({"TeamIdentifier": ["TEAM000001"], "Entitlements": {
                "application-identifier": "TEAM000001.com.unreal.console.mobile"}})
            with patch.object(Path, "home", return_value=home), patch.object(backend, "CACHE", home), patch.object(backend.subprocess, "check_output", return_value=profile):
                self.assertEqual(backend.find_team(), "TEAM000001")

    def test_unrelated_profile_does_not_select_team(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            profiles = home / "Library/Developer/Xcode/UserData/Provisioning Profiles"
            profiles.mkdir(parents=True)
            (profiles / "other.mobileprovision").touch()
            profile = plistlib.dumps({"TeamIdentifier": ["OTHER00000"], "Entitlements": {
                "application-identifier": "OTHER00000.com.example.other"}})
            with patch.object(Path, "home", return_value=home), patch.object(backend, "CACHE", home), patch.object(backend.subprocess, "check_output", return_value=profile):
                with self.assertRaisesRegex(RuntimeError, "Team ID"):
                    backend.find_team()

    def test_legacy_and_new_team_resolve_to_stable_distinct_ids(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(backend, "CACHE", Path(tmp)), \
                patch.object(backend, "legacy_teams", return_value={"TEAM000001"}):
            legacy = backend.CONFIG["bundleID"]
            self.assertEqual(backend.resolve_signing("TEAM000001"), ("TEAM000001", legacy))
            self.assertEqual(backend.resolve_signing("team000002"), ("TEAM000002", legacy + ".tteam000002"))
            with self.assertRaisesRegex(RuntimeError, "独立 Bundle ID"):
                backend.resolve_signing("TEAM000002", legacy)

    def test_saved_custom_bundle_is_reused_and_cannot_be_reassigned(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(backend, "CACHE", Path(tmp)), \
                patch.object(backend, "legacy_teams", return_value=set()):
            custom = "com.example.my-mobile"
            backend.write_record(backend.CACHE / "signing-teams.json", {"TEAM000001": custom})
            self.assertEqual(backend.resolve_signing("TEAM000001"), ("TEAM000001", custom))
            with self.assertRaisesRegex(RuntimeError, "已经绑定"):
                backend.resolve_signing("TEAM000001", "com.example.other")
            with self.assertRaisesRegex(RuntimeError, "另一个团队"):
                backend.resolve_signing("TEAM000002", custom)

    def test_install_rejects_wrong_version_and_records_right_bundle(self):
        metadata = {"team": "TEAM000002", "bundleID": "com.example.app", "version": "0.1.1", "build": "2"}
        device_app = {"bundleIdentifier": metadata["bundleID"], "bundleShortVersion": "0.1.1", "bundleVersion": "1"}
        with tempfile.TemporaryDirectory() as tmp, patch.object(backend, "CACHE", Path(tmp)), \
                patch.object(backend, "developer", new=AsyncMock(return_value=True)), patch.object(backend, "run"), \
                patch.object(backend, "installed_apps", return_value=[device_app]):
            installations = backend.CACHE / "installations.json"
            with self.assertRaisesRegex(RuntimeError, "未确认"):
                backend.install(Path("App.app"), "phone", metadata)
            self.assertFalse(installations.exists())
            device_app["bundleVersion"] = "2"
            backend.install(Path("App.app"), "phone", metadata)
            self.assertEqual(backend.read_record(installations), {"phone": {"TEAM000002": "com.example.app"}})

    def test_failed_update_preserves_cache_and_never_builds_stale_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            (cache / "source").mkdir()
            marker = cache / "source/old-version"
            marker.touch()
            with patch.object(backend, "CACHE", cache), patch.object(backend, "run", side_effect=RuntimeError("network failed")), patch.object(backend, "emit"):
                with self.assertRaisesRegex(RuntimeError, "无法取得最新版本"):
                    backend.latest_source()
                self.assertTrue(marker.exists())

    def test_update_falls_back_to_second_remote(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            clones = []

            def fake_run(args, **kwargs):
                if "clone" in args:
                    clones.append(args[-2])
                    if len(clones) == 1:
                        raise RuntimeError("github unavailable")
                    Path(args[-1]).mkdir()

            with patch.object(backend, "CACHE", cache), patch.object(backend, "run", side_effect=fake_run), patch.object(backend, "output", return_value="abcdef\n"), patch.object(backend, "emit"):
                source, commit = backend.latest_source()
                self.assertEqual(clones, backend.CONFIG["repositories"])
                self.assertTrue(source.is_dir())
                self.assertEqual(commit, "abcdef")

    def test_reveal_checks_and_closes_selected_device(self):
        client = MagicMock()
        client.get_developer_mode_status = AsyncMock(return_value=True)
        client.close = AsyncMock()
        with patch.object(backend, "connect", new=AsyncMock(return_value=client)) as connect:
            self.assertTrue(asyncio.run(backend.developer("selected-udid", reveal=True)))
            connect.assert_awaited_once_with("selected-udid")
            client.close.assert_awaited_once()

    def test_install_does_not_proceed_when_target_mode_is_off(self):
        with patch.object(backend, "developer", new=AsyncMock(return_value=False)) as status, patch.object(backend, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "未开启"):
                backend.install(Path("App.app"), "selected-udid", {
                    "team": "TEAM000001", "bundleID": "com.unreal.console.mobile.tteam000001",
                    "version": "0.1.1", "build": "2",
                })
            status.assert_awaited_once_with("selected-udid")
            run.assert_not_called()

    def test_installer_does_not_report_success_without_device_confirmation(self):
        with patch.object(backend, "developer", new=AsyncMock(return_value=True)), patch.object(backend, "progress"):
            def fake_run(args, **kwargs):
                if "--json-output" in args:
                    args[args.index("--json-output") + 1].write_text(json.dumps({"result": {"apps": []}}))
            with patch.object(backend, "run", side_effect=fake_run):
                with self.assertRaisesRegex(RuntimeError, "设备列表未确认"):
                    backend.install(Path("App.app"), "selected-udid", {
                    "team": "TEAM000001", "bundleID": "com.unreal.console.mobile.tteam000001",
                    "version": "0.1.1", "build": "2",
                })


if __name__ == "__main__":
    unittest.main()
