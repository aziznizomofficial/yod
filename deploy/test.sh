#!/bin/zsh
# Tries deploy/install.sh without Apple and without an iPhone. Small stand-ins play the tools it calls, the home folder is a
# temporary one, and a played keyboard answers its questions.
here=${0:A:h}
W=$(mktemp -d)
trap 'rm -rf "${W:?}"' EXIT
export HOME=$W/home TMPDIR=$W/tmp STAGE=$W YOD_COLLECTION= YOD_TEAM= YOD_BUNDLE_ID=
mkdir -p $W/{bin,home,phone,tmp,source/app/Packages/YodCore/{Sources,Tests,YodEngine.xcframework},source/catalog,source/deploy}
sed 's|^export PATH=.*|export PATH="$STAGE/bin:/opt/homebrew/bin:$PATH"|' $here/install.sh > $W/source/deploy/install.sh
cp -R $here/../app/{project.yml,Resources,Shared,Yod,YodShare,YodWidgets,YodUITests} $W/source/app/
cp $here/../app/Packages/YodCore/Package.swift $W/source/app/Packages/YodCore/
cp $here/../catalog/decks.json $W/source/catalog/

play() { cat > $W/bin/$1; chmod +x $W/bin/$1 }
play security <<'X'
#!/bin/zsh
case $1 in cms) cat ${@[-1]};; find-certificate) [[ -f $STAGE/no-key ]] || cat $STAGE/key.pem;; esac
X
play launchctl <<'X'
#!/bin/zsh
echo "launchctl $1" >> $STAGE/calls
[[ $1 != print ]]
X
play df <<'X'
#!/bin/zsh
echo "Filesystem 1M-blocks Used Available\n/dev/disk1 100 1 $(cat $STAGE/free 2>/dev/null || echo 9000)"
X
# Signs with the profiles in their folder. When there is none, Apple gives a new one, good for seven days.
play xcodebuild <<'X'
#!/bin/zsh
[[ $1 == -version ]] && exit
echo build >> $STAGE/calls
[[ -f $STAGE/refusal ]] && { cat $STAGE/refusal; exit 65 }
[[ -f $STAGE/locked && "$*" == *"id=PHONE-1"* ]] && { echo "error: Unlock the iPhone to continue"; exit 70 }
for part in Yod YodWidgets YodShare; do
  group=$(plutil -extract com\\.apple\\.security\\.application-groups.0 raw $part/$part.entitlements)
  [[ $group == group.*yod ]] || { echo "error: the group is $group"; exit 65 }
done
grep -q "DEVELOPMENT_TEAM = TEAM123456" Yod.xcodeproj/project.pbxproj || { echo "error: no team"; exit 65 }
folder="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; mkdir -p $folder
app=${@[$@[(i)-derivedDataPath] + 1]}/Build/Products/Release-iphoneos/Yod.app
for part in $app $app/PlugIns/YodWidgets.appex $app/PlugIns/YodShare.appex; do
  mkdir -p $part
  mine=($folder/${part:t:r}-*(N))
  if (( ! $#mine )); then
    [[ -f $STAGE/offline ]] && { echo "error: The Internet connection appears to be offline."; exit 65 }
    mine=($folder/${part:t:r}-$RANDOM.mobileprovision)
    ends=$(date -ujf %s $(( $(date +%s) + 7 * 86400 )) +%Y-%m-%dT%H:%M:%SZ)
    echo "<plist version=\"1.0\"><dict><key>UUID</key><string>${mine[1]:t:r}</string><key>ExpirationDate</key><date>$ends</date></dict></plist>" > $mine[1]
    echo "new profile" >> $STAGE/calls
  fi
  cp $mine[1] $part/embedded.mobileprovision
done
X
play xcrun <<'X'
#!/bin/zsh
json=${@[$@[(i)--json-output] + 1]:-/dev/null}
case "$*" in
  *"list devices"*) [[ -f $STAGE/away ]] && state=unavailable || state=connected
    echo '{"result":{"devices":[{"hardwareProperties":{"platform":"iOS","udid":"PHONE-1"},"connectionProperties":{"tunnelState":"'$state'"},"deviceProperties":{"osVersionNumber":"'$(cat $STAGE/ios 2>/dev/null || echo 26.6)'","developerModeStatus":"enabled"}}]}}' > $json;;
  *"info apps"*) apps=(); for app in $STAGE/phone/*(N:t); do apps+="{\"bundleIdentifier\":\"$app\"}"; done; echo "{\"result\":{\"apps\":[${(j:,:)apps}]}}" > $json;;
  *"info lockState"*) [[ -f $STAGE/in-use ]] && locked=false || locked=true; echo "{\"result\":{\"passcodeRequired\":$locked}}" > $json;;
  *"info files"*) [[ $* != */Transfer* || ! -f $STAGE/has-cards ]];;
  *"uninstall app"*) echo "uninstall $5" >> $STAGE/calls; rm $STAGE/phone/$5;;
  *"install app"*) echo install >> $STAGE/calls; phone=($STAGE/phone/*(N:t))
    [[ -f $STAGE/fell-asleep ]] && { echo "ERROR: The device is locked."; exit 1 }
    (( $#phone >= 3 && ! $phone[(Ie)your.name.yod] )) && { echo "This device has reached the maximum number of installed apps using a free developer profile"; exit 1 }
    cp $5/embedded.mobileprovision $STAGE/phone/your.name.yod;;
  *"copy to"*) source=${@[$@[(i)--source] + 1]}; echo "copy $(ls -d $source/*(N) $source(.N) | xargs -n 1 basename | tr '\n' ' ')to ${@[$@[(i)--destination] + 1]}" >> $STAGE/calls
    [[ -f $STAGE/unplugged && $source == *.anki2 ]] && exit 1
    [[ $source == *.anki2 ]] && touch $STAGE/arrived || true;;
  *"process launch"*) echo launch >> $STAGE/calls
    [[ -f $STAGE/arrived && ! -f $STAGE/damaged ]] && { rm $STAGE/arrived; touch $STAGE/has-cards }
    [[ ! -f $STAGE/asleep ]] || (( $(grep -c launch $STAGE/calls) > 40 ));;
esac
X
play sleep <<'X'
#!/bin/zsh
X
openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -out $W/key.pem -days 2 -subj "/CN=Apple Development: somebody/OU=TEAM123456/O=somebody" 2>/dev/null
cat > $W/keys.py <<'P'
import os, pty, sys
answers = sys.argv[1].split("|")
pid, screen = pty.fork()
if pid == 0: os.execvp(sys.argv[2], sys.argv[2:])
line = b""
while True:
    try: new = os.read(screen, 4096)
    except OSError: break
    if not new: break
    sys.stdout.buffer.write(new)
    line += new
    if line.rstrip().endswith((b"to stop:", b"N]")): os.write(screen, ((answers.pop(0) if answers else "") + "\n").encode()); line = b""
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
P

export YOD_BUNDLE_ID=your.name.yod
keep="$HOME/Library/Application Support/your.name.yod.renew"
agent="$HOME/Library/LaunchAgents/your.name.yod.renew.plist"
install() { : > $W/calls; python3 $W/keys.py "$1" /bin/zsh $W/source/deploy/install.sh > $W/said 2>&1; code=$? }
renew() { : > $W/calls; /bin/zsh "$keep/deploy/install.sh" --renew PHONE-1 > $W/said 2>&1 </dev/null; code=$? }
left() { # so many hours for everything that was signed
  rm -f "$keep/tried"
  local ends=$(( $(date +%s) + $1 * 3600 ))
  sed -i '' "s|<date>.*</date>|<date>$(date -ujf %s $ends +%Y-%m-%dT%H:%M:%SZ)</date>|" "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/"* $W/phone/your.name.yod
  echo $ends > "$keep/until"
}
hours() { echo $(( ($(date -juf %Y-%m-%dT%H:%M:%SZ $(plutil -extract ExpirationDate raw $W/phone/your.name.yod) +%s) - $(date +%s) + 1800) / 3600 )) }
calls() { grep -c "$1" $W/calls }
failed=0
ok() { if eval $2; then echo "  ok    $1"; else echo "  FAIL  $1"; failed=1; sed 's/^/        | /' $W/said; sed 's/^/        > /' $W/calls; fi }

touch $W/phone/{com.first,com.second,com.third} $W/no-key
install; ok "without a certificate it says where to get one" '(( code && ! $(calls build) )) && grep -q "Manage Certificates" $W/said'
rm $W/no-key; echo 700 > $W/free
install; ok "too little space: nothing is built" '(( code && ! $(calls build) )) && grep -q "only 700 MB" $W/said'
rm $W/free; touch $W/away
install; ok "no iPhone" '(( code && ! $(calls build) )) && grep -q "No iPhone found" $W/said'
rm $W/away; echo 18.5 > $W/ios
install; ok "an old iOS" '(( code && ! $(calls build) )) && grep -q "Yod needs iOS 26, and this iPhone has 18.5" $W/said'
rm $W/ios
for text says in "error: No Accounts: Add a new account" "does not know your Apple ID" "error: Your maximum App ID limit has been reached." "ten new app names" \
  "error: The app identifier cannot be registered to your development team" "Choose your own" "error: cannot find x in scope" "cannot find x" "it broke" "it broke"; do
  echo $text > $W/refusal
  install; ok "Xcode says “$text”" '(( code && ! $(calls install) )) && grep -q $says $W/said && grep -q $text $W/tmp/yod-build/build.log'
done
rm $W/refusal
install; ok "a full iPhone: nothing is removed without a number" '(( code && ! $(calls uninstall) )) && grep -q "Nothing was removed" $W/said'
install "2|n"; ok "the chosen app goes, and Yod comes" '(( ! code && $(calls "uninstall com.second") == 1 && $(hours) == 168 )) && [[ ! -e $agent && ! -e $W/tmp/yod-build ]]'
YOD_COLLECTION=$W/cards; export YOD_COLLECTION; mkdir -p $W/cards/collection.media; sqlite3 $W/cards/collection.anki2 "create table a(b)"
touch $W/fell-asleep
install; ok "the iPhone does not take Yod" '(( code && ! $(calls launch) )) && grep -q "did not take Yod. Unlock it" $W/said'
rm $W/fell-asleep
zsh -c 'zmodload zsh/system; : >> $TMPDIR/yod.lock; zsystem flock $TMPDIR/yod.lock; touch $STAGE/locks; while [[ -f $STAGE/locks ]]; do /bin/sleep 0.1; done' &
until [[ -f $W/locks ]]; do /bin/sleep 0.1; done
install; ok "two at once: the second one stops" '(( code && ! $(calls build) )) && grep -q "Let that finish first" $W/said'
rm $W/locks; wait
python3 -c "import os, sqlite3, time; c = sqlite3.connect('$W/cards/collection.anki2'); c.execute('begin exclusive'); open('$W/open', 'w')
while os.path.exists('$W/open'): time.sleep(0.1)" &
until [[ -f $W/open ]]; do /bin/sleep 0.1; done
install; ok "Anki has the cards open" '(( code && ! $(calls copy) )) && grep -q "If Anki is open, quit it" $W/said'
rm $W/open; wait
touch $W/unplugged
install; ok "the cable slips: Yod gets nothing" '(( code )) && [[ ! -f $W/has-cards ]] && grep -q "stopped half-way" $W/said'
rm $W/unplugged; touch $W/damaged
install "n"; ok "Yod does not like the cards" '(( ! code )) && grep -q "Yod has not taken the cards yet" $W/said'
rm $W/damaged $W/arrived; touch $W/asleep
install "n"; ok "cards come along, the collection last, and it waits for a locked iPhone" '(( ! code && $(calls launch) == 42 )) && [[ "$(grep copy $W/calls)" == "copy collection.media to Documents/Transfer
copy collection.anki2 to Documents/Transfer/collection.anki2" ]] && grep -q "Unlock the iPhone" $W/said && grep -q "Your cards are in Yod" $W/said'
rm $W/asleep
install "y"; ok "but not twice, and the startup item is made" '(( ! code && ! $(calls copy) && $(calls "launchctl bootstrap") == 1 )) && grep -q "No cards were copied" $W/said && plutil -lint -s $agent && [[ -d $keep/app/Yod.xcodeproj && $(plutil -extract ProgramArguments.1 raw $agent) == $keep/deploy/install.sh ]]'

renew; ok "the day after: nothing to do" '(( ! code && ! $(calls build) )) && [[ ! -s $W/said ]]'
left 60; touch $W/in-use
renew; ok "60 hours left and in use: later" '(( ! code && ! $(calls build) )) && [[ ! -s $W/said ]]'
rm $W/in-use; mv $W/source $W/elsewhere
renew; ok "60 hours left and locked: renewed, also without the project" '(( ! code && $(calls "new profile") == 3 && $(calls install) == 1 && ! $(calls launch) && $(hours) == 168 )) && [[ ! -e $W/tmp/yod-build ]]'
mv $W/elsewhere $W/source
left 60; touch $W/locked
renew; ok "Xcode wants the iPhone unlocked: renewed all the same" '(( ! code && $(calls install) == 1 && $(hours) == 168 ))'
rm $W/locked
left 20; touch $W/in-use
renew; ok "20 hours left: renewed, even when in use" '(( ! code && $(calls install) == 1 && $(hours) == 168 ))'
rm $W/in-use; left 60; touch $W/offline
renew; ok "no internet: the old profiles are still there" '(( code && ! $(calls install) )) && [[ $(ls "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" | wc -l) -eq 3 ]] && grep -q "Is it online" $W/said'
renew; ok "and it does not try again at once" '(( ! code && ! $(calls build) ))'
rm $W/offline; rm "$keep/tried"; touch $W/away
renew; ok "not near: later" '(( ! code && ! $(calls build) ))'
rm $W/away
renew; ok "near again: renewed" '(( ! code && $(hours) == 168 ))'
left 60; install; ok "by hand again: a fresh signature, no more questions" '(( ! code && $(hours) == 168 )) && ! grep -q "startup item" $W/said'
left 60; rm $W/phone/your.name.yod
renew; ok "Yod was deleted: the startup item goes too" '(( ! code )) && [[ ! -e $agent && ! -e $keep ]]'
exit $failed
