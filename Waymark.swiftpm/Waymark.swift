import SwiftUI
import MapKit
import CoreLocation
import UniformTypeIdentifiers

@main
struct Waymark: App {
    var body: some Scene {
        WindowGroup { PinView() }
    }
}

struct PinView: View {
    @State private var pin: CLLocationCoordinate2D?
    @State private var camera = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var locationManager = CLLocationManager()
    @State private var query = ""
    @State private var message = "Tap the map to place a pin."
    @State private var searching = false
    @State private var selectingConfiguration = false
    @State private var configurationStatus: String?

    var body: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let pin {
                    Marker("Preview", coordinate: pin).tint(.indigo)
                }
            }
            .task {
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
                    TextField("Search for a place", text: $query)
                        .submitLabel(.search)
                        .onSubmit { search() }
                    Button("Search") { search() }
                }
                .disabled(searching)
                .padding().background(.regularMaterial, in: Capsule()).padding()
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Waymark · Map preview").font(.headline)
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
                    Button("Import WireGuard Config", systemImage: "doc.badge.plus") {
                        selectingConfiguration = true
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
        .fileImporter(
            isPresented: $selectingConfiguration,
            allowedContentTypes: [UTType(filenameExtension: "conf") ?? .data, .plainText],
            onCompletion: importConfiguration
        )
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
            configurationStatus = "Profile read · \(peerCount) peer(s) · VPN setup happens in WireGuard."
        } catch {
            configurationStatus = "Couldn’t read the selected profile."
        }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !searching else { return }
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
