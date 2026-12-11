// swift-tools-version: 6.0
import Foundation
import PackageDescription

var testSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5)
]

let cltTestingPlugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if ProcessInfo.processInfo.environment["XCODE_VERSION_ACTUAL"] == nil,
   FileManager.default.fileExists(atPath: cltTestingPlugin) {
    testSwiftSettings.append(.unsafeFlags(["-load-plugin-library", cltTestingPlugin]))
}

let package = Package(
    name: "InterviewCue",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "InterviewCue", targets: ["InterviewCue"])
    ],
    targets: [
        .executableTarget(
            name: "InterviewCue",
            path: "Sources/InterviewCue",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("PDFKit"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "InterviewCueTests",
            dependencies: ["InterviewCue"],
            path: "Tests/InterviewCueTests",
            swiftSettings: testSwiftSettings
        )
    ]
)
