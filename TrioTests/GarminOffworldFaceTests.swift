import Foundation
import Testing

@testable import Trio

@Suite("Garmin Off-world face") struct GarminOffworldFaceTests {
    /// The keys the stock faces have always been sent for element 0, when every value is present.
    private static let stockKeys: Set<String> = [
        "date", "glucoseDate", "sgv", "delta", "direction", "noise", "units_hint", "iob", "tbr", "cob",
        "eventualBG", "isf", "sensRatio", "displayPrimaryAttributeChoice", "displaySecondaryAttributeChoice",
        "glucoseColorScheme", "targetGlucose"
    ]

    private func fullState() -> GarminWatchState {
        var state = GarminWatchState()
        state.date = 1_798_300_000_000
        state.glucoseDate = 1_798_300_000_000
        state.sgv = 112
        state.delta = -3
        state.direction = "Flat"
        state.noise = 1
        state.units_hint = "mgdl"
        state.iob = 1.25
        state.tbr = 0.7
        state.cob = 12
        state.eventualBG = 98
        state.isf = 50
        state.sensRatio = 1.1
        state.displayPrimaryAttributeChoice = "cob"
        state.displaySecondaryAttributeChoice = "tbr"
        state.glucoseColorScheme = "static"
        state.targetGlucose = 94
        return state
    }

    private func keys(_ state: GarminWatchState) throws -> Set<String> {
        let data = try JSONEncoder().encode([state])
        let array = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return Set(try #require(array.first).keys)
    }

    private func brief(now: String?, headline: String = "Headline") -> BaysylBrief {
        BaysylBrief(
            updated: nil,
            headline: headline,
            items: [],
            test: nil,
            today: nil,
            watch: now.map { BaysylBrief.Watch(now: $0, tests: []) }
        )
    }

    @Test("The new case, its name and its app id") func identity() {
        #expect(GarminWatchface.offworld.rawValue == "offworld")
        #expect(GarminWatchface.offworld.displayName == "Off-world (Baysyl)")
        #expect(GarminWatchface.offworld.watchfaceUUID == UUID(uuidString: "DBC5456C-07AB-47BC-B01B-67F711978060"))
        #expect(GarminWatchface.allCases == [.trio, .swissalpine, .complication, .offworld])
    }

    @Test("The stock faces keep their app ids") func stockIDs() {
        #expect(GarminWatchface.trio.watchfaceUUID == UUID(uuidString: "7a121867-140e-41ba-9982-2e82e2aa6579"))
        #expect(GarminWatchface.swissalpine.watchfaceUUID == UUID(uuidString: "4cea4efd-4aaf-4db4-8891-ef36dde14303"))
        #expect(GarminWatchface.complication.watchfaceUUID == UUID(uuidString: "0986fd19-604b-4bcb-a931-6f8621738682"))
        let ids = GarminWatchface.allCases.compactMap(\.watchfaceUUID)
        #expect(ids.count == GarminWatchface.allCases.count)
        #expect(Set(ids).count == ids.count)
    }

    @Test("Saved settings still decode, and the new face round-trips") func settingsCoding() throws {
        var settings = GarminWatchSettings()
        #expect(settings.watchface == .trio)
        settings.watchface = .offworld
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(GarminWatchSettings.self, from: data).watchface == .offworld)
    }

    @Test("No Baysyl line for the stock faces, whatever the brief says") func stockFacesGetNoLine() {
        let withLine = brief(now: "Basal read due at 3 pm")
        for face in GarminWatchface.allCases where face != .offworld {
            #expect(face.baysylNow(from: withLine) == nil)
            #expect(face.baysylNow(from: nil) == nil)
        }
    }

    @Test("The payload for the stock faces has exactly the old keys") func stockPayloadUnchanged() throws {
        var state = fullState()
        state.baysylNow = GarminWatchface.trio.baysylNow(from: brief(now: "Basal read due at 3 pm"))
        #expect(try keys(state) == Self.stockKeys)
        // An empty state still encodes to an empty object.
        #expect(try keys(GarminWatchState()).isEmpty)
    }

    @Test("The Off-world face gets one extra key, and only when there is a line") func offworldPayload() throws {
        var state = fullState()
        state.baysylNow = GarminWatchface.offworld.baysylNow(from: brief(now: "Basal read due at 3 pm"))
        #expect(try keys(state) == Self.stockKeys.union(["baysylNow"]))

        state.baysylNow = GarminWatchface.offworld.baysylNow(from: nil) // add-on off: no brief
        #expect(try keys(state) == Self.stockKeys)
    }

    @Test("The line: watch line first, then the headline, one line, 60 characters at most") func line() {
        let face = GarminWatchface.offworld
        #expect(face.baysylNow(from: brief(now: "  Now line \n")) == "Now line")
        #expect(face.baysylNow(from: brief(now: nil, headline: "Head")) == "Head")
        #expect(face.baysylNow(from: brief(now: "   ", headline: "Head")) == "Head")
        #expect(face.baysylNow(from: brief(now: nil, headline: " ")) == nil)
        #expect(face.baysylNow(from: brief(now: "a\nb \u{2192} c\u{2026}")) == "a b -> c...")
        let long = String(repeating: "x", count: 300)
        #expect(face.baysylNow(from: brief(now: long))?.count == 60)
        #expect(GarminWatchface.baysylNowLimit == 60)
    }

    @Test("The line is part of equality and the hash, so a new line is sent") func dedupe() {
        var a = fullState()
        var b = fullState()
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        a.baysylNow = "one"
        b.baysylNow = "two"
        #expect(a != b)
    }
}
