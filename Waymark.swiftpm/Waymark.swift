import SwiftUI
import MapKit
import CoreLocation
import UniformTypeIdentifiers
import CoreTransferable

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
                            ShareLink(
                                item: TestLocation(coordinate: pin),
                                preview: SharePreview("Waymark Test Location.gpx")
                            ) {
                                Label("Export GPX", systemImage: "square.and.arrow.up")
                            }
                            Spacer()
                            Button("Clear pin") { self.pin = nil }
                        }
                    }
                    Text(message).font(.callout)
                    Text("Load the exported GPX in Xcode to simulate this pin.").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22)).padding()
            }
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

private struct TestLocation: Transferable {
    let coordinate: CLLocationCoordinate2D

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .xml) { location in
            let latitude = location.coordinate.latitude
            let longitude = location.coordinate.longitude
            let gpx = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gpx version="1.1" creator="Waymark" xmlns="http://www.topografix.com/GPX/1/1">
              <wpt lat="\(latitude)" lon="\(longitude)">
                <name>Waymark Test Location</name>
              </wpt>
            </gpx>
            """
            return Data(gpx.utf8)
        }
        .suggestedFileName("Waymark-Test-Location.gpx")
    }
}
