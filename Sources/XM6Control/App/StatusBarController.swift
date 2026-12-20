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
        popover.contentViewController = hostingController
        updatePopoverSize()
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func observeState() {
        viewModel.connection.$connectionState
            .merge(with: viewModel.connection.$headsetState.map { _ in self.viewModel.connectionState })
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusIcon()
                self?.updatePopoverSize()
            }
            .store(in: &cancellables)
    }

    private func updatePopoverSize() {
        let targetHeight: CGFloat = viewModel.connectionState.isConnected ? 464 : 230
        let targetSize = NSSize(width: 356, height: targetHeight)
        if popover.contentSize != targetSize {
            popover.contentSize = targetSize
        }
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let bestMatch = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        let colorScheme: ColorScheme = (bestMatch == .darkAqua) ? .dark : .light

        button.image = MenuBarIconRenderer.makeMenuBarImage(
            iconName: viewModel.menuBarIconName,
            battery: viewModel.headsetState.battery,
            isConnected: viewModel.connectionState.isConnected,
            colorScheme: colorScheme
        )
        button.toolTip = viewModel.menuBarAccessibilityLabel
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
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu() {
        let menu = NSMenu()

        // Header status line
        let titleItem = NSMenuItem(title: statusMenuTitle(), action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        menu.addItem(.separator())

        if viewModel.connectionState.isConnected {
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
                makeActionItem(
                    title: "DSEE Extreme",
                    action: #selector(toggleDSEE),
                    checked: viewModel.headsetState.smartFeatures.dseeExtremeEnabled == true
                ))
            menu.addItem(
                makeActionItem(
                    title: "Speak-to-Chat",
                    action: #selector(toggleSpeakToChat),
                    checked: viewModel.headsetState.smartFeatures.speakToChatEnabled == true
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
        } else {
            let connectTitle: String
            if let device = viewModel.selectedDevice {
                connectTitle = "Connect to \(device.name)"
            } else {
                connectTitle = "Connect"
            }
            let connectItem = makeActionItem(title: connectTitle, action: #selector(connectHeadset))
            connectItem.isEnabled = viewModel.selectedDevice != nil && !viewModel.connectionState.isBusy
            menu.addItem(connectItem)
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

    private func statusMenuTitle() -> String {
        guard viewModel.connectionState.isConnected else {
            return "WH-1000XM6 · Disconnected"
        }
        var parts = [viewModel.headsetState.deviceName ?? "WH-1000XM6"]
        if let battery = viewModel.headsetState.battery {
            parts.append("\(battery.level)%")
        }
        if let codec = viewModel.headsetState.audioCodec?.displayName {
            parts.append(codec)
        }
        return parts.joined(separator: " · ")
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
        let current = viewModel.headsetState.smartFeatures.dseeExtremeEnabled ?? false
        viewModel.setDSEE(!current)
    }

    @objc private func toggleSpeakToChat() {
        let current = viewModel.headsetState.smartFeatures.speakToChatEnabled ?? false
        viewModel.setSpeakToChat(!current)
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
