// swift-tools-version: 6.0
// Air Gesture — controle do cursor do Mac pela mão, na webcam.
//
//   swift build -c release            compila
//   swift test                        testes (unitários + simulação de 2 mãos + 50 mil sessões)
//   ./scripts/build-app.sh            gera dist/Air Gesture.app e dist/AirGesture-<versão>.dmg
//
// Avisos viram erro (inclusive os de concorrência do Swift 6).
import PackageDescription

let strict: [SwiftSetting] = [.unsafeFlags(["-warnings-as-errors"])]

let package = Package(
    name: "AirGesture",
    platforms: [.macOS("15.0")],
    products: [
        .executable(name: "AirGesture", targets: ["AirGesture"]),
    ],
    targets: [
        // Núcleo (puro: matemática da mão, cursor, pinça, rolagem) + app (câmera, Vision, menu, eventos).
        .target(
            name: "AirGestureKit",
            path: "Sources/AirGestureKit",
            swiftSettings: strict
        ),
        .executableTarget(
            name: "AirGesture",
            dependencies: ["AirGestureKit"],
            path: "Sources/AirGesture",
            swiftSettings: strict
        ),
        .testTarget(
            name: "AirGestureKitTests",
            dependencies: ["AirGestureKit"],
            path: "Tests/AirGestureKitTests",
            swiftSettings: strict
        ),
    ],
    swiftLanguageModes: [.v6]
)
