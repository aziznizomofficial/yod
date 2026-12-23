#!/bin/zsh
# Build Yod and put it on a connected iPhone. A free Apple ID is enough; iOS then asks for a fresh build every 7 days.
#
#   deploy/install.sh                 the connected iPhone, your own signing team
#   deploy/install.sh <device-id>     when several are connected (list them: xcrun devicectl list devices)
#
# YOD_TEAM       signing team, found by itself if there is only one
# YOD_BUNDLE_ID  must be unique in the world; the default belongs to the author's own phone
set -e
cd "${0:A:h}/../app"
export PATH="/opt/homebrew/bin:$PATH"

team=${YOD_TEAM:-$(security find-certificate -a -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | head -1)}
[[ -n $team ]] || { echo "No signing certificate here. Open Xcode › Settings › Accounts and sign in with your Apple ID."; exit 1 }

json=$(mktemp); trap 'rm -f $json' EXIT
xcrun devicectl list devices --json-output $json >/dev/null
device=${1:-$(python3 - $json <<'P'
import json, sys
found = [d for d in json.load(open(sys.argv[1]))["result"]["devices"]
         if d["hardwareProperties"].get("platform") == "iOS" and d["connectionProperties"].get("tunnelState") != "unavailable"]
print(found[0]["hardwareProperties"]["udid"] if found else "")
P
)}
[[ -n $device ]] || { echo "No iPhone found. Connect it, unlock it, and tap Trust."; exit 1 }

[[ -d Packages/YodCore/YodEngine.xcframework ]] || ../tools/build-engine.sh ios
command -v xcodegen >/dev/null && xcodegen generate --quiet
out=${TMPDIR:-/tmp}/yod-build
echo "Building for $device with team $team…"
xcodebuild -project Yod.xcodeproj -scheme Yod -configuration Release -destination "id=$device" -derivedDataPath $out \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration -skipPackagePluginValidation \
  DEVELOPMENT_TEAM=$team ${YOD_BUNDLE_ID:+YOD_BUNDLE_ID=$YOD_BUNDLE_ID} -quiet build
xcrun devicectl device install app --device $device $out/Build/Products/Release-iphoneos/Yod.app
echo "Yod is on the iPhone. The first time, allow it in Settings › General › VPN & Device Management."
