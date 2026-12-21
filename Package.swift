// swift-tools-version: 6.1
import PackageDescription
import Foundation

let isAppStore = ProcessInfo.processInfo.environment["DRAWSTATE_APP_STORE"] == "1"
let appDependencies: [Target.Dependency] = ["DrawstateCore"] + (isAppStore ? [] : [
    .product(name: "Sparkle", package: "Sparkle")
])

let package = Package(
    name: "Drawstate",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DrawstateCore", targets: ["DrawstateCore"]),
        .executable(name: "Drawstate", targets: ["Drawstate"])
    ],
    dependencies: isAppStore ? [] : [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")
    ],
    targets: [
        .target(
            name: "DrawstateCore",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "Drawstate",
            dependencies: appDependencies,
            swiftSettings: isAppStore ? [.define("APP_STORE")] : [],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SwiftUI")
            ] + (isAppStore ? [] : [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])])
        ),
        .testTarget(name: "DrawstateCoreTests", dependencies: ["DrawstateCore"]),
        .testTarget(name: "DrawstateUITests", dependencies: ["Drawstate"], swiftSettings: isAppStore ? [.define("APP_STORE")] : [])
    ],
    swiftLanguageModes: [.v5]
)
