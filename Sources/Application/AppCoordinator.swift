import AppKit
import Dispatch
import LightViewCore

@MainActor
final class AppCoordinator: NSObject {
    private let preferences = PreferencesStore()
    private let pipeline = ImageLoadPipeline()
    private let systemIntegration = SystemIntegration(workspace: AppKitSystemWorkspace())
    private let folderAccessProvider: any FolderAccessProvider = {
        let channel = Bundle.main.object(forInfoDictionaryKey: "LightViewDistributionChannel") as? String
        return channel == "app-store"
            ? SandboxFolderAccessProvider()
            : DirectFolderAccessProvider()
    }()
    private var windowControllers: [ViewerWindowController] = []
    private var preferencesWindowController: PreferencesWindowController?
    private weak var informationViewer: ViewerWindowController?
    private var informationWindowController: ImageInfoWindowController?
    private let openRecentMenu = NSMenu(title: L10n.text("menu.openRecent"))
    private var backgroundCancellation: DecodeCancellation?
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    override init() {
        super.init()
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        let pipeline = self.pipeline
        source.setEventHandler { [weak pipeline] in pipeline?.handleMemoryPressure() }
        source.resume()
        memoryPressureSource = source
        buildMainMenu()
        applyPreferences()
    }

    func makeWindowController() -> ViewerWindowController {
        let controller = ViewerWindowController(
            session: ViewingSession(loader: pipeline),
            preferences: preferences,
            systemIntegration: systemIntegration,
            folderAccessProvider: folderAccessProvider,
            onOpenPanelRequest: { [weak self] in self?.showOpenPanel(nil) },
            onFolderAuthorizationRequest: { [weak self] folderURL in
                self?.authorizeFolderAccess(to: folderURL)
            },
            onMotionPlaybackChange: { [weak self] enabled in
                guard let self else { return }
                self.preferences.motionPlaybackEnabled = enabled
                self.windowControllers.forEach { $0.applyMotionPreference() }
            },
            onShowInformation: { [weak self] viewer, model in self?.showInformation(model, from: viewer) },
            onInformationChange: { [weak self] viewer, model in
                guard let self, self.informationViewer === viewer,
                      self.informationWindowController?.window?.isVisible == true else { return }
                if let model {
                    self.informationWindowController?.update(model: model)
                } else {
                    self.informationWindowController?.clear()
                }
            },
            onClose: { [weak self] controller in self?.viewerWindowDidClose(controller) }
        )
        windowControllers.append(controller)
        return controller
    }

    func openEmptyWindow() {
        let controller = makeWindowController()
        if !preferences.showsWelcomeGuide {
            controller.showEmptyCanvas()
        }
        controller.showWindow(nil)
    }

    func open(_ url: URL) { open([url]) }

    func open(_ urls: [URL], replacing preferredViewer: ViewerWindowController? = nil) {
        var replacement = preferredViewer
        var files: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                openInViewer([url], replacing: replacement)
                replacement = nil
            } else {
                files.append(url)
            }
        }
        if !files.isEmpty { openInViewer(files, replacing: replacement) }
        for url in urls.prefix(10).reversed() {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
        refreshOpenRecentMenu()
    }

    private func openInViewer(_ urls: [URL], replacing preferredViewer: ViewerWindowController?) {
        // An explicit new window is the destination even when the same image is already open.
        if preferredViewer?.isAvailableForOpen != true, urls.count == 1,
           let url = urls.first?.standardizedFileURL,
           let existing = windowControllers.first(where: { $0.session.currentURL == url || $0.openFolderURL == url }) {
            focus(existing)
            return
        }
        let controller = preferredViewer ?? windowControllers.first(where: \.isAvailableForOpen) ?? makeWindowController()
        focus(controller)
        controller.open(urls)
    }

    private func focus(_ controller: ViewerWindowController) {
        controller.window?.deminiaturize(nil)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    @objc func newWindow(_ sender: Any?) { openEmptyWindow() }

    @objc func toggleViewerToolbar(_ sender: NSMenuItem) {
        preferences.showsViewerToolbar.toggle()
        windowControllers.forEach { $0.applyPreferences() }
        updateViewerToolbarMenuItem(sender)
    }

    @objc func showOpenPanel(_ sender: Any?) {
        let presentingController = windowControllers.first(where: { $0.window?.isKeyWindow == true })
            ?? windowControllers.first(where: { $0.window?.isMainWindow == true })
        let restoresSlideshow = presentingController?.suspendSlideshowForModalPanel() == true
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else {
            presentingController?.restoreSlideshowAfterModalPanel(ifNeeded: restoresSlideshow)
            return
        }
        presentingController?.stopSlideshow()
        open(panel.urls, replacing: presentingController)
    }

    @objc func showWelcomeGuide(_ sender: Any?) {
        let controller = windowControllers.first ?? makeWindowController()
        controller.showWindow(nil)
        controller.showWelcome()
    }

    private func authorizeFolderAccess(to requestedFolder: URL) -> AccessLease? {
        let panel = NSOpenPanel()
        panel.title = L10n.text("folderAccess.title")
        panel.message = L10n.text("folderAccess.message")
        panel.prompt = L10n.text("folderAccess.allow")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = requestedFolder
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return nil }
        let selected = selectedURL.standardizedFileURL
        let requested = requestedFolder.standardizedFileURL
        guard Self.directory(selected, contains: requested) else { return nil }
        return try? folderAccessProvider.authorizeFolder(at: selected)
    }

    private static func directory(_ parent: URL, contains child: URL) -> Bool {
        let parentComponents = parent.pathComponents
        let childComponents = child.pathComponents
        guard parentComponents.count <= childComponents.count else { return false }
        return Array(childComponents.prefix(parentComponents.count)) == parentComponents
    }

    @objc func showPreferences(_ sender: Any?) {
        if preferencesWindowController == nil {
            let controller = PreferencesWindowController(preferences: preferences)
            controller.onPreferencesChanged = { [weak self] in self?.applyPreferences() }
            preferencesWindowController = controller
        }
        preferencesWindowController?.showWindow(sender)
        preferencesWindowController?.window?.makeKeyAndOrderFront(sender)
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        open(url)
    }

    func showInformationForTesting(path: String) {
        let url = URL(fileURLWithPath: path)
        open(url)
        guard let controller = windowControllers.first(where: { $0.session.currentURL == url.standardizedFileURL }) else { return }
        controller.showImageInformationWhenReady()
    }

    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.text("menu.about"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let preferencesItem = NSMenuItem(title: L10n.text("menu.settings"), action: #selector(showPreferences(_:)), keyEquivalent: ",")
        preferencesItem.target = self
        appMenu.addItem(preferencesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.text("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileMenu = NSMenu(title: "File")
        add(.newWindow, to: fileMenu, action: #selector(newWindow(_:)), target: self)
        add(.open, to: fileMenu, action: #selector(showOpenPanel(_:)), target: self)
        let openRecentItem = NSMenuItem(title: L10n.text("menu.openRecent"), action: nil, keyEquivalent: "")
        openRecentItem.submenu = openRecentMenu
        fileMenu.addItem(openRecentItem)
        fileMenu.addItem(.separator())
        add(.closeWindow, to: fileMenu, action: #selector(NSWindow.performClose(_:)))
        add(.information, to: fileMenu, action: #selector(ViewerWindowController.showImageInformation(_:)))
        add(.openWith, to: fileMenu, action: #selector(ViewerWindowController.openImageWith(_:)))
        add(.reload, to: fileMenu, action: #selector(ViewerWindowController.reloadImage(_:)))
        add(.refreshFolder, to: fileMenu, action: #selector(ViewerWindowController.refreshFolder(_:)))
        add(.browseFolder, to: fileMenu, action: #selector(ViewerWindowController.browseFolder(_:)))
        add(.revealInFinder, to: fileMenu, action: #selector(ViewerWindowController.revealImageInFinder(_:)))
        append(fileMenu, titled: "File", to: main)

        let viewMenu = NSMenu(title: "View")
        add(.previous, to: viewMenu, action: #selector(ViewerWindowController.previousImage(_:)))
        add(.next, to: viewMenu, action: #selector(ViewerWindowController.nextImage(_:)))
        add(.first, to: viewMenu, action: #selector(ViewerWindowController.firstImage(_:)))
        add(.last, to: viewMenu, action: #selector(ViewerWindowController.lastImage(_:)))
        add(.toggleThumbnails, to: viewMenu, action: #selector(ViewerWindowController.toggleThumbnails(_:)))
        add(.jumpToFilename, to: viewMenu, action: #selector(ViewerWindowController.jumpToFilename(_:)))
        viewMenu.addItem(.separator())
        add(.zoomIn, to: viewMenu, action: #selector(ViewerWindowController.zoomIn(_:)))
        add(.zoomOut, to: viewMenu, action: #selector(ViewerWindowController.zoomOut(_:)))
        add(.fit, to: viewMenu, action: #selector(ViewerWindowController.fitToWindow(_:)))
        add(.fill, to: viewMenu, action: #selector(ViewerWindowController.fillWindow(_:)))
        add(.actualSize, to: viewMenu, action: #selector(ViewerWindowController.actualSize(_:)))
        add(.toggleEXIFOverlay, to: viewMenu, action: #selector(ViewerWindowController.toggleEXIFOverlay(_:)))
        let viewerToolbarItem = add(
            .toggleViewerToolbar,
            to: viewMenu,
            action: #selector(toggleViewerToolbar(_:)),
            target: self
        )
        updateViewerToolbarMenuItem(viewerToolbarItem)
        viewMenu.addItem(.separator())
        add(.rotateLeft, to: viewMenu, action: #selector(ViewerWindowController.rotateLeft(_:)))
        add(.rotateRight, to: viewMenu, action: #selector(ViewerWindowController.rotateRight(_:)))
        add(.flipHorizontal, to: viewMenu, action: #selector(ViewerWindowController.flipHorizontal(_:)))
        add(.flipVertical, to: viewMenu, action: #selector(ViewerWindowController.flipVertical(_:)))
        add(.toggleFullScreen, to: viewMenu, action: #selector(ViewerWindowController.toggleViewerFullScreen(_:)))
        append(viewMenu, titled: "View", to: main)

        let animationMenu = NSMenu(title: "Animation")
        add(.togglePlayback, to: animationMenu, action: #selector(ViewerWindowController.toggleAnimationPlayback(_:)))
        animationMenu.addItem(.separator())
        add(.previousAnimationFrame, to: animationMenu, action: #selector(ViewerWindowController.previousAnimationFrame(_:)))
        add(.nextAnimationFrame, to: animationMenu, action: #selector(ViewerWindowController.nextAnimationFrame(_:)))
        animationMenu.addItem(.separator())
        add(.decreaseAnimationSpeed, to: animationMenu, action: #selector(ViewerWindowController.decreaseAnimationSpeed(_:)))
        add(.normalAnimationSpeed, to: animationMenu, action: #selector(ViewerWindowController.normalAnimationSpeed(_:)))
        add(.increaseAnimationSpeed, to: animationMenu, action: #selector(ViewerWindowController.increaseAnimationSpeed(_:)))
        append(animationMenu, titled: "Animation", to: main)

        let slideshowMenu = NSMenu(title: "Slideshow")
        add(.toggleSlideshow, to: slideshowMenu, action: #selector(ViewerWindowController.toggleSlideshow(_:)))
        add(.startReverseSlideshow, to: slideshowMenu, action: #selector(ViewerWindowController.startReverseSlideshow(_:)))
        slideshowMenu.addItem(.separator())
        add(.toggleSlideshowPause, to: slideshowMenu, action: #selector(ViewerWindowController.toggleSlideshowPause(_:)))
        append(slideshowMenu, titled: "Slideshow", to: main)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: L10n.text("menu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        append(windowMenu, titled: "Window", to: main)
        NSApplication.shared.windowsMenu = windowMenu

        let helpMenu = NSMenu(title: "Help")
        let guide = NSMenuItem(title: L10n.text("menu.guide"), action: #selector(showWelcomeGuide(_:)), keyEquivalent: "?")
        guide.target = self
        helpMenu.addItem(guide)
        append(helpMenu, titled: "Help", to: main)
        NSApplication.shared.helpMenu = helpMenu
        NSApplication.shared.mainMenu = main
        refreshOpenRecentMenu()
    }

    private func append(_ menu: NSMenu, titled title: String, to main: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
    }

    @discardableResult
    private func add(
        _ identifier: CommandIdentifier,
        to menu: NSMenu,
        action: Selector,
        target: AnyObject? = nil
    ) -> NSMenuItem {
        let definition = CommandCatalog.definition(for: identifier)
        let item = NSMenuItem(title: L10n.text(definition.title), action: action, keyEquivalent: definition.keyEquivalent)
        item.keyEquivalentModifierMask = definition.modifiers.appKitFlags
        item.target = target
        menu.addItem(item)
        return item
    }

    private func updateViewerToolbarMenuItem(_ item: NSMenuItem) {
        item.title = L10n.text(
            preferences.showsViewerToolbar ? "menu.hideViewerToolbar" : "menu.showViewerToolbar"
        )
        item.state = preferences.showsViewerToolbar ? .on : .off
    }

    private func showInformation(_ model: ImageInformationModel, from viewer: ViewerWindowController) {
        if informationViewer === viewer, informationWindowController?.window?.isVisible == true {
            informationWindowController?.window?.orderOut(nil)
            return
        }
        informationViewer = viewer
        if let informationWindowController {
            informationWindowController.update(model: model)
        } else {
            informationWindowController = ImageInfoWindowController(model: model)
        }
        informationWindowController?.showWindow(nil)
    }

    private func viewerWindowDidClose(_ controller: ViewerWindowController) {
        if informationViewer === controller {
            informationViewer = nil
            informationWindowController?.window?.orderOut(nil)
        }
        controller.releaseViewerMenuTargets(in: NSApplication.shared.mainMenu)
        windowControllers.removeAll { $0 === controller }
        let replacement = windowControllers.first(where: { $0.window?.isKeyWindow == true })
            ?? windowControllers.last(where: { $0.window?.isVisible == true })
        replacement?.bindViewerMenuTargets(in: NSApplication.shared.mainMenu)
    }

    private func refreshOpenRecentMenu() {
        openRecentMenu.removeAllItems()
        for url in NSDocumentController.shared.recentDocumentURLs.prefix(10) {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            openRecentMenu.addItem(item)
        }
        if openRecentMenu.items.isEmpty {
            let empty = NSMenuItem(title: L10n.text("menu.noRecent"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            openRecentMenu.addItem(empty)
        }
    }

    private func applyPreferences() {
        switch preferences.appearance {
        case .followSystem: NSApplication.shared.appearance = nil
        case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        }
        windowControllers.forEach { $0.applyPreferences() }
        loadBackgroundImageIfNeeded()
    }

    private func loadBackgroundImageIfNeeded() {
        backgroundCancellation?.cancel()
        backgroundCancellation = nil
        guard preferences.viewerBackground == .customImage,
              let url = preferences.backgroundImageURL else {
            windowControllers.forEach { $0.setBackgroundAsset(nil) }
            return
        }
        let screen = NSScreen.main
        let logicalSize = screen?.frame.size ?? CGSize(width: 1_920, height: 1_080)
        let target = DisplayRasterState(
            logicalViewportSize: logicalSize,
            backingScale: screen?.backingScaleFactor ?? 1,
            imageSpaceCenter: .zero
        ).targetPixelSize
        let request = DecodeRequest(
            url: url,
            targetPixelSize: target,
            requiresFullResolution: false,
            generation: 0
        )
        backgroundCancellation = pipeline.load(request) { [weak self] result in
            guard case .success(.raster(let asset)) = result else { return }
            DispatchQueue.main.async { [weak self] in
                self?.windowControllers.forEach { $0.setBackgroundAsset(asset) }
            }
        }
    }
}

enum L10n {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
    }
}

private extension CommandModifiers {
    var appKitFlags: NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if contains(.command) { result.insert(.command) }
        if contains(.shift) { result.insert(.shift) }
        if contains(.control) { result.insert(.control) }
        if contains(.option) { result.insert(.option) }
        return result
    }
}
