#!/bin/zsh
# Build Anki's Rust engine as app/Packages/YodCore/YodEngine.xcframework (iPhone, Simulator, Mac for tests).
#   tools/build-engine.sh            all three slices
#   tools/build-engine.sh ios        only the slices named (ios, sim, mac); the others are reused
# Needs: rustup (https://rustup.rs), protoc (brew install protobuf), Xcode.
set -e
cd "${0:A:h}/../engine"
export PATH="$HOME/.cargo/bin:$PATH"
export PROTOC=${PROTOC:-$(command -v protoc)}
export IPHONEOS_DEPLOYMENT_TARGET=26.0 MACOSX_DEPLOYMENT_TARGET=26.0
mkdir -p ../vendor/anki/out && cat ../vendor/anki/.version | tr -d '\n' > ../vendor/anki/out/buildhash

typeset -A targets=(ios aarch64-apple-ios sim aarch64-apple-ios-sim mac aarch64-apple-darwin)
for name in ${@:-ios sim mac}; do
  cargo build --release --locked --target $targets[$name]
done

out=../app/Packages/YodCore/YodEngine.xcframework
args=()
for name in ios sim mac; do
  lib=target/$targets[$name]/release/libyod_engine.a
  [[ -f $lib ]] && args+=(-library $lib -headers include)
done
rm -rf $out && mkdir -p ${out:h}
xcodebuild -create-xcframework $args -output $out
du -sh $out
