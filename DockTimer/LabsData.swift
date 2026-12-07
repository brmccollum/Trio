import AVFoundation
import CoreLocation
import SwiftUI

/// Where the phone is, for tagging races and videos (Labs).
@MainActor
final class LocationTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var last: CLLocation?
    @Published private(set) var denied = false
    /// Where the top of the phone points, degrees from true north (compass), when known.
    @Published private(set) var heading: Double?
    private let manager = CLLocationManager()
    private var running = false

    /// The direction of travel when moving faster than a slow walk (GPS), otherwise where the phone points.
    var facing: Double? {
        if let last, last.speed > 1.5, last.course >= 0 { return last.course }
        return heading
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func start() {
        guard !running else { return }
        running = true
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        manager.headingFilter = 2
        manager.startUpdatingHeading()
    }

    func stop() {
        running = false
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let value = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in self.heading = value }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            // Keep the better fix unless the old one is stale (2 s: a chase boat moves).
            if let last = self.last, last.horizontalAccuracy < location.horizontalAccuracy,
               location.timestamp.timeIntervalSince(last.timestamp) < 2 { return }
            self.last = location
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.denied = status == .denied || status == .restricted }
    }
}

/// The internet-set clock for tagging (Labs). Falls back to the phone's own clock, and says which.
@MainActor
final class ClockSync: ObservableObject {
    @Published private(set) var synced: TimeSync.Result?
    private var loop: Task<Void, Never>?

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                if let result = await TimeSync.measure() { self?.synced = result }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Unix time = continuous clock + this.
    var offset: Double { synced?.offset ?? (Date().timeIntervalSince1970 - Clock.continuous()) }

    var source: String {
        if let synced { return String(format: "internet time (±%.0f ms)", synced.uncertainty * 1000) }
        return "phone clock"
    }
}

/// What gets written into videos and the results file for uploading (Labs).
enum RaceExport {
    static func iso(_ unix: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: unix))
    }

    private static func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /// Standard video tags (place, time, app) plus Dock Timer's own details as JSON.
    static func videoMetadata(location: CLLocation?, created: Double, details: [String: Any]) -> [AVMetadataItem] {
        var items = [
            item(.quickTimeMetadataCreationDate, iso(created)),
            item(.quickTimeMetadataSoftware, "Dock Timer"),
        ]
        if let location {
            items.append(item(.quickTimeMetadataLocationISO6709, String(
                format: "%+08.4f%+09.4f%+.1f/", location.coordinate.latitude, location.coordinate.longitude,
                location.altitude)))
        }
        if let data = try? JSONSerialization.data(withJSONObject: details, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            items.append(item(AVMetadataItem.identifier(forKey: "com.docktimer.race", keySpace: .quickTimeMetadata)!, json))
            items.append(item(.quickTimeMetadataDescription, "Dock Timer race video. Details in com.docktimer.race."))
        }
        return items
    }

    /// Everything about a race, for an upload or another program to read.
    static func details(_ race: Race) -> [String: Any] {
        var out: [String: Any] = [
            "app": "Dock Timer",
            "format": 1,
            "raceID": race.id.uuidString,
            "startedAt": iso(race.startedAt.timeIntervalSince1970),
            "finishes": race.splits.enumerated().map { index, split -> [String: Any] in
                var finish: [String: Any] = ["place": index + 1, "seconds": (split * 1000).rounded() / 1000]
                if let start = race.startUTC { finish["clockTime"] = iso(start + split) }
                if let names = race.names, index < names.count, !names[index].isEmpty { finish["name"] = names[index] }
                return finish
            },
        ]
        if let start = race.soundStart { out["soundStartsAtRaceSeconds"] = (start * 1000).rounded() / 1000 }
        if let title = race.title { out["title"] = title }
        if let racers = race.racers { out["racers"] = racers }
        if let heard = race.heardNotes { out["heard"] = heard }
        if let start = race.startUTC { out["startTime"] = iso(start) }
        if let course = race.course {
            out["course"] = ["metres": (course.metres * 10).rounded() / 10, "giveOrTakeMetres": (course.error * 10).rounded() / 10,
                             "startLine": ["latitude": race.startLineLatitude!, "longitude": race.startLineLongitude!]]
        }
        if let source = race.clockSource { out["clockSource"] = source }
        if let lat = race.latitude, let lon = race.longitude {
            var place: [String: Any] = ["latitude": lat, "longitude": lon]
            if let accuracy = race.locationAccuracy { place["accuracyMetres"] = (accuracy * 10).rounded() / 10 }
            if let altitude = race.altitude { place["altitudeMetres"] = (altitude * 10).rounded() / 10 }
            out["location"] = place
        }
        var start: [String: Any] = [:]
        if race.linkedStart == true { start["source"] = "starter phone" }
        if race.heardGo == true { start["source"] = "radio go" }
        if let adjust = race.startAdjust, adjust != 0 { start["handAdjustSeconds"] = adjust }
        if !start.isEmpty { out["start"] = start }
        if let video = race.video {
            var v: [String: Any] = ["file": video]
            if let first = race.videoStart {
                v["firstFrameRaceSeconds"] = first
                if let start = race.startUTC { v["firstFrameClockTime"] = iso(start + first) }
            }
            if let line = race.line { v["finishLine"] = ["x1": line.x1, "y1": line.y1, "x2": line.x2, "y2": line.y2] }
            out["video"] = v
        }
        return out
    }

    /// Writes the results file next to nothing else; returns its URL in the temporary folder.
    static func resultsFile(_ race: Race) -> URL? {
        let name = "Dock Timer \(race.startedAt.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name.replacingOccurrences(of: ":", with: ""))
        guard let data = try? JSONSerialization.data(withJSONObject: details(race), options: [.prettyPrinted, .sortedKeys]),
              (try? data.write(to: url)) != nil else { return nil }
        return url
    }
}

// MARK: - Labs screens

/// Shares a race video together with its results file, for uploading to another platform.
struct UploadPackageList: View {
    @ObservedObject var timer: RaceTimer
    @State private var sharing: [URL]?

    var body: some View {
        let races = ((timer.current.map { [$0] } ?? []) + timer.history).filter { !$0.splits.isEmpty || $0.video != nil }
        List(races) { race in
            Button {
                var items: [URL] = []
                if let url = RaceExport.resultsFile(race) { items.append(url) }
                if let video = race.video { items.append(Store.videoURL(video)) }
                sharing = items
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(race.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                    Text([race.video != nil ? "video" : nil, "\(race.splits.count) finishes",
                          race.latitude != nil ? "GPS" : nil, race.startUTC != nil ? (race.clockSource ?? "") : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundColor(.secondary)
                }
            }
            .foregroundColor(.primary)
        }
        .navigationTitle("Share for upload")
        .sheet(isPresented: Binding(get: { sharing != nil }, set: { if !$0 { sharing = nil } })) {
            ActivityView(items: sharing ?? [])
        }
        .safeAreaInset(edge: .top) {
            Text("Shares the race video with a results file (start time, every finish with its clock time, names, GPS). Races timed with GPS tagging on have the most detail.")
                .font(.footnote).foregroundColor(.secondary).padding()
        }
    }
}

/// Mark two spots and get the distance between them by GPS.
struct DistanceView: View {
    @StateObject private var location = LocationTracker()
    @State private var pointA: CLLocation?
    @State private var pointB: CLLocation?

    var body: some View {
        List {
            Section {
                Text("Stand at the first spot and tap Mark A. Walk (or paddle) to the second spot and tap Mark B. Wait for the accuracy to settle before marking; GPS is usually good to a few metres in the open.")
                    .font(.footnote).foregroundColor(.secondary)
            }
            Section("Here") {
                if location.denied {
                    Text("Location is off for Dock Timer. Turn it on in Settings.").foregroundColor(.red)
                } else if let here = location.last {
                    Text(String(format: "%.6f, %.6f", here.coordinate.latitude, here.coordinate.longitude))
                        .font(.body.monospacedDigit())
                    Text(String(format: "accuracy ±%.0f m", here.horizontalAccuracy))
                        .foregroundColor(here.horizontalAccuracy <= 5 ? .green : .orange)
                    if let pointA, pointB == nil {
                        Text(String(format: "%.1f m from A", here.distance(from: pointA)))
                            .font(.title2.weight(.bold).monospacedDigit())
                    }
                } else {
                    ProgressView("Finding you…")
                }
            }
            Section {
                Button(pointA == nil ? "Mark A" : "Mark A again") { pointA = location.last; pointB = nil }
                    .disabled(location.last == nil)
                Button("Mark B") { pointB = location.last }
                    .disabled(location.last == nil || pointA == nil)
            }
            if let pointA, let pointB {
                Section("Distance") {
                    Text(String(format: "%.1f m", pointB.distance(from: pointA)))
                        .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                    let error = (pointA.horizontalAccuracy * pointA.horizontalAccuracy
                                 + pointB.horizontalAccuracy * pointB.horizontalAccuracy).squareRoot()
                    Text(String(format: "give or take about %.0f m", error)).foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Measure distance")
        .onAppear { location.start() }
        .onDisappear { location.stop() }
    }
}

extension Race {
    /// Labs: start phone to finish phone by GPS, with how far off it could be.
    var course: (metres: Double, error: Double)? {
        guard let a = startLineLatitude, let b = startLineLongitude, let c = latitude, let d = longitude else { return nil }
        let start = CLLocation(latitude: a, longitude: b), finish = CLLocation(latitude: c, longitude: d)
        let startError: Double = startLineAccuracy ?? 10
        let finishError: Double = locationAccuracy ?? 10
        let error = (startError * startError + finishError * finishError).squareRoot()
        return (finish.distance(from: start), error)
    }
}
