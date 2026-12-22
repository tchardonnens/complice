import MapKit
import SwiftUI

/// A still map around a location, with its pin: the sender's initial for where someone is (in a
/// pulsing ring while it's live), a red pin for a picked place.
struct LocationMap: View {
    let location: Location
    let from: String
    let live: Bool

    var body: some View {
        Map(position: .constant(Self.camera(location, span: 600)), interactionModes: []) {
            Self.pin(location: location, from: from, live: live)
        }
    }

    static func coordinate(_ location: Location) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude)
    }

    static func camera(_ location: Location, span: CLLocationDistance) -> MapCameraPosition {
        .region(MKCoordinateRegion(center: coordinate(location), latitudinalMeters: span, longitudinalMeters: span))
    }

    @MapContentBuilder
    static func pin(location: Location, from: String, live: Bool) -> some MapContent {
        if let name = location.name {
            Marker(name, coordinate: coordinate(location))
        } else {
            Annotation(from, coordinate: coordinate(location), anchor: .center) {
                PersonPin(initial: String(from.prefix(1)).uppercased(), live: live)
            }
            .annotationTitles(.hidden)
        }
    }
}

/// Someone on the map: their initial in a white disc, with a ring that pulses while they're live.
private struct PersonPin: View {
    let initial: String
    let live: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            if live {
                Circle()
                    .fill(Color.blue.opacity(0.25))
                    .frame(width: 56, height: 56)
                    .scaleEffect(pulse ? 1 : 0.6)
                    .opacity(pulse ? 0 : 1)
                    .onAppear {
                        withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulse = true }
                    }
            }
            Circle()
                .fill(.white)
                .frame(width: 34, height: 34)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            Text(initial)
                .font(.headline)
                .foregroundStyle(.black)
        }
        .frame(width: 56, height: 56)
    }
}
