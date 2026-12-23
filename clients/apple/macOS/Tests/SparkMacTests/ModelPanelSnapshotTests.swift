import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor
struct ModelPanelSnapshotTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_MODEL19_SNAPSHOT"] != nil))
    func modelWindowInFourPalettes() async throws {
        _ = NSApplication.shared
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_MODEL19_SNAPSHOT"])
        try #require(!path.isEmpty)
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let suite = "Spark.ModelPanelSnapshot." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        let root = try WorkflowTests().root()
        let originalPalette = PaletteSelection.app.value
        defer {
            PaletteSelection.app.value = originalPalette
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: root)
        }

        let jobs = LibraryJobs(try LibraryLocation(root), defaults: defaults)

        for role in ModelRole.allCases {
            jobs.setProvider(.local, for: role)
            jobs.setModel(role == .answer ? "qwen3:8b" : "qwen3:4b", for: role)
        }
        jobs.setProvider(nil, for: .report)
        jobs.setModel("", for: .report)
        try #require(ModelRole.allCases.allSatisfy { jobs.target($0).provider == .local })

        for palette in AppPalette.allCases {
            PaletteSelection.app.value = palette
            for advanced in [false, true] {
                jobs.setProvider(advanced ? .router : .local, for:.answer)
                jobs.setModel(advanced ? "google/gemini-3.8-flash" : "qwen3:8b", for:.answer)
                let mode = advanced ? "高级展开" : "默认"
                let panel = ProfilePanelFrame(title: "助手与模型", id: "profile.models.title") {
                    Form {
                        ModelPanel(jobs: jobs, advancedExpanded: advanced, usageStore: .init(directory:root.appendingPathComponent("usage")),
                                   keyStore:{ ModelKeyStore($0, home:root, defaults:defaults, environment:{ _ in "fixture" }) })
                    }
                        .formStyle(.grouped)
                        .scrollContentBackground(.hidden)
                }
                .defaultAppStorage(defaults)
                try await ShelfTests().capture(panel, CGSize(width: advanced ? 620 : 520, height: advanced ? 1640 : 1070),
                                               folder, "模型配置-\(palette.title)-\(mode)")
            }
        }
    }

}
