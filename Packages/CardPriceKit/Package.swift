// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CardPriceKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CardPriceKit", targets: ["CardPriceKit"]),
    ],
    targets: [
        .target(name: "CardPriceKit"),
        // Piccolo tool da riga di comando per provare le API dal Mac:
        //   swift run pricecheck "charizard"
        //   swift run pricecheck --id swsh3-20 --variant holo
        .executableTarget(name: "pricecheck", dependencies: ["CardPriceKit"]),
        .testTarget(name: "CardPriceKitTests", dependencies: ["CardPriceKit"]),
    ]
)
