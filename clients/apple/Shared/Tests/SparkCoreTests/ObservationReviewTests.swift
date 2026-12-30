import Foundation
import Testing
@testable import SparkCore

struct ObservationReviewTests {
    @Test(arguments:0..<60) func independentSamples(_ n:Int) throws {
        let xy = ["原件","译文","采访节选","更正","独立复现","同名异作"][n % 6]
        let texts = (0...10).map { "\(xy)\($0) · \(n) 🌏" }
        let sources = texts.enumerated().map { ResearchEvidence.Source(id:"\($0.offset)",carrier:nil,paragraphs:[$0.element]) }
        let corpus = try ResearchCorpus(texts.map{ .init(title:xy,paragraphs:[$0]) })
        let line = "【事实】实验" + (1...11).map { "[E\($0)]" }.joined()
        let claims = ["A","B"].map { ResearchArchive.Claim(id:$0,chapter:"",paragraph:line,pending:false) }
        let graph = try ResearchEvidence(corpus:corpus,sources:sources,claims:claims)
        let anchors = graph.anchors.filter { $0.claim == "A" }
        let group = "实验\(n)"
        var history = try anchors.map { a in
            try ObservationReview(source:sources[a.source-1],anchor:a,origin:group,
                sample:"共享样本",conditions:"同一对照",reason:"逐段核对",action:.verified,checked:.distantPast)
        }
        let reviewed = graph.applying(history)
        #expect(reviewed.observations(for:"A").count == 1)
        #expect(reviewed.observations(for:"A") == reviewed.observations(for:"B"))
        history.append(try ObservationReview(source:sources[0],anchor:anchors[0],origin:"另一实验\(n)",
            sample:"共享样本",conditions:"独立运行",reason:"误合并后拆分",action:.verified,checked:.now))
        let split = graph.applying(history.reversed())
        #expect(split.observations(for:"A").count == 2)
        #expect(split.dependencies(for:"B").values.first?.count == 2)
        history.append(try ObservationReview(source:sources[0],anchor:anchors[0],origin:"",
            sample:"",conditions:"",reason:"已核对撤稿通知",action:.retracted,checked:.distantFuture))
        #expect(graph.applying(history).observations(for:"A").count == 1)
        #expect(graph.anchors.allSatisfy { $0.observation == nil })
    }
}

extension ObservationReviewTests {
    /// Fixed, reviewed metadata, not an evaluation of automatic extraction.
    /// Pair labels are independent of the order in which the reviews are applied.
    @Test func originPairs() throws {
        typealias Link = ResearchEvidence.Anchor.Connection
        var labels = [(expected:Link,actual:Link)]()
        for medium in ["论文","访谈","会议","文章","播客","预印本"] {
            for variant in 0..<10 {
                let text = "实测完整周期十小时。"
                let second = ["Cycle time was 10 hours.","同一结果的节选。","同研究另一组用时九小时。",
                              "另一研究使用相同测试集。","不同实验未能复现。","同标题，另一实验。",
                              "一份无法核对来源的摘录。","作者已更正。","期刊撤回。","两位核查人意见不一。"][variant]
                let source = variant == 2 ? "work-A" : "work-B"
                let corpus = try ResearchCorpus([.init(title:medium,paragraphs:[text]),.init(title:medium,paragraphs:[second])])
                let sources = [ResearchEvidence.Source(id:"a",carrier:"work-A",paragraphs:[text]),
                               ResearchEvidence.Source(id:"b",carrier:source,paragraphs:[second])]
                let claim = ResearchArchive.Claim(id:"C",chapter:"",paragraph:"【事实】周期 [E1][E2]",pending:false)
                let graph = try ResearchEvidence(corpus:corpus,sources:sources,claims:[claim])
                func review(_ n:Int,_ origin:String,_ sample:String,_ action:ObservationReview.Action = .verified,
                            _ date:Date = .distantPast) throws -> ObservationReview {
                    guard let link = graph.anchors.first(where:{ $0.source == n }) else { throw ResearchFailure("样例缺少来源锚点") }
                    return try .init(source:sources[n-1],anchor:link,origin:origin,sample:sample,
                        conditions:"同周期",reason:"逐段比对实验记录",action:action,checked:date,specific:true)
                }
                var reviews = [try review(1,"run-1","control")]
                let expected:Link
                switch variant {
                case 0,1:
                    expected = .repeated
                    reviews.append(try review(2,"run-1","control"))
                case 2,3:
                    expected = .sharedControl
                    reviews.append(try review(2,"run-2","control"))
                case 4,5:
                    expected = .separateObservation
                    reviews.append(try review(2,"run-2","other"))
                case 6:
                    expected = .unresolved
                case 7,8:
                    expected = .unresolved
                    reviews += [try review(2,"run-1","control"),
                                try review(2,"","",variant == 7 ? .corrected : .retracted,.distantFuture)]
                default:
                    expected = .unresolved
                    reviews += [try review(2,"run-1","control"),try review(2,"run-2","other")]
                }
                let anchors = graph.applying(reviews.reversed()).anchors
                try #require(anchors.count == 2)
                let actual = anchors[0].connection(to:anchors[1])
                #expect(actual == expected)
                labels.append((expected,actual))
            }
        }
        #expect(labels.count == 60)
        #expect(labels.count(where:{ $0.expected == .repeated }) == 12)
        #expect(labels.count(where:{ $0.actual == .unresolved }) == 24)
        #expect(labels.count(where:{ $0.expected != .repeated && $0.actual == .repeated }) == 0)
        #expect(labels.count(where:{ $0.expected == .repeated && $0.actual != .repeated }) == 0)
        #expect(labels.count(where:{ $0.expected != .separateObservation && $0.actual == .separateObservation }) == 0)
    }
}
