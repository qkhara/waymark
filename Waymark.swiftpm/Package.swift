// swift-tools-version: 5.9
import PackageDescription
import AppleProductTypes

let package = Package(
    name: "Waymark",
    platforms: [.iOS("17.0")],
    products: [
        .iOSApplication(
            name: "Waymark",
            targets: ["App"],
            bundleIdentifier: "local.waymark.pinpreview",
            teamIdentifier: "",
            displayVersion: "0.1",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .pencil),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [.phone, .pad],
            supportedInterfaceOrientations: [.portrait, .landscapeLeft, .landscapeRight],
            capabilities: [
                .locationWhenInUse(purposeString: "Waymark shows your current location on the map.")
            ]
        )
    ],
    targets: [.executableTarget(name: "App", path: ".")]
)
