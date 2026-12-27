import Foundation

// MARK: - Garmin Data Type Settings

/// Primary attribute selection for Garmin watchface and datafield.
/// Determines whether to display COB, ISF, or Sensitivity Ratio alongside glucose data.
/// Used by both Trio and SwissAlpine watchfaces.
enum GarminPrimaryAttributeChoice: String, JSON, CaseIterable, Identifiable, Codable, Hashable {
    var id: String { rawValue }

    case cob
    case isf
    case sensRatio

    var displayName: String {
        switch self {
        case .cob:
            return String(localized: "COB", comment: "")
        case .isf:
            return String(localized: "ISF", comment: "")
        case .sensRatio:
            return String(localized: "Sens Ratio", comment: "")
        }
    }
}

/// Secondary attribute selection for both Trio and SwissAlpine watchfaces.
/// Determines whether to display Temp Basal Rate or Eventual BG.
enum GarminSecondaryAttributeChoice: String, JSON, CaseIterable, Identifiable, Codable, Hashable {
    var id: String { rawValue }

    case tbr
    case eventualBG

    var displayName: String {
        switch self {
        case .tbr:
            return String(localized: "TBR", comment: "")
        case .eventualBG:
            return String(localized: "evBG", comment: "")
        }
    }
}

// MARK: - Garmin Watchface Setting

/// Defines the available Garmin watchfaces with their associated UUIDs.
enum GarminWatchface: String, JSON, CaseIterable, Identifiable, Codable, Hashable {
    var id: String { rawValue }

    case trio
    case swissalpine
    /// Not a watchface but a Connect IQ watch app that republishes the payload as
    /// complications, so any watchface with complication slots can show Trio data.
    /// It takes the watchface slot because someone on complications is by definition
    /// not running one of the Trio watchfaces, which leaves that slot free.
    case complication
    /// Bryan's own Off-world watch face (side-loaded, source in the diabetic-automation repo under
    /// garmin/offworld-face). Display only. It reads element 0 of the same payload as the Trio face,
    /// plus one optional short Baysyl line (`GarminWatchState.baysylNow`) that only this face is sent.
    case offworld

    var displayName: String {
        switch self {
        case .trio:
            return String(localized: "Trio", comment: "")
        case .swissalpine:
            return String(localized: "Swissalpine", comment: "")
        case .complication:
            return String(localized: "Complication", comment: "")
        case .offworld:
            return String(localized: "Off-world (Baysyl)", comment: "")
        }
    }

    /// The UUID for the watchface applications in Garmin Connect IQ
    var watchfaceUUID: UUID? {
        switch self {
        case .trio:
            // return UUID(uuidString: "EC3420F6-027D-49B3-B45F-D81D6D3ED90A")  // local build
            // return UUID(uuidString: "81204522-B1BE-4E19-8E6E-C4032AAF8C6D") // ConnectIQ test build
            return UUID(uuidString: "7a121867-140e-41ba-9982-2e82e2aa6579") // ConnectIQ live build
        case .swissalpine:
            // return UUID(uuidString: "5A643C13-D5A7-40D4-B809-84789FDF4A1F") // ConnectIQ test build
            return UUID(uuidString: "4cea4efd-4aaf-4db4-8891-ef36dde14303") // ConnectIQ live build
        case .complication:
            // return UUID(uuidString: "a897ce34-1135-4632-b855-1c75f1ec27bf") // ConnectIQ beta build
            return UUID(uuidString: "0986fd19-604b-4bcb-a931-6f8621738682") // ConnectIQ live build
        case .offworld:
            // Side-loaded only (not in the Connect IQ store). Must equal the application id in
            // garmin/offworld-face/manifest.xml.
            return UUID(uuidString: "dbc5456c-07ab-47bc-b01b-67f711978060")
        }
    }
}

extension GarminWatchface {
    /// Longest Baysyl line sent to the Off-world face, in characters.
    static let baysylNowLimit = 60

    /// The one short Baysyl line for the Off-world face: the brief's watch line, or else its headline,
    /// on one line, in characters a Garmin system font has, at most `baysylNowLimit` long.
    /// nil for every other face (their payload stays exactly as it was) and when there is no brief
    /// (the "Baysyl brief" add-on is off, or nothing has been read yet). Display only.
    func baysylNow(from brief: BaysylBrief?) -> String? {
        guard self == .offworld, let brief else { return nil }
        let replacements: [(String, String)] = [
            ("\r", " "), ("\n", " "), ("\u{2026}", "..."), ("\u{2192}", "->"), ("\u{00B7}", "-"),
            ("\u{2013}", "-"), ("\u{2014}", "-"), ("\u{2018}", "'"), ("\u{2019}", "'"),
            ("\u{201C}", "\""), ("\u{201D}", "\"")
        ]
        for candidate in [brief.watch?.now, brief.headline] {
            guard var text = candidate else { continue }
            for (from, to) in replacements {
                text = text.replacingOccurrences(of: from, with: to)
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            return String(text.prefix(Self.baysylNowLimit)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}

// MARK: - Garmin Datafield Setting

/// Defines the available Garmin datafields with their associated UUIDs.
enum GarminDatafield: String, JSON, CaseIterable, Identifiable, Codable, Hashable {
    var id: String { rawValue }

    case trio
    case swissalpine
    case none

    var displayName: String {
        switch self {
        case .trio:
            return String(localized: "Trio", comment: "")
        case .swissalpine:
            return String(localized: "Swissalpine", comment: "")
        case .none:
            return String(localized: "None", comment: "")
        }
    }

    /// The UUID for the datafield application in Garmin Connect IQ
    var datafieldUUID: UUID? {
        switch self {
        case .trio:
            // return UUID(uuidString: "71cf0982-ca41-42a5-8441-ea81d36056c3")  // local build
            // return UUID(uuidString: "f07f4ef9-108b-4397-95c9-217b5173412e")  // ConnectIQ test build
            return UUID(uuidString: "3d9b6528-8c84-459a-bbab-989b5f001ebd") // ConnectIQ live build
        case .swissalpine:
            // return UUID(uuidString: "7A2268F6-3381-4474-81BD-0A3E7F458CB7") // ConnectIQ test build
            return UUID(uuidString: "dec5292a-74b0-41bc-8e45-cd93f1d5e137") // ConnectIQ live build
        case .none:
            return nil
        }
    }
}

// MARK: - Garmin Watch Settings Group

/// Groups related Garmin watch settings together for easier management.
/// Both watchfaces use the same settings: primaryAttributeChoice and secondaryAttributeChoice.
struct GarminWatchSettings: Codable, Hashable {
    var watchface: GarminWatchface = .trio
    var datafield: GarminDatafield = .trio
    var primaryAttributeChoice: GarminPrimaryAttributeChoice = .cob
    var secondaryAttributeChoice: GarminSecondaryAttributeChoice = .tbr
    var isWatchfaceDataEnabled: Bool = false
}
