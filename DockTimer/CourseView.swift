import CoreLocation
import MapKit
import SwiftUI

/// Labs: a virtual course (start line, finish line, buoys) placed by GPS, shared by code, and shown on a
/// map with live distances. GPS is a few metres off, so this is for setting up and lining up, not judging.
struct Course: Codable, Equatable, RawRepresentable {
    struct Mark: Codable, Equatable {
        var latitude: Double
        var longitude: Double
        var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    var startA: Mark?
    var startB: Mark?
    var finishA: Mark?
    var finishB: Mark?
    var buoys: [Mark] = []

    init() {}

    init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8), let course = try? JSONDecoder().decode(Course.self, from: data) else {
            return nil
        }
        self = course
    }

    var rawValue: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// A short text anyone can paste into Dock Timer to load the same course.
    var shareCode: String { "DTCOURSE1:" + Data(rawValue.utf8).base64EncodedString() }

    static func from(code text: String) -> Course? {
        guard let range = text.range(of: "DTCOURSE1:") else { return nil }
        let code = text[range.upperBound...].prefix { !$0.isWhitespace }
        guard let data = Data(base64Encoded: String(code)), let raw = String(data: data, encoding: .utf8) else { return nil }
        return Course(rawValue: raw)
    }

    var startMid: Mark? { mid(startA, startB) }
    var finishMid: Mark? { mid(finishA, finishB) }

    private func mid(_ a: Mark?, _ b: Mark?) -> Mark? {
        guard let a, let b else { return nil }
        return Mark(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
    }
}

/// Flat-earth geometry around a point: fine over a regatta course.
enum CourseMath {
    /// Metres east and north of `origin`.
    static func local(_ p: Course.Mark, from origin: Course.Mark) -> (x: Double, y: Double) {
        let r = 6_371_000.0
        let x = (p.longitude - origin.longitude) * .pi / 180 * r * cos(origin.latitude * .pi / 180)
        let y = (p.latitude - origin.latitude) * .pi / 180 * r
        return (x, y)
    }

    /// Distance from `p` to the line through a and b (signed: positive on the same side as `reference`).
    static func distance(from p: Course.Mark, toLine a: Course.Mark, _ b: Course.Mark, reference: Course.Mark?) -> Double {
        let bb = local(b, from: a), pp = local(p, from: a)
        let length = max(0.01, (bb.x * bb.x + bb.y * bb.y).squareRoot())
        let side = (bb.x * pp.y - bb.y * pp.x) / length
        guard let reference else { return abs(side) }
        let rr = local(reference, from: a)
        let refSide = bb.x * rr.y - bb.y * rr.x
        return refSide >= 0 ? side : -side
    }
}

struct CourseView: View {
    @AppStorage("course") private var course = Course()
    @StateObject private var location = LocationTracker()
    @State private var placing: Placing?
    @State private var importText = ""
    @State private var message: String?

    enum Placing: String, CaseIterable, Identifiable {
        case startA = "Start line, end A", startB = "Start line, end B"
        case finishA = "Finish line, end A", finishB = "Finish line, end B"
        case buoy = "A buoy"
        var id: String { rawValue }
    }

    var body: some View {
        List {
            Section {
                mapView
                    .frame(height: 300)
                    .listRowInsets(EdgeInsets())
            } footer: {
                Text(placing == nil ? "Your position is the blue dot. GPS is usually good to a few metres in the open: use this to set up and line up, not to judge a start or finish."
                                    : "Tap the map to place \(placing!.rawValue.lowercased()), or use Here below.")
            }
            Section("Where you are") { distances }
            Section("Place marks") {
                Picker("Placing", selection: $placing) {
                    Text("Nothing (look only)").tag(Placing?.none)
                    ForEach(Placing.allCases) { Text($0.rawValue).tag(Placing?.some($0)) }
                }
                if let placing {
                    Button("Put \(placing.rawValue.lowercased()) here (my GPS position)") {
                        guard let here = location.last else { return }
                        place(placing, at: here.coordinate)
                    }
                    .disabled(location.last == nil)
                    if let here = location.last {
                        Text(String(format: "Your position is good to about ±%.0f m right now.", here.horizontalAccuracy))
                            .font(.footnote).foregroundColor(here.horizontalAccuracy <= 5 ? .green : .orange)
                    }
                }
                if !course.buoys.isEmpty {
                    Button("Remove the last buoy", role: .destructive) { course.buoys.removeLast() }
                }
                Button("Clear the whole course", role: .destructive) { course = Course() }
            }
            Section {
                ShareLink(item: "Dock Timer course (paste into Labs > Course): \(course.shareCode)") {
                    Label("Share this course", systemImage: "square.and.arrow.up")
                }
                Button {
                    let text = UIPasteboard.general.string ?? ""
                    if let loaded = Course.from(code: text) {
                        course = loaded
                        message = "Course loaded."
                    } else {
                        message = "No Dock Timer course code found on the clipboard."
                    }
                } label: {
                    Label("Load a course from the clipboard", systemImage: "doc.on.clipboard")
                }
                if let message { Text(message).font(.footnote).foregroundColor(.secondary) }
            } header: {
                Text("Share")
            } footer: {
                Text("Share sends a code; whoever receives it copies the message and taps Load to see the same lines and buoys.")
            }
        }
        .navigationTitle("Course")
        .onAppear { location.start() }
        .onDisappear { location.stop() }
    }

    @ViewBuilder
    private var mapView: some View {
        if #available(iOS 17.0, *) {
            MapReader { proxy in
                Map(initialPosition: .userLocation(fallback: .automatic)) {
                    UserAnnotation()
                    if let a = course.startA, let b = course.startB {
                        MapPolyline(coordinates: [a.coordinate, b.coordinate]).stroke(.green, lineWidth: 4)
                    }
                    if let a = course.finishA, let b = course.finishB {
                        MapPolyline(coordinates: [a.coordinate, b.coordinate]).stroke(Neon.line, lineWidth: 4)
                    }
                    ForEach(Array([course.startA, course.startB].enumerated()), id: \.offset) { i, mark in
                        if let mark { Annotation("Start \(i == 0 ? "A" : "B")", coordinate: mark.coordinate) { dot(.green) } }
                    }
                    ForEach(Array([course.finishA, course.finishB].enumerated()), id: \.offset) { i, mark in
                        if let mark { Annotation("Finish \(i == 0 ? "A" : "B")", coordinate: mark.coordinate) { dot(Neon.line) } }
                    }
                    ForEach(Array(course.buoys.enumerated()), id: \.offset) { i, buoy in
                        Annotation("Buoy \(i + 1)", coordinate: buoy.coordinate) { dot(.orange) }
                    }
                }
                .mapStyle(.hybrid)
                .onTapGesture { point in
                    guard let placing, let coordinate = proxy.convert(point, from: .local) else { return }
                    place(placing, at: coordinate)
                }
            }
        } else {
            Text("The map needs iOS 17 or later.").foregroundColor(.secondary)
        }
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2))
    }

    @ViewBuilder
    private var distances: some View {
        if location.denied {
            Text("Location is off for Dock Timer. Turn it on in Settings.").foregroundColor(.red)
        } else if let here = location.last {
            let me = Course.Mark(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude)
            let error = here.horizontalAccuracy
            if let a = course.startA, let b = course.startB {
                let d = CourseMath.distance(from: me, toLine: a, b, reference: course.finishMid)
                // Just over the line before a start is the warning; well past it, you're racing.
                let text = d < 0 ? String(format: "%.1f m behind", -d)
                    : d < 30 ? String(format: "%.1f m over the line", d) : String(format: "%.0f m past the start", d)
                row("Start line", text, error: error, warn: d >= 0 && d < 30 && course.finishMid != nil)
            }
            if let a = course.finishA, let b = course.finishB {
                let d = CourseMath.distance(from: me, toLine: a, b, reference: course.startMid)
                row("Finish line", d >= 0 ? String(format: "%.1f m to go", d) : String(format: "%.1f m past it", -d), error: error)
            }
            ForEach(Array(course.buoys.enumerated()), id: \.offset) { i, buoy in
                row("Buoy \(i + 1)", String(format: "%.1f m away", here.distance(from: buoy.location)), error: error)
            }
            if course.startA == nil && course.finishA == nil && course.buoys.isEmpty {
                Text("No marks yet. Pick what to place below.").foregroundColor(.secondary)
            }
        } else {
            ProgressView("Finding you…")
        }
    }

    private func row(_ title: String, _ value: String, error: Double, warn: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).font(.headline.monospacedDigit()).foregroundColor(warn ? .red : .primary)
            Text(String(format: "±%.0f", error)).font(.caption).foregroundColor(.secondary)
        }
    }

    private func place(_ what: Placing, at coordinate: CLLocationCoordinate2D) {
        let mark = Course.Mark(latitude: coordinate.latitude, longitude: coordinate.longitude)
        switch what {
        case .startA: course.startA = mark; placing = .startB
        case .startB: course.startB = mark; placing = nil
        case .finishA: course.finishA = mark; placing = .finishB
        case .finishB: course.finishB = mark; placing = nil
        case .buoy: course.buoys.append(mark)
        }
    }
}
