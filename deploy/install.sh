#!/bin/zsh
# Build Yod and put it on a connected iPhone. A free Apple ID is enough; iOS then asks for a fresh build every 7 days.
# Your cards stay on the phone when you run it again.
#
#   deploy/install.sh                 the connected iPhone, your own signing team
#   deploy/install.sh <device-id>     when several are connected (list them: xcrun devicectl list devices)
#   deploy/install.sh --renew <id>    the same build again, once the copy on the iPhone has less than three days left. It asks
#                                     nothing and does not open the app. The startup item offered at the end runs this.
#
# YOD_TEAM        signing team, found by itself if there is only one
# YOD_BUNDLE_ID   must be unique in the world; the default belongs to the author's own phone
# YOD_COLLECTION  a folder with collection.anki2 and collection.media to bring along, for example
#                 "$HOME/Library/Application Support/Anki2/User 1". Used only while Yod has no cards.
set -e
script=${0:A}
sources=${script:h:h}
[[ $1 == --renew ]] && { renews=yes; shift }
export PATH="/opt/homebrew/bin:$PATH"
id=${YOD_BUNDLE_ID:-io.github.aziznizomofficial.yod}
label=$id.renew
agent="$HOME/Library/LaunchAgents/$label.plist"
keep="$HOME/Library/Application Support/$label" # the startup item's own sources, and the day the copy on the iPhone ends
work=$(mktemp -d)
put_back() { for old in $work/old/*.mobileprovision(N); do mv $old "$(<$old.from)/"; done }
trap 'put_back; rm -rf "${work:?}"' EXIT # also after Ctrl-C
trap 'exit 130' INT TERM
phone() { xcrun devicectl device "$@" --device $device }
stop() { echo "\n$1"; exit 1 }

if [[ -n $renews ]]; then
  left=$(( $(<"$keep/until") - $(date +%s) ))
  (( left < 3 * 86400 )) || exit 0
fi
zmodload zsh/system
: >> ${TMPDIR:-/tmp}/yod.lock
zsystem flock -t 0 ${TMPDIR:-/tmp}/yod.lock 2>/dev/null || stop "Yod is being built or renewed on this Mac right now. Let that finish first."

xcodebuild -version >/dev/null 2>&1 || stop "Xcode is missing, or was never opened in this login. Open it once and let it finish."
free=$(df -m ${TMPDIR:-/tmp} | awk 'NR == 2 { print $4 }')
(( free > 1500 )) || stop "This Mac has only $free MB of free space. The build needs about 1 GB."
team=${YOD_TEAM:-$(security find-certificate -a -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | head -1)}
[[ -n $team ]] || stop "No signing certificate here. Sign in with your Apple ID in Xcode › Settings › Accounts, then choose Manage Certificates › + › Apple Development."

xcrun devicectl list devices --json-output $work/devices.json >/dev/null
near=($(python3 - $work/devices.json <<'P' # id, version of iOS, Developer Mode
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hardware, about = d["hardwareProperties"], d.get("deviceProperties", {})
    if hardware.get("platform") in ("iOS", "iPadOS") and d["connectionProperties"].get("tunnelState") != "unavailable":
        print(hardware["udid"], about.get("osVersionNumber") or 26, about.get("developerModeStatus") or "unknown")
P
))
device=${1:-$near[1]}
at=$near[(Ie)$device]

list_apps() { # into $own: the apps on the iPhone that do not come from the App Store
  phone info apps --json-output $work/apps.json >/dev/null
  own=($(python3 -c 'import json, sys; print(*[a["bundleIdentifier"] for a in json.load(open(sys.argv[1]))["result"]["apps"]])' $work/apps.json))
}
if [[ -n $renews ]]; then
  (( at )) || exit 0 # not here now, the next try is in an hour
  list_apps
  if (( ! $own[(Ie)$id] )); then
    echo "$(date)\nYod is no longer on the iPhone, so there is nothing left to renew."
    rm -rf "${agent:?}" "${keep:?}"
    launchctl bootout gui/$UID/$label
    exit 0
  fi
  # Installing closes Yod. As long as there is time, that waits for a moment when the iPhone is locked.
  phone info lockState --json-output $work/lock.json >/dev/null
  (( left > 86400 )) && [[ $(plutil -extract result.passcodeRequired raw $work/lock.json) == false ]] && exit 0
  tried=("$keep"/tried(Nmh-5)) # something stopped it a while ago, and will probably do so again
  (( ! $#tried )) || exit 0
  touch "$keep/tried"
  date
else
  (( at )) || stop "No iPhone found. Connect it, unlock it, and tap Trust."
  (( ${near[at+1]%%.*} >= 26 )) || stop "Yod needs iOS 26, and this iPhone has $near[at+1]. Update it in Settings › General › Software Update."
  [[ $near[at+2] != disabled ]] || stop "Turn on Developer Mode on the iPhone: Settings › Privacy & Security › Developer Mode. It restarts once."
fi

# 1. Build, from a copy in which the team and the name of the App Group are written out. With a placeholder for the group Xcode
#    does not ask Apple for it, gets a signature without it, and stops.
build_in=${TMPDIR:-/tmp}/yod-build
if [[ -z $renews ]]; then
  cd $sources
  [[ -d app/Packages/YodCore/YodEngine.xcframework ]] || tools/build-engine.sh ios
  command -v xcodegen >/dev/null || stop "XcodeGen is missing: brew install xcodegen"
  copy=$build_in/source
  rm -rf "${copy:?}"
  mkdir -p $copy/{deploy,catalog,app/Packages/YodCore}
  cp $script $copy/deploy/
  cp catalog/decks.json $copy/catalog/
  cp -Rc app/{project.yml,Resources,Shared,Yod,YodShare,YodWidgets,YodUITests} $copy/app/
  cp -Rc app/Packages/YodCore/{Package.swift,Sources,Tests,YodEngine.xcframework} $copy/app/Packages/YodCore/
  sources=$copy
  cd $sources/app
  sed -i '' -e "s/\\[group\\.\$(YOD_BUNDLE_ID)\\]/[group.$id]/" -e "s/^    YOD_BUNDLE_ID: .*/    YOD_BUNDLE_ID: $id\\
    DEVELOPMENT_TEAM: $team/" project.yml
  xcodegen generate --quiet
fi
cd $sources/app
app=$build_in/Build/Products/Release-iphoneos/Yod.app
build() { # Xcode may refuse to build for an iPhone that is locked. Once Apple knows it, any iPhone will do.
  for place in "id=$device" ${renews:+generic/platform=iOS}; do
    xcodebuild -project Yod.xcodeproj -scheme Yod -configuration Release -destination $place -derivedDataPath $build_in \
      -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet build > $work/build.log 2>&1 && return
  done
  return 1
}
why() { # it stopped, and what to do about that
  says() { grep -qiE $1 $work/build.log }
  if says "No Accounts"; then echo "\nXcode does not know your Apple ID here. Sign in at Xcode › Settings › Accounts, then run this again."
  elif says "session has expired|unable to log in|log in to your account"; then echo "\nApple wants your password again. Sign in at Xcode › Settings › Accounts, then run this again."
  elif says "maximum App ID"; then echo "\nA free Apple ID gets ten new app names in seven days, and yours are used up. Run this again in a few days."
  elif says "cannot be registered|Application Group with Identifier"; then echo "\nThe name $id is taken. Choose your own: YOD_BUNDLE_ID=your.name.yod deploy/install.sh"
  elif says "appears to be offline|network connection was lost"; then echo "\nThis Mac did not reach Apple. Is it online?"
  elif says "is locked|is not connected|to be unlocked"; then echo "\nThe iPhone was locked or lost its connection. Unlock it, then run this again."
  elif says "error:"; then grep "error:" $work/build.log | sort -u | head -8
  else tail -20 $work/build.log; fi
  cp $work/build.log $build_in/build.log
  echo "The whole log: $build_in/build.log"
  exit 1
}
# One value from the signing profile inside a built app or extension.
profile() { security cms -D -i "$1/embedded.mobileprovision" 2>/dev/null | plutil -extract $2 raw - }
seconds() { date -juf %Y-%m-%dT%H:%M:%SZ "$1" +%s }
hours_left() { echo $(( ($(seconds "$(profile $app ExpirationDate)") - $(date +%s)) / 3600 )) }

echo "Building with team $team. This takes a few minutes, and nothing moves here in the meantime."
[[ -n $renews ]] || echo "If macOS asks for your password, so that codesign may use your key, enter it and choose Always Allow."
build || why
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
  if build; then rm -r "${work:?}/old"; else
    app=$work/first/Yod.app
    [[ -z $renews ]] && (( $(hours_left) > 0 )) || why
    echo "Apple gave no new signature, so this copy ends with the old one."
  fi
fi
ends=$(seconds "$(profile $app ExpirationDate)")
last=$(date -r $ends "+%A %-d %B, %H:%M")

# 2. Install
until phone install app $app >$work/install.log 2>&1; do
  [[ -z $renews ]] && grep -qi "maximum number" $work/install.log || {
    cat $work/install.log
    stop "The iPhone did not take Yod. Unlock it, then run this again. Nothing is lost."
  }
  list_apps
  echo "\nWith a free Apple ID an iPhone holds three apps of your own, and it is full:"
  for n in {1..$#own}; do echo "  $n  $own[$n]"; done
  read "n?Remove which one, with all its data? Its number, or Return to stop: "
  [[ $n == <-> ]] && (( n > 0 && n <= $#own )) || stop "Nothing was removed, and Yod is not installed."
  phone uninstall app $own[$n] >/dev/null
done
echo "Yod is on the iPhone. This copy opens until $last."
if [[ -n $renews ]]; then
  echo $ends > "$keep/until"
  rm -rf "${build_in:?}"
  exit 0
fi

# 3. Start it, and bring the cards along
start() { # the iPhone has probably locked itself while the Mac was building
  for try in {1..300}; do
    phone process launch --terminate-existing $id >$work/start.log 2>&1 && return
    [[ $try == 1 ]] && echo "Unlock the iPhone. If Yod then says it is not trusted, allow it in Settings › General › VPN & Device Management."
    sleep 3
  done
  tail -3 $work/start.log
  stop "Yod did not open. Open it on the iPhone yourself, then run this again to go on."
}
place=(--domain-type appDataContainer --domain-identifier $id)
has() { phone info files $place --subdirectory $1 >/dev/null 2>&1 }
send() {
  phone copy to $place --source $1 --destination $2 >/dev/null ||
    stop "Copying stopped half-way. Keep the iPhone unlocked and near this Mac, and run this again. Until then Yod waits for the rest."
}
start
if [[ -f $YOD_COLLECTION/collection.anki2 ]]; then
  for try in {1..10}; do has Documents/Transfer && break; sleep 1; done # Yod keeps this folder ready until it has cards
  if has Documents/Transfer; then
    echo "Copying your cards…"
    sqlite3 "$YOD_COLLECTION/collection.anki2" ".backup '$work/collection.anki2'" || # one complete file, whatever is still in its journal
      stop "The cards on this Mac could not be read. If Anki is open, quit it and run this again."
    if [[ -d $YOD_COLLECTION/collection.media ]]; then
      mkdir $work/cards # around the media: a new folder on the iPhone does not belong to Yod, only what is in it does
      cp -Rc "$YOD_COLLECTION/collection.media" $work/cards/
      send $work/cards Documents/Transfer
    fi
    send $work/collection.anki2 Documents/Transfer/collection.anki2 # last, because Yod waits for it
    sleep 6 # Yod takes only files that have stopped changing
    start
    for try in {1..15}; do has Documents/Transfer || break; sleep 2; done
    if has Documents && ! has Documents/Transfer; then echo "Your cards are in Yod."
    else echo "Yod has not taken the cards yet. Open it: it says why. They are still on this Mac as well."; fi
  else
    echo "No cards were copied. That is right if Yod has some already. If it is empty, run this again."
  fi
fi

# 4. Seven days are short
if [[ -t 0 && ! -f $agent ]] && (( ends - $(date +%s) < 9 * 86400 )); then
  echo "\nThis Mac can renew that copy by itself every few days, whenever it is on and the iPhone is near."
  read "answer?Add a startup item for it? [y/N] "
  if [[ $answer == [yY]* ]]; then
    mkdir -p ${agent:h}
    python3 - $agent $label "$keep" $device $team $id <<'P'
import plistlib, sys
path, label, keep, device, team, app = sys.argv[1:]
plistlib.dump({"Label": label, "ProgramArguments": ["/bin/zsh", keep + "/deploy/install.sh", "--renew", device], "StartInterval": 3600, "RunAtLoad": True,
               "EnvironmentVariables": {"YOD_TEAM": team, "YOD_BUNDLE_ID": app}, "ProcessType": "Background",
               "StandardOutPath": keep + "/renew.log", "StandardErrorPath": keep + "/renew.log"}, open(path, "wb"))
P
    echo "To stop it later: launchctl bootout gui/$UID/$label; rm '$agent'"
  fi
fi
if [[ -f $agent ]]; then # it builds this version again, until this script is run the next time
  rm -rf "${keep:?}"/{app,catalog,deploy}
  mkdir -p $keep
  mv $sources/* $keep/
  echo $ends > "$keep/until"
  launchctl print gui/$UID/$label >/dev/null 2>&1 || launchctl bootstrap gui/$UID $agent 2>/dev/null || echo "It starts at your next login."
fi
cd /
rm -rf "${build_in:?}"
echo "Done."
