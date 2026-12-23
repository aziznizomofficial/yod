#!/bin/zsh
# Walk through the app in the Simulator like a person would, and keep a picture of every step in build/screens.
#   tools/screens.sh                           every walk
#   tools/screens.sh testStudying testDark     only these
# DEVICE picks the simulator (default: iPhone 17 Pro Max).
set -e
cd "${0:A:h}/../app"
export PATH="/opt/homebrew/bin:$PATH"
root=${0:A:h}/../build
name=${DEVICE:-iPhone 17 Pro Max}
result=$root/screens-${1:-all}.xcresult
mkdir -p $root/screens && rm -rf $result

device=$(xcrun simctl list devices available --json | python3 -c '
import json, sys
found = [(runtime, d["udid"]) for runtime, devices in json.load(sys.stdin)["devices"].items() if "iOS-26" in runtime for d in devices if d["name"] == sys.argv[1]]
print(max(found)[1] if found else "")' "$name")
[[ -n $device ]] || { echo "No simulator called $name with iOS 26. See: xcrun simctl list devices available"; exit 1 }
xcrun simctl boot $device 2>/dev/null || true
xcrun simctl bootstatus $device >/dev/null
# The same clock and full battery in every picture.
xcrun simctl status_bar $device override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3

[[ -d Yod.xcodeproj ]] || xcodegen generate --quiet
only=(); for walk in $@; do only+=(-only-testing:YodUITests/YodUITests/$walk); done
code=0
xcodebuild test -project Yod.xcodeproj -scheme Yod -destination "id=$device" -derivedDataPath ${DERIVED:-$root/derived} \
  -resultBundlePath $result -parallel-testing-enabled NO ARCHS=arm64 $only > $root/screens-${1:-all}.log 2>&1 || code=$?
grep -E "error:|Test Case .*(passed|failed)|\*\* TEST" $root/screens-${1:-all}.log | sort -u | tail -60

pictures=$(mktemp -d)
xcrun xcresulttool export attachments --path $result --output-path $pictures >/dev/null
python3 - $pictures $root/screens <<'P'
import json, pathlib, re, shutil, sys
source, target = map(pathlib.Path, sys.argv[1:])
for test in json.load(open(source / "manifest.json")):
    walk = re.sub(r"^.*/|\(\)$", "", test["testIdentifier"])
    for item in test["attachments"]:
        name = re.sub(r"_\d+_[0-9A-F-]{36}", "", item["suggestedHumanReadableName"])
        if name.endswith(".png"): shutil.copy(source / item["exportedFileName"], target / f"{walk}-{name}")
P
rm -rf $pictures
ls $root/screens | wc -l | xargs echo "Pictures in build/screens:"
exit $code
