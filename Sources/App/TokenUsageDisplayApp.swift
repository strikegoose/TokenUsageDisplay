import SwiftUI
import AppKit
import TokenUsageCore

// MARK: - Status Bar Controller (replaces MenuBarExtra for better positioning control)

@MainActor
final class StatusBarController: @unchecked Sendable {
    static let shared = StatusBarController()

    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var viewModel: DashboardViewModel?
    private var eventMonitor: Any?

    /// Menu-bar carousel: cycles through services so each one's usage shows
    /// in turn instead of collapsing to a single aggregate.
    private var carouselIndex = 0
    private var carouselTimer: Timer?

    private init() {}

    func setup(with viewModel: DashboardViewModel) {
        self.viewModel = viewModel

        // Create status item in the menu bar
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        // Use autosaveName so macOS remembers position (tends to place new items on the right)
        statusItem.autosaveName = "com.tokenusage.statusitem"

        if let button = statusItem.button {
            button.action = #selector(togglePopover)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // Create popover
        popover = NSPopover()
        popover.contentSize = NSSize(width: 360, height: 500)
        popover.behavior = .transient
        popover.animates = true

        let contentView = MenuBarContentView().environment(viewModel)
        popover.contentViewController = NSHostingController(rootView: contentView)

        refreshIcon()
        observeViewModel()

        // Trigger initial data load
        Task { await viewModel.onAppear() }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }

        // NOTE: no NSApp.activate here — activating the app makes macOS jump
        // to whatever Space/screen it associates with the app. The popover
        // works fine without it.
        if popover.isShown {
            closePopover()
        } else {
            fitPopoverToContent()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            startMonitoringOutsideClicks()
        }
    }

    /// Resizes the popover to fit all cards (capped at screen height). Called
    /// on open and whenever snapshots change while open, so a newly-added or
    /// freshly-loaded service never sits below the fold.
    private func fitPopoverToContent() {
        let height = MenuBarSizing.contentHeight(
            for: viewModel?.snapshots ?? [],
            serviceErrors: viewModel?.serviceErrors ?? [:],
            includesMiniGooseCard: true,
            includesFranklinCard: true
        )
        popover.contentSize = NSSize(width: MenuBarSizing.width, height: height)
    }

    private func closePopover() {
        popover?.performClose(nil)
        stopMonitoringOutsideClicks()
    }

    /// A .transient popover only auto-dismisses reliably when the app is
    /// active, which we deliberately avoid (it causes Space switching).
    /// Instead, close on any click that lands outside our own process.
    private func startMonitoringOutsideClicks() {
        stopMonitoringOutsideClicks()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            // event.window is non-nil for clicks inside our own app
            // (the popover itself, the status button) — those are fine
            guard event.window == nil else { return }
            self?.closePopover()
        }
    }

    private func stopMonitoringOutsideClicks() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    // MARK: - Icon

    /// Colored dot + the current carousel service's short label and percentage,
    /// rendered as an attributed title so colors survive the menu bar's template
    /// rendering. When only one service exists (or none), this collapses to the
    /// legacy single-value look.
    private func refreshIcon() {
        guard statusItem?.button != nil, let viewModel else { return }

        let summaries = viewModel.serviceSummaries
        let settings = SettingsStore.shared.settings

        if summaries.count > 1 {
            startCarousel(count: summaries.count)
            renderIcon(for: summaries[min(carouselIndex, summaries.count - 1)], showsMiniGoose: settings.showMiniGooseInMenuBar)
        } else if let only = summaries.first {
            stopCarousel()
            renderIcon(for: only, showsMiniGoose: settings.showMiniGooseInMenuBar)
        } else {
            stopCarousel()
            renderIcon(for: nil, showsMiniGoose: settings.showMiniGooseInMenuBar)
        }
    }

    /// Renders `● [迷你鹅摘要] [服务摘要]`.
    private func renderIcon(for summary: DashboardViewModel.ServiceSummary?, showsMiniGoose: Bool) {
        // Apple-style: healthy stays monochrome, color means attention needed
        let serviceColor: NSColor
        switch summary?.status {
        case .ok:       serviceColor = .labelColor
        case .warning:  serviceColor = .systemOrange
        case .critical: serviceColor = .systemRed
        case .error:    serviceColor = .systemOrange
        case nil:       serviceColor = .secondaryLabelColor
        }

        let miniStatus = viewModel?.miniGooseStatus
        let miniColor: NSColor
        switch miniStatus?.severity {
        case .ok, .none: miniColor = .labelColor
        case .warning:   miniColor = .systemOrange
        case .critical:  miniColor = .systemRed
        }

        let franklinStatus = viewModel?.franklinStatus
        let franklinColor: NSColor
        switch franklinStatus?.severity {
        case .ok, .none: franklinColor = .labelColor
        case .warning:   franklinColor = .systemOrange
        case .critical:  franklinColor = .systemRed
        }

        let m1GooseStatus = viewModel?.m1GooseStatus
        let m1GooseColor: NSColor
        switch m1GooseStatus?.severity {
        case .ok, .none: m1GooseColor = .labelColor
        case .warning:   m1GooseColor = .systemOrange
        case .critical:  m1GooseColor = .systemRed
        }

        let showsService = summary != nil && SettingsStore.shared.settings.showPercentageInMenuBar
        let showsMini = showsMiniGoose && miniStatus != nil
        let showsFranklin = showsMiniGoose && franklinStatus != nil
        let showsM1Goose = showsMiniGoose && m1GooseStatus != nil
        let color: NSColor
        if !showsService && !showsMini && !showsFranklin && !showsM1Goose {
            color = .secondaryLabelColor
        } else if miniStatus?.severity == .critical || franklinStatus?.severity == .critical || m1GooseStatus?.severity == .critical {
            color = .systemRed
        } else if let summary, rank(for: summary.status) >= rank(for: .warning) {
            color = serviceColor
        } else if miniStatus?.severity == .warning || franklinStatus?.severity == .warning || m1GooseStatus?.severity == .warning {
            color = .systemOrange
        } else {
            color = .labelColor
        }
        let title = NSMutableAttributedString(string: "●", attributes: [
            .foregroundColor: color,
            .font: NSFont.systemFont(ofSize: 9)
        ])

        if showsMini, let miniStatus {
            title.append(NSAttributedString(string: " \(miniStatus.shortMenuBarText)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: miniColor,
            ]))
        }

        if showsFranklin, let franklinStatus {
            title.append(NSAttributedString(string: " \(franklinStatus.shortMenuBarText(shortName: "富"))", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: franklinColor,
            ]))
        }

        if showsM1Goose, let m1GooseStatus {
            title.append(NSAttributedString(string: " \(m1GooseStatus.shortMenuBarText(shortName: "M1"))", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: m1GooseColor,
            ]))
        }

        if showsService, let summary {
            title.append(NSAttributedString(string: " \(summary.serviceType.shortLabel) \(summary.menuBarText)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]))
        }

        statusItem?.button?.attributedTitle = title
    }

    private func rank(for status: ServiceStatus) -> Int {
        [.ok: 0, .warning: 1, .critical: 2, .error: 3][status] ?? 0
    }

    // MARK: - Carousel

    private func startCarousel(count: Int) {
        guard carouselTimer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let viewModel = self.viewModel else { return }
                let summaries = viewModel.serviceSummaries
                guard summaries.count > 1 else { self.stopCarousel(); return }
                self.carouselIndex = (self.carouselIndex + 1) % summaries.count
                self.renderIcon(
                    for: summaries[self.carouselIndex],
                    showsMiniGoose: SettingsStore.shared.settings.showMiniGooseInMenuBar
                )
            }
        }
        // Run on the common mode so it keeps firing while the popover/menu is open.
        RunLoop.main.add(timer, forMode: .common)
        carouselTimer = timer
    }

    private func stopCarousel() {
        carouselTimer?.invalidate()
        carouselTimer = nil
        carouselIndex = 0
    }

    /// Re-render the icon whenever the underlying values change.
    /// `withObservationTracking` fires once, so it re-registers itself.
    private func observeViewModel() {
        withObservationTracking {
            _ = viewModel?.snapshots.count
            _ = viewModel?.aggregatePercentage
            _ = viewModel?.worstStatus
            _ = viewModel?.miniGooseStatus
            _ = viewModel?.franklinStatus
            _ = viewModel?.m1GooseStatus
            _ = SettingsStore.shared.settings.showPercentageInMenuBar
            _ = SettingsStore.shared.settings.showMiniGooseInMenuBar
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.refreshIcon()
                if self?.popover.isShown == true { self?.fitPopoverToContent() }
                self?.observeViewModel()
            }
        }
    }
}

// MARK: - App Entry Point

@main
struct TokenUsageDisplayApp: App {
    @State private var viewModel = DashboardViewModel()

    init() {
        // Set up traditional NSStatusBar for better positioning.
        // Auto-config + initial fetch happen in viewModel.onAppear().
        let vm = viewModel
        DispatchQueue.main.async {
            StatusBarController.shared.setup(with: vm)
            DashboardWindowController.shared.setViewModel(vm)
            Self.closeSwiftUISettingsPlaceholder()

            // Recover the login item if it was enabled but the system
            // registration was lost (e.g. after rebuilding the .app).
            if SettingsStore.shared.settings.launchAtLogin {
                LaunchAtLoginManager.ensureRegistered()
            }
        }

        // Register global hotkey
        HotkeyManager.shared.onHotkey = {
            DashboardWindowController.shared.toggle()
        }
        HotkeyManager.shared.register()
    }

    /// SwiftUI's Settings scene is structural only here; on this LSUIElement app
    /// macOS can still materialise its 900×450 empty window at launch. The real
    /// settings UI is the 480×440 NSWindow owned by SettingsWindowController.
    @MainActor
    private static func closeSwiftUISettingsPlaceholder() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            for window in NSApp.windows where window.title == "TokenUsage设置" {
                let size = window.frame.size
                if abs(size.width - 900) < 1 && abs(size.height - 450) < 1 {
                    window.close()
                }
            }
        }
    }

    var body: some Scene {
        // No WindowGroup — a window (even a 1×1 one) anchors the app to a
        // Space/screen and makes macOS jump there on activation.
        // A Settings scene satisfies SwiftUI's scene requirement without
        // creating any window.
        if #available(macOS 15.0, *) {
            Settings {
                EmptyView()
            }
            .restorationBehavior(.disabled)
        }
    }
}
