// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "novrin-photos",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../novrin-kit")],
    targets: [
        // Fast also in a debug build: the tests compare a hundred thousand pictures
        .target(name: "PhotosCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "NovrinPhotos", dependencies: [
            "PhotosCore", .product(name: "NovrinKit", package: "novrin-kit"), .product(name: "NovrinUI", package: "novrin-kit"),
        ]),
        .testTarget(name: "PhotosCoreTests", dependencies: ["PhotosCore", "NovrinPhotos"]),
        .testTarget(name: "NovrinPhotosTests", dependencies: ["NovrinPhotos", "PhotosCore"]),
    ],
    swiftLanguageModes: [.v6]
)
