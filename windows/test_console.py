import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from PySide6.QtWidgets import QApplication

from console import Console
from routes import timeline


class DefaultTrackTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
        cls.app = QApplication.instance() or QApplication([])

    def test_laps_apply_without_centerline_through_play_button(self):
        with TemporaryDirectory() as folder, patch.object(Console, "launch", lambda self, *args: None):
            console = Console(Path(folder))
            console.devices.addItem("Test iPhone", "TEST")
            console.centerline.setChecked(False)
            single = timeline(console.adjusted_segments(), console.gpx, console.pace.value())
            for laps in (1, 3, 99):
                with self.subTest(laps=laps):
                    console.laps.setValue(laps)
                    console.play.click()
                    written = json.loads(console.route_file.read_text())
                    self.assertEqual(len(written), (len(single) - 1) * laps + 1)
                    self.assertAlmostEqual(written[-1]["offset"], single[-1]["offset"] * laps)
                    self.assertAlmostEqual(written[-1]["meters"], single[-1]["meters"] * laps)
            console.km.setValue(.5)
            self.assertFalse(console.laps.isEnabled())
            console.play.click()
            self.assertAlmostEqual(console.points[-1]["meters"], 500)
            console.marker.unlink(missing_ok=True)
            console.close()

    def test_clean_list_failure_preserves_pending_device(self):
        with TemporaryDirectory() as folder, patch.object(Console, "launch", lambda self, *args: None):
            console = Console(Path(folder))
            console.marker.write_text("OLD", encoding="utf-8")
            console.operation = "list"
            with patch.object(console.bridge, "readAllStandardOutput", return_value=b'{"kind":"result","clean":true,"ok":false}\n'):
                console.receive()
            self.assertEqual(console.pending(), "OLD")
            console.close()

    def test_failed_play_before_first_write_restores_previous_pending(self):
        with TemporaryDirectory() as folder, patch.object(Console, "launch", lambda self, *args: None):
            console = Console(Path(folder))
            console.device = "NEW"
            console.previous_pending = "OLD"
            console.marker.write_text("NEW", encoding="utf-8")
            console.operation = "play"
            with patch.object(console.bridge, "readAllStandardOutput", return_value=b'{"kind":"result","clean":true,"ok":false}\n'):
                console.receive()
            self.assertEqual(console.pending(), "OLD")
            console.close()

    def test_restoring_selected_device_keeps_other_connected_device_pending(self):
        with TemporaryDirectory() as folder, patch.object(Console, "launch", lambda self, *args: None):
            console = Console(Path(folder))
            console.devices.addItem("Other iPhone", "OLD")
            console.devices.addItem("Selected iPhone", "NEW")
            console.marker.write_text("OLD", encoding="utf-8")
            console.operation = "restore"
            console.restore_device = "NEW"
            events = b'{"kind":"cleared"}\n{"kind":"result","clean":true,"ok":true}\n'
            with patch.object(console.bridge, "readAllStandardOutput", return_value=events):
                console.receive()
            self.assertEqual(console.pending(), "OLD")
            console.marker.unlink()
            console.close()

    def test_launch_loads_default_and_can_return_to_it_after_import(self):
        with TemporaryDirectory() as folder, patch.object(Console, "launch", lambda self, *args: None):
            console = Console(Path(folder))
            self.assertEqual(console.source.text(), "已载入默认轨迹")
            self.assertTrue(console.preview.segments)
            default_segments = console.segments
            points = timeline(console.adjusted_segments(), console.gpx, 449)
            self.assertGreater(points[-1]["meters"], 0)

            sample = Path(__file__).resolve().parents[1] / "macos/Tests/Fixtures/sample.gpx"
            console.load(sample)
            console.datum.setCurrentText("GCJ-02")
            self.assertEqual(console.source.text(), sample.name)
            self.assertTrue(console.gpx)

            console.default_track.click()
            self.assertEqual(console.segments, default_segments)
            self.assertEqual(console.source.text(), "已载入默认轨迹")
            self.assertEqual(console.datum.currentText(), "WGS-84")
            self.assertFalse(console.gpx)
            console.close()

    def test_stale_pending_device_does_not_lock_new_iphone(self):
        actions = []
        with TemporaryDirectory() as folder, patch.object(
            Console, "launch", lambda self, *args: actions.append(args)
        ):
            (Path(folder) / "pending-device").write_text("OLD-2001E", encoding="utf-8")
            console = Console(Path(folder))
            console.devices.addItem("iPhone 17 Pro Max · 27.0.1 · USB 已连接", "NEW-9401C")
            console.sync_controls()

            self.assertTrue(console.anchor.isEnabled())
            self.assertTrue(console.play.isEnabled())
            self.assertTrue(console.restore.isEnabled())

            actions.clear()
            console.restore.click()
            self.assertEqual(actions, [("restore", "NEW-9401C")])

            # 即使上一台设备处于中断待续播（detached）状态，切到新手机也必须完全解锁且从头回放。
            console.device = "OLD-2001E"
            console.detached = True
            console.last_index = 42
            console.sync_controls()
            self.assertTrue(console.anchor.isEnabled())
            self.assertTrue(console.play.isEnabled())
            self.assertEqual(console.play.text(), "开始回放")
            self.assertTrue(console.pace.isEnabled())

            actions.clear()
            console.play.click()
            self.assertEqual(actions[0][0], "play")
            self.assertEqual(actions[0][1], "NEW-9401C")
            self.assertEqual(actions[0][-2:], ("--index", "0"))
            console.close()
