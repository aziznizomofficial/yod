#!/bin/zsh
# Make build/Yod.ipa for people without a Mac: AltStore, Sideloadly and similar tools sign it with their Apple ID.
set -e
cd "${0:A:h}/../app"
export PATH="/opt/homebrew/bin:$PATH"
out=../build
command -v xcodegen >/dev/null && xcodegen generate --quiet
xcodebuild -project Yod.xcodeproj -scheme Yod -configuration Release -destination 'generic/platform=iOS' -derivedDataPath $out/derived \
  CODE_SIGNING_ALLOWED=NO -quiet build
rm -rf $out/Payload $out/Yod.ipa && mkdir -p $out/Payload
cp -R $out/derived/Build/Products/Release-iphoneos/Yod.app $out/Payload/
# A signature without an identity. It only carries the entitlements, so the signing tool knows about the shared folder.
id=$(plutil -extract CFBundleIdentifier raw $out/Payload/Yod.app/Info.plist)
for bundle in $out/Payload/Yod.app/PlugIns/*.appex $out/Payload/Yod.app; do
  sed "s/\$(YOD_BUNDLE_ID)/$id/" ${${bundle:t:r}/Yod.app/Yod}/${bundle:t:r}.entitlements > $out/entitlements.plist
  codesign --force --sign - --entitlements $out/entitlements.plist $bundle
done
(cd $out && zip -qry -9 Yod.ipa Payload && rm -rf Payload entitlements.plist)
du -h $out/Yod.ipa
