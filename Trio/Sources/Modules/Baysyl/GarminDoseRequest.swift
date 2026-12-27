import CryptoKit
import Foundation
import Security

// Garmin test bolus (proof of concept, owner's amendment of Dec 26 2026).
//
// A Connect IQ watch app ("Baysyl dose", source in the diabetic-automation repo under garmin/baysyl-dose) may
// REQUEST one bolus of exactly 0.1 U. Nothing here delivers insulin: when every rule below holds, the Garmin
// manager calls the same APSManager.enactBolus the Apple Watch bolus request ends in, with the constant
// `GarminDose.amount`. The amount is never read from a message.
//
// This file holds everything that can be decided without the app running:
//   - the constants (amount, limits),
//   - the refusal reasons and the text the watch shows for each,
//   - the message parser (pure),
//   - the decision (pure, synchronous): `GarminDoseRules.preflight` and `GarminDoseRules.decide`,
//   - the code store (Keychain) and the gate that owns the nonce and the rate-limit ledger.
// When in doubt, every path refuses.

// MARK: - Constants

enum GarminDose {
    /// The only amount this path can ever request: 0.1 U. A compile-time constant, built from its digits
    /// (significand 1, exponent -1) so there is no string to parse and nothing to unwrap.
    static let amount = Decimal(sign: .plus, exponent: -1, significand: 1)

    /// The application id of the "Baysyl dose" watch app. Must equal the id in garmin/baysyl-dose/manifest.xml.
    /// Side-loaded only (not in the Connect IQ store).
    static let appUUIDString = "04736c57-ec16-47dd-9ad8-a562fc5b0ae2"
    static var appUUID: UUID? { UUID(uuidString: appUUIDString) }
    static let appName = "app:Baysyl dose"

    /// A nonce is good for this long after the phone issued it.
    static let nonceLifetime: TimeInterval = 60
    /// At least this long between two accepted requests.
    static let minimumSpacing: TimeInterval = 10 * 60
    /// At most this many accepted requests in any `dayWindow`.
    static let dailyLimit = 3
    static let dayWindow: TimeInterval = 24 * 60 * 60
    /// The newest glucose reading may be at most this old.
    static let glucoseMaxAge: TimeInterval = 12 * 60
    /// The newest glucose reading must be at least this high (mg/dL), so the test can never be run into a low.
    static let glucoseFloor = 100
    /// After this many wrong codes in a row, nothing is accepted until the code is set again on the phone.
    static let wrongProofLimit = 5

    /// The last loop cycle and the IOB figure may be at most this old.
    static let loopMaxAge: TimeInterval = 15 * 60
    static let iobMaxAge: TimeInterval = 15 * 60
    /// Refused while glucose falls faster than this (mg/dL per minute, over the last two sensor readings).
    static let maxFallPerMinute: Double = 2
    /// Two readings give a trend only when they are between one and twelve minutes apart.
    static let trendMinGap: TimeInterval = 60
    static let trendMaxGap: TimeInterval = 12 * 60

    static let codeLength = 4
    static let nonceHexLength = 32
    static let proofHexLength = 64

    /// The Note written to Nightscout when a request is accepted.
    static let acceptedNote = "Garmin test bolus: 0.1 U requested from watch"

    /// What the watch is told at each step after a request is accepted.
    static let requestedText = "Requested. Waiting for pump"
    static let deliveredText = "Delivered 0.1 U"

    /// "Failed: ..." for the watch: one line, at most 80 characters.
    static func failedText(_ detail: String) -> String {
        let oneLine = detail.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return String(("Failed: " + oneLine).prefix(80))
    }

    /// Posted when the switch is turned on or off (or safe mode is cleared), so the Garmin manager registers or
    /// unregisters the dose app with Connect IQ.
    static let switchChanged = Foundation.Notification.Name("bryan.garminDose.switchChanged")

    /// Message words shared with the watch app (garmin/baysyl-dose/source/DoseProtocol.mc).
    enum Wire {
        static let type = "type"
        static let hello = "hello"
        static let nonce = "nonce"
        static let dose = "dose01"
        static let proof = "proof"
        static let result = "result"
        static let final = "final"
        static let ok = "ok"
        static let why = "why"
    }

    /// Exactly four ASCII digits (whatever they are).
    static func isFourDigits(_ code: String) -> Bool {
        let scalars = Array(code.unicodeScalars)
        return scalars.count == codeLength && scalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    /// A usable code: four ASCII digits that are not all the same (0000, 1111, ... are refused: with the
    /// buttons such a code is one key pressed four times).
    static func isValidCode(_ code: String) -> Bool {
        guard isFourDigits(code) else { return false }
        return Set(code.unicodeScalars).count > 1
    }

    /// Exactly `length` ASCII hex digits.
    static func isHex(_ text: String, length: Int) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count == length else { return false }
        return scalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
        }
    }
}

// MARK: - Refusal reasons

/// Every reason a Garmin dose request (or the hello before it) is refused.
enum GarminDoseRefusal: String, CaseIterable, Equatable {
    case wrongApp
    case deviceNotRegistered
    case malformed
    case wrongType
    case amountField
    case unexpectedField
    case switchOff
    case safeMode
    case noCodeSet
    case lockedOut
    case noNonce
    case unknownNonce
    case nonceUsed
    case nonceExpired
    case wrongProof
    case tooSoon
    case dailyLimit
    case rebootRecent
    case loopStale
    case noGlucose
    case glucoseStale
    case glucoseLow
    case glucoseTrendUnknown
    case glucoseFalling
    case iobUnknown
    case iobStale
    case validatorRefused
    case overMaxIOB
    case overMaxBolus
    case noPump
    case pumpSuspended
    case bolusInProgress
    case amountNotSupported
    case internalError

    /// The short text the watch shows. Never contains a glucose value, the code or the proof.
    var why: String {
        switch self {
        case .wrongApp: return "Not the Baysyl dose app"
        case .deviceNotRegistered: return "Watch not registered in Trio"
        case .malformed: return "Message not understood"
        case .wrongType: return "Unknown request"
        case .amountField: return "Refused: message names an amount"
        case .unexpectedField: return "Refused: unexpected field"
        case .switchOff: return "Switch is off in Trio"
        case .safeMode: return "Trio is in safe mode"
        case .noCodeSet: return "No code set in Trio"
        case .lockedOut: return "Too many wrong codes. Set the code again in Trio"
        case .noNonce: return "Start again"
        case .unknownNonce: return "Start again"
        case .nonceUsed: return "Already used. Start again"
        case .nonceExpired: return "Too slow (60 s). Start again"
        case .wrongProof: return "Wrong code"
        case .tooSoon: return "Wait 10 min between requests"
        case .dailyLimit: return "Limit reached: 3 in 24 h"
        case .rebootRecent: return "Phone restarted. Wait 10 min"
        case .loopStale: return "Loop over 15 min old"
        case .noGlucose: return "No glucose reading"
        case .glucoseStale: return "Glucose reading too old"
        case .glucoseLow: return "Glucose under 100"
        case .glucoseTrendUnknown: return "Glucose trend unknown"
        case .glucoseFalling: return "Glucose falling fast"
        case .iobUnknown: return "Insulin on board unknown"
        case .iobStale: return "Insulin on board figure too old"
        case .validatorRefused: return "Refused by Trio safety check"
        case .overMaxIOB: return "Would pass max IOB"
        case .overMaxBolus: return "Over max bolus"
        case .noPump: return "No pump"
        case .pumpSuspended: return "Pump suspended"
        case .bolusInProgress: return "A bolus is running"
        case .amountNotSupported: return "Pump cannot give 0.1 U"
        case .internalError: return "Phone error. Nothing requested"
        }
    }
}

enum GarminDoseDecision: Equatable {
    case accept
    case refuse(GarminDoseRefusal)
}

// MARK: - Message parsing (pure)

/// What a message from the watch app asks for.
enum GarminDoseMessage: Equatable {
    case hello
    case dose(nonce: String, proof: String)
    case invalid(GarminDoseRefusal)

    /// Key names that would name an amount. A message with any of them is refused outright.
    static let amountKeys: Set<String> = [
        "amount", "units", "unit", "u", "bolus", "dose", "insulin", "value", "quantity", "qty", "size"
    ]

    /// Pure. Accepts exactly `{type: "hello"}` and `{type: "dose01", nonce: <32 hex>, proof: <64 hex>}`.
    /// Anything else is `.invalid`: another shape, another type, an extra key, a value that is not text.
    static func parse(_ message: Any) -> GarminDoseMessage {
        guard let fields = message as? [String: Any] else { return .invalid(.malformed) }
        guard let type = fields[GarminDose.Wire.type] as? String else { return .invalid(.malformed) }

        let allowed: Set<String>
        switch type {
        case GarminDose.Wire.hello:
            allowed = [GarminDose.Wire.type]
        case GarminDose.Wire.dose:
            allowed = [GarminDose.Wire.type, GarminDose.Wire.nonce, GarminDose.Wire.proof]
        default:
            return .invalid(.wrongType)
        }

        for (key, value) in fields where !allowed.contains(key) {
            // An extra key that names an amount, or any extra key carrying a number.
            if amountKeys.contains(key.lowercased()) || value is NSNumber {
                return .invalid(.amountField)
            }
        }
        guard Set(fields.keys).isSubset(of: allowed) else { return .invalid(.unexpectedField) }

        if type == GarminDose.Wire.hello { return .hello }

        guard let nonce = fields[GarminDose.Wire.nonce] as? String,
              let proof = fields[GarminDose.Wire.proof] as? String
        else {
            // Missing, or not text (a number where the nonce or proof should be is refused too).
            return .invalid(fields[GarminDose.Wire.nonce] == nil ? .noNonce : .malformed)
        }
        guard GarminDose.isHex(nonce, length: GarminDose.nonceHexLength),
              GarminDose.isHex(proof, length: GarminDose.proofHexLength)
        else { return .invalid(.malformed) }
        return .dose(nonce: nonce, proof: proof)
    }
}

// MARK: - Facts and decision (pure)

/// Everything the decision reads, as plain values. The impure wrapper fills it; tests build it by hand.
struct GarminDoseFacts: Equatable {
    var now: Date
    /// The "Garmin test bolus (0.1 U)" switch as stored (default off).
    var switchOn: Bool
    /// The launch guard's safe mode. Safe mode refuses whatever the switch says.
    var safeMode: Bool
    /// A valid 4-digit code is stored on the phone.
    var codeSet: Bool
    /// Wrong codes in a row since the code was last set or a request was last accepted.
    var wrongProofs: Int
    /// The message came from the Baysyl dose app id.
    var fromDoseApp: Bool
    /// The message came from a device in Trio's Garmin device list.
    var deviceRegistered: Bool
    /// The monotonic clock now (seconds since the phone booted), and which boot of the phone this is (a
    /// counter the gate keeps).
    var uptime: TimeInterval
    var boot: Int
    /// When earlier Garmin requests were accepted (delivered or not), on both clocks.
    var acceptedAt: [GarminDoseStamp]
    /// When the loop last completed a cycle. nil when unknown.
    var lastLoopAt: Date?
    /// The newest glucose reading in mg/dL, and its time. nil when there is none.
    var glucose: Int?
    var glucoseAt: Date?
    /// Change between the last two sensor readings in mg/dL per minute (negative = falling). nil when unknown.
    var glucosePerMinute: Double?
    /// Insulin on board as Trio knows it, and when that figure was computed. nil when unknown.
    var iob: Decimal?
    var iobAt: Date?
    /// What the app's own `BolusSafetyValidator` (the one Shortcuts and remote control use) said about 0.1 U:
    /// true = allowed, false = rejected, nil = it could not be asked.
    var validatorAllowed: Bool?
    var maxIOB: Decimal
    var maxBolus: Decimal
    var pumpPresent: Bool
    var pumpSuspended: Bool
    var bolusInProgress: Bool
    /// What the pump would round `GarminDose.amount` to. nil when there is no pump.
    var roundedAmount: Decimal?
}

/// One moment on both clocks: wall time, the monotonic clock, and the boot it belongs to.
struct GarminDoseStamp: Equatable {
    var wall: Date
    var uptime: TimeInterval
    var boot: Int
}

/// The nonce the phone last issued.
struct GarminDoseNonce: Equatable {
    var value: String?
    var issuedAt: Date?
    var used: Bool = false
}

/// One dose01 message, with the proof the phone computed itself (nil when no code is stored).
struct GarminDoseAttempt: Equatable {
    var nonce: String
    var proof: String
    var expectedProof: String?
}

enum GarminDoseRules {
    /// SHA-256 of the nonce text followed by the code text (both UTF-8), as lowercase hex.
    static func proof(nonce: String, code: String) -> String {
        let digest = SHA256.hash(data: Data((nonce + code).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Compares two proofs without regard to hex case, in time that does not depend on where they differ.
    static func proofsMatch(_ a: String, _ b: String) -> Bool {
        let left = Array(a.lowercased().utf8)
        let right = Array(b.lowercased().utf8)
        guard left.count == right.count, left.count == GarminDose.proofHexLength else { return false }
        var difference: UInt8 = 0
        for index in 0 ..< left.count {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }

    /// The first gate, checked before anything else is read: safe mode and the switch. Pure.
    static func switchRefusal(switchOn: Bool, safeMode: Bool) -> GarminDoseRefusal? {
        if safeMode { return .safeMode }
        if !switchOn { return .switchOff }
        return nil
    }

    /// Change in mg/dL per minute between two readings, or nil when they do not give a trend (out of order,
    /// under a minute or over twelve minutes apart).
    static func ratePerMinute(latest: Int, latestAt: Date, previous: Int, previousAt: Date) -> Double? {
        let gap = latestAt.timeIntervalSince(previousAt)
        guard gap >= GarminDose.trendMinGap, gap <= GarminDose.trendMaxGap else { return nil }
        return Double(latest - previous) / (gap / 60)
    }

    /// How long ago a stamp was, by whichever clock says "less long ago": the wall clock, and (for a stamp
    /// from this boot) the monotonic clock. A stamp from any other boot, earlier or (which should not happen)
    /// later, has only the wall clock.
    ///
    /// A restart the gate did not notice leaves an old stamp marked as "this boot". Its monotonic age is then
    /// the current uptime minus the old one, which is never more than the real time since the stamp (the boot
    /// came after it), so an unnoticed restart can only make this answer smaller: refuse longer, never earlier.
    static func age(of stamp: GarminDoseStamp, facts: GarminDoseFacts) -> TimeInterval {
        let wallAge = facts.now.timeIntervalSince(stamp.wall)
        guard stamp.boot == facts.boot else { return wallAge }
        return min(wallAge, facts.uptime - stamp.uptime)
    }

    /// Everything that must hold before a code is even asked for: used to answer "hello", and again as the
    /// last part of `decide`. Pure. Returns nil when nothing stands in the way.
    static func preflight(_ facts: GarminDoseFacts) -> GarminDoseRefusal? {
        guard facts.fromDoseApp else { return .wrongApp }
        guard facts.deviceRegistered else { return .deviceNotRegistered }
        if let refusal = switchRefusal(switchOn: facts.switchOn, safeMode: facts.safeMode) { return refusal }
        guard facts.codeSet else { return .noCodeSet }
        guard facts.wrongProofs < GarminDose.wrongProofLimit else { return .lockedOut }

        // Rate limits, on both clocks: whichever says less time has passed wins. A time in the future (a
        // clock was moved back) counts as "just now": refuse.
        var inDay = 0
        for accepted in facts.acceptedAt {
            let elapsed = age(of: accepted, facts: facts)
            if elapsed < GarminDose.minimumSpacing { return .tooSoon }
            if elapsed < GarminDose.dayWindow { inDay += 1 }
        }
        guard inDay < GarminDose.dailyLimit else { return .dailyLimit }
        // After a restart the monotonic clock starts again, so only the wall clock vouches for older entries:
        // nothing is accepted in the first 10 minutes after the phone booted (read from the clock itself, so
        // it needs no stored state and does not depend on the restart having been noticed).
        guard facts.uptime.isFinite, facts.uptime >= GarminDose.minimumSpacing else { return .rebootRecent }

        // The loop: it must have completed a cycle in the last 15 minutes.
        guard let lastLoopAt = facts.lastLoopAt else { return .loopStale }
        let loopAge = facts.now.timeIntervalSince(lastLoopAt)
        guard loopAge >= 0, loopAge <= GarminDose.loopMaxAge else { return .loopStale }

        // Glucose: present, recent, not from the future, at or over the floor, not falling fast.
        guard let glucose = facts.glucose, let glucoseAt = facts.glucoseAt else { return .noGlucose }
        let glucoseAge = facts.now.timeIntervalSince(glucoseAt)
        guard glucoseAge >= 0, glucoseAge <= GarminDose.glucoseMaxAge else { return .glucoseStale }
        guard glucose >= GarminDose.glucoseFloor else { return .glucoseLow }
        guard let perMinute = facts.glucosePerMinute, perMinute.isFinite else { return .glucoseTrendUnknown }
        guard perMinute >= -GarminDose.maxFallPerMinute else { return .glucoseFalling }

        // Trio's own limits, on an IOB figure that is known and recent.
        guard GarminDose.amount <= facts.maxBolus else { return .overMaxBolus }
        guard let iob = facts.iob else { return .iobUnknown }
        guard let iobAt = facts.iobAt else { return .iobStale }
        let iobAge = facts.now.timeIntervalSince(iobAt)
        guard iobAge >= 0, iobAge <= GarminDose.iobMaxAge else { return .iobStale }
        guard iob + GarminDose.amount <= facts.maxIOB else { return .overMaxIOB }
        // The app's own validator for boluses that come from outside the bolus screen. nil = not asked: refuse.
        guard facts.validatorAllowed == true else { return .validatorRefused }

        // Pump.
        guard facts.pumpPresent else { return .noPump }
        guard !facts.pumpSuspended else { return .pumpSuspended }
        guard !facts.bolusInProgress else { return .bolusInProgress }
        guard let rounded = facts.roundedAmount, rounded == GarminDose.amount else { return .amountNotSupported }

        return nil
    }

    /// The one decision. Pure and synchronous: accept only when every rule holds.
    static func decide(
        facts: GarminDoseFacts,
        nonce: GarminDoseNonce,
        attempt: GarminDoseAttempt
    ) -> GarminDoseDecision {
        // Who is asking, and is the feature on at all.
        guard facts.fromDoseApp else { return .refuse(.wrongApp) }
        guard facts.deviceRegistered else { return .refuse(.deviceNotRegistered) }
        if let refusal = switchRefusal(switchOn: facts.switchOn, safeMode: facts.safeMode) { return .refuse(refusal) }
        guard facts.codeSet else { return .refuse(.noCodeSet) }
        guard facts.wrongProofs < GarminDose.wrongProofLimit else { return .refuse(.lockedOut) }

        // The nonce: issued by this phone, the same one, unused, at most 60 s old.
        guard let issued = nonce.value, let issuedAt = nonce.issuedAt else { return .refuse(.noNonce) }
        guard GarminDose.isHex(issued, length: GarminDose.nonceHexLength),
              attempt.nonce.lowercased() == issued.lowercased()
        else { return .refuse(.unknownNonce) }
        guard !nonce.used else { return .refuse(.nonceUsed) }
        let nonceAge = facts.now.timeIntervalSince(issuedAt)
        guard nonceAge >= 0, nonceAge <= GarminDose.nonceLifetime else { return .refuse(.nonceExpired) }

        // The code, through its proof. No proof of the phone's own to compare with: refuse.
        guard let expected = attempt.expectedProof else { return .refuse(.noCodeSet) }
        guard proofsMatch(attempt.proof, expected) else { return .refuse(.wrongProof) }

        // Limits, glucose, pump.
        if let refusal = preflight(facts) { return .refuse(refusal) }
        return .accept
    }
}

// MARK: - Code store (Keychain)

/// The 4-digit code, kept in the Keychain: this device only, never synchronised to iCloud, readable while the
/// phone is locked after its first unlock (a request arrives with the phone in a pocket).
///
/// Why the Keychain and not UserDefaults: UserDefaults is a plain file that travels in backups and is read by
/// the add-on state reporter; a Keychain item is in neither. The app's own `BaseKeychain` is not used because
/// its default is to synchronise items to iCloud Keychain.
///
/// The code is never logged and never uploaded. The add-on state reports only `isSet`.
enum GarminDoseCodeStore {
    private static let service = "bryan.garminDose"
    private static let account = "code"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
    }

    /// The stored code, or nil when there is none, it cannot be read, or it is not four digits.
    static func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let code = String(data: data, encoding: .utf8), GarminDose.isValidCode(code)
        else { return nil }
        return code
    }

    static var isSet: Bool { load() != nil }

    /// Stores a new code. Returns false (and stores nothing) unless it is exactly four digits.
    @discardableResult static func save(_ code: String) -> Bool {
        guard GarminDose.isValidCode(code) else { return false }
        SecItemDelete(baseQuery as CFDictionary)
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(code.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

// MARK: - Clocks

/// The two readings of the phone itself the gate uses besides the wall clock.
enum GarminDoseClock {
    /// Seconds on the monotonic clock that keeps counting while the phone sleeps and cannot be set by the
    /// user (CLOCK_MONOTONIC_RAW). It starts again at every boot. `ProcessInfo.systemUptime` was not used
    /// because it stops while the phone sleeps.
    static func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    /// An identifier of the current boot, when the system gives one ("" when it does not). A change means the
    /// phone restarted, even if the monotonic clock has already passed its old value.
    static func bootMarker() -> String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1, size < 128 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }
}

// MARK: - Gate (nonce and ledger)

/// Owns the state the decision needs between messages: the nonce last issued (memory only, so an app restart
/// cancels it), and in UserDefaults (so an app restart does NOT reset the limits) the ledger of accepted
/// requests on both clocks, the wrong-code count and what is known about the phone's boots. One lock; the
/// decision and the bookkeeping that follows it happen inside the same critical section, so two messages
/// arriving together cannot both be accepted.
final class GarminDoseGate {
    static let shared = GarminDoseGate(defaults: .standard)

    /// Not add-on switches (they are state), so they are not declared in `BaysylAddOns`.
    static let acceptedLedgerName = "bryan.garminDose.accepted"
    static let wrongProofsName = "bryan.garminDose.wrongProofs"
    static let bootCounterName = "bryan.garminDose.bootCounter"
    static let lastUptimeName = "bryan.garminDose.lastUptime"
    static let bootMarkerName = "bryan.garminDose.bootMarker"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let uptimeSource: () -> TimeInterval
    private let bootMarkerSource: () -> String
    private var nonce = GarminDoseNonce()

    init(
        defaults: UserDefaults,
        uptime: @escaping () -> TimeInterval = GarminDoseClock.uptime,
        bootMarker: @escaping () -> String = GarminDoseClock.bootMarker
    ) {
        self.defaults = defaults
        uptimeSource = uptime
        bootMarkerSource = bootMarker
    }

    /// Wall-clock times of the accepted requests that still count, oldest first.
    func acceptedTimes(now: Date) -> [Date] {
        lock.lock()
        defer { lock.unlock() }
        return filledLocked(Self.blankFacts(now: now)).acceptedAt.map(\.wall)
    }

    var wrongProofs: Int {
        lock.lock()
        defer { lock.unlock() }
        return max(0, defaults.integer(forKey: Self.wrongProofsName))
    }

    /// Called when the user stores a new code on the phone: clears the wrong-code count and any open nonce.
    func codeWasSet() {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(0, forKey: Self.wrongProofsName)
        nonce = GarminDoseNonce()
    }

    /// Called when the user presses "Remove code" on the phone: clears the
    /// wrong-code count and any open nonce; the record of accepted requests stays (see below).
    func codeWasRemoved() {
        lock.lock()
        defer { lock.unlock() }
        // The record of accepted doses is kept on purpose: removing and re-setting the code must not reset the
        // 10-minute and 3-per-day limits. Stamps expire by age.
        defaults.set(0, forKey: Self.wrongProofsName)
        nonce = GarminDoseNonce()
    }

    /// Answers a hello: runs the preflight on `facts` (with this gate's ledger, clocks and wrong-code count)
    /// and, only when nothing stands in the way, issues a fresh nonce that replaces any earlier one.
    func hello(_ partial: GarminDoseFacts) -> (nonce: String?, refusal: GarminDoseRefusal?) {
        lock.lock()
        defer { lock.unlock() }
        // Any hello cancels the nonce before it.
        nonce = GarminDoseNonce()
        let facts = filledLocked(partial)
        if let refusal = GarminDoseRules.preflight(facts) { return (nil, refusal) }
        guard let fresh = Self.randomNonce() else { return (nil, .internalError) }
        nonce = GarminDoseNonce(value: fresh, issuedAt: facts.now, used: false)
        return (fresh, nil)
    }

    /// Decides one dose01 message and does the bookkeeping, atomically:
    /// the nonce is spent whatever the outcome; an accept is entered in the ledger BEFORE anything is
    /// delivered (so a failed delivery still counts against the limits); a wrong code is counted.
    /// `code` is the stored code (nil when none); it is used only to compute the expected proof.
    func resolve(_ partial: GarminDoseFacts, nonce attemptNonce: String, proof: String, code: String?) -> GarminDoseDecision {
        lock.lock()
        defer { lock.unlock() }
        let facts = filledLocked(partial)
        var expected: String?
        if let code, GarminDose.isValidCode(code), let issued = nonce.value {
            expected = GarminDoseRules.proof(nonce: issued, code: code)
        }
        let decision = GarminDoseRules.decide(
            facts: facts,
            nonce: nonce,
            attempt: GarminDoseAttempt(nonce: attemptNonce, proof: proof, expectedProof: expected)
        )
        // Single use: whatever was decided, this nonce is finished.
        nonce.used = true

        switch decision {
        case .accept:
            var ledger = facts.acceptedAt
            ledger.append(GarminDoseStamp(wall: facts.now, uptime: facts.uptime, boot: facts.boot))
            defaults.set(ledger.map(Self.encode), forKey: Self.acceptedLedgerName)
            defaults.set(0, forKey: Self.wrongProofsName)
        case .refuse(.wrongProof):
            defaults.set(facts.wrongProofs + 1, forKey: Self.wrongProofsName)
        case .refuse:
            break
        }
        return decision
    }

    /// Facts that carry only a time: for reading the ledger outside a request.
    private static func blankFacts(now: Date) -> GarminDoseFacts {
        GarminDoseFacts(
            now: now, switchOn: false, safeMode: false, codeSet: false, wrongProofs: 0, fromDoseApp: false,
            deviceRegistered: false, uptime: 0, boot: 0, acceptedAt: [], lastLoopAt: nil,
            glucose: nil, glucoseAt: nil, glucosePerMinute: nil, iob: nil, iobAt: nil, validatorAllowed: nil,
            maxIOB: 0, maxBolus: 0, pumpPresent: false, pumpSuspended: false, bolusInProgress: false,
            roundedAmount: nil
        )
    }

    /// Reads both clocks, notices a restart, and fills the parts of the facts this gate owns.
    private func filledLocked(_ partial: GarminDoseFacts) -> GarminDoseFacts {
        var facts = partial
        let uptime = uptimeSource()
        let marker = bootMarkerSource()
        var boot = max(0, defaults.integer(forKey: Self.bootCounterName))

        // A restart: the boot identifier changed, or the monotonic clock is behind where it was last seen.
        let storedMarker = defaults.string(forKey: Self.bootMarkerName) ?? ""
        let markerChanged = !marker.isEmpty && !storedMarker.isEmpty && marker != storedMarker
        let lastUptime = defaults.object(forKey: Self.lastUptimeName) as? Double
        let wentBack = lastUptime.map { uptime < $0 } ?? false
        if markerChanged || wentBack {
            boot += 1
            defaults.set(boot, forKey: Self.bootCounterName)
        }
        defaults.set(uptime, forKey: Self.lastUptimeName)
        if !marker.isEmpty { defaults.set(marker, forKey: Self.bootMarkerName) }

        facts.uptime = uptime
        facts.boot = boot
        facts.wrongProofs = max(0, defaults.integer(forKey: Self.wrongProofsName))
        // Entries are dropped only when BOTH clocks agree they have left the day window.
        facts.acceptedAt = []
        let stored = defaults.array(forKey: Self.acceptedLedgerName) as? [[Double]] ?? []
        facts.acceptedAt = stored
            .compactMap(Self.decode)
            .filter { GarminDoseRules.age(of: $0, facts: facts) < GarminDose.dayWindow }
            .sorted { $0.wall < $1.wall }
        return facts
    }

    private static func encode(_ stamp: GarminDoseStamp) -> [Double] {
        [stamp.wall.timeIntervalSince1970, stamp.uptime, Double(stamp.boot)]
    }

    private static func decode(_ values: [Double]) -> GarminDoseStamp? {
        guard values.count == 3, values.allSatisfy(\.isFinite), values[2] >= 0, values[2] < 1_000_000 else { return nil }
        return GarminDoseStamp(wall: Date(timeIntervalSince1970: values[0]), uptime: values[1], boot: Int(values[2]))
    }

    /// 16 bytes from the system's secure random source, as 32 lowercase hex digits. nil if that source fails.
    static func randomNonce() -> String? {
        var bytes = [UInt8](repeating: 0, count: GarminDose.nonceHexLength / 2)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
