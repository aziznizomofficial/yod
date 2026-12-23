#!/bin/zsh
# Build Yod and put it on a connected iPhone. A free Apple ID is enough; iOS then asks for a fresh build every 7 days.
# Your cards stay on the phone when you run it again.
#
#   deploy/install.sh                 the connected iPhone, your own signing team
#   deploy/install.sh <device-id>     when several are connected (list them: xcrun devicectl list devices)
#   deploy/install.sh --renew <id>    a fresh build once the one on the iPhone has less than three days left. It asks nothing
#                                     and does not open the app. The startup item offered at the end runs this.
#
# YOD_TEAM        signing team, found by itself if there is only one
# YOD_BUNDLE_ID   must be unique in the world; the default belongs to the author's own phone
# YOD_COLLECTION  a folder with collection.anki2 and collection.media to bring along, for example
#                 "$HOME/Library/Application Support/Anki2/User 1". Used only while Yod has no cards.
set -e
script=${0:A}
cd "${script:h}/../app"
[[ $1 == --renew ]] && { renews=yes; shift }
export PATH="/opt/homebrew/bin:$PATH"
id=${YOD_BUNDLE_ID:-io.github.aziznizomofficial.yod}
work=$(mktemp -d)
put_back() { for old in $work/old/*.mobileprovision(N); do mv $old "$(<$old.from)/"; done }
trap 'put_back; rm -rf $work' EXIT # also after Ctrl-C
trap 'exit 130' INT TERM
phone() { xcrun devicectl device "$@" --device $device }
ends=../build/installed-until # when the copy on the iPhone stops opening
label=$id.renew
agent="$HOME/Library/LaunchAgents/$label.plist"

[[ -n $renews && -f $ends ]] && (( $(<$ends) > $(date +%s) + 3 * 86400 )) && exit 0

team=${YOD_TEAM:-$(security find-certificate -a -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | head -1)}
[[ -n $team ]] || { echo "No signing certificate here. Sign in with your Apple ID in Xcode › Settings › Accounts, then choose Manage Certificates › + › Apple Development."; exit 1 }

xcrun devicectl list devices --json-output $work/devices.json >/dev/null
near=($(python3 - $work/devices.json <<'P'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    if d["hardwareProperties"].get("platform") in ("iOS", "iPadOS") and d["connectionProperties"].get("tunnelState") != "unavailable":
        print(d["hardwareProperties"]["udid"])
P
))
device=${1:-$near[1]}
[[ -n $device ]] || { echo "No iPhone found. Connect it, unlock it, and tap Trust."; exit 1 }

list_apps() { # into $own: the apps on the iPhone that do not come from the App Store
  phone info apps --json-output $work/apps.json >/dev/null
  own=($(python3 -c 'import json, sys; print(*[a["bundleIdentifier"] for a in json.load(open(sys.argv[1]))["result"]["apps"]])' $work/apps.json))
}
if [[ -n $renews ]]; then
  (( $near[(Ie)$device] )) || exit 0 # not here now, the next try is in four hours
  date
  list_apps
  if (( ! $own[(Ie)$id] )); then
    echo "Yod is no longer on the iPhone, so there is nothing left to renew."
    rm -f $agent $ends
    launchctl bootout gui/$UID/$label
    exit 0
  fi
fi

# 1. Build
[[ -d Packages/YodCore/YodEngine.xcframework ]] || ../tools/build-engine.sh ios
command -v xcodegen >/dev/null && xcodegen generate --quiet
out=${TMPDIR:-/tmp}/yod-build
app=$out/Build/Products/Release-iphoneos/Yod.app
build() {
  xcodebuild -project Yod.xcodeproj -scheme Yod -configuration Release -destination "id=$device" -derivedDataPath $out \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration -skipPackagePluginValidation \
    DEVELOPMENT_TEAM=$team YOD_BUNDLE_ID=$id -quiet build 2>&1 | tee $work/build.log
  (( $pipestatus[1] == 0 ))
}
# One value from the signing profile inside a built app or extension.
profile() { security cms -D -i "$1/embedded.mobileprovision" 2>/dev/null | plutil -extract $2 raw - }
seconds() { date -juf %Y-%m-%dT%H:%M:%SZ "$1" +%s }
hours_left() { echo $(( ($(seconds "$(profile $app ExpirationDate)") - $(date +%s)) / 3600 )) }

echo "Building with team $team. This takes a few minutes…"
build || {
  grep -q "No Accounts" $work/build.log && echo "\nXcode does not know your Apple ID here. Sign in at Xcode › Settings › Accounts, then run this again."
  exit 1
}
if (( $(hours_left) < 144 )); then
  # Xcode keeps using a profile until its last day. Without the old ones it asks Apple for new ones, good for seven days.
  mkdir $work/{old,first}
  cp -Rc $app $work/first/
  for part in $app $app/PlugIns/*.appex; do
    for folder in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
      old="$folder/$(profile $part UUID).mobileprovision"
      [[ -f $old ]] && mv "$old" $work/old/ && echo "$folder" > "$work/old/${old:t}.from"
    done
  done
  if build; then rm -r $work/old; else
    app=$work/first/Yod.app
    echo "Apple gave no new signature. Is this Mac online?"
    [[ -z $renews ]] && (( $(hours_left) > 0 )) || exit 1
  fi
fi
last=$(date -r $(seconds "$(profile $app ExpirationDate)") "+%A %-d %B, %H:%M")

# 2. Install
until phone install app $app >$work/install.log 2>&1; do
  [[ -z $renews ]] && grep -qi "maximum number" $work/install.log || { cat $work/install.log; exit 1 }
  list_apps
  echo "\nWith a free Apple ID an iPhone holds three apps of your own, and it is full:"
  for n in {1..$#own}; do echo "  $n  $own[$n]"; done
  read "n?Remove which one, with all its data? Its number, or Return to stop: "
  [[ $n == <-> ]] && (( n > 0 && n <= $#own )) || { echo "Nothing was removed, and Yod is not installed."; exit 1 }
  phone uninstall app $own[$n] >/dev/null
done
mkdir -p ${ends:h}
seconds "$(profile $app ExpirationDate)" > $ends
echo "Yod is on the iPhone. This copy opens until $last."
[[ -n $renews ]] && exit 0

# 3. Start it, and bring the cards along
start() {
  for try in {1..40}; do
    phone process launch --terminate-existing $id >$work/start.log 2>&1 && return
    [[ $try == 1 ]] && echo "Unlock the iPhone. If Yod does not open, allow it in Settings › General › VPN & Device Management."
    sleep 3
  done
  tail -3 $work/start.log; exit 1
}
has_no_cards() { # Yod keeps this folder ready for them until it has some
  for try in {1..10}; do
    phone info files --domain-type appDataContainer --domain-identifier $id --subdirectory Documents/Transfer >/dev/null 2>&1 && return
    sleep 1
  done
  return 1
}
start
if [[ -f $YOD_COLLECTION/collection.anki2 ]] && has_no_cards; then
  echo "Copying your cards…"
  mkdir $work/cards
  # SQLite makes one complete file, also from a collection that Anki has open right now.
  sqlite3 "$YOD_COLLECTION/collection.anki2" ".backup '$work/cards/collection.anki2'"
  [[ -d $YOD_COLLECTION/collection.media ]] && cp -Rc "$YOD_COLLECTION/collection.media" $work/cards/
  phone copy to --domain-type appDataContainer --domain-identifier $id --source $work/cards --destination Documents/Transfer >/dev/null
  sleep 6 # the app takes only files that have stopped changing
  start
fi

# 4. Seven days are short
if [[ -t 0 && ! -f $agent ]] && (( $(hours_left) < 200 )); then
  echo "\nThis Mac can renew that copy by itself every few days, whenever it is on and the iPhone is near."
  read "answer?Add a startup item for it? [y/N] "
  if [[ $answer == [yY]* ]]; then
    mkdir -p ${agent:h}
    python3 - $agent $label $script $device $team $id ${ends:A:h}/renew.log <<'P'
import plistlib, sys
path, label, script, device, team, app, log = sys.argv[1:]
plistlib.dump({"Label": label, "ProgramArguments": ["/bin/zsh", script, "--renew", device], "StartInterval": 4 * 3600,
               "EnvironmentVariables": {"YOD_TEAM": team, "YOD_BUNDLE_ID": app}, "ProcessType": "Background",
               "StandardOutPath": log, "StandardErrorPath": log}, open(path, "wb"))
P
    launchctl bootstrap gui/$UID $agent 2>/dev/null || echo "It starts at your next login."
    echo "To stop it later: launchctl bootout gui/$UID/$label; rm '$agent'"
  fi
fi
echo "Done."
