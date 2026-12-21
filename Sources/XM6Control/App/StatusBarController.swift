import AppKit
import Combine
import SwiftUI
import XM6AppCore
import XM6Protocol

/// Manages the macOS `NSStatusItem` (left-click popover + right-click quick actions `NSMenu`).
@MainActor
final class StatusBarController: NSObject {
    private let viewModel: HeadsetViewModel
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables = Set<AnyCancellable>()
    private var appearanceObservation: NSKeyValueObservation?
    private var renderedColorScheme: ColorScheme?

    init(viewModel: HeadsetViewModel) {
        self.viewModel = viewModel
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configurePopover()
        configureStatusButton()
        observeState()
        updateStatusIcon()
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        let hostingController = NSHostingController(rootView: MenuBarContentView(viewModel: viewModel))
        hostingController.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hostingController
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, let button = self.statusItem.button,
                    Self.colorScheme(of: button) != self.renderedColorScheme
                else { return }
                self.updateStatusIcon()
            }
        }
    }

    private func observeState() {
        viewModel.connection.$connectionState.map { _ in }
            .merge(
                with: viewModel.connection.$headsetState.map { _ in },
                viewModel.connection.$pairedDevices.map { _ in }
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.updateStatusIcon()
            }
            .store(in: &cancellables)
    }

    private static func colorScheme(of button: NSStatusBarButton) -> ColorScheme {
        button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let colorScheme = Self.colorScheme(of: button)
        renderedColorScheme = colorScheme

        button.image = MenuBarIconRenderer.makeMenuBarImage(
            iconName: viewModel.menuBarIconName,
            battery: viewModel.headsetState.battery,
            isConnected: viewModel.connectionState.isConnected,
            colorScheme: colorScheme
        )
        button.toolTip = viewModel.menuBarAccessibilityLabel
        button.setAccessibilityLabel(viewModel.menuBarAccessibilityLabel)
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }

        let isRightClick =
            event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            if popover.isShown {
                popover.performClose(sender)
            }
            showContextMenu()
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            viewModel.refreshLaunchAtLoginStatus()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu() {
        let menu = NSMenu()
        // Otherwise AppKit enables every item that has a target, overriding `isEnabled`.
        menu.autoenablesItems = false

        // Header status line
        let titleItem = NSMenuItem(title: viewModel.menuStatusTitle, action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        menu.addItem(.separator())

        if viewModel.connectionState.isConnected {
            addHeadsetItems(to: menu)
        } else {
            addConnectionItems(to: menu)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit XM6Control", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        // Clear menu afterward so left-click continues opening the popover.
        statusItem.menu = nil
    }

    private func addHeadsetItems(to menu: NSMenu) {
        // Noise Control quick actions
        menu.addItem(
            makeActionItem(
                title: "Noise Canceling (ANC)",
                action: #selector(selectANC),
                checked: viewModel.headsetState.noiseControl?.kind == .noiseCanceling
            ))
        menu.addItem(
            makeActionItem(
                title: "Ambient Sound",
                action: #selector(selectAmbient),
                checked: viewModel.headsetState.noiseControl?.kind == .ambientSound
            ))
        menu.addItem(
            makeActionItem(
                title: "Noise Control Off",
                action: #selector(selectOff),
                checked: viewModel.headsetState.noiseControl?.kind == .off
            ))

        menu.addItem(.separator())

        // Quick feature toggles
        menu.addItem(
            makeToggleItem(
                title: "DSEE Extreme",
                action: #selector(toggleDSEE),
                value: viewModel.headsetState.smartFeatures.dseeExtremeEnabled
            ))
        menu.addItem(
            makeToggleItem(
                title: "Speak-to-Chat",
                action: #selector(toggleSpeakToChat),
                value: viewModel.headsetState.smartFeatures.speakToChatEnabled
            ))

        // Curated EQ Profiles submenu
        let eqSubmenu = NSMenu()
        for profile in CuratedEQProfile.xm6Profiles {
            let item = NSMenuItem(
                title: "\(profile.name) (\(profile.source))",
                action: #selector(selectCuratedEQ(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = profile.id
            if let eq = viewModel.headsetState.equalizer,
                eq.preset.isCustom && eq.bands == profile.bands
            {
                item.state = .on
            }
            eqSubmenu.addItem(item)
        }
        let eqMenuItem = NSMenuItem(title: "EQ Profile", action: nil, keyEquivalent: "")
        eqMenuItem.submenu = eqSubmenu
        menu.addItem(eqMenuItem)

        menu.addItem(.separator())

        menu.addItem(makeActionItem(title: "Refresh Status", action: #selector(refreshStatus)))
        menu.addItem(makeActionItem(title: "Disconnect", action: #selector(disconnectHeadset)))
    }

    private func addConnectionItems(to menu: NSMenu) {
        let connectTitle: String
        if let device = viewModel.selectedDevice {
            connectTitle = "Connect to \(device.name)"
        } else {
            connectTitle = "Connect"
        }
        let connectItem = makeActionItem(title: connectTitle, action: #selector(connectHeadset))
        connectItem.isEnabled = viewModel.canConnect
        menu.addItem(connectItem)

        if viewModel.connectionState.isBusy {
            menu.addItem(makeActionItem(title: "Cancel Connection", action: #selector(disconnectHeadset)))
        }
    }

    private func makeToggleItem(title: String, action: Selector, value: Bool?) -> NSMenuItem {
        let item = makeActionItem(title: title, action: action)
        switch ReportedToggle(value) {
        case .on: item.state = .on
        case .off: item.state = .off
        case .unknown:
            item.state = .mixed
            item.isEnabled = false
        }
        return item
    }

    private func makeActionItem(title: String, action: Selector, checked: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = checked ? .on : .off
        return item
    }

    // MARK: - Menu Actions

    @objc private func selectANC() {
        viewModel.setNoiseControlKind(.noiseCanceling)
    }

    @objc private func selectAmbient() {
        viewModel.setNoiseControlKind(.ambientSound)
    }

    @objc private func selectOff() {
        viewModel.setNoiseControlKind(.off)
    }

    @objc private func toggleDSEE() {
        guard let value = ReportedToggle(viewModel.headsetState.smartFeatures.dseeExtremeEnabled).toggledValue
        else { return }
        viewModel.setDSEE(value)
    }

    @objc private func toggleSpeakToChat() {
        guard let value = ReportedToggle(viewModel.headsetState.smartFeatures.speakToChatEnabled).toggledValue
        else { return }
        viewModel.setSpeakToChat(value)
    }

    @objc private func selectCuratedEQ(_ sender: NSMenuItem) {
        guard let profileID = sender.representedObject as? String,
            let profile = CuratedEQProfile.xm6Profiles.first(where: { $0.id == profileID })
        else {
            return
        }
        viewModel.applyCuratedEQProfile(profile)
    }

    @objc private func refreshStatus() {
        viewModel.refreshAllState()
    }

    @objc private func connectHeadset() {
        viewModel.connectSelectedDevice()
    }

    @objc private func disconnectHeadset() {
        viewModel.disconnect()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
