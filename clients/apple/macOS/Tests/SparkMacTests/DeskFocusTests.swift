import Foundation
import SparkMobile
import Testing
import os
@testable import SparkMac

@MainActor struct DeskFocusTests {
    private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("focus-" + UUID().uuidString) }

    private func model(_ asked: OSAllocatedUnfairLock<Int>) -> DeskFocus.Model {
        .init(ModelChoice(provider: .openRouter, model: "sample/model"), key: "sample") { _ in
            asked.withLock { $0 += 1 }
            return (data: Data(), status: 500)
        }
    }

    private var readings: [DeskFocus.Reading] {
        (1...4).map { .init(id: "样例\($0)", title: "样例标题\($0)", source: "样例来源", words: "样例正文", moment: Date(), isClipped: true) }
    }

    @Test func nothingIsAskedBeforeBothSwitchesAreOn() async {
        let desk = DeskFocus(), asked = OSAllocatedUnfairLock(initialState: 0), rows = readings
        desk.open(folder())
        #expect(!desk.focus.isOn && !desk.spending.isOn)
        desk.update(model(asked), readings: { rows }, stillAllowed: { true })
        desk.setFocus(on: true)
        desk.update(model(asked), readings: { rows }, stillAllowed: { true })
        #expect(desk.addOrg("样例机构") == nil)
        desk.updateOrgs(model(asked), naming: { _ in rows }, stillAllowed: { true })
        await desk.settled()
        #expect(asked.withLock { $0 } == 0)
    }

    @Test func aDayIsPaidForOnce() async {
        let desk = DeskFocus(), asked = OSAllocatedUnfairLock(initialState: 0), rows = readings, place = folder()
        desk.open(place)
        desk.setSpending(on: true)
        desk.setFocus(on: true)
        desk.update(model(asked), readings: { rows }, stillAllowed: { true })
        await desk.settled()
        let first = asked.withLock { $0 }
        #expect(first > 0)
        desk.update(model(asked), readings: { rows }, stillAllowed: { true })
        await desk.settled()
        #expect(asked.withLock { $0 } == first)
    }

    @Test func theKeptFolderIsTheSameEveryTimeAndOutsideTheLibrary() {
        let library = URL(fileURLWithPath: "/tmp/sample-library")
        #expect(FocusFolder.url(for: library) == FocusFolder.url(for: library))
        #expect(!FocusFolder.url(for: library).path.hasPrefix(library.path))
    }
}
