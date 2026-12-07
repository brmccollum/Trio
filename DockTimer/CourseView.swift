import CoreLocation
import MapKit
import SwiftUI

struct CourseView: View {
    @AppStorage("course") private var course = Course()
    @StateObject private var location = LocationTracker()
    @State private var placing: Placing?
    @State private var message: String?
    @State private var showCamera = false
    /// The buoy to drive to (index into the course's buoys).
    @State private var target = 0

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
            if !course.buoys.isEmpty {
                Section {
                    driveTo
                } header: {
                    Text("Drive to a buoy")
                } footer: {
                    Text("The arrow points to the buoy from the way you are going (GPS, once you move faster than a walk) or the way the top of the phone points when you are still. Up means straight ahead.")
                }
            }
            Section("Where you are") { distances }
            Section {
                Button { showCamera = true } label: {
                    Label("View course in camera", systemImage: "camera.viewfinder")
                }
                .disabled(!course.hasMarks)
            } footer: {
                Text("Place a mark to try the camera view. GPS and compass errors can shift the overlay by several metres.")
            }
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
                    Button("Remove the last buoy", role: .destructive) {
                        course.buoys.removeLast()
                        target = min(target, max(0, course.buoys.count - 1))
                    }
                }
                Button("Clear the whole course", role: .destructive) { course = Course(); target = 0 }
            }
            Section {
                ShareLink(item: "Dock Timer course (paste into Labs > Course): \(course.shareCode)") {
                    Label("Share this course", systemImage: "square.and.arrow.up")
                }
                Button {
                    let text = UIPasteboard.general.string ?? ""
                    let pasted = Course.marks(fromCoordinates: text)
                    if let loaded = Course.from(code: text) {
                        course = loaded
                        target = 0
                        message = "Course loaded."
                    } else if !pasted.isEmpty {
                        course.buoys.append(contentsOf: pasted)
                        message = "Added \(pasted.count) buoy\(pasted.count == 1 ? "" : "s") from the coordinates on the clipboard."
                    } else {
                        message = "No course code or coordinates found on the clipboard."
                    }
                } label: {
                    Label("Load a course or coordinates from the clipboard", systemImage: "doc.on.clipboard")
                }
                if let message { Text(message).font(.footnote).foregroundColor(.secondary) }
            } header: {
                Text("Share")
            } footer: {
                Text("Share sends a code; whoever receives it copies the message and taps Load to see the same lines and buoys. Load also takes plain GPS coordinates copied from another map, one buoy per line, latitude first: 47.33914, -122.58457.")
            }
        }
        .navigationTitle("Course")
        .fullScreenCover(isPresented: $showCamera) {
            CourseCameraView(course: course)
        }
        .onAppear { location.start() }
        .onDisappear { location.stop() }
    }

    @ViewBuilder
    private var mapView: some View {
        if #available(iOS 17.0, *) {
            MapReader { proxy in
                // With marks placed, open on the whole course and you; with none, on you.
                Map(initialPosition: course.hasMarks ? .automatic : .userLocation(fallback: .automatic)) {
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
                // Rebuilt when the first marks arrive (a loaded course), so it opens on them.
                .id(course.hasMarks)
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
            if !course.hasMarks {
                Text("No marks yet. Pick what to place below.").foregroundColor(.secondary)
            }
        } else {
            ProgressView("Finding you…")
        }
    }

    @ViewBuilder
    private var driveTo: some View {
        let index = min(target, course.buoys.count - 1)
        let buoy = course.buoys[index]
        Picker("Buoy", selection: $target) {
            ForEach(course.buoys.indices, id: \.self) { Text("Buoy \($0 + 1)").tag($0) }
        }
        .pickerStyle(.segmented)
        if let here = location.last {
            let me = Course.Mark(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude)
            let metres = here.distance(from: buoy.location)
            let bearing = CourseMath.bearing(from: me, to: buoy)
            HStack(spacing: 18) {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 64))
                    .foregroundColor(location.facing == nil ? .secondary : .orange)
                    .rotationEffect(.degrees(bearing - (location.facing ?? 0)))
                    .frame(width: 90, height: 90)
                VStack(alignment: .leading, spacing: 2) {
                    Text(metres >= 1000 ? String(format: "%.2f km", metres / 1000) : String(format: "%.0f m", metres))
                        .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text(String(format: "%.0f° %@   ±%.0f m", bearing, CourseMath.compassWord(bearing), here.horizontalAccuracy))
                        .font(.headline.monospacedDigit()).foregroundColor(.secondary)
                    if location.facing == nil {
                        Text("No compass yet: the arrow shows north up.").font(.footnote).foregroundColor(.secondary)
                    } else if metres <= max(5, here.horizontalAccuracy) {
                        Text("You are on it, within GPS error.").font(.footnote.weight(.semibold)).foregroundColor(.green)
                    }
                }
            }
            .padding(.vertical, 4)
            Text(String(format: "%.5f, %.5f", buoy.latitude, buoy.longitude))
                .font(.footnote.monospacedDigit()).foregroundColor(.secondary)
                .textSelection(.enabled)
        } else if location.denied {
            Text("Location is off for Dock Timer. Turn it on in Settings.").foregroundColor(.red)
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
