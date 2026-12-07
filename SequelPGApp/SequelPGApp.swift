import AppKit
import SwiftUI
import Sparkle

/// Process entry point. The same executable serves two roles: the app, and —
/// with `--mcp-stdio` — the headless bridge an MCP client launches. The
/// bridge branch runs before any AppKit/SwiftUI setup.
@main
enum AppEntry {
    static func main() {
        if MCPStdioBridge.isBridgeInvocation {
            MCPStdioBridge.run()
        }
        SequelPGApp.main()
    }
}

struct SequelPGApp: App {
    /// Shared connection list — all windows read/write the same saved profiles.
    @State private var connectionListVM = ConnectionListViewModel(
        store: TestingHooks.makeConnectionStore(),
        keychainService: TestingHooks.keychainService
    )

    /// User's chosen appearance (Auto / Light / Dark). Shared across all
    /// windows and the Settings scene.
    @State private var themePreference = ThemePreference.shared

    /// SQL-editor preferences (completion, timeout, font). Shared across all
    /// windows and the Settings scene.
    @State private var editorPreference = EditorPreference.shared

    private let updates: SPUStandardUpdaterController?

    init() {
        updates = TestingHooks.isAutomatedTestRun ? nil : SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        // Register bundled JetBrains Mono so the editor-font preference can
        // offer it; SF Mono remains the default.
        Theme.registerBundledFonts()
        // Unit/integration test hosts never serve MCP.
        if !TestingHooks.isTestHost {
            MCPServerController.shared.apply()
        }
    }

    var body: some Scene {
        // One window per connection. Windows are native macOS window tabs:
        // ⌘T opens a new one as a tab of the current window, and the system
        // tab bar handles reordering, tearing off, and merging.
        WindowGroup(id: ConnectionWindowView.windowID) {
            ConnectionWindowView()
                .environment(connectionListVM)
                .environment(themePreference)
                .environment(editorPreference)
                .preferredColorScheme(themePreference.colorScheme)
        }
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            AppCommands(themePreference: themePreference, connectionListVM: connectionListVM, updates: updates)
            MCPMenuCommands(server: MCPServerController.shared)
        }

        Settings {
            SettingsView(updater: updates?.updater)
                .environment(connectionListVM)
                .environment(MCPServerController.shared)
                .environment(themePreference)
                .environment(editorPreference)
                .preferredColorScheme(themePreference.colorScheme)
        }
    }
}

// MARK: - Menu bar

/// MCP is app-wide, so these actions are available without a database window.
private struct MCPMenuCommands: Commands {
    let server: MCPServerController

    var body: some Commands {
        CommandMenu("MCP") {
            Button("Server Status & Connection…", action: showConnectionDetails)
            Button("Start Server") {
                if server.isEnabled {
                    server.apply()
                } else {
                    server.isEnabled = true
                }
            }
            Button("Stop Server") { server.isEnabled = false }
            Divider()
            Button("Copy JSON Config") { copy(MCPClientInstaller.jsonSnippet) }
            Button("Copy Executable Path") { copy(MCPClientInstaller.bridgeExecutable) }
        }
    }

    private func showConnectionDetails() {
        let alert = NSAlert()
        alert.messageText = "MCP Connection"
        let status: String
        switch server.status {
        case .running: status = "Server running."
        case .stopped: status = "Server stopped."
        case let .failed(reason): status = "Server failed to start. \(reason)"
        }
        alert.informativeText = """
        \(status)

        Transport: stdio · Local socket · No TCP port
        Command: \(MCPClientInstaller.bridgeExecutable)
        Argument: \(MCPStdioBridge.argument)
        """
        alert.addButton(withTitle: "Copy JSON Config")
        alert.addButton(withTitle: "Close")
        if alert.runModal() == .alertFirstButtonReturn { copy(MCPClientInstaller.jsonSnippet) }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

/// Application menus. Every action targets the *key* window's session via the
/// focused `AppViewModel`, so menu items and their shortcuts never fire in a
/// background window.
struct AppCommands: Commands {
    let themePreference: ThemePreference
    let connectionListVM: ConnectionListViewModel
    let updates: SPUStandardUpdaterController?

    @FocusedValue(\.appViewModel) private var appVM
    @FocusedValue(\.canImportCSV) private var canImportCSV
    @Environment(\.openWindow) private var openWindow

    private var isConnected: Bool { appVM?.isConnected ?? false }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About FS Postgree") {
                NSApp.orderFrontStandardAboutPanel(options: [
                    .applicationName: "FS Postgree",
                    .credits: NSAttributedString(string: "Fast & Simple\nBased on SequelPG by Mihail Shumilov and contributors.")
                ])
            }
            if let updates {
                Button("Check for Updates…") { updates.checkForUpdates(nil) }
            }
            if let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") {
                Button("PostgreSQL Acknowledgments…") {
                    if let notices = try? String(contentsOf: url, encoding: .utf8) {
                        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: notices)])
                    }
                }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Connection Window") {
                openWindow(id: ConnectionWindowView.windowID)
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("New Connection Tab") {
                WindowTabbing.openNewTab(openWindow: openWindow)
            }
            .keyboardShortcut("t", modifiers: .command)

            Menu("Open Connection in New Tab") {
                ForEach(connectionListVM.profiles) { profile in
                    Button(profile.displayName) {
                        WindowTabbing.openNewTab(openWindow: openWindow, connectingTo: profile.id)
                    }
                }
            }
            .disabled(connectionListVM.profiles.isEmpty)

            Divider()
            Button("Edit Connection…") { appVM?.showEditConnectionSheet = true }
                .disabled(appVM?.connectedProfileID == nil)
        }

        CommandGroup(replacing: .importExport) {
            Button("Export Database…") { appVM?.showExportSheet = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!isConnected)
            Button("Compare Schemas…") { appVM?.showSchemaComparison = true }
                .disabled(!isConnected)
            Button("Clone Database…") { appVM?.showCloneDatabaseSheet = true }
                .disabled(!isConnected)
            Button("Import CSV…") { appVM?.openCSVImport() }
                .disabled(canImportCSV != true)
            Button("Import SQL File…") { appVM?.showImportSheet = true }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!isConnected)
        }

        CommandGroup(replacing: .textEditing) {
            // ⌘F is contextual: the row filter on the Content tab, the
            // editor's native find bar everywhere else.
            Button(appVM?.selectedTab == .content && isConnected ? "Filter Rows" : "Find…") {
                if let appVM, appVM.isConnected, appVM.selectedTab == .content {
                    appVM.tableVM.filterFocusRequest += 1
                } else {
                    TextFinderAction.send(.showFindInterface)
                }
            }
            .keyboardShortcut("f", modifiers: .command)

            Button("Find Next") { TextFinderAction.send(.nextMatch) }
                .keyboardShortcut("g", modifiers: .command)
            Button("Find Previous") { TextFinderAction.send(.previousMatch) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Use Selection for Find") { TextFinderAction.send(.setSearchString) }
                .keyboardShortcut("e", modifiers: .command)
        }

        CommandGroup(after: .sidebar) {
            Button(appVM?.showNavigator == true ? "Hide Sidebar" : "Show Sidebar") {
                appVM?.showNavigator.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .disabled(!isConnected)

            Divider()
            ForEach(Array(AppViewModel.MainTab.allCases.enumerated()), id: \.element) { index, tab in
                Button(tab.rawValue) { appVM?.selectedTab = tab }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(!isConnected)
            }
            Divider()
            Button(appVM?.showInspector == true ? "Hide Inspector" : "Show Inspector") {
                appVM?.showInspector.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(!isConnected)

            Button(appVM?.showQueryHistory == true ? "Hide Query History" : "Show Query History") {
                appVM?.showQueryHistory.toggle()
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            .disabled(!isConnected)

            Divider()
            Toggle("Show Advanced Objects", isOn: Binding(
                get: { appVM?.navigatorVM.complexity == .advanced },
                set: { appVM?.navigatorVM.complexity = $0 ? .advanced : .simple }
            ))
            .disabled(!isConnected)

            Divider()
            Menu("Appearance") {
                Picker("Appearance", selection: Binding(
                    get: { themePreference.mode },
                    set: { themePreference.mode = $0 }
                )) {
                    ForEach(ThemeMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.inline)
            }
        }

        CommandMenu("Database") {
            Button("Refresh Database Structure") {
                guard let appVM else { return }
                Task { await appVM.refreshNavigator() }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!isConnected)

            Divider()
            Button("New Database…") { appVM?.showCreateDatabaseSheet = true }
                .disabled(!isConnected)
            Button("New Schema…") { appVM?.showCreateSchemaSheet = true }
                .disabled(!isConnected)

            Divider()
            Button("Extensions…") { appVM?.showExtensionsSheet = true }
                .disabled(!isConnected)
            Button("Roles & Privileges…") { appVM?.showRolesSheet = true }
                .disabled(!isConnected)
            Button("Function Library…") { appVM?.showFunctionLibrary = true }
                .disabled(!isConnected)

            Divider()
            Button("Disconnect") {
                guard let appVM else { return }
                Task { await appVM.disconnect() }
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(!isConnected)
        }

        CommandMenu("Query") {
            Button("Run Query") {
                guard let appVM else { return }
                appVM.runQueryAction(appVM.queryVM.queryText)
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!isConnected || appVM?.queryVM.isExecuting == true)

            Button("Stop") { appVM?.cancelRunningQuery() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(appVM?.queryVM.isExecuting != true)

            Divider()
            Button("Explain") {
                guard let appVM else { return }
                appVM.runExplainAction(appVM.queryVM.queryText, analyze: false)
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(!isConnected || appVM?.queryVM.isExecuting == true)

            Button("Explain Analyze") {
                guard let appVM else { return }
                appVM.runExplainAction(appVM.queryVM.queryText, analyze: true)
            }
            .keyboardShortcut("e", modifiers: [.command, .option, .shift])
            .disabled(!isConnected || appVM?.queryVM.isExecuting == true)

            Divider()
            Button("Beautify") { appVM?.queryVM.beautify() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!isConnected)
            Button("Clear Query") { appVM?.clearQuery() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(!isConnected)
        }
    }
}

// MARK: - Focused session

struct AppViewModelFocusedKey: FocusedValueKey {
    typealias Value = AppViewModel
}

private struct CSVImportAvailabilityKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var canImportCSV: Bool? {
        get { self[CSVImportAvailabilityKey.self] }
        set { self[CSVImportAvailabilityKey.self] = newValue }
    }

    /// The session behind the key window. Set by `ConnectionWindowView` so
    /// menu commands act on the window the user is looking at.
    var appViewModel: AppViewModel? {
        get { self[AppViewModelFocusedKey.self] }
        set { self[AppViewModelFocusedKey.self] = newValue }
    }
}

// MARK: - Text finder bridge

/// Sends a standard `performTextFinderAction:` down the responder chain so the
/// first responder (the SQL editor, the Definition view) shows or drives its
/// native find bar.
enum TextFinderAction {
    static func send(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    }
}

// MARK: - Window tabbing

/// Opens connection windows as native tabs of the current window. `openNewTab`
/// records the anchor window and asks SwiftUI for a new scene; the new
/// window's `WindowAccessor` then attaches itself to that anchor's tab group,
/// and the new window picks up the saved connection to open, if any.
@MainActor
enum WindowTabbing {
    private static weak var anchorWindow: NSWindow?
    private static var pendingProfileID: UUID?

    static func openNewTab(openWindow: OpenWindowAction, connectingTo profileID: UUID? = nil) {
        anchorWindow = NSApp.keyWindow ?? NSApp.mainWindow
        pendingProfileID = profileID
        openWindow(id: ConnectionWindowView.windowID)
    }

    /// The saved connection the newly opened window should connect to.
    /// Handed over once, so restored or later windows start on the start page.
    static func takePendingProfileID() -> UUID? {
        defer { pendingProfileID = nil }
        return pendingProfileID
    }

    /// Called by every new connection window once it has an `NSWindow`.
    static func attachIfRequested(_ window: NSWindow) {
        guard let anchor = anchorWindow, anchor !== window, anchor.isVisible else {
            anchorWindow = nil
            return
        }
        anchorWindow = nil
        if !(anchor.tabbedWindows?.contains(window) ?? false) {
            anchor.addTabbedWindow(window, ordered: .above)
        }
        window.makeKeyAndOrderFront(nil)
    }
}
