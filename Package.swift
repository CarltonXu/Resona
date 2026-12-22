// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Resona",
    platforms: [
        .macOS("14.4")
    ],
    targets: [
        // C shim over the sherpa-onnx C API (dlopen at runtime, so the
        // app builds and falls back to Python without the native libs).
        .target(name: "CSherpa", path: "Sources/CSherpa"),
        .executableTarget(
            name: "Resona",
            dependencies: ["CSherpa"],
            path: "Sources/Resona",
            linkerSettings: [
                // Embed Info.plist for permission prompts when running the
                // bare executable during development. The .app bundle built
                // by scripts/build_app.sh carries the same plist.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Info.plist",
                ])
            ]
        )
    ]
)
