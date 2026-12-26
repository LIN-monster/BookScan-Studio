// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "ScanCore", platforms: [.macOS(.v14), .iOS(.v17)], targets: [
    .target(name: "ScanCore", path: "BookScan/Core"),
    .testTarget(name: "ScanTests", dependencies: ["ScanCore"], path: "Tests")
])
