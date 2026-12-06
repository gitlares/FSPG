import AppKit
import SwiftUI

/// Root of one connection window. Shows the start page until a connection is
/// established, then the three-column workspace: navigator sidebar, main area,
/// and an inspector. Each window owns its own `AppViewModel`, so several
/// connections can be open side by side as native window tabs.
struct ConnectionWindowView: View {
    static let windowID = "connection"

    @Environment(ConnectionListViewModel.self) private var connectionListVM
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appVM = AppViewModel()

    var body: some View {
        Group {
            if appVM.isConnected {
                workspace
            } else {
                StartPageView()
                    .navigationTitle("SequelPG")
                    .alert("Connection Error", isPresented: errorBinding) {
                        Button("OK") { appVM.errorMessage = nil }
                    } message: {
                        Text(appVM.errorMessage ?? "")
                    }
            }
        }
        .environment(appVM)
        .environment(appVM.navigatorVM)
        .environment(appVM.tableVM)
        .environment(appVM.queryVM)
        .environment(appVM.queryHistoryVM)
        .environment(appVM.erdVM)
        .environment(connectionListVM)
        .focusedSceneValue(\.appViewModel, appVM)
        .focusedSceneValue(\.canImportCSV, appVM.canImportCSV)
        .frame(minWidth: 760, minHeight: 600)
        .background(WindowAccessor { window in
            WindowTabbing.attachIfRequested(window)
        })
        // Opened via "Open Connection in New Tab": connect straight away.
        .task {
            if let profileID = WindowTabbing.takePendingProfileID() {
                await connectToSavedProfile(profileID)
            }
        }
        // Closing the window (or its tab) ends the session it owned.
        .onDisappear {
            if appVM.isConnected {
                Task { await appVM.disconnect() }
            }
        }
    }

    private func connectToSavedProfile(_ id: UUID) async {
        guard let profile = connectionListVM.profiles.first(where: { $0.id == id }) else { return }
        let password = connectionListVM.loadPasswordForProfile(profile)
        let sshPassword = connectionListVM.loadSSHPasswordForProfile(profile)
        await appVM.connect(
            profile: profile,
            password: password.isEmpty ? nil : password,
            sshPassword: profile.useSSHTunnel ? sshPassword : nil
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { appVM.errorMessage != nil },
            set: { if !$0 { appVM.errorMessage = nil } }
        )
    }

    // MARK: - Connected workspace

    private var workspace: some View {
        @Bindable var appVM = appVM
        return WorkspaceSplitView(showNavigator: appVM.showNavigator, showInspector: appVM.showInspector,
                                  animatePanels: !reduceMotion)
        .navigationTitle(appVM.connectedProfileName ?? "SequelPG")
        .navigationSubtitle(appVM.navigatorVM.connectedDatabase)
        .toolbar(removing: systemTitleItem)
        .toolbar(id: "connection-workspace") {
            compactItem(ToolbarItem(id: "sidebar", placement: .navigation) {
                Button {
                    appVM.showNavigator.toggle()
                } label: {
                    toolbarLabel(appVM.showNavigator ? "Hide Sidebar" : "Show Sidebar", symbol: "sidebar.leading")
                }
                .help("Show or hide the Sidebar (⌥⌘S)")
                .accessibilityIdentifier(A11yID.Workspace.sidebar)
            })

            compactItem(ToolbarItem(id: "connections", placement: .navigation) {
                connectionMenu
            })

            if #available(macOS 15, *) {
                compactItem(ToolbarItem(id: "connection-title", placement: .navigation) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(appVM.connectedProfileName ?? "SequelPG")
                            .font(.system(size: 12))
                        Text(appVM.navigatorVM.connectedDatabase)
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 120, alignment: .leading)
                    .accessibilityElement(children: .combine)
                })
            }

            compactItem(ToolbarItem(id: "refresh", placement: .automatic) {
                Button {
                    Task { await appVM.refreshNavigator() }
                } label: {
                    toolbarLabel("Refresh", symbol: "arrow.clockwise")
                }
                .help("Reload schemas and objects (⌘R)")
                .accessibilityIdentifier(A11yID.Workspace.refresh)
            })

            compactItem(ToolbarItem(id: "database", placement: .automatic) {
                Menu {
                    Button("Extensions…") { appVM.showExtensionsSheet = true }
                    Button("Roles & Privileges…") { appVM.showRolesSheet = true }
                    Button("Function Library…") { appVM.showFunctionLibrary = true }
                    Divider()
                    Button("Export Database…") { appVM.showExportSheet = true }
                    Button("Clone Database…") { appVM.showCloneDatabaseSheet = true }
                    Button("Import CSV…") { appVM.openCSVImport() }
                        .disabled(!appVM.canImportCSV)
                    Button("Import SQL File…") { appVM.showImportSheet = true }
                    Divider()
                    Button("Disconnect") { Task { await appVM.disconnect() } }
                } label: {
                    toolbarLabel("Database", symbol: "cylinder.split.1x2")
                }
                .help("Database tools")
                .accessibilityIdentifier(A11yID.Workspace.databaseMenu)
            })

            ForEach(AppViewModel.MainTab.allCases, id: \.self) { mode in
                compactItem(ToolbarItem(id: A11yID.Workspace.mode(mode.rawValue), placement: .principal) {
                    Toggle(isOn: Binding(
                        get: { appVM.selectedTab == mode },
                        set: { if $0 { appVM.selectedTab = mode } }
                    )) {
                        toolbarLabel(mode.rawValue, symbol: mode.toolbarSymbol, selected: appVM.selectedTab == mode)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.plain)
                    .help(mode.rawValue)
                    .accessibilityIdentifier(A11yID.Workspace.mode(mode.rawValue))
                })
            }

            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible, placement: .automatic)
            }

            let inspectorItem = compactItem(ToolbarItem(id: "inspector", placement: .primaryAction) {
                Button {
                    appVM.showInspector.toggle()
                } label: {
                    toolbarLabel("Inspector", symbol: "sidebar.trailing")
                }
                .help("Show or hide the Inspector (⌥⌘I)")
                .accessibilityIdentifier(A11yID.Workspace.inspector)
            })
            if #available(macOS 26.1, *) {
                inspectorItem.visibilityPriority(.high)
            } else {
                inspectorItem
            }
        }
        .background {
            WorkspaceTitlebar()
        }
        .sheet(isPresented: $appVM.showEditConnectionSheet) {
            if let profileID = appVM.connectedProfileID {
                EditConnectionSheet(profileID: profileID)
                    .environment(appVM)
                    .environment(connectionListVM)
            }
        }
        .sheet(isPresented: $appVM.showExtensionsSheet) {
            ExtensionsSheet().environment(appVM)
        }
        .sheet(isPresented: $appVM.showRolesSheet) {
            RolesSheet().environment(appVM)
        }
        .sheet(isPresented: $appVM.showFunctionLibrary) {
            FunctionLibrarySheet().environment(appVM.queryVM)
        }
        .sheet(isPresented: $appVM.showExportSheet) {
            ExportSheet().environment(appVM)
        }
        .sheet(isPresented: $appVM.showCloneDatabaseSheet) {
            CloneDatabaseSheet().environment(appVM).environment(connectionListVM)
        }
        .sheet(item: $appVM.csvImportTarget) { target in
            CSVImportSheet(target: target)
                .environment(appVM)
        }
        .sheet(isPresented: $appVM.showImportSheet) {
            ImportSheet().environment(appVM)
        }
        .alert("Error", isPresented: errorBinding) {
            Button("OK") { appVM.errorMessage = nil }
        } message: {
            Text(appVM.errorMessage ?? "")
        }
    }

    private var systemTitleItem: ToolbarDefaultItemKind? {
        if #available(macOS 15, *) { .title } else { nil }
    }

    private func toolbarLabel(_ title: String, symbol: String, selected: Bool = false) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        }
    }

    @ToolbarContentBuilder
    private func compactItem<Content: View>(_ item: ToolbarItem<String, Content>) -> some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }
}

/// The window owns the toolbar and glass as a single fixed strip.
private struct WorkspaceTitlebar: NSViewRepresentable {
    func makeNSView(context _: Context) -> HostView { HostView() }
    func updateNSView(_: HostView, context _: Context) {}

    static func dismantleNSView(_ view: HostView, coordinator _: ()) {
        view.restoreWindow()
    }

    final class HostView: NSView {
        private weak var configuredWindow: NSWindow?
        private var glassBacking: NSView?
        private var restoreAppearance: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window !== configuredWindow { restoreWindow() }
            guard let window else { return }
            Task { @MainActor [weak self, weak window] in
                guard let self, let window, self.window === window,
                      self.configuredWindow == nil, let toolbar = window.toolbar
                else { return }

                self.configuredWindow = window
                let separator = window.titlebarSeparatorStyle
                let transparent = window.titlebarAppearsTransparent
                let fullSize = window.styleMask.contains(.fullSizeContentView)
                self.restoreAppearance = { [weak window] in
                    guard let window else { return }
                    window.titlebarSeparatorStyle = separator
                    window.titlebarAppearsTransparent = transparent
                    if fullSize {
                        window.styleMask.insert(.fullSizeContentView)
                    } else {
                        window.styleMask.remove(.fullSizeContentView)
                    }
                }
                toolbar.displayMode = .iconOnly
                toolbar.centeredItemIdentifiers = Set(AppViewModel.MainTab.allCases.map {
                    NSToolbarItem.Identifier(A11yID.Workspace.mode($0.rawValue))
                })
                for item in toolbar.items { item.isBordered = false }

                if #available(macOS 26, *),
                   let content = window.contentView, let guide = window.contentLayoutGuide as? NSLayoutGuide {
                    window.styleMask.insert(.fullSizeContentView)
                    window.titlebarAppearsTransparent = true
                    window.titlebarSeparatorStyle = .none
                    let backing = TitlebarGlassBacking()
                    backing.translatesAutoresizingMaskIntoConstraints = false
                    content.addSubview(backing)
                    NSLayoutConstraint.activate([
                        backing.topAnchor.constraint(equalTo: content.topAnchor),
                        backing.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                        backing.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                        backing.bottomAnchor.constraint(equalTo: guide.topAnchor),
                    ])
                    self.glassBacking = backing
                } else {
                    window.styleMask.remove(.fullSizeContentView)
                    window.titlebarSeparatorStyle = .line
                }
            }
        }

        func restoreWindow() {
            glassBacking?.removeFromSuperview()
            glassBacking = nil
            restoreAppearance?()
            restoreAppearance = nil
            configuredWindow = nil
        }
    }
}

@available(macOS 26, *)
private final class TitlebarGlassBacking: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        // The split view starts below the title bar. Sample the background
        // behind the window here, then let Liquid Glass render the strip.
        let backdrop = NSVisualEffectView(frame: bounds)
        backdrop.material = .titlebar
        backdrop.blendingMode = .behindWindow
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)

        let glass = NSGlassEffectView(frame: bounds)
        glass.cornerRadius = 0
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_: NSPoint) -> NSView? { nil }
}

/// Keeps pane layout below the window toolbar, with persistent split items
/// so collapsing a pane preserves its view and its width.
private struct WorkspaceSplitView: NSViewControllerRepresentable {
    var showNavigator: Bool
    var showInspector: Bool
    var animatePanels: Bool

    func makeNSViewController(context: Context) -> SplitController {
        SplitController(environment: context.environment, showNavigator: showNavigator, showInspector: showInspector)
    }

    func updateNSViewController(_ controller: SplitController, context: Context) {
        controller.updateEnvironment(context.environment)
        controller.setPanels(navigator: showNavigator, inspector: showInspector, animated: animatePanels)
    }

    final class SplitController: NSSplitViewController {
        private let navigatorHost: NSHostingController<AnyView>
        private let workspaceHost: NSHostingController<AnyView>
        private let inspectorHost: NSHostingController<AnyView>
        private let navigatorItem: NSSplitViewItem
        private let inspectorItem: NSSplitViewItem
        private var needsNavigatorWidth = true
        private var needsInspectorWidth = true

        init(environment: EnvironmentValues, showNavigator: Bool, showInspector: Bool) {
            navigatorHost = NSHostingController(rootView: Self.navigatorView(environment))
            workspaceHost = NSHostingController(rootView: AnyView(MainAreaView().environment(\.self, environment)))
            inspectorHost = NSHostingController(rootView: Self.inspectorView(environment))
            // Sidebar/inspector item styles let AppKit track their dividers in
            // the title bar. Plain split items keep the toolbar independent.
            navigatorItem = NSSplitViewItem(viewController: navigatorHost)
            inspectorItem = NSSplitViewItem(viewController: inspectorHost)
            super.init(nibName: nil, bundle: nil)

            // AppKit owns pane sizing. The SwiftUI hosts only fill their panes.
            navigatorHost.sizingOptions = []
            workspaceHost.sizingOptions = []
            inspectorHost.sizingOptions = []
            splitView.isVertical = true
            splitView.dividerStyle = .thin
            let workspaceItem = NSSplitViewItem(viewController: workspaceHost)
            workspaceItem.minimumThickness = 200
            configurePanel(navigatorItem, minimum: 200, maximum: 360, visible: showNavigator)
            configurePanel(inspectorItem, minimum: 220, maximum: 440, visible: showInspector)
            addSplitViewItem(navigatorItem)
            addSplitViewItem(workspaceItem)
            addSplitViewItem(inspectorItem)
        }

        private func configurePanel(_ item: NSSplitViewItem, minimum: CGFloat, maximum: CGFloat, visible: Bool) {
            item.minimumThickness = minimum
            item.maximumThickness = maximum
            item.holdingPriority = .defaultHigh
            item.canCollapse = false
            item.canCollapseFromWindowResize = false
            item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            item.isCollapsed = !visible
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidLayout() {
            super.viewDidLayout()
            guard splitView.bounds.width > 0 else { return }
            if needsNavigatorWidth, !navigatorItem.isCollapsed {
                needsNavigatorWidth = false
                splitView.setPosition(240, ofDividerAt: 0)
            }
            if needsInspectorWidth, !inspectorItem.isCollapsed {
                needsInspectorWidth = false
                splitView.setPosition(splitView.bounds.width - 270 - splitView.dividerThickness, ofDividerAt: 1)
            }
        }

        func updateEnvironment(_ environment: EnvironmentValues) {
            navigatorHost.rootView = Self.navigatorView(environment)
            workspaceHost.rootView = AnyView(MainAreaView().environment(\.self, environment))
            inspectorHost.rootView = Self.inspectorView(environment)
        }

        private static func navigatorView(_ environment: EnvironmentValues) -> AnyView {
            AnyView(NavigatorView().background(Color(nsColor: .windowBackgroundColor)).environment(\.self, environment))
        }

        private static func inspectorView(_ environment: EnvironmentValues) -> AnyView {
            AnyView(InspectorView().background(Color(nsColor: .windowBackgroundColor)).environment(\.self, environment))
        }

        func setPanels(navigator: Bool, inspector: Bool, animated: Bool) {
            let changes = [(navigatorItem, !navigator), (inspectorItem, !inspector)].filter { item, collapsed in
                item.isCollapsed != collapsed
            }
            guard !changes.isEmpty else { return }
            if animated, view.window != nil {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    for (item, collapsed) in changes { item.animator().isCollapsed = collapsed }
                }
            } else {
                for (item, collapsed) in changes { item.isCollapsed = collapsed }
            }
        }
    }
}

private extension AppViewModel.MainTab {
    var toolbarSymbol: String {
        switch self {
        case .structure: "rectangle.split.3x1"
        case .content: "tablecells"
        case .definition: "doc.text"
        case .query: "terminal"
        case .diagram: "point.3.connected.trianglepath.dotted"
        }
    }
}

// MARK: - Connection menu

private extension ConnectionWindowView {
    /// Toolbar menu for this window's connection and for opening others.
    var connectionMenu: some View {
        Menu {
            Section(appVM.connectedProfileName ?? "Connection") {
                Button("Edit Connection…") { appVM.showEditConnectionSheet = true }
                    .disabled(appVM.connectedProfileID == nil)
                Button("Disconnect") { Task { await appVM.disconnect() } }
            }
            Section("Open in New Tab") {
                ForEach(connectionListVM.profiles) { profile in
                    Button(profile.displayName) {
                        WindowTabbing.openNewTab(openWindow: openWindow, connectingTo: profile.id)
                    }
                }
                Button("New Connection Tab") {
                    WindowTabbing.openNewTab(openWindow: openWindow)
                }
            }
        } label: {
            toolbarLabel("Connections", symbol: "server.rack")
        }
        .help("Edit this connection, or open another one in a new tab")
    }
}

// MARK: - Window access

/// Hands the hosting `NSWindow` to a callback once the view is in a window.
/// Used to join a freshly opened window to the current window's tab group.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context _: Context) -> NSView {
        let view = HostView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_: NSView, context _: Context) {}

    private final class HostView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        private var reported = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !reported, let window else { return }
            reported = true
            onWindow?(window)
        }
    }
}
