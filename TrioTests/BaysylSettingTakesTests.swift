import Foundation
import Testing

@testable import Trio

@Suite("Baysyl setting takes") struct BaysylSettingTakesTests {
    @Test("Decodes good rows, skips bad ones") func decode() {
        let raw: [Any] = [
            ["label": "Fat and Protein Percentage", "verdict": "test", "to": "50 %", "percent": 60, "why": "Fewer late lows."],
            ["label": "Autosens Max", "verdict": "keep", "to": "1.2", "percent": 70, "why": "Set on purpose."],
            ["label": "No verdict", "why": "x"],
            ["label": "Bad verdict", "verdict": "apply", "why": "x"],
            ["verdict": "keep", "why": "no label"],
            "junk"
        ]
        let takes = BaysylSettingTakes.decode(raw)
        #expect(takes?.count == 2)
        #expect(takes?[0].to == "50 %")
        #expect(takes?[0].percent == 60)
        #expect(takes?[1].to == nil) // a suggested value is kept only for a test verdict
    }

    @Test("Nothing usable is nil") func empty() {
        #expect(BaysylSettingTakes.decode(nil) == nil)
        #expect(BaysylSettingTakes.decode("text") == nil)
        #expect(BaysylSettingTakes.decode([["label": "x"]]) == nil)
    }

    @Test("Lookup ignores case and outer spaces") func lookup() {
        let takes = [BaysylSettingTake(label: "SMB Delivery Ratio", verdict: .study, to: nil, percent: nil, why: "Replay first.")]
        #expect(BaysylSettingTakes.take(for: " smb delivery ratio ", in: takes) != nil)
        #expect(BaysylSettingTakes.take(for: "SMB Interval", in: takes) == nil)
        #expect(BaysylSettingTakes.take(for: "SMB Delivery Ratio", in: nil) == nil)
    }

    @Test("Headline text") func headline() {
        #expect(
            BaysylSettingTakes
                .headline(.init(label: "a", verdict: .test, to: "50 %", percent: 60, why: "w")) == "Baysyl: try 50 % · 60% sure"
        )
        #expect(
            BaysylSettingTakes
                .headline(.init(label: "a", verdict: .keep, to: nil, percent: nil, why: "w")) == "Baysyl: keep as it is"
        )
        #expect(
            BaysylSettingTakes
                .headline(.init(label: "a", verdict: .study, to: nil, percent: nil, why: "w")) == "Baysyl: studying this one"
        )
    }

    @Test("A brief carries takes through the decoder") func inBrief() throws {
        let json = #"{"v":1,"headline":"h","takes":[{"label":"Maximum Bolus","verdict":"keep","why":"Fine."}]}"#
        let brief = try BaysylBriefDecoder.decode(Data(json.utf8)).get()
        #expect(brief.takes?.first?.label == "Maximum Bolus")
        let old = try BaysylBriefDecoder.decode(Data(#"{"v":1,"headline":"h"}"#.utf8)).get()
        #expect(old.takes == nil)
    }

    @Test("Schedule blocks: picked by kind, in order, with a clean headline") func blocks() {
        let takes = [
            BaysylSettingTake(label: "basal@00:00", verdict: .keep, to: nil, percent: 60, why: "a"),
            BaysylSettingTake(label: "Autosens Max", verdict: .keep, to: nil, percent: nil, why: "b"),
            BaysylSettingTake(label: "isf@21:00", verdict: .test, to: "60", percent: 55, why: "c"),
            BaysylSettingTake(label: "basal@10:00", verdict: .test, to: "0.90", percent: 65, why: "d")
        ]
        let basal = BaysylSettingTakes.blocks(for: "basal", in: takes)
        #expect(basal.map(\.label) == ["basal@00:00", "basal@10:00"])
        #expect(BaysylSettingTakes.blocks(for: "cr", in: takes).isEmpty)
        #expect(BaysylSettingTakes.blocks(for: "basal", in: nil).isEmpty)
        #expect(BaysylSettingTakes.blockHeadline(basal[1]) == "10:00  try 0.90 · 65% sure")
        #expect(BaysylSettingTakes.blockHeadline(basal[0]) == "00:00  keep · 60% sure")
        // A schedule row never shows up under a plain setting.
        #expect(BaysylSettingTakes.take(for: "basal", in: takes) == nil)
    }

    @Test("A saved value settles its suggestion") func settled() {
        let takes = [
            BaysylSettingTake(label: "basal@10:00", verdict: .test, to: "0.90", percent: 65, why: "d"),
            BaysylSettingTake(label: "basal@02:00", verdict: .test, to: "0.60", percent: 60, why: "e"),
            BaysylSettingTake(label: "isf@21:00", verdict: .test, to: "60, later", percent: 55, why: "f")
        ]
        let saved: [(minutes: Int, value: Decimal)] = [(0, 0.5), (120, 0.55), (600, 0.9), (840, 0.7)]
        let out = BaysylSettingTakes.settled(takes, saved: saved)
        #expect(out[0].verdict == .keep && out[0].to == nil)
        #expect(out[1].verdict == .test) // 0.55 saved, 0.60 wanted: still a suggestion
        #expect(out[2].verdict == .test) // not a plain number: left alone
        #expect(BaysylScheduleTakesList.buttonTitle(out) == "Baysyl recommends (2)")
        #expect(BaysylSettingTakes.minutes("10:00") == 600)
        #expect(BaysylSettingTakes.minutes("24:00") == nil)
    }
}
