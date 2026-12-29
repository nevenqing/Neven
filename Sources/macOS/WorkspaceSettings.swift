import SwiftUI

@MainActor
struct WorkspaceSettings: View {
    @ObservedObject var sync: CaptureFolderSync
    let quick: QuickCaptureController
    let clipboard: ClipboardShelfController
    let selection: SelectionCapture
    @Binding var followsSystemAppearance: Bool

    @AppStorage(WorkspaceSetup.selectionKey) private var selectedPage = WorkspaceSetup.Page.capture.rawValue
    private var page: WorkspaceSetup.Page { WorkspaceSetup.selection(selectedPage) }
    @AppStorage(WorkspaceConfiguration.setupHintKey) private var showHint = false
    @State private var detected = AIInstallations()
    @State private var login = CodexCLI.Login.notInstalled
    #if BRACKET_PUBLIC_CN
    @State private var showingPrivacy = false
    #endif

    var body: some View {
        HStack(spacing: 0) {
            WorkspaceSettingsSidebar(page: Binding(get: { page }, set: { selectedPage = $0.rawValue }),
                                     quick: quick, clipboard: clipboard, selection: selection, sync: sync,
                                     followsSystemAppearance: followsSystemAppearance, detected: detected)
            Divider()
            VStack(spacing: 0) {
                Text(page.title)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 21).padding(.top, 18)
                    .accessibilityAddTraits(.isHeader)
                if !page.purpose.isEmpty {
                    Text(page.purpose)
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 21).padding(.top, 5)
                }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 762, height: 574)
        .onAppear {
            if showHint { showHint = false }
            detectApplications()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            detectApplications()
        }
    }

    private func detectApplications() {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return }
        let tools = AIInstallations.scan()
        if tools.codex != detected.codex || login == .notConfirmed {
            login = tools.codex == nil ? .notInstalled : .installed
        }
        detected = tools
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general:
            Form {
                Section {
                    Picker("外观", selection: $followsSystemAppearance) {
                        Text("跟随系统").tag(true)
                        Text("浅色").tag(false)
                    }.accessibilityIdentifier("settingsAppearance")
                }
                Section("关于") {
                    LabeledContent("括号清单", value: "Mac 版")
                    #if BRACKET_PUBLIC_CN
                    Button("隐私与数据…") { showingPrivacy = true }
                        .accessibilityIdentifier("macPrivacySettings")
                        .sheet(isPresented: $showingPrivacy) {
                            VStack(spacing: 0) {
                                HStack {
                                    Text("隐私与数据").font(.title2.bold())
                                    Spacer()
                                    Button("完成") { showingPrivacy = false }.keyboardShortcut(.defaultAction)
                                }.padding()
                                PublicPrivacy()
                            }.frame(width: 520, height: 490)
                        }
                    #endif
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        LabeledContent("版本", value: version).textSelection(.enabled)
                    }
                }
            }.formStyle(.grouped)
        case .capture:
            NativeShortcutSettingsView(quick: quick, clipboard: clipboard, selection: selection)
        case .sync:
            CaptureSyncSettings(sync: sync)
        case .ai:
            CaptureModelSettingsView()
        case .tasks:
            WorkspaceConnectionSettings(detected: $detected, login: $login)
        case .schedule:
            JournalAutomationSettings()
        }
    }
}
