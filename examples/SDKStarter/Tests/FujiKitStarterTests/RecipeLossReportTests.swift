import FujiKit
import Testing
@testable import FujiKitStarter

struct RecipeLossReportTests {
    private func snapshot(_ props: [(UInt16, String)]) -> SlotSnapshot {
        SlotSnapshot(slot: 7, name: "Private example", props: props.map {
            SlotSnapshot.Prop(id: Int($0.0), hex: $0.1)
        })
    }

    @Test func whitePriorityIsDistinctEvenWhenRecipeConversionFails() {
        let slot = snapshot([
            (FujiProp.whiteBalance, "2080"), (FujiProp.smoothSkin, "0200"),
            (FujiProp.dRangePriority, "0080"), (FujiProp.filmSimulation, "0100"),
            (FujiProp.grain, "0100"), (FujiProp.dynamicRange, "6400"),
        ])
        #expect(slot.recipe == nil)
        let report = RecipeLossReport(slot)
        #expect(report.whiteBalance == .omitted("Auto White Priority"))
        #expect(report.smoothSkin == .omitted("Weak"))
        #expect(report.dRangePriority == .omitted("Auto"))
        var auto = slot
        auto.props[0].hex = "0200"
        #expect(auto.recipe?.whiteBalance == .auto)
        #expect(RecipeLossReport(auto).whiteBalance == .represented("Auto"))
        #expect(RecipeLossReport(auto).smoothSkin == .omitted("Weak"))
        #expect(RecipeLossReport(snapshot([(FujiProp.whiteBalance, "2180")])).whiteBalance == .represented("Auto Ambience"))
    }

    @Test func offAndZeroRequireEvidence() {
        let missing = RecipeLossReport(snapshot([]))
        #expect(missing.whiteBalance == .missing)
        #expect(missing.smoothSkin == .missing)
        #expect(missing.dRangePriority == .missing)
        #expect(missing.warmCool == .missing)
        #expect(missing.magentaGreen == .missing)
        let report = RecipeLossReport(snapshot([
            (FujiProp.smoothSkin, "0100"), (FujiProp.dRangePriority, "0000"),
            (FujiProp.filmSimulation, "0600"), (FujiProp.monoWarmCool, "0000"),
        ]))
        #expect(report.smoothSkin == .neutral("Off"))
        #expect(report.dRangePriority == .neutral("Off"))
        #expect(report.warmCool == .neutral("0"))
    }

    @Test func tintUsesSignedDialStepsOnlyForMonochrome() {
        let tint = [(FujiProp.monoWarmCool, "4cff"), (FujiProp.monoMagentaGreen, "1e00")]
        let mono = RecipeLossReport(snapshot(tint + [(FujiProp.filmSimulation, "0c00")]))
        #expect(mono.warmCool == .omitted("-18"))
        #expect(mono.magentaGreen == .omitted("3"))
        let color = RecipeLossReport(snapshot(tint + [(FujiProp.filmSimulation, "0100")]))
        #expect(color.warmCool == .inactive)
        #expect(color.magentaGreen == .inactive)
        #expect(RecipeLossReport(snapshot(tint)).warmCool == .unknown)
        #expect(RecipeLossReport(snapshot(tint + [(FujiProp.filmSimulation, "ffff")])).magentaGreen == .unknown)
    }

    @Test func invalidAndDuplicateReadingsStayUnknownAndPrivate() {
        let slot = snapshot([
            (FujiProp.whiteBalance, "efbe"), (FujiProp.smoothSkin, "0000"),
            (FujiProp.dRangePriority, "0000"), (FujiProp.dRangePriority, "oops"),
            (FujiProp.filmSimulation, "0600"), (FujiProp.monoWarmCool, "0500"),
            (FujiProp.monoMagentaGreen, "be00"),
        ])
        let report = RecipeLossReport(slot)
        #expect(report.whiteBalance == .unknown)
        #expect(report.smoothSkin == .unknown)
        #expect(report.dRangePriority == .unknown)
        #expect(report.warmCool == .unknown)
        #expect(report.magentaGreen == .unknown)
        let text = String(describing: report)
        for privateValue in [slot.name, "efbe", "oops", String(FujiProp.whiteBalance)] {
            #expect(!text.contains(privateValue))
        }
        for bad in ["zzzz", "01", "01000000", "ffff"] {
            #expect(RecipeLossReport(snapshot([(FujiProp.smoothSkin, bad)])).smoothSkin == .unknown)
        }
    }
}
