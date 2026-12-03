import AppKit
import SwiftUI

/// Native macOS entry point for EZ Metronome.
///
/// The app uses an explicit AppKit lifecycle instead of SwiftUI's `App`
/// protocol so the main menu can stay stable while the metronome updates
/// SwiftUI state on every beat.
@main
@MainActor
private enum MetronomeMain {
    /// Configures the shared `NSApplication`, installs the delegate, and starts
    /// the AppKit run loop.
    static func main() {
        let app = NSApplication.shared
        let delegate = MetronomeAppDelegate()

        app.setActivationPolicy(.regular)
        app.delegate = delegate
        delegate.start()
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

/// Owns the application-level objects that must live for the entire process.
///
/// The delegate creates one shared `MetronomeModel`, installs the static menu
/// bar, and hosts the SwiftUI content in a fixed-size `NSWindow`.
@MainActor
private final class MetronomeAppDelegate: NSObject, NSApplicationDelegate {
    /// Shared source of truth for tempo, time signature, run state, beat
    /// position, and options.
    private let model = MetronomeModel()

    /// Strong reference to the main application window.
    private var window: NSWindow?

    /// Builds and owns menu item targets for the custom app menu.
    private lazy var menuController = MetronomeMenuController(model: model)

    /// Prevents duplicate setup when `start()` is called manually and by AppKit.
    private var hasStarted = false

    /// Completes app startup if AppKit reaches the launch callback before
    /// manual startup has already run.
    ///
    /// - Parameter notification: The launch notification from `NSApplication`.
    func applicationDidFinishLaunching(_ notification: Notification) {
        start()
    }

    /// Performs one-time application setup.
    ///
    /// Call this before `NSApplication.run()` so the menu and window are present
    /// as soon as the app activates. The method is idempotent because AppKit may
    /// also call `applicationDidFinishLaunching(_:)`.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        FontRegistrar.registerBundledFonts()

        menuController.install()
        createWindow()
        NSApplication.shared.activate()
    }

    /// Requests process termination when the user closes the only window.
    ///
    /// - Parameter sender: The running application.
    /// - Returns: `true` so closing the main window exits the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Creates the fixed-size main window and embeds `ContentView`.
    private func createWindow() {
        let contentSize = NSSize(width: Design.windowWidth, height: Design.contentHeight)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        let fixedFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
        let menuController = self.menuController
        let contentView = ContentView(model: model) {
            menuController.popUpTimeSignatureMenu()
        }

        window.title = "EZ Metronome"
        window.contentViewController = NSHostingController(rootView: contentView)
        window.setContentSize(contentSize)
        window.minSize = fixedFrameSize
        window.maxSize = fixedFrameSize
        window.center()
        window.makeKeyAndOrderFront(nil)

        self.window = window
    }
}

/// Builds the intentionally small macOS menu bar.
///
/// Keep this separate from SwiftUI view state. Rebuilding `NSApplication.mainMenu`
/// from a SwiftUI render path can cause the menu to flicker or temporarily show
/// default AppKit menus while the metronome is playing.
@MainActor
private final class MetronomeMenuController: NSObject {
    /// Model used by menu commands that change application options.
    private let model: MetronomeModel

    /// Menu item whose checkmark mirrors `MetronomeModel.accentFirstBeat`.
    private weak var accentItem: NSMenuItem?

    /// Creates a menu controller bound to the app model.
    ///
    /// - Parameter model: Shared model that backs menu commands.
    init(model: MetronomeModel) {
        self.model = model
    }

    /// Replaces the default AppKit menu with the custom Application and Options
    /// menus used by EZ Metronome.
    func install() {
        let mainMenu = NSMenu(title: "MainMenu")
        mainMenu.addItem(applicationMenuItem())
        mainMenu.addItem(optionsMenuItem())
        NSApplication.shared.mainMenu = mainMenu
    }

    /// Creates the application menu containing standard macOS app commands.
    ///
    /// - Returns: A top-level menu item with an application submenu.
    private func applicationMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "EZ Metronome")
        let aboutItem = NSMenuItem(
            title: "About EZ Metronome",
            action: #selector(showApplicationInformation),
            keyEquivalent: ""
        )
        let servicesMenu = NSMenu(title: "Services")
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let hideItem = NSMenuItem(
            title: "Hide EZ Metronome",
            action: #selector(hideMetronome),
            keyEquivalent: "h"
        )
        let hideOthersItem = NSMenuItem(
            title: "Hide Others",
            action: #selector(hideOtherApplications),
            keyEquivalent: "h"
        )
        let showAllItem = NSMenuItem(
            title: "Show All",
            action: #selector(showAllApplications),
            keyEquivalent: ""
        )
        let quitItem = NSMenuItem(
            title: "Quit EZ Metronome",
            action: #selector(quitApplication),
            keyEquivalent: "q"
        )

        aboutItem.target = self
        servicesItem.submenu = servicesMenu
        hideItem.target = self
        hideOthersItem.target = self
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        showAllItem.target = self
        quitItem.target = self

        menu.addItem(aboutItem)
        menu.addItem(.separator())
        menu.addItem(servicesItem)
        menu.addItem(.separator())
        menu.addItem(hideItem)
        menu.addItem(hideOthersItem)
        menu.addItem(showAllItem)
        menu.addItem(.separator())
        menu.addItem(quitItem)
        item.submenu = menu
        NSApplication.shared.servicesMenu = servicesMenu
        return item
    }

    /// Creates the Options menu and stores the accent menu item for later
    /// checkmark updates.
    ///
    /// - Returns: A top-level menu item with an Options submenu.
    private func optionsMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Options")
        let timeSignatureItem = NSMenuItem(title: "Time Signature", action: nil, keyEquivalent: "")
        let accentItem = NSMenuItem(
            title: "Accent First Beat",
            action: #selector(toggleAccentFirstBeat),
            keyEquivalent: ""
        )

        timeSignatureItem.submenu = makeTimeSignatureMenu()
        accentItem.target = self
        accentItem.state = model.accentFirstBeat ? .on : .off
        menu.addItem(timeSignatureItem)
        menu.addItem(.separator())
        menu.addItem(accentItem)
        item.submenu = menu
        self.accentItem = accentItem
        return item
    }

    /// Creates a menu with one item per time signature.
    ///
    /// Checkmarks are set in `validateMenuItem(_:)` each time the menu opens,
    /// because the signature can also change from the LCD.
    ///
    /// - Returns: A menu whose items select a time signature.
    private func makeTimeSignatureMenu() -> NSMenu {
        let menu = NSMenu(title: "Time Signature")

        for signature in TimeSignature.allCases {
            let item = NSMenuItem(
                title: signature.title,
                action: #selector(selectTimeSignature(_:)),
                keyEquivalent: ""
            )

            item.target = self
            item.representedObject = signature.rawValue
            menu.addItem(item)
        }

        return menu
    }

    /// Shows the time signature menu at the pointer with the current signature
    /// under it, like a pop-up button.
    func popUpTimeSignatureMenu() {
        let menu = makeTimeSignatureMenu()
        let currentItem = menu.items.first { item in
            item.representedObject as? String == model.timeSignature.rawValue
        }

        menu.popUp(positioning: currentItem, at: NSEvent.mouseLocation, in: nil)
    }

    /// Handles the application menu's Quit command.
    @objc private func quitApplication() {
        NSApplication.shared.terminate(nil)
    }

    /// Handles the application menu's Hide command.
    @objc private func hideMetronome() {
        NSApplication.shared.hide(nil)
    }

    /// Handles the application menu's Hide Others command.
    @objc private func hideOtherApplications() {
        NSApplication.shared.hideOtherApplications(nil)
    }

    /// Handles the application menu's Show All command.
    @objc private func showAllApplications() {
        NSApplication.shared.unhideAllApplications(nil)
    }

    /// Toggles whether accented beats use the higher-pitched clicks.
    @objc private func toggleAccentFirstBeat() {
        model.accentFirstBeat.toggle()
        accentItem?.state = model.accentFirstBeat ? .on : .off
    }

    /// Applies the time signature chosen from the Options menu or the LCD.
    ///
    /// - Parameter sender: Menu item whose represented object is the raw value
    ///   of the chosen `TimeSignature`.
    @objc private func selectTimeSignature(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let signature = TimeSignature(rawValue: rawValue)
        else {
            return
        }

        model.timeSignature = signature
    }

    /// Presents a minimal app information dialog with the marketing version and
    /// build number from the app bundle.
    @objc private func showApplicationInformation() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        let alert = NSAlert()

        NSApplication.shared.activate()
        alert.messageText = "EZ Metronome"
        alert.informativeText = "Version \(version) (\(build))"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

extension MetronomeMenuController: NSMenuItemValidation {
    /// Refreshes time signature checkmarks before a menu is shown, because the
    /// signature can also change from the LCD.
    ///
    /// - Parameter menuItem: Menu item AppKit is about to display.
    /// - Returns: `true`, because every menu command is always available.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(selectTimeSignature(_:)) {
            let isCurrent = menuItem.representedObject as? String == model.timeSignature.rawValue
            menuItem.state = isCurrent ? .on : .off
        }

        return true
    }
}
