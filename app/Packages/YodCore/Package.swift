// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "YodCore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "YodCore", targets: ["YodCore"])],
    targets: [
        // Anki's Rust engine, built by tools/build-engine.sh.
        .binaryTarget(name: "YodEngine", path: "YodEngine.xcframework"),
        // Apple's protobuf runtime 1.44.0, unchanged. Copied in because its repository takes minutes to clone.
        .target(
            name: "SwiftProtobuf",
            exclude: ["LICENSE.txt"],
            resources: [.copy("PrivacyInfo.xcprivacy")],
            swiftSettings: [.define("BinaryDelimitedStreams"), .define("FieldMaskUtilities")]
        ),
        .target(
            name: "YodCore",
            dependencies: ["YodEngine", "SwiftProtobuf"],
            linkerSettings: [
                .linkedFramework("Security"), .linkedFramework("CoreFoundation"),
                .linkedFramework("SystemConfiguration"), .linkedLibrary("iconv"),
            ]
        ),
        .testTarget(name: "YodCoreTests", dependencies: ["YodCore"]),
    ]
)
