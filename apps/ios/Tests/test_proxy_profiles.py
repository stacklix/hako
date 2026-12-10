import copy
from datetime import datetime, timedelta
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("proxy_profiles", Path(__file__).resolve().parents[1] / "scripts/proxy_profiles.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ProxyProfileTests(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 12, 2)
        self.app = self.profile("me.stackli.hako")
        self.extension = self.profile("me.stackli.hako.PacketTunnel")

    def profile(self, bundle):
        return {
            "TeamIdentifier": ["TEAM"], "ExpirationDate": self.now + timedelta(days=30),
            "ProvisionedDevices": ["device"], "DeveloperCertificates": [b"certificate"],
            "Entitlements": {
                "application-identifier": "TEAM." + bundle,
                "com.apple.security.application-groups": [module.GROUP],
                "com.apple.developer.networking.networkextension": [module.PACKET_TUNNEL],
                "com.apple.developer.networking.wifi-info": True,
            },
        }

    def test_matching_profiles(self):
        module.validate_proxy_profiles(self.app, self.extension, self.now)

    def test_each_missing_extension_capability_is_rejected(self):
        for key in ("com.apple.security.application-groups", "com.apple.developer.networking.networkextension", "com.apple.developer.networking.wifi-info"):
            with self.subTest(key=key):
                value = copy.deepcopy(self.extension); value["Entitlements"].pop(key)
                with self.assertRaises(ValueError): module.validate_proxy_profiles(self.app, value, self.now)

    def test_identity_expiry_devices_certificate_and_signing_type(self):
        for field, value in (("TeamIdentifier", ["OTHER"]), ("ExpirationDate", self.now), ("ProvisionedDevices", ["other"]), ("DeveloperCertificates", [b"other"])):
            with self.subTest(field=field):
                candidate = copy.deepcopy(self.extension); candidate[field] = value
                with self.assertRaises(ValueError): module.validate_proxy_profiles(self.app, candidate, self.now)
        self.extension["Entitlements"]["get-task-allow"] = True
        with self.assertRaises(ValueError): module.validate_proxy_profiles(self.app, self.extension, self.now)

    def test_main_app_also_requires_shared_capabilities(self):
        self.app["Entitlements"]["com.apple.security.application-groups"] = []
        with self.assertRaises(ValueError): module.validate_proxy_profiles(self.app, self.extension, self.now)

    def test_share_extension_requires_only_its_own_id_group_and_matching_signing(self):
        share = self.profile("me.stackli.hako.ShareExtension")
        share["Entitlements"].pop("com.apple.developer.networking.networkextension")
        share["Entitlements"].pop("com.apple.developer.networking.wifi-info")
        module.validate_share_profile(self.app, share, self.now)
        for key, value in (("application-identifier", "TEAM.me.stackli.hako"),
                           ("com.apple.security.application-groups", []), ("get-task-allow", True)):
            candidate = copy.deepcopy(share)
            candidate["Entitlements"][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                module.validate_share_profile(self.app, candidate, self.now)

    def test_widget_signing_requires_matching_identity_devices_and_certificate(self):
        widget = self.profile("me.stackli.hako.Widgets")
        widget["Entitlements"] = {"application-identifier": "TEAM.me.stackli.hako.Widgets"}
        module.validate_widget_profile(self.app, widget, self.now)
        for field, value in (("TeamIdentifier", ["OTHER"]), ("ExpirationDate", self.now),
                             ("ProvisionedDevices", []), ("DeveloperCertificates", [b"other"])):
            candidate = copy.deepcopy(widget); candidate[field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                module.validate_widget_profile(self.app, candidate, self.now)
        for key, value in (("application-identifier", "TEAM.me.stackli.hako"), ("get-task-allow", True)):
            candidate = copy.deepcopy(widget); candidate["Entitlements"][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                module.validate_widget_profile(self.app, candidate, self.now)

if __name__ == "__main__": unittest.main()
