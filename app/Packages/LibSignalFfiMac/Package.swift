// swift-tools-version:5.9
import Foundation
import PackageDescription

// libsignal's Rust library for the Mac app. Signal publishes it prebuilt for iOS only (see
// ../LibSignalFfi), so tools/build-libsignal-mac.sh builds it once, here, from the same release.
// Until then the package still resolves, so the iPhone app builds as usual, and only the Mac app
// stops with a message saying what to run.
let xcframework = "LibSignalFfi.xcframework"
let built = FileManager.default.fileExists(atPath: Context.packageDirectory + "/" + xcframework)

let package = Package(
    name: "LibSignalFfiMac",
    products: [.library(name: "LibSignalFfiMac", targets: [built ? "LibSignalFfiMacBinary" : "NotBuiltYet"])],
    targets: [built ? .binaryTarget(name: "LibSignalFfiMacBinary", path: xcframework) : .target(name: "NotBuiltYet")]
)
