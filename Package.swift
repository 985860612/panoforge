// swift-tools-version: 6.0

import PackageDescription
import Foundation

let homebrewPrefix = FileManager.default.fileExists(atPath: "/opt/homebrew")
    ? "/opt/homebrew"
    : "/usr/local"

func commandOutput(_ executable: String, _ arguments: [String]) -> String {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = output
    try! process.run()
    process.waitUntilExit()
    return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

let clangPath = commandOutput("/usr/bin/xcrun", ["--find", "clang++"])
let compilerInclude = URL(fileURLWithPath: clangPath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("include/c++/v1")
    .path
let sdkInclude = URL(fileURLWithPath: commandOutput("/usr/bin/xcrun", ["--show-sdk-path"]))
    .appendingPathComponent("usr/include/c++/v1")
    .path
let standardLibraryInclude = FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: compilerInclude).appendingPathComponent("chrono").path
) ? compilerInclude : sdkInclude

let package = Package(
    name: "PanoForge",
    // SwiftUI APIs used by the app are available on macOS 14 and later.
    platforms: [.macOS("14.0")],
    products: [
        .executable(name: "PanoForge", targets: ["PanoForge"]),
        .executable(name: "PanoCoreSmoke", targets: ["PanoCoreSmoke"])
    ],
    targets: [
        .target(
            name: "PanoCore",
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags([
                    "-I\(homebrewPrefix)/opt/libraw/include",
                    "-I\(homebrewPrefix)/opt/opencv/include/opencv5",
                    "-isystem",
                    standardLibraryInclude
                ])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(homebrewPrefix)/opt/libraw/lib",
                    "-L\(homebrewPrefix)/opt/opencv/lib",
                    "-Xlinker", "-rpath",
                    "-Xlinker", "\(homebrewPrefix)/opt/libraw/lib",
                    "-Xlinker", "-rpath",
                    "-Xlinker", "\(homebrewPrefix)/opt/opencv/lib"
                ]),
                .linkedLibrary("raw"),
                .linkedLibrary("opencv_stitching"),
                .linkedLibrary("opencv_imgcodecs"),
                .linkedLibrary("opencv_imgproc"),
                .linkedLibrary("opencv_features"),
                .linkedLibrary("opencv_calib"),
                .linkedLibrary("opencv_core"),
                .linkedLibrary("c++")
            ]
        ),
        .executableTarget(
            name: "PanoForge",
            dependencies: ["PanoCore"]
        ),
        .executableTarget(
            name: "PanoCoreSmoke",
            dependencies: ["PanoCore"],
            path: "Tests/PanoCoreSmoke",
            cxxSettings: [
                .unsafeFlags([
                    "-isystem",
                    standardLibraryInclude
                ])
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
