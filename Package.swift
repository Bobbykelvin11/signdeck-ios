// swift-tools-version:5.9
// Lets CI run the core unit tests with `swift test` on macOS (and Linux).
// The iOS app is built by XcodeGen + xcodebuild, which compiles Shared/Core, Shared/CMiniZip,
// the vendored zsign sources and OpenSSL straight into the app.
import PackageDescription

let package = Package(
    name: "SignDeckCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "SignDeckCore", targets: ["SignDeckCore"])],
    targets: [
        .target(
            name: "CMiniZip",
            path: "Shared/CMiniZip",
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("."), .unsafeFlags(["-w"])],
            linkerSettings: [.linkedLibrary("z")]
        ),
        .target(name: "SignDeckCore", dependencies: ["CMiniZip"], path: "Shared/Core"),
        .testTarget(name: "SignDeckCoreTests", dependencies: ["SignDeckCore"], path: "Tests/SignDeckCoreTests"),
    ]
)
