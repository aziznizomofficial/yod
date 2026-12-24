#!/bin/zsh
# Walk through the app in the Simulator like a person would, and keep a picture of every step.
#   tools/walk.sh                           every walk
#   tools/walk.sh testStudying testDark     only these
# DEVICE  the simulator (default: iPhone 17 Pro Max)
# PARTS   how many simulators share the work (default: 1)
# OUT     where the pictures go (default: a new folder in build)
# LOOK    light or dark (default: light)
# TEXT    the text size chosen in iOS, such as extra-large or accessibility-large (default: large, which is Apple's own)
# RETRY   when set, a walk that failed gets a second try, and the summary names it (for machines that are too busy now and then)
root=${0:A:h:h}/build
cd "${0:A:h:h}/app"
export PATH="/opt/homebrew/bin:$PATH"
model=${DEVICE:-iPhone 17 Pro Max}
derived=${DERIVED:-$root/derived}
out=${OUT:-$root/walk-$(date +%m%d-%H%M%S)}
walks=(${@:-$(grep -o 'func test[A-Za-z]*' YodUITests/YodUITests.swift | cut -c6-)})
mkdir -p $out/log

xcodegen generate --quiet || exit 1
xcodebuild build-for-testing -project Yod.xcodeproj -scheme Yod -destination "generic/platform=iOS Simulator" -derivedDataPath $derived \
  ARCHS=arm64 > $out/log/build.log 2>&1 || { grep -E "error:" $out/log/build.log | sort -u; exit 1 }
plan=$(ls -t $derived/Build/Products/*.xctestrun | head -1)

device() { # the simulator for part $1, made when it is not there yet
  local name=$model found
  (( $1 > 1 )) && name="$model $1"
  found=($(xcrun simctl list --json | python3 -c '
import json, sys
data, model, name = json.load(sys.stdin), *sys.argv[1:]
runtimes = [r["identifier"] for r in data["runtimes"] if r["isAvailable"] and "iOS-26" in r["identifier"]]
runtime = max(runtimes, key=lambda i: [int(n) for n in i.split("iOS-")[1].split("-")])
print(next((d["udid"] for d in data["devices"].get(runtime, []) if d["name"] == name), "none"), runtime,
      next(t["identifier"] for t in data["devicetypes"] if t["name"] == model))' "$model" "$name"))
  if [[ $found[1] == none ]]; then xcrun simctl create "$name" $found[3] $found[2]; else echo $found[1]; fi
}

again=()
[[ -n $RETRY ]] && again=(-retry-tests-on-failure -test-iterations 2)

walk() { # part, simulator, walks
  local part=$1 id=$2; shift 2
  xcrun simctl boot $id 2>/dev/null
  xcrun simctl bootstatus $id >/dev/null
  # The same clock and a full battery in every picture.
  xcrun simctl ui $id appearance ${LOOK:-light}
  xcrun simctl ui $id content_size ${TEXT:-large}
  xcrun simctl status_bar $id override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
  xcodebuild test-without-building -xctestrun $plan -destination "id=$id" -resultBundlePath $out/log/part-$part.xcresult $again \
    -only-testing:YodUITests/YodUITests/${^@} > $out/log/part-$part.log 2>&1
}

parts=${PARTS:-1}
(( parts > $#walks )) && parts=$#walks
jobs=()
for part in {1..$parts}; do
  mine=()
  for n in {1..$#walks}; do (( n % parts == part % parts )) && mine+=($walks[$n]); done
  walk $part $(device $part) $mine & jobs+=($!)
done
code=0
for job in $jobs; do wait $job || code=1; done

for part in {1..$parts}; do
  grep -E "error:|Test Case .*(passed|failed|skipped)" $out/log/part-$part.log | sed 's/^.*YodUITests\.swift/YodUITests.swift/' | sort -u
  xcrun xcresulttool export attachments --path $out/log/part-$part.xcresult --output-path $out/log/part-$part >/dev/null
  python3 - $out/log/part-$part $out <<'P'
import json, pathlib, re, shutil, sys
source, target = map(pathlib.Path, sys.argv[1:])
for test in json.load(open(source / "manifest.json")):
    walk = re.sub(r"^.*/|\(\)$", "", test["testIdentifier"])
    for item in test["attachments"]:
        name = re.sub(r"_\d+_[0-9A-F-]{36}", "", item["suggestedHumanReadableName"])
        if re.fullmatch(r"[\w -]+\.(png|txt)", name):
            shutil.copy(source / item["exportedFileName"], target / f"{walk}-{name}")
P
done
[[ -n $RETRY ]] && grep -hoE "test[A-Za-z]+\]' (passed|failed)" $out/log/part-*.log | sort -u | cut -d"]" -f1 | uniq -d | sed 's/$/ needed a second try/'
echo "Pictures: $out"
exit $code
