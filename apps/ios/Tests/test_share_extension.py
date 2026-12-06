import plistlib
from pathlib import Path
import unittest


class ShareExtensionConfigurationTests(unittest.TestCase):
    def test_user_configured_endpoints_have_the_same_transport_policy(self):
        configuration = Path(__file__).resolve().parents[1] / "Configuration"
        with (configuration / "Info.plist").open("rb") as stream:
            host = plistlib.load(stream)["NSAppTransportSecurity"]
        with (configuration / "ShareExtension-Info.plist").open("rb") as stream:
            extension = plistlib.load(stream)["NSAppTransportSecurity"]
        self.assertEqual(host, extension,
                         "The same workshop endpoint must not be subject to a different ATS policy in the extension")
        if extension.get("NSAllowsArbitraryLoads"):
            for override in ("NSAllowsLocalNetworking", "NSAllowsArbitraryLoadsForMedia", "NSAllowsArbitraryLoadsInWebContent"):
                self.assertNotIn(override, extension,
                                 "Presence of this key makes iOS ignore NSAllowsArbitraryLoads")


if __name__ == "__main__":
    unittest.main()
