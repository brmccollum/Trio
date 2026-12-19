import CoreLocation
import MapKit
import SwiftUI

struct CourseView: View {
    @AppStorage("course") private var course = Course()
    @StateObject private var location = LocationTracker()
    @State private var placing: Placing?
    @State private var message: String?
    @State private var showCamera = false
    @AppStorage("courseOnTimer") private var courseOnTimer = true
    /// The buoy to drive to (index into the course's buoys).
    @State private var target = 0
    @State private var mapLink = ""
    @State private var fetching = false
    /// Markers found on a map link, waiting for the coach to pick which are buoys.
    @State private var found: [MapLink.Found] = []
    @State private var picking = false
    /// Bumped to make the map show the whole course again (after a load, or on the button).
    @State private var reframe = 0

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
                if course.hasMarks {
                    Button { reframe += 1 } label: { Label("Show the whole course", systemImage: "arrow.up.left.and.arrow.down.right") }
                }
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
            Section {
                TextField("Paste a SARTopo or CalTopo map link", text: $mapLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit { fetchLink(mapLink) }
                Button {
                    // An empty box means: use whatever link is on the clipboard.
                    fetchLink(mapLink.trimmingCharacters(in: .whitespaces).isEmpty ? (UIPasteboard.general.string ?? "") : mapLink)
                } label: {
                    HStack {
                        Label("Get the buoys from this map", systemImage: "arrow.down.circle.fill").font(.headline)
                        if fetching { Spacer(); ProgressView() }
                    }
                }
                .disabled(fetching)
            } header: {
                Text("Buoys from a map link")
            } footer: {
                Text("Paste the link a teammate shared (like sartopo.com/m/ABC123), or copy it and just tap the button. You then pick which of the map's markers are your buoys. Needs the internet.")
            }
            if !course.buoys.isEmpty {
                Section("Your buoys (swipe one to remove it)") {
                    ForEach(course.buoys.indices, id: \.self) { index in
                        HStack {
                            Text(buoyName(index))
                            Spacer()
                            Text(String(format: "%.5f, %.5f", course.buoys[index].latitude, course.buoys[index].longitude))
                                .font(.footnote.monospacedDigit()).foregroundColor(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        course.buoys.remove(atOffsets: offsets)
                        target = min(target, max(0, course.buoys.count - 1))
                    }
                    if !course.legs.isEmpty {
                        let lengths = course.legs.map { $0.from.location.distance(from: $0.to.location) }
                        ForEach(Array(course.legs.enumerated()), id: \.offset) { index, _ in
                            let next = (index + 1) % course.buoys.count
                            HStack {
                                Text("\(buoyName(index)) to \(buoyName(next))").foregroundColor(.secondary)
                                Spacer()
                                Text(String(format: "%.0f m", lengths[index])).font(.subheadline.monospacedDigit())
                            }
                        }
                        HStack {
                            Text(course.buoys.count >= 3 ? "One lap" : "Length").font(.headline)
                            Spacer()
                            Text(String(format: "%.0f m", lengths.reduce(0, +))).font(.headline.monospacedDigit())
                        }
                    }
                    Button("Remove all buoys", role: .destructive) { course.buoys = []; target = 0 }
                }
            }
            Section("Where you are") { distances }
            Section {
                Toggle("Show the course on the timer's Video screen", isOn: $courseOnTimer)
            } footer: {
                Text("In Video mode the buoys, their names and distances, and the dotted course lines are drawn over the timer's camera. A buoy out of the picture shows at the edge with an arrow for which way to turn. Placed by GPS and compass: a guide, a few metres off.")
            }
            Section {
                Button { showCamera = true } label: {
                    Label("View course in camera", systemImage: "camera.viewfinder")
                }
                .disabled(!course.hasMarks)
            } footer: {
                Text("Shows the buoys with their names and a dotted yellow line along the whole course, laid over the water. GPS and compass errors can shift it by several metres.")
            }
            Section {
                Button("Start a line here (my GPS position)") {
                    guard let here = location.last else { return }
                    course.lineA = Course.Mark(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude)
                    course.lineB = nil
                    courseOnTimer = true
                }
                .disabled(location.last == nil)
                if let a = course.lineA {
                    if let b = course.lineB {
                        let bearing = CourseMath.bearing(from: a, to: b)
                        Text(String(format: "Line: %.0f m long, heading %.0f° (%@)", a.location.distance(from: b.location),
                                    bearing, CourseMath.compassWord(bearing)))
                    } else {
                        Text("Line started. Now go to the timer's Video screen and drag the blue dot to where the line should end.")
                            .foregroundColor(.secondary)
                    }
                    Button("Remove the line", role: .destructive) {
                        course.lineA = nil
                        course.lineB = nil
                    }
                }
            } header: {
                Text("A line you can drag")
            } footer: {
                Text("Stand where the line should start and tap the button. Then, on the timer's Video screen (not during a race), a blue line runs from that spot across the water: drag the blue dot at its far end to put it where you want. It stays there as you move or turn the phone. A guide to look at only: it changes no times. Placed by GPS and the compass, so expect it to be a few metres off.")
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
                        reframe += 1
                        message = "Course loaded."
                    } else if MapLink.mapAddress(in: text) != nil {
                        fetchLink(text)
                    } else if !pasted.isEmpty {
                        course.buoys.append(contentsOf: pasted)
                        reframe += 1
                        message = "Added \(pasted.count) buoy\(pasted.count == 1 ? "" : "s") from the coordinates on the clipboard."
                    } else {
                        message = "Nothing to load: the clipboard has no Dock Timer course code, map link or GPS coordinates on it. Copy one first, then tap this again."
                    }
                } label: {
                    Label("Load a course or coordinates from the clipboard", systemImage: "doc.on.clipboard")
                }
            } header: {
                Text("Share")
            } footer: {
                Text("Share sends a code; whoever receives it copies the message and taps Load to see the same lines and buoys. Load also takes plain GPS coordinates copied from another map, one buoy per line, latitude first: 47.33914, -122.58457.")
            }
        }
        .navigationTitle("Course")
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                List {
                    Section {
                        ForEach($found) { $item in
                            Button {
                                item.picked.toggle()
                            } label: {
                                HStack {
                                    Image(systemName: item.picked ? "checkmark.circle.fill" : "circle")
                                        .font(.title3).foregroundColor(item.picked ? .orange : .secondary)
                                    VStack(alignment: .leading) {
                                        Text(item.title).foregroundColor(.primary)
                                        Text(String(format: "%.5f, %.5f", item.mark.latitude, item.mark.longitude))
                                            .font(.footnote.monospacedDigit()).foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Markers on that map")
                    } footer: {
                        Text("Ticked markers become buoys, in this order.")
                    }
                    let picked = found.filter(\.picked).map(\.mark)
                    Section {
                        Button {
                            course.buoys = picked
                            target = 0
                            picking = false
                            reframe += 1
                        } label: {
                            Text("Replace my buoys with these \(picked.count)").font(.headline)
                        }
                        if !course.buoys.isEmpty {
                            Button("Add these \(picked.count) to the \(course.buoys.count) I have") {
                                course.buoys.append(contentsOf: picked)
                                picking = false
                                reframe += 1
                            }
                        }
                    }
                    .disabled(picked.isEmpty)
                }
                .navigationTitle("Pick the buoys")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picking = false } }
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CourseCameraView(course: course)
        }
        .onAppear { location.start() }
        .onDisappear { location.stop() }
    }

    @ViewBuilder
    private var mapView: some View {
        if #available(iOS 17.0, *) {
            CourseMap(course: course, reframe: reframe) { coordinate in
                guard let placing else { return }
                place(placing, at: coordinate)
            }
        } else {
            Text("The map needs iOS 17 or later.").foregroundColor(.secondary)
        }
    }

    private func buoyName(_ index: Int) -> String {
        guard course.buoys.indices.contains(index) else { return "Buoy" }
        return course.buoys[index].name ?? "Buoy \(index + 1)"
    }

    private func fetchLink(_ text: String) {
        guard let address = MapLink.mapAddress(in: text) else {
            message = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Paste the map link into the box first (or copy it, then tap the button)."
                : "That is not a SARTopo or CalTopo map link. It should look like sartopo.com/m/ABC123."
            return
        }
        fetching = true
        Task { @MainActor in
            defer { fetching = false }
            do {
                let markers = try await MapLink.fetch(host: address.host, id: address.id)
                if markers.isEmpty {
                    message = "That map has no markers on it (or it is not shared by link)."
                } else {
                    found = markers
                    picking = true
                }
            } catch {
                message = "Could not reach the map: \(error.localizedDescription)"
            }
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
                row(buoyName(i), String(format: "%.1f m away", here.distance(from: buoy.location)), error: error)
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
            ForEach(course.buoys.indices, id: \.self) { Text(buoyName($0)).tag($0) }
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

/// The satellite map with the course on it. Opens on the whole course when there is one, else on you.
@available(iOS 17.0, *)
private struct CourseMap: View {
    let course: Course
    let reframe: Int
    let tapped: (CLLocationCoordinate2D) -> Void
    @State private var position: MapCameraPosition

    init(course: Course, reframe: Int, tapped: @escaping (CLLocationCoordinate2D) -> Void) {
        self.course = course
        self.reframe = reframe
        self.tapped = tapped
        _position = State(initialValue: Self.region(of: course).map { .region($0) } ?? .userLocation(fallback: .automatic))
    }

    var body: some View {
        MapReader { proxy in
            Map(position: $position) {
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
                ForEach(Array(course.legs.enumerated()), id: \.offset) { _, leg in
                    MapPolyline(coordinates: [leg.from.coordinate, leg.to.coordinate])
                        .stroke(.yellow, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                }
                ForEach(Array(course.buoys.enumerated()), id: \.offset) { i, buoy in
                    Annotation(buoy.name ?? "Buoy \(i + 1)", coordinate: buoy.coordinate) { dot(.orange) }
                }
            }
            .mapStyle(.hybrid)
            .onTapGesture { point in
                guard let coordinate = proxy.convert(point, from: .local) else { return }
                tapped(coordinate)
            }
        }
        .onChange(of: reframe) { _, _ in
            if let region = Self.region(of: course) { withAnimation { position = .region(region) } }
        }
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2))
    }

    /// Every mark in view with some room around them.
    private static func region(of course: Course) -> MKCoordinateRegion? {
        let marks = [course.startA, course.startB, course.finishA, course.finishB].compactMap { $0 } + course.buoys
        guard let first = marks.first else { return nil }
        var south = first.latitude, north = first.latitude, west = first.longitude, east = first.longitude
        for mark in marks {
            south = min(south, mark.latitude); north = max(north, mark.latitude)
            west = min(west, mark.longitude); east = max(east, mark.longitude)
        }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(0.002, (north - south) * 1.6),
                                   longitudeDelta: max(0.002, (east - west) * 1.6)))
    }
}
