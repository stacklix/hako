#!/bin/bash
set -euo pipefail
# Signing material lives only in a temporary directory and is never uploaded.
: "${IOS_CERTIFICATE_P12_BASE64:?Set IOS_CERTIFICATE_P12_BASE64}"
: "${IOS_PROFILE_BASE64:?Set IOS_PROFILE_BASE64}"
: "${IOS_PACKET_TUNNEL_PROFILE_BASE64:?Set IOS_PACKET_TUNNEL_PROFILE_BASE64}"
: "${IOS_SHARE_EXTENSION_PROFILE_BASE64:?Set IOS_SHARE_EXTENSION_PROFILE_BASE64}"
: "${IOS_WIDGETS_PROFILE_BASE64:?Set IOS_WIDGETS_PROFILE_BASE64}"
: "${IOS_CERTIFICATE_PASSWORD?Set IOS_CERTIFICATE_PASSWORD (may be empty)}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_ROOT="$(cd "$ROOT/../.." && pwd)"
DIST="$REPO_ROOT/dist/ios"
cd "$ROOT"
SIGNING_DIR="$(mktemp -d)"
KEYCHAIN="$SIGNING_DIR/signing.keychain-db"
PROFILE_PATH=""
TUNNEL_PROFILE_PATH=""
SHARE_PROFILE_PATH=""
WIDGET_PROFILE_PATH=""
cleanup() {
  security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
  if [[ -n "$PROFILE_PATH" ]]; then rm -f "$PROFILE_PATH"; fi
  if [[ -n "$TUNNEL_PROFILE_PATH" ]]; then rm -f "$TUNNEL_PROFILE_PATH"; fi
  if [[ -n "$SHARE_PROFILE_PATH" ]]; then rm -f "$SHARE_PROFILE_PATH"; fi
  if [[ -n "$WIDGET_PROFILE_PATH" ]]; then rm -f "$WIDGET_PROFILE_PATH"; fi
  rm -rf "$SIGNING_DIR"
}
trap cleanup EXIT
export SIGNING_DIR
python3 - <<'PY'
import base64, os
from pathlib import Path
p=Path(os.environ['SIGNING_DIR'])
for env, name in [('IOS_CERTIFICATE_P12_BASE64','certificate.p12'),('IOS_PROFILE_BASE64','profile.mobileprovision'),('IOS_PACKET_TUNNEL_PROFILE_BASE64','tunnel.mobileprovision'),('IOS_SHARE_EXTENSION_PROFILE_BASE64','share.mobileprovision'),('IOS_WIDGETS_PROFILE_BASE64','widget.mobileprovision')]:
    p.joinpath(name).write_bytes(base64.b64decode(''.join(os.environ[env].split()),validate=True))
PY
security cms -D -i "$SIGNING_DIR/profile.mobileprovision" > "$SIGNING_DIR/profile.plist"
security cms -D -i "$SIGNING_DIR/tunnel.mobileprovision" > "$SIGNING_DIR/tunnel.plist"
security cms -D -i "$SIGNING_DIR/share.mobileprovision" > "$SIGNING_DIR/share.plist"
security cms -D -i "$SIGNING_DIR/widget.mobileprovision" > "$SIGNING_DIR/widget.plist"
python3 - <<'PY'
import datetime, os, plistlib, sys
from pathlib import Path
sys.path.insert(0, 'scripts')
from proxy_profiles import validate_proxy_profiles, validate_share_profile, validate_widget_profile
p=Path(os.environ['SIGNING_DIR'])
v=plistlib.loads(p.joinpath('profile.plist').read_bytes()); e=v['Entitlements']
tunnel=plistlib.loads(p.joinpath('tunnel.plist').read_bytes())
validate_proxy_profiles(v, tunnel)
share=plistlib.loads(p.joinpath("share.plist").read_bytes())
validate_share_profile(v, share)
widget=plistlib.loads(p.joinpath("widget.plist").read_bytes())
validate_widget_profile(v, widget)
assert v['ExpirationDate'] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None), 'Provisioning profile expired'
assert v.get('ProvisionedDevices'), 'Use a Development or Ad Hoc profile containing your iPhone'
team=v['TeamIdentifier'][0]
assert e.get('application-identifier') == team+'.me.stackli.hako', 'Profile must be for me.stackli.hako'
for key in (
    'com.apple.developer.family-controls',
    'com.apple.developer.family-controls.app-and-website-usage',
    'com.apple.developer.networking.wifi-info',
):
    assert e.get(key) is True, 'Update IOS_PROFILE_BASE64: provisioning profile is missing '+key
entitlements = plistlib.loads(Path('Hako/Hako.entitlements').read_bytes())
assert e.get('aps-environment') in ('development', 'production'), 'Profile must retain Push Notifications capability'
entitlements['aps-environment'] = e['aps-environment']
p.joinpath('Hako.entitlements').write_bytes(plistlib.dumps(entitlements))
method='debugging' if e.get('get-task-allow') else 'release-testing'
for name,value in [('team',team),('uuid',v['UUID'])]: p.joinpath(name).write_text(value)
p.joinpath('tunnel-uuid').write_text(tunnel['UUID'])
p.joinpath('share-uuid').write_text(share['UUID'])
p.joinpath('widget-uuid').write_text(widget['UUID'])
options={'method':method,'teamID':team,'signingStyle':'manual','provisioningProfiles':{'me.stackli.hako':v['UUID'],'me.stackli.hako.PacketTunnel':tunnel['UUID'],'me.stackli.hako.ShareExtension':share['UUID'],'me.stackli.hako.Widgets':widget['UUID']},'manageAppVersionAndBuildNumber':False}
p.joinpath('ExportOptions.plist').write_bytes(plistlib.dumps(options))
PY
TEAM="$(cat "$SIGNING_DIR/team")"
PROFILE_UUID="$(cat "$SIGNING_DIR/uuid")"
TUNNEL_PROFILE_UUID="$(cat "$SIGNING_DIR/tunnel-uuid")"
SHARE_PROFILE_UUID="$(cat "$SIGNING_DIR/share-uuid")"
WIDGET_PROFILE_UUID="$(cat "$SIGNING_DIR/widget-uuid")"
KEYCHAIN_PASSWORD="$(openssl rand -hex 24)"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$SIGNING_DIR/certificate.p12" -k "$KEYCHAIN" -P "$IOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
IDENTITY="$(security find-identity -v -p codesigning "$KEYCHAIN" | awk '/"/ {print $2; exit}')"
[[ -n "$IDENTITY" ]] || { echo 'No valid signing identity in P12'; exit 1; }
security list-keychains -d user -s "$KEYCHAIN" "$HOME/Library/Keychains/login.keychain-db"
PROFILE_DIR="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$PROFILE_DIR"
PROFILE_PATH="$PROFILE_DIR/$PROFILE_UUID.mobileprovision"
cp "$SIGNING_DIR/profile.mobileprovision" "$PROFILE_PATH"
TUNNEL_PROFILE_PATH="$PROFILE_DIR/$TUNNEL_PROFILE_UUID.mobileprovision"
cp "$SIGNING_DIR/tunnel.mobileprovision" "$TUNNEL_PROFILE_PATH"
SHARE_PROFILE_PATH="$PROFILE_DIR/$SHARE_PROFILE_UUID.mobileprovision"
cp "$SIGNING_DIR/share.mobileprovision" "$SHARE_PROFILE_PATH"
WIDGET_PROFILE_PATH="$PROFILE_DIR/$WIDGET_PROFILE_UUID.mobileprovision"
cp "$SIGNING_DIR/widget.mobileprovision" "$WIDGET_PROFILE_PATH"
xcodebuild -version
mkdir -p build/ci "$DIST"
BUILD_NUMBER="$(python3 scripts/build-number.py)"
# SwiftTerm's build-tool plugin generates its version information. The package
# is pinned to an exact version in the project; CI has no interactive trust UI.
# Target settings select separate App and PacketTunnel profiles. Avoid global
# CODE_SIGN_* overrides, which would also affect SwiftPM's macOS build tools.
xcodebuild -skipPackagePluginValidation -project Hako.xcodeproj -scheme Hako -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/ci/Hako.xcarchive -derivedDataPath build/ci/DerivedData \
  HAKO_SIGN_STYLE=Manual HAKO_SIGN_TEAM="$TEAM" HAKO_SIGN_IDENTITY="$IDENTITY" \
  HAKO_SIGN_ENTITLEMENTS="$SIGNING_DIR/Hako.entitlements" \
  HAKO_SIGN_PROFILE="$PROFILE_UUID" HAKO_SIGN_FLAGS="--keychain $KEYCHAIN" \
  HAKO_TUNNEL_SIGN_PROFILE="$TUNNEL_PROFILE_UUID" HAKO_SHARE_SIGN_PROFILE="$SHARE_PROFILE_UUID" HAKO_WIDGET_SIGN_PROFILE="$WIDGET_PROFILE_UUID" \
  SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=singlefile \
  DEBUG_INFORMATION_FORMAT= GCC_GENERATE_DEBUGGING_SYMBOLS=NO \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" archive
xcodebuild -exportArchive -archivePath build/ci/Hako.xcarchive \
  -exportPath "$DIST" -exportOptionsPlist "$SIGNING_DIR/ExportOptions.plist"
