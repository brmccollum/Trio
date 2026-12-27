import Foundation
import Testing

@testable import Trio

/// Tests for the Garmin test bolus (0.1 U proof of concept): the message parser, the pure decision and the
/// gate that keeps the nonce and the rate-limit ledger. Nothing here touches a pump, the Keychain or a watch.
@Suite("Garmin dose request") struct GarminDoseRequestTests {
    private static let now = Date(timeIntervalSince1970: 1_798_300_000)
    private static let code = "4821"
    private static let nonceText = "00112233445566778899aabbccddeeff"

    /// Facts under which a request is accepted.
    private func goodFacts() -> GarminDoseFacts {
        GarminDoseFacts(
            now: Self.now,
            switchOn: true,
            safeMode: false,
            codeSet: true,
            wrongProofs: 0,
            fromDoseApp: true,
            deviceRegistered: true,
            uptime: 500_000,
            boot: 3,
            acceptedAt: [],
            lastLoopAt: Self.now.addingTimeInterval(-200),
            glucose: 140,
            glucoseAt: Self.now.addingTimeInterval(-120),
            glucosePerMinute: -0.4,
            iob: 1,
            iobAt: Self.now.addingTimeInterval(-200),
            validatorAllowed: true,
            maxIOB: 8,
            maxBolus: 6,
            pumpPresent: true,
            pumpSuspended: false,
            bolusInProgress: false,
            roundedAmount: GarminDose.amount
        )
    }

    private func goodNonce() -> GarminDoseNonce {
        GarminDoseNonce(value: Self.nonceText, issuedAt: Self.now.addingTimeInterval(-10), used: false)
    }

    private func goodAttempt() -> GarminDoseAttempt {
        let proof = GarminDoseRules.proof(nonce: Self.nonceText, code: Self.code)
        return GarminDoseAttempt(nonce: Self.nonceText, proof: proof, expectedProof: proof)
    }

    private func decide(
        _ change: (inout GarminDoseFacts) -> Void = { _ in },
        nonce: GarminDoseNonce? = nil,
        attempt: GarminDoseAttempt? = nil
    ) -> GarminDoseDecision {
        var facts = goodFacts()
        change(&facts)
        return GarminDoseRules.decide(facts: facts, nonce: nonce ?? goodNonce(), attempt: attempt ?? goodAttempt())
    }

    /// A stamp `seconds` ago on both clocks, in the same boot as `goodFacts`.
    private func ago(_ seconds: TimeInterval) -> GarminDoseStamp {
        GarminDoseStamp(wall: Self.now.addingTimeInterval(-seconds), uptime: 500_000 - seconds, boot: 3)
    }

    /// A clock the gate tests can move.
    private final class FakeClock {
        var uptime: TimeInterval = 500_000
        var marker = "boot-a"
    }

    private func makeGate(_ defaults: UserDefaults, _ clock: FakeClock) -> GarminDoseGate {
        GarminDoseGate(defaults: defaults, uptime: { clock.uptime }, bootMarker: { clock.marker })
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let name = "GarminDoseRequestTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    // MARK: Constants

    @Test("The amount is exactly 0.1 U and nothing else") func amount() {
        #expect(GarminDose.amount == Decimal(string: "0.1"))
        #expect(NSDecimalNumber(decimal: GarminDose.amount).doubleValue == 0.1)
        #expect(GarminDose.acceptedNote == "Garmin test bolus: 0.1 U requested from watch")
        #expect(GarminDose.appUUID != nil)
        #expect(GarminDose.appUUID != GarminWatchface.offworld.watchfaceUUID)
    }

    @Test("The switch is off by default and reported") func switchDefault() {
        #expect(BaysylAddOnState.reportedDefaults[BaysylAddOns.garminTestBolusKey] == false)
    }

    @Test("The proof is SHA-256 of nonce then code, in lowercase hex") func proof() {
        // SHA-256("abc"), the standard test vector: nonce "a" followed by code "bc".
        #expect(
            GarminDoseRules.proof(nonce: "a", code: "bc")
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        let proof = GarminDoseRules.proof(nonce: Self.nonceText, code: Self.code)
        #expect(proof.count == GarminDose.proofHexLength)
        #expect(GarminDoseRules.proofsMatch(proof, proof.uppercased()))
        #expect(!GarminDoseRules.proofsMatch(proof, GarminDoseRules.proof(nonce: Self.nonceText, code: "4822")))
        #expect(!GarminDoseRules.proofsMatch(proof, String(proof.dropLast())))
        #expect(!GarminDoseRules.proofsMatch("", ""))
    }

    @Test("A code is exactly four ASCII digits") func codeShape() {
        #expect(GarminDose.isValidCode("4821"))
        #expect(GarminDose.isValidCode("0001"))
        // Four equal digits: with the buttons that is one key pressed four times.
        for digit in 0 ... 9 {
            let same = String(repeating: String(digit), count: 4)
            #expect(GarminDose.isFourDigits(same))
            #expect(!GarminDose.isValidCode(same), "\(same)")
            #expect(GarminDoseSettingsSection.entryWarning(same) == GarminDoseSettingsSection.sameDigitsWarning)
        }
        #expect(GarminDoseSettingsSection.entryWarning("4821") == nil)
        #expect(GarminDoseSettingsSection.entryWarning("000") == nil)
        #expect(GarminDoseSettingsSection.entryWarning("") == nil)
        #expect(!GarminDose.isValidCode(""))
        #expect(!GarminDose.isValidCode("482"))
        #expect(!GarminDose.isValidCode("48211"))
        #expect(!GarminDose.isValidCode("48a1"))
        #expect(!GarminDose.isValidCode("48 1"))
        #expect(!GarminDose.isValidCode("٤٨٢١"))
    }

    // MARK: Message parsing

    @Test("Only the two exact message shapes are understood") func parse() {
        let proof = String(repeating: "ab", count: 32)
        #expect(GarminDoseMessage.parse(["type": "hello"]) == .hello)
        #expect(
            GarminDoseMessage.parse(["type": "dose01", "nonce": Self.nonceText, "proof": proof])
                == .dose(nonce: Self.nonceText, proof: proof)
        )
        #expect(GarminDoseMessage.parse("status") == .invalid(.malformed))
        #expect(GarminDoseMessage.parse(["hello"]) == .invalid(.malformed))
        #expect(GarminDoseMessage.parse([String: Any]()) == .invalid(.malformed))
        #expect(GarminDoseMessage.parse(["type": 1]) == .invalid(.malformed))
        #expect(GarminDoseMessage.parse(["type": "bolus"]) == .invalid(.wrongType))
        #expect(GarminDoseMessage.parse(["type": "dose02", "nonce": Self.nonceText, "proof": proof]) == .invalid(.wrongType))
        #expect(GarminDoseMessage.parse(["type": "dose01", "proof": proof]) == .invalid(.noNonce))
        #expect(GarminDoseMessage.parse(["type": "dose01", "nonce": Self.nonceText]) == .invalid(.malformed))
        #expect(GarminDoseMessage.parse(["type": "dose01", "nonce": "short", "proof": proof]) == .invalid(.malformed))
        #expect(GarminDoseMessage.parse(["type": "dose01", "nonce": Self.nonceText, "proof": "zz"]) == .invalid(.malformed))
        #expect(GarminDoseMessage.parse(["type": "dose01", "nonce": 5, "proof": proof]) == .invalid(.malformed))
    }

    @Test("A message that names an amount is refused") func amountField() {
        let proof = String(repeating: "ab", count: 32)
        for key in ["amount", "units", "bolus", "dose", "insulin", "u", "Amount", "UNITS", "value"] {
            let message: [String: Any] = ["type": "dose01", "nonce": Self.nonceText, "proof": proof, key: 0.1]
            #expect(GarminDoseMessage.parse(message) == .invalid(.amountField), "key \(key)")
            let text: [String: Any] = ["type": "dose01", "nonce": Self.nonceText, "proof": proof, key: "0.1"]
            #expect(GarminDoseMessage.parse(text) == .invalid(.amountField), "key \(key) as text")
        }
        // Any extra number, whatever its name.
        let numbered: [String: Any] = ["type": "dose01", "nonce": Self.nonceText, "proof": proof, "x": 5]
        #expect(GarminDoseMessage.parse(numbered) == .invalid(.amountField))
        // On a hello too.
        #expect(GarminDoseMessage.parse(["type": "hello", "amount": 0.1] as [String: Any]) == .invalid(.amountField))
        // Any other extra field.
        let extra: [String: Any] = ["type": "dose01", "nonce": Self.nonceText, "proof": proof, "note": "hi"]
        #expect(GarminDoseMessage.parse(extra) == .invalid(.unexpectedField))
        #expect(GarminDoseMessage.parse(["type": "hello", "note": "hi"]) == .invalid(.unexpectedField))
    }

    // MARK: Decision

    @Test("Everything in order: accepted") func accept() {
        #expect(decide() == .accept)
        #expect(GarminDoseRules.preflight(goodFacts()) == nil)
    }

    @Test("Switch off, safe mode, no code") func switches() {
        #expect(decide({ $0.switchOn = false }) == .refuse(.switchOff))
        #expect(decide({ $0.safeMode = true }) == .refuse(.safeMode))
        // Safe mode wins even with the switch on, and is named even with it off.
        #expect(decide({ $0.safeMode = true
            $0.switchOn = false }) == .refuse(.safeMode))
        #expect(decide({ $0.codeSet = false }) == .refuse(.noCodeSet))
        var noExpected = goodAttempt()
        noExpected.expectedProof = nil
        #expect(decide(attempt: noExpected) == .refuse(.noCodeSet))
        #expect(GarminDoseRules.preflight({ var f = goodFacts()
            f.switchOn = false
            return f }()) == .switchOff)
        #expect(GarminDoseRules.preflight({ var f = goodFacts()
            f.safeMode = true
            return f }()) == .safeMode)
        #expect(GarminDoseRules.preflight({ var f = goodFacts()
            f.codeSet = false
            return f }()) == .noCodeSet)

        // The first gate on its own: safe mode, then the switch.
        #expect(GarminDoseRules.switchRefusal(switchOn: true, safeMode: false) == nil)
        #expect(GarminDoseRules.switchRefusal(switchOn: false, safeMode: false) == .switchOff)
        #expect(GarminDoseRules.switchRefusal(switchOn: true, safeMode: true) == .safeMode)
        #expect(GarminDoseRules.switchRefusal(switchOn: false, safeMode: true) == .safeMode)
    }

    @Test("Wrong app or unregistered device") func source() {
        #expect(decide({ $0.fromDoseApp = false }) == .refuse(.wrongApp))
        #expect(decide({ $0.deviceRegistered = false }) == .refuse(.deviceNotRegistered))
        #expect(GarminDoseRules.preflight({ var f = goodFacts()
            f.fromDoseApp = false
            return f }()) == .wrongApp)
        #expect(
            GarminDoseRules.preflight({ var f = goodFacts()
                f.deviceRegistered = false
                return f }())
                == .deviceNotRegistered
        )
    }

    @Test("Nonce: missing, different, used, too old, from the future") func nonce() {
        #expect(decide(nonce: GarminDoseNonce()) == .refuse(.noNonce))
        #expect(decide(nonce: GarminDoseNonce(value: Self.nonceText, issuedAt: nil, used: false)) == .refuse(.noNonce))

        var other = goodAttempt()
        other.nonce = "ffeeddccbbaa99887766554433221100"
        #expect(decide(attempt: other) == .refuse(.unknownNonce))

        var used = goodNonce()
        used.used = true
        #expect(decide(nonce: used) == .refuse(.nonceUsed))

        var atLimit = goodNonce()
        atLimit.issuedAt = Self.now.addingTimeInterval(-60)
        #expect(decide(nonce: atLimit) == .accept)
        var old = goodNonce()
        old.issuedAt = Self.now.addingTimeInterval(-61)
        #expect(decide(nonce: old) == .refuse(.nonceExpired))
        var future = goodNonce()
        future.issuedAt = Self.now.addingTimeInterval(1)
        #expect(decide(nonce: future) == .refuse(.nonceExpired))

        // A nonce the phone holds that is not 32 hex digits is never matched.
        #expect(decide(nonce: GarminDoseNonce(value: "", issuedAt: Self.now, used: false)) == .refuse(.unknownNonce))
    }

    @Test("Wrong proof, and the lock after five wrong codes") func wrongProof() {
        var wrong = goodAttempt()
        wrong.proof = GarminDoseRules.proof(nonce: Self.nonceText, code: "0000")
        #expect(decide(attempt: wrong) == .refuse(.wrongProof))
        // The proof of the right code over another nonce.
        var replayed = goodAttempt()
        replayed.proof = GarminDoseRules.proof(nonce: "ffeeddccbbaa99887766554433221100", code: Self.code)
        #expect(decide(attempt: replayed) == .refuse(.wrongProof))

        #expect(decide({ $0.wrongProofs = 4 }) == .accept)
        #expect(decide({ $0.wrongProofs = 5 }) == .refuse(.lockedOut))
        #expect(GarminDoseRules.preflight({ var f = goodFacts()
            f.wrongProofs = 5
            return f }()) == .lockedOut)
    }

    @Test("Rate limits: 10 minutes apart, 3 in 24 hours") func rateLimits() {
        #expect(decide({ $0.acceptedAt = [self.ago(599)] }) == .refuse(.tooSoon))
        #expect(decide({ $0.acceptedAt = [self.ago(600)] }) == .accept)
        #expect(decide({ $0.acceptedAt = [self.ago(0)] }) == .refuse(.tooSoon))
        // An accept "in the future" on both clocks refuses.
        #expect(decide({ $0.acceptedAt = [self.ago(-3600)] }) == .refuse(.tooSoon))

        let hours: (Double) -> GarminDoseStamp = { self.ago($0 * 3600) }
        #expect(decide({ $0.acceptedAt = [hours(20), hours(10)] }) == .accept)
        #expect(decide({ $0.acceptedAt = [hours(23), hours(10), hours(1)] }) == .refuse(.dailyLimit))
        // The oldest has left the window.
        #expect(decide({ $0.acceptedAt = [hours(24), hours(10), hours(1)] }) == .accept)
        #expect(decide({ $0.acceptedAt = [hours(30), hours(29), hours(28), hours(27)] }) == .accept)
    }

    @Test("Rate limits hold when either clock is changed") func twoClocks() {
        let now = Self.now
        // The wall clock was set FORWARD two hours after an accept one minute ago: the monotonic clock still
        // says one minute.
        let wallForward = GarminDoseStamp(wall: now.addingTimeInterval(-7200), uptime: 500_000 - 60, boot: 3)
        #expect(decide({ $0.acceptedAt = [wallForward] }) == .refuse(.tooSoon))
        // The wall clock was set BACK: the accept looks like it is in the future.
        let wallBack = GarminDoseStamp(wall: now.addingTimeInterval(3600), uptime: 500_000 - 7200, boot: 3)
        #expect(decide({ $0.acceptedAt = [wallBack] }) == .refuse(.tooSoon))
        // Three accepts within 24 h by the monotonic clock, though the wall clock was set forward two days.
        let far: (Double) -> GarminDoseStamp = {
            GarminDoseStamp(wall: now.addingTimeInterval(-48 * 3600 - $0), uptime: 500_000 - $0, boot: 3)
        }
        #expect(decide({ $0.acceptedAt = [far(3 * 3600), far(2 * 3600), far(3600)] }) == .refuse(.dailyLimit))

        // An entry from an earlier boot has only the wall clock.
        let earlierBoot = GarminDoseStamp(wall: now.addingTimeInterval(-300), uptime: 9_000_000, boot: 2)
        #expect(decide({ $0.acceptedAt = [earlierBoot] }) == .refuse(.tooSoon))
        let earlierBootOld = GarminDoseStamp(wall: now.addingTimeInterval(-900), uptime: 9_000_000, boot: 2)
        #expect(decide({ $0.acceptedAt = [earlierBootOld] }) == .accept)
        // An entry marked with a later boot than this one (it should not exist) also has only the wall clock:
        // it refuses while recent and stops counting once it is a day old, so it cannot block for ever.
        let laterBoot = GarminDoseStamp(wall: now.addingTimeInterval(-300), uptime: 0, boot: 4)
        #expect(decide({ $0.acceptedAt = [laterBoot] }) == .refuse(.tooSoon))
        #expect(GarminDoseRules.age(of: laterBoot, facts: goodFacts()) == 300)
        let laterBootOld = GarminDoseStamp(wall: now.addingTimeInterval(-90000), uptime: 0, boot: 4)
        #expect(decide({ $0.acceptedAt = [laterBootOld] }) == .accept)
        #expect(GarminDoseRules.age(of: laterBootOld, facts: goodFacts()) == 90000)
        // Monotonic time running backwards inside one boot is refused.
        let ahead = GarminDoseStamp(wall: now.addingTimeInterval(-3600), uptime: 500_100, boot: 3)
        #expect(decide({ $0.acceptedAt = [ahead] }) == .refuse(.tooSoon))
    }

    @Test("Nothing is accepted in the first 10 minutes after the phone boots") func reboot() {
        #expect(decide({ $0.uptime = 0 }) == .refuse(.rebootRecent))
        #expect(decide({ $0.uptime = 599 }) == .refuse(.rebootRecent))
        #expect(decide({ $0.uptime = 600 }) == .accept)
        #expect(decide({ $0.uptime = -5 }) == .refuse(.rebootRecent))
        #expect(decide({ $0.uptime = Double.nan }) == .refuse(.rebootRecent))
        #expect(GarminDoseRules.preflight({ var f = goodFacts()
            f.uptime = 30
            return f }()) == .rebootRecent)
        // A restart long ago holds nothing: only the time since boot counts.
        #expect(decide({ $0.uptime = 86400
            $0.boot = 9 }) == .accept)
    }

    @Test("The loop must have run in the last 15 minutes") func loopFresh() {
        #expect(decide({ $0.lastLoopAt = nil }) == .refuse(.loopStale))
        #expect(decide({ $0.lastLoopAt = .distantPast }) == .refuse(.loopStale))
        #expect(decide({ $0.lastLoopAt = Self.now.addingTimeInterval(-900) }) == .accept)
        #expect(decide({ $0.lastLoopAt = Self.now.addingTimeInterval(-901) }) == .refuse(.loopStale))
        #expect(decide({ $0.lastLoopAt = Self.now.addingTimeInterval(10) }) == .refuse(.loopStale))
    }

    @Test("Glucose trend: unknown or falling faster than 2 a minute refuses") func trend() {
        #expect(decide({ $0.glucosePerMinute = nil }) == .refuse(.glucoseTrendUnknown))
        #expect(decide({ $0.glucosePerMinute = Double.nan }) == .refuse(.glucoseTrendUnknown))
        #expect(decide({ $0.glucosePerMinute = -Double.infinity }) == .refuse(.glucoseTrendUnknown))
        #expect(decide({ $0.glucosePerMinute = -2 }) == .accept)
        #expect(decide({ $0.glucosePerMinute = -2.01 }) == .refuse(.glucoseFalling))
        #expect(decide({ $0.glucosePerMinute = -6 }) == .refuse(.glucoseFalling))
        #expect(decide({ $0.glucosePerMinute = 0 }) == .accept)
        #expect(decide({ $0.glucosePerMinute = 3 }) == .accept)

        let t = Self.now
        let fiveMin = t.addingTimeInterval(-300)
        #expect(GarminDoseRules.ratePerMinute(latest: 140, latestAt: t, previous: 150, previousAt: fiveMin) == -2)
        #expect(GarminDoseRules.ratePerMinute(latest: 140, latestAt: t, previous: 151, previousAt: fiveMin) == -2.2)
        #expect(GarminDoseRules.ratePerMinute(latest: 150, latestAt: t, previous: 140, previousAt: fiveMin) == 2)
        // No trend: the same moment, out of order, under a minute or over twelve minutes apart.
        #expect(GarminDoseRules.ratePerMinute(latest: 140, latestAt: t, previous: 150, previousAt: t) == nil)
        #expect(GarminDoseRules.ratePerMinute(latest: 140, latestAt: fiveMin, previous: 150, previousAt: t) == nil)
        #expect(
            GarminDoseRules.ratePerMinute(latest: 140, latestAt: t, previous: 150, previousAt: t.addingTimeInterval(-59))
                == nil
        )
        #expect(
            GarminDoseRules.ratePerMinute(latest: 140, latestAt: t, previous: 150, previousAt: t.addingTimeInterval(-721))
                == nil
        )
        #expect(
            GarminDoseRules.ratePerMinute(latest: 140, latestAt: t, previous: 150, previousAt: t.addingTimeInterval(-720))
                != nil
        )
    }

    @Test("IOB must have a recent time, and Trio's own validator must allow it") func iobAndValidator() {
        #expect(decide({ $0.iobAt = nil }) == .refuse(.iobStale))
        #expect(decide({ $0.iobAt = Self.now.addingTimeInterval(-900) }) == .accept)
        #expect(decide({ $0.iobAt = Self.now.addingTimeInterval(-901) }) == .refuse(.iobStale))
        #expect(decide({ $0.iobAt = Self.now.addingTimeInterval(10) }) == .refuse(.iobStale))
        #expect(decide({ $0.iob = nil
            $0.iobAt = nil }) == .refuse(.iobUnknown))

        #expect(decide({ $0.validatorAllowed = false }) == .refuse(.validatorRefused))
        #expect(decide({ $0.validatorAllowed = nil }) == .refuse(.validatorRefused))
        #expect(GarminDoseRules.preflight({ var f = goodFacts()
            f.validatorAllowed = nil
            return f }()) == .validatorRefused)
    }

    @Test("What the watch is told after an accept") func texts() {
        #expect(GarminDose.requestedText == "Requested. Waiting for pump")
        #expect(GarminDose.deliveredText == "Delivered 0.1 U")
        #expect(GarminDose.failedText("Pump suspended") == "Failed: Pump suspended")
        #expect(GarminDose.failedText("a\nb") == "Failed: a b")
        #expect(GarminDose.failedText(String(repeating: "x", count: 300)).count == 80)
        #expect(GarminDose.Wire.final == "final")
    }

    @Test("Glucose: none, stale, from the future, under 100") func glucose() {
        #expect(decide({ $0.glucose = nil }) == .refuse(.noGlucose))
        #expect(decide({ $0.glucoseAt = nil }) == .refuse(.noGlucose))
        #expect(decide({ $0.glucoseAt = Self.now.addingTimeInterval(-720) }) == .accept)
        #expect(decide({ $0.glucoseAt = Self.now.addingTimeInterval(-721) }) == .refuse(.glucoseStale))
        #expect(decide({ $0.glucoseAt = Self.now.addingTimeInterval(5) }) == .refuse(.glucoseStale))
        #expect(decide({ $0.glucose = 100 }) == .accept)
        #expect(decide({ $0.glucose = 99 }) == .refuse(.glucoseLow))
        #expect(decide({ $0.glucose = 54 }) == .refuse(.glucoseLow))
        #expect(decide({ $0.glucose = 0 }) == .refuse(.glucoseLow))
    }

    @Test("Trio's limits: max IOB and max bolus") func limits() {
        #expect(decide({ $0.iob = nil }) == .refuse(.iobUnknown))
        #expect(decide({ $0.iob = Decimal(string: "7.9")
            $0.maxIOB = 8 }) == .accept)
        #expect(decide({ $0.iob = Decimal(string: "7.95")
            $0.maxIOB = 8 }) == .refuse(.overMaxIOB))
        #expect(decide({ $0.iob = 8
            $0.maxIOB = 8 }) == .refuse(.overMaxIOB))
        #expect(decide({ $0.iob = 0
            $0.maxIOB = 0 }) == .refuse(.overMaxIOB))
        // Negative IOB leaves room.
        #expect(decide({ $0.iob = -1
            $0.maxIOB = 0 }) == .accept)
        #expect(decide({ $0.maxBolus = Decimal(string: "0.1")! }) == .accept)
        #expect(decide({ $0.maxBolus = Decimal(string: "0.05")! }) == .refuse(.overMaxBolus))
        #expect(decide({ $0.maxBolus = 0 }) == .refuse(.overMaxBolus))
    }

    @Test("Pump: missing, suspended, bolusing, cannot give 0.1 U") func pump() {
        #expect(decide({ $0.pumpPresent = false }) == .refuse(.noPump))
        #expect(decide({ $0.pumpSuspended = true }) == .refuse(.pumpSuspended))
        #expect(decide({ $0.bolusInProgress = true }) == .refuse(.bolusInProgress))
        #expect(decide({ $0.roundedAmount = nil }) == .refuse(.amountNotSupported))
        #expect(decide({ $0.roundedAmount = 0 }) == .refuse(.amountNotSupported))
        #expect(decide({ $0.roundedAmount = Decimal(string: "0.15") }) == .refuse(.amountNotSupported))
        #expect(decide({ $0.roundedAmount = 1 }) == .refuse(.amountNotSupported))
    }

    @Test("Every refusal has a short text with no secret in it, and every reason is reachable") func reasons() {
        for reason in GarminDoseRefusal.allCases {
            #expect(!reason.why.isEmpty)
            #expect(reason.why.count <= 60, "\(reason.rawValue) is too long for the watch")
            #expect(!reason.why.contains(Self.code))
        }
        // The reasons the decision itself can give (the parser gives malformed, wrongType, amountField,
        // unexpectedField; the gate gives internalError).
        let reached: Set<GarminDoseRefusal> = [
            .wrongApp, .deviceNotRegistered, .switchOff, .safeMode, .noCodeSet, .lockedOut, .noNonce, .unknownNonce,
            .nonceUsed, .nonceExpired, .wrongProof, .tooSoon, .dailyLimit, .noGlucose, .glucoseStale, .glucoseLow,
            .iobUnknown, .overMaxIOB, .overMaxBolus, .noPump, .pumpSuspended, .bolusInProgress, .amountNotSupported,
            .rebootRecent, .loopStale, .glucoseTrendUnknown, .glucoseFalling, .iobStale, .validatorRefused
        ]
        let elsewhere: Set<GarminDoseRefusal> = [.malformed, .wrongType, .amountField, .unexpectedField, .internalError]
        #expect(reached.union(elsewhere) == Set(GarminDoseRefusal.allCases))
    }

    // MARK: Gate

    @Test("Gate: hello issues a nonce only when ready; one dose per nonce; the ledger limits the next") func gate() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = FakeClock()
        let gate = makeGate(defaults, clock)
        var facts = goodFacts()

        // Not ready: no nonce.
        facts.switchOn = false
        let off = gate.hello(facts)
        #expect(off.nonce == nil)
        #expect(off.refusal == .switchOff)
        // A dose01 without a hello that issued a nonce.
        facts.switchOn = true
        #expect(
            gate.resolve(facts, nonce: Self.nonceText, proof: String(repeating: "a", count: 64), code: Self.code)
                == .refuse(.noNonce)
        )

        // Ready.
        let ready = gate.hello(facts)
        let nonce = try #require(ready.nonce)
        #expect(ready.refusal == nil)
        #expect(GarminDose.isHex(nonce, length: 32))
        let proof = GarminDoseRules.proof(nonce: nonce, code: Self.code)

        // No code stored on the phone.
        #expect(gate.resolve(facts, nonce: nonce, proof: proof, code: nil) == .refuse(.noCodeSet))
        // That attempt spent the nonce: the right proof is now refused.
        #expect(gate.resolve(facts, nonce: nonce, proof: proof, code: Self.code) == .refuse(.nonceUsed))
        #expect(gate.acceptedTimes(now: facts.now).isEmpty)

        // A fresh hello, the right proof: accepted once.
        let second = try #require(gate.hello(facts).nonce)
        #expect(second != nonce)
        let secondProof = GarminDoseRules.proof(nonce: second, code: Self.code)
        #expect(gate.resolve(facts, nonce: second, proof: secondProof, code: Self.code) == .accept)
        #expect(gate.acceptedTimes(now: facts.now) == [facts.now])
        // The same message again.
        #expect(gate.resolve(facts, nonce: second, proof: secondProof, code: Self.code) == .refuse(.nonceUsed))

        // Within 10 minutes even hello says no, and issues nothing.
        facts.now = Self.now.addingTimeInterval(300)
        clock.uptime += 300
        let soon = gate.hello(facts)
        #expect(soon.nonce == nil)
        #expect(soon.refusal == .tooSoon)

        // A new gate on the same store (the app restarted, the phone did not) still knows the ledger.
        let restarted = makeGate(defaults, clock)
        #expect(restarted.hello(facts).refusal == .tooSoon)
        #expect(restarted.acceptedTimes(now: facts.now) == [Self.now])

        // The wall clock is set forward a day; the monotonic clock has moved 5 minutes: still too soon.
        facts.now = Self.now.addingTimeInterval(86400 + 300)
        facts.lastLoopAt = facts.now.addingTimeInterval(-100)
        facts.glucoseAt = facts.now.addingTimeInterval(-100)
        facts.iobAt = facts.now.addingTimeInterval(-100)
        #expect(restarted.hello(facts).refusal == .tooSoon)
        #expect(restarted.acceptedTimes(now: facts.now) == [Self.now])
        // Ten minutes on both clocks: ready again.
        clock.uptime += 300
        #expect(restarted.hello(facts).refusal == nil)
    }

    @Test("Gate: after a restart the first 10 minutes of uptime refuse, and old entries keep the wall clock") func gateReboot() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = FakeClock()
        let gate = makeGate(defaults, clock)
        var facts = goodFacts()
        let nonce = try #require(gate.hello(facts).nonce)
        #expect(
            gate.resolve(facts, nonce: nonce, proof: GarminDoseRules.proof(nonce: nonce, code: Self.code), code: Self.code)
                == .accept
        )

        // The phone restarted (the monotonic clock is behind where it was), 5 minutes of wall time later.
        func at(_ seconds: TimeInterval) {
            facts.now = Self.now.addingTimeInterval(seconds)
            facts.lastLoopAt = facts.now.addingTimeInterval(-100)
            facts.glucoseAt = facts.now.addingTimeInterval(-100)
            facts.iobAt = facts.now.addingTimeInterval(-100)
        }
        clock.uptime = 40
        at(300)
        #expect(gate.hello(facts).refusal == .tooSoon)
        // The accept is past its 10 minutes on the wall clock, but the phone has been up under 10 minutes.
        clock.uptime = 400
        at(660)
        #expect(gate.hello(facts).refusal == .rebootRecent)
        clock.uptime = 640
        at(900)
        #expect(gate.hello(facts).refusal == nil)
        #expect(gate.acceptedTimes(now: facts.now) == [Self.now])

        // A phone restarted long ago (a new gate, uptime of a day) refuses nothing on that account.
        clock.marker = "boot-b"
        clock.uptime = 86400
        at(1200)
        #expect(makeGate(defaults, clock).hello(facts).refusal == nil)
    }

    @Test("Gate: removing the code clears the lockout but keeps the dose record and its limits") func gateRemoveCode() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = FakeClock()
        let gate = makeGate(defaults, clock)
        let facts = goodFacts()
        let nonce = try #require(gate.hello(facts).nonce)
        #expect(
            gate.resolve(facts, nonce: nonce, proof: GarminDoseRules.proof(nonce: nonce, code: Self.code), code: Self.code)
                == .accept
        )
        defaults.set(GarminDose.wrongProofLimit, forKey: GarminDoseGate.wrongProofsName)
        #expect(gate.acceptedTimes(now: facts.now).count == 1)
        #expect(gate.wrongProofs == GarminDose.wrongProofLimit)

        gate.codeWasRemoved()
        #expect(gate.acceptedTimes(now: facts.now).count == 1)
        #expect(gate.wrongProofs == 0)
        // The dose a moment ago still counts: the 10-minute limit refuses the next hello.
        #expect(gate.hello(facts).refusal != nil)
    }

    @Test("Gate: an old nonce is replaced by a new hello; wrong codes count up and lock") func gateWrongCodes() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = FakeClock()
        let gate = makeGate(defaults, clock)
        let facts = goodFacts()

        let first = try #require(gate.hello(facts).nonce)
        let second = try #require(gate.hello(facts).nonce)
        // The first nonce was cancelled by the second hello.
        #expect(
            gate.resolve(facts, nonce: first, proof: GarminDoseRules.proof(nonce: first, code: Self.code), code: Self.code)
                == .refuse(.unknownNonce)
        )
        // ...and that attempt spent the second one too.
        #expect(
            gate.resolve(facts, nonce: second, proof: GarminDoseRules.proof(nonce: second, code: Self.code), code: Self.code)
                == .refuse(.nonceUsed)
        )
        #expect(gate.wrongProofs == 0)

        for attempt in 1 ... GarminDose.wrongProofLimit {
            let nonce = try #require(gate.hello(facts).nonce)
            let wrong = GarminDoseRules.proof(nonce: nonce, code: "0000")
            #expect(gate.resolve(facts, nonce: nonce, proof: wrong, code: Self.code) == .refuse(.wrongProof))
            #expect(gate.wrongProofs == attempt)
        }
        // Locked: no nonce, and nothing is accepted.
        let locked = gate.hello(facts)
        #expect(locked.nonce == nil)
        #expect(locked.refusal == .lockedOut)
        #expect(gate.acceptedTimes(now: facts.now).isEmpty)

        // Setting the code again on the phone unlocks it.
        gate.codeWasSet()
        #expect(gate.wrongProofs == 0)
        let nonce = try #require(gate.hello(facts).nonce)
        #expect(
            gate.resolve(facts, nonce: nonce, proof: GarminDoseRules.proof(nonce: nonce, code: Self.code), code: Self.code)
                == .accept
        )
    }

    @Test("Gate: an expired nonce is refused") func gateExpiry() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = FakeClock()
        let gate = makeGate(defaults, clock)
        var facts = goodFacts()
        let nonce = try #require(gate.hello(facts).nonce)
        facts.now = Self.now.addingTimeInterval(61)
        clock.uptime += 61
        #expect(
            gate.resolve(facts, nonce: nonce, proof: GarminDoseRules.proof(nonce: nonce, code: Self.code), code: Self.code)
                == .refuse(.nonceExpired)
        )
        #expect(gate.acceptedTimes(now: facts.now).isEmpty)
    }

    @Test("The settings status line") func statusLine() {
        #expect(
            GarminDoseSettingsSection.status(codeSet: false, wrongProofs: 0, acceptedInDay: 0)
                == "No code set: nothing can be requested. Accepted in the last 24 hours: 0 of 3."
        )
        #expect(
            GarminDoseSettingsSection.status(codeSet: true, wrongProofs: 2, acceptedInDay: 1)
                == "Code set. Wrong codes in a row: 2. Accepted in the last 24 hours: 1 of 3."
        )
        #expect(
            GarminDoseSettingsSection.status(codeSet: true, wrongProofs: 5, acceptedInDay: 3)
                == "Code set. Locked after 5 wrong codes: set the code again. Accepted in the last 24 hours: 3 of 3."
        )
    }
}
