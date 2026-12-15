import SwiftUI
import MapKit
import CoreLocation
import UniformTypeIdentifiers
import UIKit
import Observation
import CryptoKit
import Security

@main
struct Waymark: App {
    var body: some Scene {
        WindowGroup { PinView() }
    }
}

@MainActor
protocol LoopbackProvider {
    var isRunning: Bool { get }
    func start() throws
    func stop()
}

struct StubLoopbackProvider: LoopbackProvider {
    var isRunning: Bool { false }
    func start() throws {}
    func stop() {}
}

@MainActor
final class RustLoopbackProvider: LoopbackProvider {
    private(set) var isRunning = false
    struct Failure: Error { let code: Int32 }

    func start() throws {
        guard !isRunning, let keys = KeyStore.load() else { return }
        let code = loopback_start(keys.appPrivate, keys.phonePublic, UInt32(LoopbackKeys.port))
        guard code == 0 else { throw Failure(code: code) }
        isRunning = true
    }
    func stop() { loopback_stop(); isRunning = false }
}

struct LoopbackKeys: Codable {
    let appPrivate: String      // stays in the app, given to the peer
    let appPublic: String       // goes in the WireGuard profile
    let phonePrivate: String    // goes in the WireGuard profile
    let phonePublic: String     // given to the peer
    static let port = 51821

    static func generate() -> LoopbackKeys {
        let app = Curve25519.KeyAgreement.PrivateKey()
        let phone = Curve25519.KeyAgreement.PrivateKey()
        return LoopbackKeys(
            appPrivate: app.rawRepresentation.base64EncodedString(),
            appPublic: app.publicKey.rawRepresentation.base64EncodedString(),
            phonePrivate: phone.rawRepresentation.base64EncodedString(),
            phonePublic: phone.publicKey.rawRepresentation.base64EncodedString())
    }

    var wireGuardProfile: String {
        """
        [Interface]
        PrivateKey = \(phonePrivate)
        Address = 10.7.0.2/30

        [Peer]
        PublicKey = \(appPublic)
        AllowedIPs = 10.7.0.1/32
        Endpoint = 127.0.0.1:\(Self.port)
        PersistentKeepalive = 25
        """
    }
}

enum KeyStore {
    private static let account = "waymark.loopback.keys"

    static func load() -> LoopbackKeys? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(LoopbackKeys.self, from: data)
    }

    static func save(_ keys: LoopbackKeys) {
        guard let data = try? JSONEncoder().encode(keys) else { return }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
@MainActor
protocol LocationSimulator {
    func connect(host: String, pairingFile: URL) async throws
    func setLocation(lat: Double, lon: Double) throws
    func clear() throws
}

@MainActor
@Observable
final class MockLocationSimulator: LocationSimulator {
    private(set) var simulatedLocation: CLLocationCoordinate2D?

    func connect(host: String, pairingFile: URL) async throws {}

    func setLocation(lat: Double, lon: Double) throws {
        let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        guard CLLocationCoordinate2DIsValid(coordinate) else {
            throw InvalidCoordinate()
        }
        simulatedLocation = coordinate
    }

    func clear() throws {
        simulatedLocation = nil
    }

    private struct InvalidCoordinate: LocalizedError {
        var errorDescription: String? { "Enter a valid latitude and longitude." }
    }
}

struct PinView: View {
    @State private var simulator = MockLocationSimulator()
    @State private var pin: CLLocationCoordinate2D?
    @State private var camera = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var locationManager = CLLocationManager()
    @State private var query = ""
    @State private var message = "Tap the map to place a pin."
    @State private var searching = false
    @State private var selectingConfiguration = false
    @State private var selectingPairingFile = false
    @State private var pairingStatus: String?
    @State private var hasPairingFile = false
    @State private var confirmingRemoval = false
    @State private var configurationStatus: String?
    @State private var wireGuardHandoff = WireGuardHandoff()
    @State private var loopback = RustLoopbackProvider()

    var body: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let pin {
                    Marker("Target", coordinate: pin).tint(.indigo)
                }
                if let location = simulator.simulatedLocation {
                    Marker("Mock location", coordinate: location).tint(.orange)
                }
            }
            .task {
                hasPairingFile = (try? pairingURL().checkResourceIsReachable()) == true
                if locationManager.authorizationStatus == .notDetermined {
                    locationManager.requestWhenInUseAuthorization()
                }
            }
            .mapControls {
                MapUserLocationButton()
            }
            .onTapGesture { point in
                if let location = proxy.convert(point, from: .local) {
                    pin = location
                }
            }
            .safeAreaInset(edge: .top) {
                HStack {
                    TextField("Place or latitude, longitude", text: $query)
                        .submitLabel(.search)
                        .onSubmit { search() }
                    Button("Search") { search() }
                }
                .disabled(searching)
                .padding().background(.regularMaterial, in: Capsule()).padding()
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Waymark · Mock simulation").font(.headline)
                    HStack {
                        Button("Teleport") {
                            guard let pin else { return }
                            do {
                                try simulator.setLocation(lat: pin.latitude, lon: pin.longitude)
                                message = "Mock location set."
                            } catch {
                                message = error.localizedDescription
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(pin == nil)

                        Button("Reset") {
                            do {
                                try simulator.clear()
                                message = "Mock location cleared."
                            } catch {
                                message = error.localizedDescription
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(simulator.simulatedLocation == nil)
                    }
                    if let pin {
                        let coordinates = String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), pin.latitude, pin.longitude)
                        Text(coordinates).monospacedDigit().textSelection(.enabled)
                        HStack {
                            ShareLink(item: coordinates)
                            Spacer()
                            Button("Clear pin") { self.pin = nil }
                        }
                    }
                    Text(message).font(.callout)
                    Button(hasPairingFile ? "Replace Pairing File" : "Import Pairing File", systemImage: "lock.doc") {
                        selectingPairingFile = true
                    }
                    if hasPairingFile {
                        Button("Remove Pairing File", role: .destructive) {
                            confirmingRemoval = true
                        }
                    }
                    if let pairingStatus {
                        Text(pairingStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Open Config in WireGuard", systemImage: "doc.badge.plus") {
                        selectingConfiguration = true
                    }
                    Button("Set up loopback tunnel", systemImage: "lock.shield") {
                        let keys = KeyStore.load() ?? {
                             let k = LoopbackKeys.generate(); KeyStore.save(k); return k
                        }()
                        do {
                            configurationStatus = try wireGuardHandoff.open(data: Data(keys.wireGuardProfile.utf8))
                                ? "Choose WireGuard, then turn on the tunnel there."
                                : "No app can open this profile. Is WireGuard installed?"
                        } catch {
                            configurationStatus = "Couldn’t create the profile."
                        }
                    }
                    Button(loopback.isRunning ? "Stop peer" : "Start peer") {
                        do {
                            if loopback.isRunning { loopback.stop() }
                            else { try loopback.start() }
                            message = loopback.isRunning ? "Peer running." : "Peer stopped."
                        } catch {
                            message = "Peer failed: \(error)"
                        }
                    }
                    if let configurationStatus {
                        Text(configurationStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22)).padding()
            }
        }
        .confirmationDialog("Remove the saved pairing file?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) { removePairingFile() }
        }
        .fileImporter(
            isPresented: $selectingConfiguration,
            allowedContentTypes: [UTType(filenameExtension: "conf") ?? .data, .plainText],
            onCompletion: importConfiguration
        )
        .fileImporter(
            isPresented: $selectingPairingFile,
            allowedContentTypes: [.propertyList, UTType(filenameExtension: "mobiledevicepairing") ?? .data],
            onCompletion: importPairingFile
        )
    }

    private func pairingURL() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false
        )
        return support.appendingPathComponent("Pairing", isDirectory: true)
            .appendingPathComponent("record.plist")
    }

    private func removePairingFile() {
        do {
            try FileManager.default.removeItem(at: pairingURL())
            hasPairingFile = false
            pairingStatus = "Saved pairing file removed."
        } catch {
            pairingStatus = "Couldn’t remove the saved pairing file."
        }
    }

    private func importPairingFile(_ result: Result<URL, Error>) {
        do {
            let source = try result.get()
            let hasAccess = source.startAccessingSecurityScopedResource()
            defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }

            let file = try FileHandle(forReadingFrom: source)
            defer { try? file.close() }
            let limit = 1024 * 1024
            let data = try file.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit,
                  let fields = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  !fields.isEmpty else {
                pairingStatus = "Choose a nonempty pairing property list under 1 MB."
                return
            }

            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            )
            var folder = support.appendingPathComponent("Pairing", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try folder.setResourceValues(attributes)
            try data.write(
                to: folder.appendingPathComponent("record.plist"),
                options: [.atomic, .completeFileProtection]
            )
            hasPairingFile = true
            pairingStatus = "Pairing file saved on this device."
        } catch {
            pairingStatus = "Couldn’t import the pairing file."
        }
    }

    private func importConfiguration(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasAccess { url.stopAccessingSecurityScopedResource() }
            }

            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let limit = 256 * 1024
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit, let profile = String(data: data, encoding: .utf8) else {
                configurationStatus = "Choose a UTF-8 WireGuard profile under 256 KB."
                return
            }

            let lines = profile.split(whereSeparator: \.isNewline).map { line in
                line.prefix(while: { $0 != "#" }).trimmingCharacters(in: .whitespaces)
            }
            let interfaceCount = lines.filter { $0 == "[Interface]" }.count
            let peerCount = lines.filter { $0 == "[Peer]" }.count
            guard interfaceCount == 1, peerCount > 0 else {
                configurationStatus = "Expected one [Interface] section and at least one [Peer] section."
                return
            }
            configurationStatus = try wireGuardHandoff.open(data: data)
                ? "Choose WireGuard, then turn on the imported tunnel there."
                : "No app can open this profile. Check that WireGuard is installed."
        } catch {
            configurationStatus = "Couldn’t read the selected profile."
        }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !searching else { return }
        let parts = term.split(separator: ",", omittingEmptySubsequences: false)
        if parts.count == 2,
           let latitude = Double(parts[0].trimmingCharacters(in: .whitespaces)),
           let longitude = Double(parts[1].trimmingCharacters(in: .whitespaces)) {
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            guard CLLocationCoordinate2DIsValid(coordinate) else {
                message = "Enter a latitude from −90 to 90 and a longitude from −180 to 180."
                return
            }
            pin = coordinate
            camera = .region(MKCoordinateRegion(
                center: coordinate,
                latitudinalMeters: 1200,
                longitudinalMeters: 1200
            ))
            message = "Tap the map to adjust the pin."
            return
        }

        searching = true
        message = "Searching…"
        Task { @MainActor in
            defer { searching = false }
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = term
            do {
                let response = try await MKLocalSearch(request: request).start()
                guard let item = response.mapItems.first else {
                    message = "No match. Try a more specific address."
                    return
                }
                pin = item.placemark.coordinate
                camera = .region(MKCoordinateRegion(center: item.placemark.coordinate, latitudinalMeters: 1200, longitudinalMeters: 1200))
                message = "Tap the map to adjust the pin."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

@MainActor
private final class WireGuardHandoff: NSObject, UIDocumentInteractionControllerDelegate {
    private var controller: UIDocumentInteractionController?
    private var directory: URL?
    private var isSending = false

    func open(data: Data) throws -> Bool {
        guard controller == nil,
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .filter({ $0.activationState == .foregroundActive })
                .flatMap(\.windows)
                .first(where: \.isKeyWindow),
              let view = window.rootViewController?.view else {
            return false
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        directory = folder
        do {
            let file = folder.appendingPathComponent("Waymark.conf")
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            let interaction = UIDocumentInteractionController(url: file)
            interaction.delegate = self
            controller = interaction
            if interaction.presentOpenInMenu(from: view.bounds, in: view, animated: true) {
                return true
            }
            cleanup()
            return false
        } catch {
            cleanup()
            throw error
        }
    }

    func documentInteractionController(
        _ controller: UIDocumentInteractionController,
        willBeginSendingToApplication application: String?
    ) {
        guard self.controller === controller else { return }
        isSending = true
    }

    func documentInteractionController(
        _ controller: UIDocumentInteractionController,
        didEndSendingToApplication application: String?
    ) {
        guard self.controller === controller else { return }
        cleanup()
    }

    func documentInteractionControllerDidDismissOpenInMenu(
        _ controller: UIDocumentInteractionController
    ) {
        guard self.controller === controller, !isSending else { return }
        cleanup()
    }

    private func cleanup() {
        isSending = false
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
        controller = nil
    }
}
