import Foundation
import Testing

@testable import Trio

/// Tests for "Sensor changes on the chart": which markers fall in the visible time range, the warm-up shade,
/// where the tags sit beside the pod tags and the workout chips, the switch, and what is reported.
@Suite("Sensor timeline tests") struct SensorTimelineTests {
    private static let base = Date(timeIntervalSince1970: 1_795_990_000)

    private func at(_ minutes: Double) -> Date { Self.base.addingTimeInterval(minutes * 60) }

    private static let tenAndAHalfDays = 10.5 * 24 * 60

    /// A G7-like session: 10 days and the 12-hour grace period, 25 minutes of warm-up.
    private func session(startedAt start: Double) -> SensorTimeline.Session {
        SensorTimeline.Session(
            start: at(start), ends: at(start + Self.tenAndAHalfDays), warmupEnds: at(start + 25)
        )
    }

    // MARK: - Markers

    @Test("The change is marked where the session began, when that is in view") func changed() {
        let markers = SensorTimeline.markers(session: session(startedAt: 90), windowStart: at(0), windowEnd: at(360))
        #expect(markers == [SensorTimeline.Marker(kind: .changed, date: at(90), fraction: 0.25)])
        #expect(markers.first?.kind.label == "SENSOR CHANGED")
    }

    @Test("The end is marked at the session's last moment, grace period included") func ends() {
        let started = 100 - Self.tenAndAHalfDays
        let markers = SensorTimeline.markers(session: session(startedAt: started), windowStart: at(0), windowEnd: at(400))
        #expect(markers == [SensorTimeline.Marker(kind: .ends, date: at(100), fraction: 0.25)])
        #expect(markers.first?.kind.label == "SENSOR ENDS")
    }

    @Test("Nothing without a session, outside the window, or for an empty window") func nothing() {
        #expect(SensorTimeline.markers(session: nil, windowStart: at(0), windowEnd: at(360)).isEmpty)
        #expect(SensorTimeline.markers(session: session(startedAt: -500), windowStart: at(0), windowEnd: at(360)).isEmpty)
        #expect(SensorTimeline.markers(session: session(startedAt: 500), windowStart: at(0), windowEnd: at(360)).isEmpty)
        #expect(SensorTimeline.markers(session: session(startedAt: 0), windowStart: at(0), windowEnd: at(0)).isEmpty)
        // The edges of the window count.
        #expect(SensorTimeline.markers(session: session(startedAt: 0), windowStart: at(0), windowEnd: at(360)).count == 1)
        #expect(SensorTimeline.markers(session: session(startedAt: 360), windowStart: at(0), windowEnd: at(360)).count == 1)
    }

    @Test("A session with no end, or an end before its start, marks only the change") func noEnd() {
        let open = SensorTimeline.Session(start: at(10))
        #expect(SensorTimeline.markers(session: open, windowStart: at(0), windowEnd: at(360)).map(\.kind) == [.changed])
        let broken = SensorTimeline.Session(start: at(10), ends: at(5))
        #expect(SensorTimeline.markers(session: broken, windowStart: at(0), windowEnd: at(360)).map(\.kind) == [.changed])
        let short = SensorTimeline.Session(start: at(10), ends: at(200))
        #expect(SensorTimeline.markers(session: short, windowStart: at(0), windowEnd: at(360)).map(\.kind) == [.changed, .ends])
    }

    // MARK: - Warm-up

    @Test("The warm-up is shaded from the start to its end, clipped to the window") func warmup() {
        #expect(
            SensorTimeline.warmup(session: session(startedAt: 90), windowStart: at(0), windowEnd: at(360))
                == 0.25 ... (115.0 / 360)
        )
        // Began before the window.
        #expect(
            SensorTimeline.warmup(session: session(startedAt: -10), windowStart: at(0), windowEnd: at(360))
                == 0 ... (15.0 / 360)
        )
        // Runs past the window's end.
        #expect(
            SensorTimeline.warmup(session: session(startedAt: 350), windowStart: at(0), windowEnd: at(360))
                == (350.0 / 360) ... 1
        )
        #expect(SensorTimeline.warmup(session: session(startedAt: -30), windowStart: at(0), windowEnd: at(360)) == nil)
        #expect(SensorTimeline.warmup(session: session(startedAt: 400), windowStart: at(0), windowEnd: at(360)) == nil)
        #expect(SensorTimeline.warmup(session: nil, windowStart: at(0), windowEnd: at(360)) == nil)
        #expect(SensorTimeline.warmup(
            session: SensorTimeline.Session(start: at(90)), windowStart: at(0), windowEnd: at(360)
        ) == nil)
        // Not believed: a warm-up of a day, or one that ends before it starts.
        #expect(SensorTimeline.warmup(
            session: SensorTimeline.Session(start: at(90), warmupEnds: at(90 + 24 * 60)), windowStart: at(0), windowEnd: at(360)
        ) == nil)
        #expect(SensorTimeline.warmup(
            session: SensorTimeline.Session(start: at(90), warmupEnds: at(80)), windowStart: at(0), windowEnd: at(360)
        ) == nil)
    }

    // MARK: - Tags

    private func marker(_ fraction: Double, _ kind: SensorTimeline.Kind = .changed) -> SensorTimeline.Marker {
        SensorTimeline.Marker(kind: kind, date: at(fraction * 360), fraction: fraction)
    }

    @Test("A tag sits to the right of its rule, to the left near the right edge, always inside the chart") func tagCenter() {
        #expect(SensorTimeline.tagCenter(ruleX: 100, width: 120, chartWidth: 400) == 166)
        #expect(SensorTimeline.tagCenter(ruleX: 390, width: 120, chartWidth: 400) == 324)
        #expect(SensorTimeline.tagCenter(ruleX: 0, width: 120, chartWidth: 400) == 66)
        // Left of the rule would leave the chart: pulled back in.
        #expect(SensorTimeline.tagCenter(ruleX: 40, width: 120, chartWidth: 150) == 64)
        for x in stride(from: 0.0, through: 400, by: 10) {
            let center = SensorTimeline.tagCenter(ruleX: x, width: 120, chartWidth: 400)
            #expect(center - 60 >= 4 && center + 60 <= 396, "\(x)")
        }
    }

    @Test("A sensor tag steps under a pod tag, and two sensor tags that meet take two rows") func tagRows() {
        let free = SensorTimeline.tagPlaces(markers: [marker(0.25)], width: 120, chartWidth: 400)
        #expect(free == [SensorTimeline.TagPlace(center: 166, row: 0)])
        let underPod = SensorTimeline.tagPlaces(
            markers: [marker(0.25)], width: 120, chartWidth: 400, blockedTopRow: [200 ... 300]
        )
        #expect(underPod == [SensorTimeline.TagPlace(center: 166, row: 1)])
        let clearOfPod = SensorTimeline.tagPlaces(
            markers: [marker(0.25)], width: 120, chartWidth: 400, blockedTopRow: [240 ... 340]
        )
        #expect(clearOfPod.first?.row == 0)
        let pair = SensorTimeline.tagPlaces(markers: [marker(0.25), marker(0.3, .ends)], width: 120, chartWidth: 400)
        #expect(pair.map(\.row) == [0, 1])
        // More tags than rows: the last row takes the rest.
        let pile = SensorTimeline.tagPlaces(markers: Array(repeating: marker(0.25), count: 5), width: 120, chartWidth: 400)
        #expect(pile.map(\.row) == [0, 1, 2, 2, 2])
        #expect(SensorTimeline.tagPlaces(markers: [], width: 120, chartWidth: 400).isEmpty)
    }

    @Test("A workout chip steps around a sensor tag on whichever row it took") func chipsAvoidSensorTags() {
        let places = SensorTimeline.tagPlaces(
            markers: [marker(0.25)], width: 120, chartWidth: 400, blockedTopRow: [200 ... 300]
        )
        let rows = SensorTimeline.takenRows(places, width: 120)
        #expect(rows == [[], [106 ... 226], []])

        let run = WorkoutMarkers.Item(
            id: UUID(), kind: .run, start: at(120), end: at(132), distanceKm: nil, averageHeartRate: nil
        )
        let bands = WorkoutMarkers.bands([run], windowStart: at(0), windowEnd: at(360))
        // The run's chip is centred on 140: the top row is taken by nothing there, the sensor tag is on row 1.
        let alone = WorkoutMarkers.chipPlaces(bands: bands, widths: [70], chartWidth: 400, blockedRows: rows)
        #expect(alone.first?.row == 0)
        // With a pod tag over it too, it goes to the third row, past the sensor tag.
        let crowded = WorkoutMarkers.chipPlaces(
            bands: bands, widths: [70], chartWidth: 400, blockedTopRow: [100 ... 200], blockedRows: rows
        )
        #expect(crowded.first?.row == 2)
        // No sensor tags: as before.
        #expect(
            WorkoutMarkers.chipPlaces(bands: bands, widths: [70], chartWidth: 400, blockedTopRow: [100 ... 200])
                .first?.row == 1
        )
    }

    // MARK: - Reporting

    @Test("A session is new when its start or end moved by more than five minutes") func isNew() {
        let first = session(startedAt: 0)
        #expect(SensorTimeline.isNew(first, comparedTo: nil))
        #expect(!SensorTimeline.isNew(first, comparedTo: first))
        // The start worked out again a few seconds off is the same sensor.
        #expect(!SensorTimeline.isNew(session(startedAt: 0.05), comparedTo: first))
        #expect(!SensorTimeline.isNew(session(startedAt: 5), comparedTo: first))
        #expect(SensorTimeline.isNew(session(startedAt: 5.1), comparedTo: first))
        #expect(SensorTimeline.isNew(SensorTimeline.Session(start: at(0)), comparedTo: first))
        // The warm-up is not reported and does not count.
        #expect(!SensorTimeline.isNew(
            SensorTimeline.Session(start: at(0), ends: at(Self.tenAndAHalfDays), warmupEnds: at(120)), comparedTo: first
        ))
    }

    @Test("The session is stored once per sensor and kept when the CGM reports none") func store() throws {
        let name = "SensorTimelineTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SensorSessionStore.load(from: defaults) == nil)
        #expect(!SensorSessionStore.record(nil, in: defaults))
        #expect(SensorSessionStore.record(session(startedAt: 0), in: defaults))
        #expect(
            SensorSessionStore.load(from: defaults)
                == SensorTimeline.Session(start: at(0), ends: at(Self.tenAndAHalfDays))
        )
        #expect(!SensorSessionStore.record(session(startedAt: 0.05), in: defaults))
        #expect(SensorSessionStore.load(from: defaults)?.start == at(0))
        #expect(!SensorSessionStore.record(nil, in: defaults))
        #expect(SensorSessionStore.load(from: defaults)?.start == at(0))
        #expect(SensorSessionStore.record(session(startedAt: 14400), in: defaults))
        #expect(SensorSessionStore.load(from: defaults)?.start == at(14400))
        #expect(SensorSessionStore.record(SensorTimeline.Session(start: at(30000)), in: defaults))
        #expect(SensorSessionStore.load(from: defaults) == SensorTimeline.Session(start: at(30000)))
    }

    // MARK: - The switch

    @Test("The switch is on by default, off when stored off and off in safe mode") func addOnSwitch() throws {
        let name = "SensorTimelineTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = BaysylAddOns.sensorMarkersKey
        #expect(BaysylAddOns.isOn(key: key, defaults: defaults, safeMode: false))
        #expect(!BaysylAddOns.isOn(key: key, defaults: defaults, safeMode: true))
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).sensorMarkers == true)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: true).sensorMarkers == false)
        defaults.set(false, forKey: key)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).sensorMarkers == false)
        #expect(BaysylAddOnState.reportedDefaults[key] == true)
    }

    @Test("Reported as baysyl.sensorMarkers, sensorStartedAt and sensorEndsAt; the same sensor is not re-sent") func reported() throws {
        let name = "SensorTimelineTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let before = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(before.sensorStartedAt == nil && before.sensorEndsAt == nil)
        #expect(before.reportLine.contains("sensor markers on"))

        SensorSessionStore.record(session(startedAt: 0), in: defaults)
        let on = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(on.sensorStartedAt == at(0))
        #expect(on.sensorEndsAt == at(Self.tenAndAHalfDays))
        #expect(on.fingerprintForm != before.fingerprintForm)
        let json = try #require(
            JSONSerialization.jsonObject(with: try JSONCoding.encoder.encode(on)) as? [String: Any]
        )
        #expect(json["sensorMarkers"] as? Bool == true)
        // ISO 8601 text, like the other times in the object.
        #expect((json["sensorStartedAt"] as? String)?.hasPrefix("2026-11-29T") == true)
        #expect(json["sensorEndsAt"] is String)

        // The same sensor seen again, its start a few seconds off: nothing new to send.
        SensorSessionStore.record(session(startedAt: 0.05), in: defaults)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).fingerprintForm == on.fingerprintForm)
        // A new sensor: sent once.
        SensorSessionStore.record(session(startedAt: 14400), in: defaults)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).fingerprintForm != on.fingerprintForm)

        // Switch off or safe mode: the times are not reported.
        let safe = BaysylAddOnState.current(defaults: defaults, safeMode: true)
        #expect(safe.sensorMarkers == false && safe.sensorStartedAt == nil && safe.sensorEndsAt == nil)
        defaults.set(false, forKey: BaysylAddOns.sensorMarkersKey)
        let off = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(off.sensorMarkers == false && off.sensorStartedAt == nil)
        #expect(off.reportLine.contains("sensor markers off"))

        // A snapshot written before the switch existed still decodes.
        var old = json
        for key in ["sensorMarkers", "sensorStartedAt", "sensorEndsAt"] { old.removeValue(forKey: key) }
        let decoded = try JSONCoding.decoder.decode(
            BaysylAddOnState.self, from: JSONSerialization.data(withJSONObject: old)
        )
        #expect(decoded.sensorMarkers == nil && decoded.sensorStartedAt == nil)
    }
}
