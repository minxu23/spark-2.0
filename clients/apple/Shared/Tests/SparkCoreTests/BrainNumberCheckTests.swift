import Testing
@testable import SparkCore

/// Cases taken from revisions the V77 runs wrongly refused.
struct BrainNumberCheckTests {
    typealias Bank = ResearchPipeline.SentenceBank

    @Test func labelsAreNotClaimedNumbers() {
        #expect(Bank.ungroundedNumbers(in:"资料8作者把闭环定义为修改、保留、再用。",against:["三个动作缺一不可。"]) == [])
        #expect(Bank.ungroundedNumbers(in:"资料14作者提出竞争解释。",against:["摩擦会打破假设。"]) == [])
        #expect(Bank.ungroundedNumbers(in:"工作假设H1：至少要持久保存修改。",against:["缺一不可。"]) == [])
    }

    @Test func englishNumberWordsGroundDigits() {
        #expect(Bank.ungroundedNumbers(in:"持硕士学位者为4/11对24/46。",against:["four out of 11, compared to 24 out of 46"]) == [])
    }

    @Test func realNumbersAreStillRefused() {
        #expect(Bank.ungroundedNumbers(in:"单会话63秒。",against:["用了 200 秒，其中约 83 秒在等。"]) == ["63"])
        #expect(Bank.ungroundedNumbers(in:"资料有8份。",against:["若干份。"]) == ["8"])
        #expect(Bank.ungroundedNumbers(in:"快了1倍。",against:["one of them was faster"]) == ["1"])
        #expect(Bank.ungroundedNumbers(in:"需要4台H100。",against:["four machines"]) == ["100"])
    }
}
