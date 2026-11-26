// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LibSignalFfi",
    products: [.library(name: "LibSignalFfi", targets: ["LibSignalFfi"])],
    targets: [
        .binaryTarget(
            name: "LibSignalFfi",
            url: "https://build-artifacts.signal.org/libraries/libsignal-client-ios-build-v0.108.7.xcframework.zip",
            checksum: "a0222992b75acad4a818d79d50c2b9e73781737e4b8e84b20031345bb67e44d9"
        ),
    ]
)
