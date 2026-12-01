import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('public_bundle', Path(__file__).resolve().parents[3] / 'tools/verify_public_bundle.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class PublicBundleTests(unittest.TestCase):
    def test_blocks_private_record_even_if_renamed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            private = root / 'private'; private.mkdir()
            bundle = root / 'public.app'; bundle.mkdir()
            (private / 'hardware-sealed.bin').write_bytes(b'encrypted-private-binding')
            (bundle / 'asset.bin').write_bytes(b'encrypted-private-binding')
            self.assertEqual(module.inspect(bundle, [private])[0][1], 'copy of a private record')

    def test_blocks_invites_runtime_directories_and_account_values(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory)
            (bundle / 'friend.acfriend').write_text('invitation')
            (bundle / 'PrivateVault').mkdir()
            (bundle / 'PrivateVault' / 'record').write_text('private')
            (bundle / 'executable').write_bytes(b'prefix-private-account-suffix')
            self.assertEqual(len(module.inspect(bundle, forbidden_values=[b'private-account'])), 3)

    def test_allows_public_resources_and_configuration_type_declaration(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory)
            (bundle / 'Info.plist').write_text('com.unreal.console.acfriend')
            (bundle / 'app.js').write_text('const configuration = {};')
            self.assertEqual(module.inspect(bundle), [])
