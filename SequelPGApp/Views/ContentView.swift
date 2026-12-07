import AppKit
import QuartzCore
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
                    .navigationTitle("FS Postgree")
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
        return WorkspacePanelLayout(showSidebar: appVM.showNavigator, showInspector: appVM.showInspector,
                                    animatePanels: !reduceMotion)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if #available(macOS 26, *) {
                Divider()
                    .allowsHitTesting(false)
            }
        }
        .navigationTitle(appVM.connectedProfileName ?? "FS Postgree")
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

            compactItem(ToolbarItem(id: "database", placement: .navigation) {
                Menu {
                    Button("Extensions…") { appVM.showExtensionsSheet = true }
                    Button("Roles & Privileges…") { appVM.showRolesSheet = true }
                    Button("Function Library…") { appVM.showFunctionLibrary = true }
                    Divider()
                    Button("Export Database…") { appVM.showExportSheet = true }
                    Button("Compare Schemas…") { appVM.showSchemaComparison = true }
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

            if #available(macOS 15, *) {
                compactItem(ToolbarItem(id: "connection-title", placement: .navigation) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(appVM.connectedProfileName ?? "FS Postgree")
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

            ForEach(AppViewModel.MainTab.allCases, id: \.self) { mode in
                compactItem(ToolbarItem(id: A11yID.Workspace.mode(mode.rawValue), placement: .principal) {
                    WorkspaceModeButton(mode: mode, app: appVM)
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
        .sheet(isPresented: $appVM.showSchemaComparison) {
            SchemaComparisonSheet().environment(appVM).environment(connectionListVM)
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

    private func toolbarLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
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

/// Each hosted toolbar item observes the same selection that drives MainAreaView.
private struct WorkspaceModeButton: View {
    let mode: AppViewModel.MainTab
    let app: AppViewModel

    var body: some View {
        let selected = app.selectedTab == mode
        Button { app.selectedTab = mode } label: {
            Image(systemName: mode.toolbarSymbol)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: 32, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(selected ? "1" : "0")
        .accessibilityIdentifier(A11yID.Workspace.mode(mode.rawValue))
        .help(mode.rawValue)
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

/// The center takes the remaining width. Each handle drives exactly one
/// stored width, so resizing a sidebar cannot move the opposite handle.
private struct WorkspacePanelLayout: View {
    let showSidebar: Bool
    let showInspector: Bool
    let animatePanels: Bool

    @State private var savedSidebarWidth: CGFloat = 240
    @State private var savedInspectorWidth: CGFloat = 270

    private let sidebarLimits: ClosedRange<CGFloat> = 200...360
    private let inspectorLimits: ClosedRange<CGFloat> = 220...440
    private let minimumContentWidth: CGFloat = 200
    private let handleWidth: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            let handleSpace = (showSidebar ? handleWidth : 0) + (showInspector ? handleWidth : 0)
            let available = geometry.size.width - minimumContentWidth - handleSpace
            let inspectorMinimum = showInspector ? inspectorLimits.lowerBound : 0
            let sidebarWidth = showSidebar
                ? clamped(savedSidebarWidth, limits: sidebarLimits, available: available - inspectorMinimum)
                : 0
            let inspectorWidth = showInspector
                ? clamped(savedInspectorWidth, limits: inspectorLimits, available: available - sidebarWidth)
                : 0

            HStack(spacing: 0) {
                NavigatorView()
                    .background(Color(nsColor: .windowBackgroundColor))
                    .frame(width: showSidebar ? sidebarWidth : savedSidebarWidth)
                    .frame(width: sidebarWidth, alignment: .trailing)
                    .clipped()
                    .allowsHitTesting(showSidebar)
                    .accessibilityHidden(!showSidebar)
                PanelDivider(label: "Sidebar size", width: sidebarWidth, direction: 1) { proposed in
                    savedSidebarWidth = clamped(proposed, limits: sidebarLimits, available: available - inspectorWidth)
                }
                .frame(width: showSidebar ? handleWidth : 0)
                .clipped()
                .accessibilityHidden(!showSidebar)

                MainAreaView()
                    .frame(minWidth: minimumContentWidth, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                PanelDivider(label: "Inspector size", width: inspectorWidth, direction: -1) { proposed in
                    savedInspectorWidth = clamped(proposed, limits: inspectorLimits, available: available - sidebarWidth)
                }
                .frame(width: showInspector ? handleWidth : 0)
                .clipped()
                .accessibilityHidden(!showInspector)
                InspectorView()
                    .background(Color(nsColor: .windowBackgroundColor))
                    .frame(width: showInspector ? inspectorWidth : savedInspectorWidth)
                    .frame(width: inspectorWidth, alignment: .leading)
                    .clipped()
                    .allowsHitTesting(showInspector)
                    .accessibilityHidden(!showInspector)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(A11yID.Workspace.panes)
            .animation(animatePanels ? .easeOut(duration: 0.15) : nil, value: showSidebar)
            .animation(animatePanels ? .easeOut(duration: 0.15) : nil, value: showInspector)
        }
    }

    private func clamped(_ width: CGFloat, limits: ClosedRange<CGFloat>, available: CGFloat) -> CGFloat {
        min(max(width, limits.lowerBound), max(limits.lowerBound, min(limits.upperBound, available)))
    }
}

private struct PanelDivider: NSViewRepresentable {
    let label: String
    let width: CGFloat
    let direction: CGFloat
    let resize: (CGFloat) -> Void

    func makeNSView(context _: Context) -> Handle {
        let view = Handle()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.splitter)
        view.setAccessibilityLabel(label)
        return view
    }

    func updateNSView(_ view: Handle, context _: Context) {
        view.panelWidth = width
        view.direction = direction
        view.resize = resize
        view.setAccessibilityValue(Int(width))
        view.setAccessibilityElement(width > 0)
    }

    final class Handle: NSView {
        var panelWidth: CGFloat = 0
        var direction: CGFloat = 1
        var resize: ((CGFloat) -> Void)?
        private var dragOrigin: CGFloat?
        private var widthAtMouseDown: CGFloat = 0

        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            NSRect(x: floor(bounds.midX), y: 0, width: 1, height: bounds.height).fill()
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            dragOrigin = event.locationInWindow.x
            widthAtMouseDown = panelWidth
        }

        override func mouseDragged(with event: NSEvent) {
            guard let dragOrigin else { return }
            resize?(widthAtMouseDown + direction * (event.locationInWindow.x - dragOrigin))
        }

        override func mouseUp(with event: NSEvent) {
            dragOrigin = nil
        }
    }
}

/// The saved connections use a single AppKit split. Only the sidebar fades;
/// the form is laid out once at the start of opening or end of closing.
struct StartPageSplitView: NSViewControllerRepresentable {
    let sidebar: AnyView
    let content: AnyView
    let showSidebar: Bool
    let animatePanels: Bool

    func makeNSViewController(context: Context) -> SplitController {
        SplitController(sidebar: hosted(sidebar, context), content: hosted(content, context), showSidebar: showSidebar)
    }

    func updateNSViewController(_ controller: SplitController, context: Context) {
        controller.updateViews(sidebar: hosted(sidebar, context), content: hosted(content, context))
        controller.setFadingSidebar(visible: showSidebar, animated: animatePanels)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController _: SplitController,
                      context _: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
              let height = proposal.height, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    private func hosted(_ view: AnyView, _ context: Context) -> AnyView {
        AnyView(view.environment(\.self, context.environment))
    }

    final class SplitController: NSSplitViewController {
        private let sidebarHost: NSHostingController<AnyView>
        private let contentHost: NSHostingController<AnyView>
        private let sidebarItem: NSSplitViewItem
        private var sidebarTarget: Bool
        private var sidebarAnimationID: UUID?
        private var needsSidebarWidth = true

        init(sidebar: AnyView, content: AnyView, showSidebar: Bool) {
            sidebarTarget = showSidebar
            sidebarHost = NSHostingController(rootView: sidebar)
            contentHost = NSHostingController(rootView: content)
            sidebarItem = NSSplitViewItem(viewController: sidebarHost)
            super.init(nibName: nil, bundle: nil)

            sidebarHost.sizingOptions = []
            contentHost.sizingOptions = []
            splitView.isVertical = true
            splitView.dividerStyle = .thin
            minimumThicknessForInlineSidebars = 0
            sidebarItem.minimumThickness = 200
            sidebarItem.maximumThickness = 360
            sidebarItem.holdingPriority = .defaultHigh
            sidebarItem.canCollapse = false
            sidebarItem.canCollapseFromWindowResize = false
            sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            sidebarItem.isCollapsed = !showSidebar
            let contentItem = NSSplitViewItem(viewController: contentHost)
            contentItem.minimumThickness = 200
            addSplitViewItem(sidebarItem)
            addSplitViewItem(contentItem)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidLayout() {
            super.viewDidLayout()
            if splitView.bounds.width > 0, needsSidebarWidth, !sidebarItem.isCollapsed {
                needsSidebarWidth = false
                splitView.setPosition(240, ofDividerAt: 0)
            }
        }

        func updateViews(sidebar: AnyView, content: AnyView) {
            sidebarHost.rootView = sidebar
            contentHost.rootView = content
        }

        func setFadingSidebar(visible: Bool, animated: Bool) {
            let changed = sidebarTarget != visible
            sidebarTarget = visible
            if !animated || view.window == nil {
                guard changed || sidebarAnimationID != nil else { return }
                sidebarAnimationID = nil
                sidebarItem.isCollapsed = !visible
                sidebarHost.view.alphaValue = 1
                return
            }
            guard changed else { return }
            let id = UUID()
            sidebarAnimationID = id
            let sidebarView = sidebarHost.view
            if visible, sidebarItem.isCollapsed {
                sidebarView.alphaValue = 0
                sidebarItem.isCollapsed = false
            }

            // Fade only the sidebar. Lay out the connection form once, at
            // the start of opening or the end of closing.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.08
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                sidebarView.animator().alphaValue = visible ? 1 : 0
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.sidebarAnimationID == id else { return }
                    self.sidebarAnimationID = nil
                    if !visible {
                        self.sidebarItem.isCollapsed = true
                        self.sidebarHost.view.alphaValue = 1
                    }
                }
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
