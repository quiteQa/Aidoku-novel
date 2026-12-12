// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "BookFormats",
    platforms: [.iOS(.v15), .macCatalyst(.v15), .macOS(.v12), .visionOS(.v1)],
    products: [
        .library(name: "BookFormats", targets: ["CBookArchive", "CLibmobi"]),
    ],
    targets: [
        .target(
            name: "CBookArchive",
            path: ".",
            exclude: ["libarchive/libarchive/test", "libmobi", "MobiHeaders"],
            sources: ["libarchive/libarchive"],
            publicHeadersPath: "ArchiveHeaders",
            cSettings: [
                .headerSearchPath("ArchiveConfig"),
                .define("PLATFORM_CONFIG_H", to: "\"AidokuArchiveConfig.h\""),
            ],
            linkerSettings: [.linkedLibrary("iconv"), .linkedLibrary("z")]
        ),
        .target(
            name: "CLibmobi",
            path: ".",
            exclude: ["libarchive", "ArchiveHeaders", "ArchiveConfig"],
            sources: [
                "libmobi/src/buffer.c",
                "libmobi/src/compression.c",
                "libmobi/src/debug.c",
                "libmobi/src/index.c",
                "libmobi/src/memory.c",
                "libmobi/src/meta.c",
                "libmobi/src/parse_rawml.c",
                "libmobi/src/read.c",
                "libmobi/src/structure.c",
                "libmobi/src/util.c",
                "libmobi/src/write.c",
            ],
            publicHeadersPath: "MobiHeaders",
            cSettings: [
                .define("PACKAGE_VERSION", to: "\"0.12\""),
                .define("HAVE_STRDUP"),
                .define("HAVE_UNISTD_H"),
                .define("MOBI_INLINE", to: "inline"),
            ],
            linkerSettings: [.linkedLibrary("z")]
        ),
    ]
)
