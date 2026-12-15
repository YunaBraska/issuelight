import AppKit
import IssueLightCore
import SwiftUI

@MainActor
struct IssueLightSettingsView: View {
    enum Tab: Hashable {
        case sources
        case general
        case about
    }

    @ObservedObject var model: IssueLightModel
    @ObservedObject var languageSettings: AppLanguageSettings
    @ObservedObject var notificationCoordinator: IssueNotificationCoordinator
    @ObservedObject private var notificationPolicies: IssueNotificationPolicyStore
    let panelColors: PanelColorSettings
    let updateController: AppUpdateController
    @Environment(\.locale) private var locale
    @State private var selection: Tab

    init(
        model: IssueLightModel,
        languageSettings: AppLanguageSettings,
        notificationCoordinator: IssueNotificationCoordinator,
        updateController: AppUpdateController,
        panelColors: PanelColorSettings? = nil,
        initialSelection: Tab = .sources
    ) {
        self.model = model
        self.languageSettings = languageSettings
        self.notificationCoordinator = notificationCoordinator
        self.updateController = updateController
        self.panelColors = panelColors ?? PanelColorSettings()
        _notificationPolicies = ObservedObject(wrappedValue: notificationCoordinator.policyStore)
        _selection = State(initialValue: initialSelection)
    }

    var body: some View {
        TabView(selection: $selection) {
            SourceSetupView(model: model) { sourceID in
                Binding(
                    get: { notificationPolicies.policy(for: sourceID) },
                    set: { policy in
                        Task { await notificationCoordinator.setPolicy(policy, for: sourceID) }
                    }
                )
            }
                .tabItem {
                    Label {
                        Text(verbatim: AppLocalization.string("Quellen", locale: locale))
                    } icon: {
                        Image(systemName: "server.rack")
                    }
                }
                .tag(Tab.sources)

            GeneralSettingsView(
                languageSettings: languageSettings,
                notificationCoordinator: notificationCoordinator,
                panelColors: panelColors
            )
                .tabItem {
                    Label {
                        Text(verbatim: AppLocalization.string("Allgemein", locale: locale))
                    } icon: {
                        Image(systemName: "gearshape")
                    }
                }
                .tag(Tab.general)

            AboutSettingsView(updateController: updateController)
                .tabItem {
                    Label {
                        Text(verbatim: AppLocalization.string("Über IssueLight", locale: locale))
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                }
                .tag(Tab.about)
        }
        .padding(16)
        .frame(
            minWidth: 760,
            maxWidth: .infinity,
            minHeight: 560,
            maxHeight: .infinity
        )
    }
}

struct SettingsWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> SettingsWindowConfigurationView {
        let view = SettingsWindowConfigurationView()
        view.windowOpenChanged = { isOpen in
            NSApp.setActivationPolicy(isOpen ? .regular : .accessory)
        }
        return view
    }

    func updateNSView(_ view: SettingsWindowConfigurationView, context _: Context) {
        view.configureWindow()
    }
}

final class SettingsWindowConfigurationView: NSView {
    var windowOpenChanged: (Bool) -> Void = { _ in }
    private var isWindowOpen = false
    private var deferredConfiguration: DispatchWorkItem?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        deferredConfiguration?.cancel()
        deferredConfiguration = nil
        if window !== newWindow {
            NotificationCenter.default.removeObserver(self)
            setWindowOpen(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowOcclusionChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.addObserver(self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
        setWindowOpen(window.isVisible || window.isMiniaturized)
        configureWindow()
        let workItem = DispatchWorkItem { [weak self] in
            self?.configureWindow()
        }
        deferredConfiguration = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
    }

    @objc private func windowBecameKey(_ notification: Notification) { setWindowOpen(true) }
    @objc private func windowOcclusionChanged(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true { setWindowOpen(true) }
    }
    @objc private func windowWillClose(_ notification: Notification) { setWindowOpen(false) }

    private func setWindowOpen(_ isOpen: Bool) {
        guard isWindowOpen != isOpen else { return }
        isWindowOpen = isOpen
        windowOpenChanged(isOpen)
    }

    func configureWindow() {
        guard let window else { return }
        if !window.styleMask.contains(.resizable) {
            window.styleMask.insert(.resizable)
        }
        let minimumSize = NSSize(width: 760, height: 560)
        if window.contentMinSize != minimumSize {
            window.contentMinSize = minimumSize
        }
        let maximumSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        if window.contentMaxSize != maximumSize {
            window.contentMaxSize = maximumSize
        }
    }

}

struct PanelPalette: Equatable {
    var overrides: [String: Int] = [:]

    static let hoverKey = "hover"

    func color(for severity: MonitoringSeverity) -> Color {
        if let value = overrides[Self.key(for: severity)] {
            return Self.decode(value, defaultOpacity: 1).opacityIndependent
        }
        switch severity {
        case .critical: return .red
        case .warning: return .yellow
        case .unknown: return .purple
        case .pending: return .gray
        }
    }

    func rowColor(for severity: MonitoringSeverity, covered: Bool = false) -> Color {
        let opacity = covered ? 0.045 : 0.09
        if let value = overrides[Self.key(for: severity)] {
            return Self.decode(value, defaultOpacity: opacity).color
        }
        return color(for: severity).opacity(opacity)
    }

    var hoverColor: Color {
        guard let value = overrides[Self.hoverKey] else { return .secondary.opacity(0.14) }
        return Self.decode(value, defaultOpacity: 0.14).color
    }

    // Existing overrides are 24-bit RGB. The marker distinguishes even a fully transparent RGBA value.
    static let rgbaMarker = 1 << 32

    private static func decode(_ value: Int, defaultOpacity: Double) -> (color: Color, opacityIndependent: Color) {
        let hasAlpha = value & rgbaMarker != 0
        let rgb = hasAlpha ? value >> 8 : value
        let opacity = hasAlpha ? Double(value & 255) / 255 : defaultOpacity
        let color = Color(
            red: Double((rgb >> 16) & 255) / 255,
            green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255
        )
        return (color.opacity(opacity), color)
    }

    static func key(for severity: MonitoringSeverity) -> String {
        switch severity {
        case .critical: "critical"
        case .warning: "warning"
        case .unknown: "unknown"
        case .pending: "pending"
        }
    }
}

extension EnvironmentValues {
    @Entry var panelPalette = PanelPalette()
}

@MainActor
final class PanelColorSettings: ObservableObject {
    @Published private(set) var palette: PanelPalette
    private let defaults: UserDefaults
    private static let key = "panel.colors"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        palette = PanelPalette(overrides: defaults.dictionary(forKey: Self.key) as? [String: Int] ?? [:])
    }

    func setColor(_ color: Color, for severity: MonitoringSeverity) {
        setColor(color, key: PanelPalette.key(for: severity))
    }

    func setHoverColor(_ color: Color) {
        setColor(color, key: PanelPalette.hoverKey)
    }

    private func setColor(_ color: Color, key: String) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
        guard components.allSatisfy(\.isFinite) else { return }
        let rgba = components.reduce(0) { partial, component in
            (partial << 8) | Int((255 * min(1, max(0, component))).rounded())
        } | PanelPalette.rgbaMarker
        guard palette.overrides[key] != rgba else { return }
        palette.overrides[key] = rgba
        defaults.set(palette.overrides, forKey: Self.key)
    }

    func reset() {
        palette = PanelPalette()
        defaults.removeObject(forKey: Self.key)
    }
}

struct GeneralSettingsView: View {
    @ObservedObject var languageSettings: AppLanguageSettings
    @ObservedObject var notificationCoordinator: IssueNotificationCoordinator
    @ObservedObject var panelColors: PanelColorSettings = PanelColorSettings()
    @Environment(\.locale) private var locale
    private var columnVisibility = StatusPanelColumnVisibility()

    var body: some View {
        Form {
            Section {
                Toggle(
                    AppLocalization.string("Benachrichtigungen", locale: locale),
                    isOn: Binding(
                        get: { notificationCoordinator.desktopNotificationsEnabled },
                        set: { enabled in
                            Task { await notificationCoordinator.setDesktopNotificationsEnabled(enabled) }
                        }
                    )
                )
                .toggleStyle(.switch)
                .disabled(notificationCoordinator.isEnablingDesktopNotifications)
                .accessibilityIdentifier("desktop-notifications-toggle")
                if notificationCoordinator.needsDesktopNotificationPermission {
                    Text(
                        verbatim: AppLocalization.string(
                            "Aktiviere IssueLight unter Systemeinstellungen › Mitteilungen.",
                            locale: locale
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                }
            }

            Section {
                Picker(
                    AppLocalization.string("App-Sprache", locale: locale),
                    selection: $languageSettings.selection
                ) {
                    Text(verbatim: AppLocalization.string("Systemstandard", locale: locale))
                        .tag(AppLanguage.system)
                    Divider()
                    ForEach(AppLanguage.supportedLanguages) { language in
                        Text(verbatim: language.nativeName).tag(language)
                    }
                }
                .accessibilityIdentifier("app-language-picker")
            }

            Section {
                colorPicker("Kritisch", severity: .critical)
                colorPicker("Warnung", severity: .warning)
                colorPicker("Unbekannt", severity: .unknown)
                colorPicker("Ausstehend", severity: .pending)
                ColorPicker(
                    AppLocalization.string("Zeilenhervorhebung", locale: locale),
                    selection: Binding(
                        get: { panelColors.palette.hoverColor },
                        set: { panelColors.setHoverColor($0) }
                    )
                )
                .accessibilityIdentifier("panel-color-hover")
                Button(AppLocalization.string("Standardfarben wiederherstellen", locale: locale)) {
                    panelColors.reset()
                }
                .disabled(panelColors.palette.overrides.isEmpty)
                .accessibilityIdentifier("reset-panel-colors")
            } header: {
                Text(verbatim: AppLocalization.string("Menüfarben", locale: locale))
            }
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 12, alignment: .leading)],
                          alignment: .leading, spacing: 8) {
                    ForEach(StatusPanelColumn.allCases, id: \.self) { column in
                        Toggle(
                            AppLocalization.string(column.title, locale: locale),
                            isOn: columnVisibility.binding(for: column)
                        )
                        .toggleStyle(.checkbox)
                        .disabled(!columnVisibility.canToggle(column))
                        .accessibilityIdentifier("panel-column-\(column.rawValue)")
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text(verbatim: AppLocalization.string("Tabellenspalten", locale: locale))
            }
        }
        .formStyle(.grouped)
        .task { await notificationCoordinator.refreshAuthorizationStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await notificationCoordinator.refreshAuthorizationStatus() }
        }
        .accessibilityIdentifier("general-settings")
    }

    private func colorPicker(_ label: LocalizedStringResource, severity: MonitoringSeverity) -> some View {
        ColorPicker(
            AppLocalization.string(label, locale: locale),
            selection: Binding(
                get: { panelColors.palette.rowColor(for: severity) },
                set: { panelColors.setColor($0, for: severity) }
            )
        )
        .accessibilityIdentifier("panel-color-\(PanelPalette.key(for: severity))")
    }
}

@MainActor
struct AboutSettingsView: View {
    #if ISSUELIGHT_APP_STORE
    private static let messages: [LocalizedStringResource] = [
        "Alerts multiply. Attention does not.\nIssueLight sorts the signal before it reaches you.",
        "Green is a temporary agreement between distributed systems.\nIssueLight watches the fine print.",
        "The quiet menu bar is not doing nothing.\nIt is waiting for evidence.",
        "Monitoring should interrupt you only when it has something useful to say.\nIssueLight keeps the noise down and the problems visible.",
    ]
    #else
    private static let messages: [LocalizedStringResource] = [
        "Alerts multiply. Attention does not.\nIssueLight sorts the signal before it reaches you.\nA star helps. Coffee keeps the beacon lit.",
        "Green is a temporary agreement between distributed systems.\nIssueLight watches the fine print.\nStar it if it saved a minute. Fuel it if it saved the night.",
        "The quiet menu bar is not doing nothing.\nIt is waiting for evidence.\nStar the repository if that restraint feels useful.",
        "Monitoring should interrupt you only when it has something useful to say.\nIssueLight keeps the noise down and the problems visible.\nCoffee is optional. Reliable alerts are not.",
    ]
    #endif

    @Environment(\.locale) private var locale
    let icon: NSImage
    let version: String
    let build: String
    let copyrightText: String
    let updateController: AppUpdateController
    @State private var messageIndex: Int

    private let installationURL = URL(string: "https://yunabraska.github.io/issuelight/install.html")!
    private let repositoryURL = URL(string: "https://github.com/YunaBraska/issuelight")!
    private let releasesURL = URL(string: "https://github.com/YunaBraska/issuelight/releases")!
    private let privacyURL = URL(string: "https://yunabraska.github.io/issuelight/privacy.html")!
    private let issuesURL = URL(string: "https://github.com/YunaBraska/issuelight/issues/new")!
    #if !ISSUELIGHT_APP_STORE
    private let sponsorsURL = URL(string: "https://github.com/sponsors/YunaBraska")!
    private let coffeeURL = URL(string: "https://buymeacoffee.com/YunaBraska")!
    private let koFiURL = URL(string: "https://ko-fi.com/YunaBraska")!
    private let liberapayURL = URL(string: "https://liberapay.com/YunaBraska")!
    #endif
    private let nagBarURL = URL(string: "https://github.com/volendavidov/NagBar")!

    init(
        icon: NSImage? = nil,
        version: String? = nil,
        build: String? = nil,
        copyrightText: String? = nil,
        updateController: AppUpdateController,
        messageIndex: Int? = nil
    ) {
        self.icon = icon ?? NSApp.applicationIconImage
        let info = Bundle.main.infoDictionary
        self.version = version ?? (info?["CFBundleShortVersionString"] as? String ?? "Development")
        self.build = build ?? (info?["CFBundleVersion"] as? String ?? "Local")
        self.copyrightText = copyrightText
            ?? Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
            ?? "Copyright © 2026 Yuna Morgenstern and IssueLight contributors."
        self.updateController = updateController
        _messageIndex = State(
            initialValue: messageIndex.map { abs($0) % Self.messages.count }
                ?? Int.random(in: Self.messages.indices)
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 16) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 72, height: 72)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "IssueLight")
                            .font(.title2.bold())
                        Text(verbatim: "\(AppLocalization.string("Version", locale: locale)) \(version) (\(build))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(verbatim: "Yuna Morgenstern · Apache License 2.0")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(verbatim: AppLocalization.string(Self.messages[messageIndex], locale: locale))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Divider()

                updateAction

                links

                Text(verbatim: copyrightText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("about-settings")
    }

    @ViewBuilder
    private var updateAction: some View {
        if AppDistribution.usesAppStoreUpdates {
            Link(destination: URL(string: "macappstore://showUpdatesPage")!) {
                Label {
                    Text(verbatim: AppLocalization.string("Open App Store Updates…", locale: locale))
                } icon: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
            }
            .buttonStyle(.link)
        } else if updateController.canCheckForUpdates {
            Button {
                updateController.checkForUpdates()
            } label: {
                Label {
                    Text(verbatim: AppLocalization.string("Check for Updates…", locale: locale))
                } icon: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("check-for-updates-button")
        }
    }

    private var links: some View {
        LazyVGrid(columns: linkColumns, alignment: .leading, spacing: 12) {
            aboutLink(AppLocalization.string("Bezugsquellen", locale: locale), systemImage: "arrow.down.circle", destination: installationURL)
            aboutLink(
                AppLocalization.string("Datenschutz", locale: locale),
                systemImage: "hand.raised",
                destination: privacyURL
            )
            aboutLink("GitHub", systemImage: "chevron.left.forwardslash.chevron.right", destination: repositoryURL)
            aboutLink(
                AppLocalization.string("Problem melden …", locale: locale),
                systemImage: "exclamationmark.bubble",
                destination: issuesURL
            )
            aboutLink(
                AppLocalization.string("Veröffentlichungen anzeigen …", locale: locale),
                systemImage: "shippingbox",
                destination: releasesURL
            )
            #if !ISSUELIGHT_APP_STORE
            aboutLink("GitHub Sponsors", systemImage: "heart", destination: sponsorsURL)
            aboutLink("Buy Me a Coffee", systemImage: "cup.and.saucer", destination: coffeeURL)
            aboutLink("Ko-fi", systemImage: "mug", destination: koFiURL)
            aboutLink("Liberapay", systemImage: "gift", destination: liberapayURL)
            #endif
            aboutLink(
                AppLocalization.string("NagBar · Danke für die Inspiration", locale: locale),
                systemImage: "sparkles",
                destination: nagBarURL
            )
        }
    }

    private func aboutLink(_ title: String, systemImage: String, destination: URL) -> some View {
        Link(destination: destination) {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: systemImage)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
        }
        .buttonStyle(.link)
    }

    private var linkColumns: [GridItem] {
        [GridItem(.flexible()), GridItem(.flexible())]
    }
}
