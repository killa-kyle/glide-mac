import plistlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import notarize
import release
import appcast


class ReleaseChecks(unittest.TestCase):
    def test_in_app_update_channel(self):
        info = plistlib.loads(Path("Info.plist").read_bytes())
        self.assertEqual(info["SUFeedURL"], appcast.FEED)
        self.assertEqual(info["CFBundleIdentifier"], appcast.ACCOUNT)
        self.assertFalse(info["SUEnableAutomaticChecks"])
        channel = appcast.ET.fromstring(appcast.feed(info, 123, "signature", "A & B")).find("channel")
        ns = "{"+appcast.NS+"}"
        self.assertEqual(channel.findtext(ns+"bundleIdentifier"), appcast.ACCOUNT)
        item = channel.find("item")
        self.assertEqual(item.findtext(ns+"version"), info["CFBundleVersion"])
        self.assertEqual(item.findtext("description"), "A & B")
        asset = item.find("enclosure")
        version = info["CFBundleShortVersionString"]
        self.assertEqual(asset.get("url"), f"{release.BASE}/download/v{version}/Glide-{version}-arm64.zip")
        self.assertEqual(asset.get(ns+"edSignature"), "signature")
        self.assertEqual(asset.get("length"), "123")

    def test_reject_other_team_before_signing(self):
        with self.assertRaises(ValueError):
            notarize.archive(Path("/unused"), Path("/unused"), "OTHER")

    def test_reject_other_team_before_export(self):
        with tempfile.TemporaryDirectory() as folder:
            bundle = Path(folder) / "Glide.xcarchive"
            bundle.mkdir()
            (bundle / "Info.plist").write_bytes(plistlib.dumps({"Distributions": [{"teamID": "OTHER"}]}))
            with self.assertRaises(ValueError):
                notarize.export_accepted(Path(folder))

    def test_distribution_signature_and_gatekeeper(self):
        info = {"CFBundleIdentifier": "org.glideapp.mac", "CFBundleShortVersionString": "1.2.3",
                "CFBundleVersion": "10"}
        signature = f"Authority=Developer ID Application: Example\nTeamIdentifier={notarize.TEAM}\n(runtime)\nTimestamp=now"
        with patch.object(notarize, "identity", return_value=info), patch.object(notarize, "run"), \
                patch.object(notarize.subprocess, "check_output") as check:
            for bad in ("Apple Development", signature.replace(notarize.TEAM, "OTHER"),
                        signature.replace("(runtime)", ""), signature.replace("Timestamp=", "")):
                check.side_effect = [bad]
                with self.assertRaises(RuntimeError):
                    notarize.validate(None, notarize.TEAM, "1.2.3", "10")
            for missing in (b"", plistlib.dumps({}), plistlib.dumps({"com.apple.security.device.audio-input": False})):
                check.side_effect = [signature, missing]
                with self.assertRaisesRegex(RuntimeError, "audio input"):
                    notarize.validate(None, notarize.TEAM, "1.2.3", "10")
            audio = Path("Glide.entitlements").read_bytes()
            check.side_effect = [signature, audio, "accepted"]
            with self.assertRaises(RuntimeError):
                notarize.validate(None, notarize.TEAM, "1.2.3", "10")
            check.side_effect = [signature, audio, "source=Notarized Developer ID"]
            notarize.validate(None, notarize.TEAM, "1.2.3", "10")

    def test_download_links_and_hash(self):
        changes = release.update_links("99.88.77", "a"*64)
        for text in changes.values():
            self.assertIn("/download/v99.88.77/Glide-99.88.77-arm64.zip", text)
            self.assertIn("/tag/v99.88.77", text)
        self.assertIn("a"*64, changes[Path("README.md")])


if __name__ == "__main__":
    unittest.main()
