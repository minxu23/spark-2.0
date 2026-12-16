import SwiftUI

struct SparkMacApp: App {
    @State private var prefs = ReaderPreferences(defaults: ReaderPreferences.preview ? nil : .standard)
    var body: some Scene {
        WindowGroup("Spark 2.0") {
            LibraryWindow()
                .environment(prefs)
                .frame(minWidth: 680, minHeight: 520)
        }
        .defaultSize(width: 1260, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands { LibraryCommands() }
    }
}
