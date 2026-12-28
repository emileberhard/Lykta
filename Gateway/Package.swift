// swift-tools-version: 6.4
import PackageDescription

let linux = TargetDependencyCondition.when(platforms: [.linux])

let package = Package(
    name: "LyktaGateway",
    platforms: [.macOS(.v27)],
    dependencies: [
        .package(path: "../Core"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.3.0"),
        .package(url: "https://github.com/apple/swift-asn1.git", exact: "1.8.1"),
        .package(url: "https://github.com/apple/swift-certificates.git", exact: "1.23.0"),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "SkillFiles"),
        .executableTarget(
            name: "LyktaGateway",
            dependencies: [
                "SkillFiles",
                .product(name: "LyktaCore", package: "Core"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto", condition: linux),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "X509", package: "swift-certificates"),
                .target(name: "CSQLite", condition: linux),
            ],
            exclude: ["Skill"]
        ),
        .testTarget(name: "LyktaGatewayTests", dependencies: [
            "LyktaGateway",
            .product(name: "NIOEmbedded", package: "swift-nio"),
        ]),
    ],
    cLanguageStandard: .c2x
)
