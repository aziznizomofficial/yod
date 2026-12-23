#!/bin/zsh
# Build Yod and put it on a connected iPhone. A free Apple ID is enough; iOS then asks for a fresh build every 7 days.
# Your cards stay on the phone when you run it again.
#
#   deploy/install.sh                 the connected iPhone, your own signing team
#   deploy/install.sh <device-id>     when several are connected (list them: xcrun devicectl list devices)
#
# YOD_TEAM        signing team, found by itself if there is only one
# YOD_BUNDLE_ID   must be unique in the world; the default belongs to the author's own phone
# YOD_COLLECTION  a folder with collection.anki2 and collection.media to bring along, for example
#                 "$HOME/Library/Application Support/Anki2/User 1". Used only while Yod has no cards.
set -e
cd "${0:A:h}/../app"
export PATH="/opt/homebrew/bin:$PATH"
id=${YOD_BUNDLE_ID:-io.github.aziznizomofficial.yod}
work=$(mktemp -d); trap 'rm -rf $work' EXIT
phone() { xcrun devicectl device "$@" --device $device }

team=${YOD_TEAM:-$(security find-certificate -a -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | head -1)}
[[ -n $team ]] || { echo "No signing certificate here. Open Xcode › Settings › Accounts and sign in with your Apple ID."; exit 1 }

xcrun devicectl list devices --json-output $work/devices.json >/dev/null
device=${1:-$(python3 - $work/devices.json <<'P'
import json, sys
found = [d for d in json.load(open(sys.argv[1]))["result"]["devices"]
         if d["hardwareProperties"].get("platform") == "iOS" and d["connectionProperties"].get("tunnelState") != "unavailable"]
print(found[0]["hardwareProperties"]["udid"] if found else "")
P
)}
[[ -n $device ]] || { echo "No iPhone found. Connect it, unlock it, and tap Trust."; exit 1 }

# 1. Build
[[ -d Packages/YodCore/YodEngine.xcframework ]] || ../tools/build-engine.sh ios
command -v xcodegen >/dev/null && xcodegen generate --quiet
out=${TMPDIR:-/tmp}/yod-build
echo "Building with team $team. This takes a few minutes…"
xcodebuild -project Yod.xcodeproj -scheme Yod -configuration Release -destination "id=$device" -derivedDataPath $out \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration -skipPackagePluginValidation \
  DEVELOPMENT_TEAM=$team YOD_BUNDLE_ID=$id -quiet build

# 2. Install
until phone install app $out/Build/Products/Release-iphoneos/Yod.app >$work/install.log 2>&1; do
  grep -qi "maximum number" $work/install.log || { cat $work/install.log; exit 1 }
  phone info apps --json-output $work/apps.json >/dev/null
  apps=(${(f)"$(python3 -c 'import json, sys; print("\n".join(a["bundleIdentifier"] for a in json.load(open(sys.argv[1]))["result"]["apps"]))' $work/apps.json)"})
  echo "\nWith a free Apple ID an iPhone holds three apps of your own, and it is full:"
  for n in {1..$#apps}; do echo "  $n  $apps[$n]"; done
  read "n?Remove which one, with all its data? Its number, or Return to stop: "
  [[ $n == <-> ]] && (( n > 0 && n <= $#apps )) || { echo "Nothing was removed, and Yod is not installed."; exit 1 }
  phone uninstall app $apps[$n] >/dev/null
done
echo "Yod is on the iPhone."

# 3. Start it, and bring the cards along
start() {
  for try in {1..40}; do
    phone process launch --terminate-existing $id >$work/start.log 2>&1 && return
    [[ $try == 1 ]] && echo "Unlock the iPhone. If Yod does not open, allow it in Settings › General › VPN & Device Management."
    sleep 3
  done
  tail -3 $work/start.log; exit 1
}
start
if [[ -f $YOD_COLLECTION/collection.anki2 ]]; then
  echo "Copying your cards…"
  mkdir $work/cards
  # SQLite makes one complete file, also from a collection that Anki has open right now.
  sqlite3 "$YOD_COLLECTION/collection.anki2" ".backup '$work/cards/collection.anki2'"
  for item in collection.media collection.media.db2; do
    [[ -e $YOD_COLLECTION/$item ]] && cp -Rc "$YOD_COLLECTION/$item" $work/cards/
  done
  phone copy to --domain-type appDataContainer --domain-identifier $id --source $work/cards --destination Documents/Transfer >/dev/null
  sleep 6 # the app takes only files that have stopped changing
  start
fi
echo "Done."
