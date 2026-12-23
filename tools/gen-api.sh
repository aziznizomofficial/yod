#!/bin/zsh
# Generate the Swift side of the engine API from Anki's protobuf files.
#   Needs protoc and protoc-gen-swift (same version as the SwiftProtobuf package in YodCore/Package.swift),
#   and one finished tools/build-engine.sh run (it writes the method numbers this script reads).
set -e
cd "${0:A:h}/.."
gen=app/Packages/YodCore/Sources/YodCore/Generated
plugin=${PROTOC_GEN_SWIFT:-$(command -v protoc-gen-swift)}
protos=(${(f)"$(ls vendor/anki/proto/anki/*.proto | grep -v -E '/(ankidroid|ankihub|frontend|github)\.proto')"})
rm -f $gen/*.swift(N)
protoc --plugin=protoc-gen-swift=$plugin --swift_opt=Visibility=Public --swift_opt=FileNaming=DropPath \
  --swift_out=$gen -I vendor/anki/proto $protos
python3 tools/gen_api.py vendor/anki/out/pylib/anki/_backend_generated.py > $gen/Engine+API.swift
wc -l $gen/*.swift | tail -1
