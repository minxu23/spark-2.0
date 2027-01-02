import AppKit
import SwiftUI

struct SparkMacApp: App {
    @NSApplicationDelegateAdaptor(ServiceExit.self) private var serviceExit
    @State private var prefs = ReaderPreferences(defaults: (ReaderPreferences.preview || MediaWindowCheck.requested) ? nil : .standard, selection: .app)
    var body: some Scene {
        WindowGroup("Spark 2.0") {
            Group {
                #if SPARK_PODCAST_AUDIT
                PodcastWindowAudit()
                #elseif SPARK_WINDOW_AUDIT
                WindowAudit()
                #else
                MacLibraryWindow(defaults: MediaWindowCheck.requested ? nil : .standard)
                #endif
            }
                .environment(prefs)
                // 系统语言里繁体排在简体前面时，标点会居中。只设 locale 没有效果。
                // 直接写在代码里的文字看应用包的语言，要靠 Info.plist 的 CFBundleDevelopmentRegion。
                .typesettingLanguage(.init(languageCode: .chinese, script: .hanSimplified))
                .frame(minWidth: 680, minHeight: 520)
                .onChange(of: prefs.icon, initial: true) { _, icon in if !MediaWindowCheck.requested { icon.apply() } }
        }
        .defaultSize(width: 1260, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands { LibraryCommands() }
    }
}

extension EnvironmentValues {
    @Entry var sparkLibrarySession: LibrarySession?
    @Entry var sparkReconnectOriginal: LibraryReconnectAction?
}

struct LibraryReconnectAction: Equatable {
    let session: ObjectIdentifier
    let location: LibraryLocation
    let perform: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.location == rhs.location
    }
}

struct MacLibraryWindow: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: LibrarySession
    @State private var paused: LibraryLocation?
    @State private var choosingOriginal = false
    @State private var browsingExample = false
    @State private var reconnectingOriginal = false
    @State private var recoveryMessage = ""
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        _session = State(initialValue: LibrarySession(defaults: defaults))
    }

    var body: some View {
        let workspace = session.workspace
        let blocking = session.phase != nil || paused != nil
        let showWelcome = session.welcome && !browsingExample
        ZStack {
            if workspace.isLocal || !showWelcome {
                GeometryReader { geometry in
                    WorkspaceView(workspace: workspace, session: browsingExample ? nil : session)
                        .id(ObjectIdentifier(workspace))
                        .overlay(alignment: .topTrailing) {
                            if workspace.showsEmptyLibrary {
                                EmptyLibraryStart(workspace: workspace)
                                    .frame(width: geometry.size.width - (geometry.size.width >= 960 ? 212 : 0))
                                    .padding(.top, 61)
                            }
                        }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !browsingExample, let jobs = workspace.jobs { TaskBar(board: jobs.board, jobs: jobs, workspace: workspace) }
                    if browsingExample {
                        HStack {
                            Label(workspace.services.isEmpty ? "内置示例资料" : "书架是内置示例，远端资料从「我的」打开", systemImage: "books.vertical").foregroundStyle(Theme.muted)
                            Spacer()
                            Button("返回资料库起始页") { browsingExample = false }
                        }.padding(.horizontal, 20).padding(.vertical, 8).background(Theme.sidebar)
                    }
                }
                .opacity(showWelcome ? 0 : 1)
                .disabled(blocking || showWelcome)
                .accessibilityHidden(blocking || showWelcome)
            }
            if session.showsWelcomePage && !browsingExample {
                let covered = paused != nil || (session.phase != nil && session.opening == nil)
                WelcomeView(session: session, openExample: { browsingExample = true })
                    .disabled(covered)
                    .accessibilityHidden(covered)
            }
            if let paused {
                LibraryAccessInterrupted(
                    location: paused, message: recoveryMessage,
                    busy: session.busy || choosingOriginal || workspace.jobs?.hasServiceWork == true,
                    chooseOriginal: { reselect(paused) },
                    chooseOther: { session.choose() }
                )
            }
            if let articles = session.opening, paused == nil, session.openingSelection != nil {
                OpeningShelf(articles: articles, selection: $session.openingSelection, paragraph: $session.openingParagraph, cancel: session.cancel)
            } else if session.opening == nil, let phase = session.phase {
                Color.black.opacity(0.24).ignoresSafeArea()
                MacLibraryCheck(session: session, phase: phase, cancel: {
                    reconnectingOriginal = false
                    session.cancel()
                })
                    .padding(24)
            }
        }
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .tint(prefs.control)
        .environment(\.sparkLibrarySession, session)
        .asksBeforeClosing(workspace)
        .modifier(ShareWatch(session: session))
        .environment(\.sparkReconnectOriginal, reconnectAction)
        .focusedSceneValue(\.librarySession, blocking || browsingExample || workspace.showTools ? nil : session)
        .onAppear {
            if MediaWindowCheck.requested {
                Task { await MediaWindowCheck.run(session, prefs: prefs) }
                return
            }
            #if DEBUG
            if InstalledWindowCheck.requested {
                Task { await InstalledWindowCheck.run(session, prefs: prefs) }
                return
            }
            #endif
            CaptionRelayAgent.renew()
            BackgroundRefresh.renew()
            if defaults === UserDefaults.standard, !ReaderPreferences.preview { PersonalShare.shared.restore() }
            session.restore()
        }
        .onDisappear {
            session.cancel()
            session.workspace.jobs?.review.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if paused == nil, !browsingExample { session.catchUp() }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active, !session.busy, paused == nil,
               let location = workspace.local?.location, (try? LibraryLocation(location.folder)) != location {
                pause(location, message: "文件夹可能已移动、外接磁盘未连接，或读取权限已变化。")
            }
        }
        .onChange(of: failure) { _, message in
            guard let message else { return }
            let saved = defaults?.data(forKey: LibrarySession.key)
                .flatMap { try? JSONDecoder().decode(LibraryLocation.self, from: $0) }
            guard let original = paused ?? workspace.local?.location ?? saved,
                  paused != nil || (try? LibraryLocation(original.folder)) != original else { return }
            pause(original, message: message)
            session.cancel()
        }
        .onChange(of: workspace.local?.location) {
            if workspace.local?.articles.isEmpty == true { workspace.go(.library) }
        }
        .onChange(of: workspace.local?.generation) {
            guard let paused, let current = session.workspace.local,
                  (try? LibraryLocation(current.location.folder)) == current.location else { return }
            if current.location == paused {
                guard reconnectingOriginal else { return }
                session.workspace.jobs?.service.resume()
            }
            reconnectingOriginal = false
            self.paused = nil
            recoveryMessage = ""
        }
    }

    private var failure: String? {
        if case .failure(let reason) = session.phase { reason } else { nil }
    }

    private var reconnectAction: LibraryReconnectAction? {
        guard let paused else { return nil }
        return LibraryReconnectAction(session: ObjectIdentifier(session), location: paused) { reselect(paused) }
    }

    private func pause(_ location: LibraryLocation, message: String) {
        paused = location
        reconnectingOriginal = false
        session.workspace.jobs?.stopService()
        session.workspace.vault?.lock()
        recoveryMessage = message
    }

    private func reselect(_ location: LibraryLocation) {
        guard !session.busy, !choosingOriginal, session.workspace.jobs?.hasServiceWork != true else { return }
        choosingOriginal = true
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
        panel.directoryURL = location.folder.deletingLastPathComponent()
        panel.message = "重新选择原资料库文件夹，Spark 会核对目录与卷的身份。"
        panel.prompt = "核对原文件夹"
        panel.begin { response in
            choosingOriginal = false
            guard response == .OK, let url = panel.url else { return }
            guard (try? LibraryLocation(url)) == location else {
                recoveryMessage = "所选位置的身份与原库不同。如需使用它，请选「打开其他库」并重新确认。"
                return
            }
            recoveryMessage = ""
            reconnectingOriginal = true
            session.inspect(url, expected: location)
        }
    }
}
