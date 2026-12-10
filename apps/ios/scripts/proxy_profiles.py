"""Validate the two decoded profiles before the archive command signs targets."""
from datetime import datetime, timezone

GROUP = "group.me.stackli.hako"
PACKET_TUNNEL = "packet-tunnel-provider"


def validate_proxy_profiles(app, extension, now=None):
    now = now or datetime.now(timezone.utc).replace(tzinfo=None)
    app_team = app["TeamIdentifier"][0]
    for profile, bundle in ((app, "me.stackli.hako"), (extension, "me.stackli.hako.PacketTunnel")):
        entitlements = profile["Entitlements"]
        if profile["ExpirationDate"] <= now:
            raise ValueError(f"Provisioning profile expired: {bundle}")
        if profile["TeamIdentifier"][0] != app_team:
            raise ValueError("App and PacketTunnel profiles must use the same team")
        if entitlements.get("application-identifier") != app_team + "." + bundle:
            raise ValueError(f"Incorrect profile Bundle ID: {bundle}")
        if GROUP not in entitlements.get("com.apple.security.application-groups", []):
            raise ValueError(f"Profile missing App Group {GROUP}: {bundle}")
        if PACKET_TUNNEL not in entitlements.get("com.apple.developer.networking.networkextension", []):
            raise ValueError(f"Profile missing Packet Tunnel capability: {bundle}")
        if entitlements.get("com.apple.developer.networking.wifi-info") is not True:
            raise ValueError(f"Profile missing Access Wi-Fi Information: {bundle}")
        if not profile.get("ProvisionedDevices"):
            raise ValueError(f"Use a Development or Ad Hoc profile containing your iPhone: {bundle}")
    if not set(app["ProvisionedDevices"]).issubset(extension["ProvisionedDevices"]):
        raise ValueError("PacketTunnel profile must contain every device in the App profile")
    if app["Entitlements"].get("get-task-allow", False) != extension["Entitlements"].get("get-task-allow", False):
        raise ValueError("App and PacketTunnel profiles must use the same signing type")
    if not set(app.get("DeveloperCertificates", [])).intersection(extension.get("DeveloperCertificates", [])):
        raise ValueError("App and PacketTunnel profiles must allow the same signing certificate")


def validate_share_profile(app, extension, now=None):
    now = now or datetime.now(timezone.utc).replace(tzinfo=None)
    team = app["TeamIdentifier"][0]
    entitlements = extension["Entitlements"]
    if extension["ExpirationDate"] <= now:
        raise ValueError("ShareExtension provisioning profile expired")
    if extension["TeamIdentifier"][0] != team:
        raise ValueError("App and ShareExtension must use the same team")
    if entitlements.get("application-identifier") != team + ".me.stackli.hako.ShareExtension":
        raise ValueError("Incorrect ShareExtension profile Bundle ID")
    if GROUP not in entitlements.get("com.apple.security.application-groups", []):
        raise ValueError("ShareExtension profile missing App Group")
    if not app.get("ProvisionedDevices") or not set(app["ProvisionedDevices"]).issubset(extension.get("ProvisionedDevices", [])):
        raise ValueError("ShareExtension profile must contain every App device")
    if app["Entitlements"].get("get-task-allow", False) != entitlements.get("get-task-allow", False):
        raise ValueError("App and ShareExtension must use the same signing type")
    if not set(app.get("DeveloperCertificates", [])).intersection(extension.get("DeveloperCertificates", [])):
        raise ValueError("App and ShareExtension must allow the same signing certificate")


def validate_widget_profile(app, extension, now=None):
    now = now or datetime.now(timezone.utc).replace(tzinfo=None)
    team = app["TeamIdentifier"][0]
    entitlements = extension["Entitlements"]
    if extension["ExpirationDate"] <= now:
        raise ValueError("Widget provisioning profile expired")
    if extension["TeamIdentifier"][0] != team:
        raise ValueError("App and Widget must use the same team")
    if entitlements.get("application-identifier") != team + ".me.stackli.hako.Widgets":
        raise ValueError("Incorrect Widget profile Bundle ID")
    if not app.get("ProvisionedDevices") or not set(app["ProvisionedDevices"]).issubset(extension.get("ProvisionedDevices", [])):
        raise ValueError("Widget profile must contain every App device")
    if app["Entitlements"].get("get-task-allow", False) != entitlements.get("get-task-allow", False):
        raise ValueError("App and Widget must use the same signing type")
    if not set(app.get("DeveloperCertificates", [])).intersection(extension.get("DeveloperCertificates", [])):
        raise ValueError("App and Widget must allow the same signing certificate")
