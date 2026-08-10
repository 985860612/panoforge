// swift-tools-version: 6.0

import PackageDescription
import Foundation

let homebrewPrefix = FileManager.default.fileExists(atPath: "/opt/homebrew")
    ? "/opt/homebrew"
    : "/usr/local"
let opencvInclude = ["opencv5", "opencv4"]
    .map { "\(homebrewPrefix)/opt/opencv/include/\($0)" }
    .first {
        FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: $0).appendingPathComponent("opencv2/core.hpp").path
        )
    } ?? "\(homebrewPrefix)/opt/opencv/include/opencv4"
let usesOpenCV5 = opencvInclude.hasSuffix("/opencv5")
let opencvFeaturesLibrary = usesOpenCV5 ? "opencv_features" : "opencv_features2d"
let opencvCalibrationLibrary = usesOpenCV5 ? "opencv_calib" : "opencv_calib3d"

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
                    "-I\(opencvInclude)",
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
                .linkedLibrary(opencvFeaturesLibrary),
                .linkedLibrary(opencvCalibrationLibrary),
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
