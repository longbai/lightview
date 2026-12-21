import AppKit
import LightViewCore

@MainActor
final class ViewerWindowController: NSWindowController, NSUserInterfaceValidations, NSWindowDelegate {
    let session: ViewingSession

    private let preferences: PreferencesStore
    private let canvas = ImageCanvasView()
    private let welcome = WelcomeViewController()
    private let container = DropContainerView()
    private lazy var viewerToolbar = ViewerToolbarView(target: self)
    private lazy var thumbnails = ThumbnailStripView(target: self)
    private lazy var browseButton = NSButton(title: L10n.text("browser.browseFolder"), target: self,
                                              action: #selector(browseFolder(_:)))
    private let canvasMessage = NSTextField(wrappingLabelWithString: "")
    private var canvasBottom: NSLayoutConstraint?
    private var thumbnailsRequested = false
    private let onOpenPanelRequest: () -> Void
    private let systemIntegration: SystemIntegration
    private let folderAccessProvider: any FolderAccessProvider
    private let onFolderAuthorizationRequest: (URL) -> AccessLease?
    private let onShowInformation: (ViewerWindowController, ImageInformationModel) -> Void
    private let onInformationChange: (ViewerWindowController, ImageInformationModel?) -> Void
    private let onClose: (ViewerWindowController) -> Void
    private var showsInformationAfterNextPresentation = false
    private var animationWorker: AnimationPlaybackWorker?
    private var animationCanvasPixelSize: CGSize?
    private var animationTimer: Timer?
    private var animationIsPlaying = false
    private var animationSpeed = 1.0
    private var resumesAnimationAfterOcclusion = false
    private var imageAccessLeases: [AccessLease] = []
    private var folderAccessLease: AccessLease?
    private var folderURL: URL?
    private(set) var openFolderURL: URL?
    private var scanGeneration: UInt64 = 0
    private var isScanning = false
    private var exifOverlayRequested = false
    private var slideshowFailures: [URL] = []
    private var skippedImages: Set<URL> = []
    private lazy var slideshowController = SlideshowController(onReachedEnd: { [weak self] in
        MainActor.assumeIsolated { self?.reportSlideshowFailures() }
    }) { [weak self] direction in
        MainActor.assumeIsolated { self?.advanceSlideshow(direction) ?? false }
    }

    init(
        session: ViewingSession,
        preferences: PreferencesStore,
        systemIntegration: SystemIntegration,
        folderAccessProvider: any FolderAccessProvider,
        onOpenPanelRequest: @escaping () -> Void,
        onFolderAuthorizationRequest: @escaping (URL) -> AccessLease?,
        onMotionPlaybackChange: @escaping (Bool) -> Void,
        onShowInformation: @escaping (ViewerWindowController, ImageInformationModel) -> Void,
        onInformationChange: @escaping (ViewerWindowController, ImageInformationModel?) -> Void,
        onClose: @escaping (ViewerWindowController) -> Void
    ) {
        self.session = session
        self.preferences = preferences
        self.systemIntegration = systemIntegration
        self.folderAccessProvider = folderAccessProvider
        self.onOpenPanelRequest = onOpenPanelRequest
        self.onFolderAuthorizationRequest = onFolderAuthorizationRequest
        self.onShowInformation = onShowInformation
        self.onInformationChange = onInformationChange
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        window.delegate = self
        if !window.setFrameUsingName("LightView.ViewerWindow") {
            window.center()
        }
        window.setFrameAutosaveName("LightView.ViewerWindow")
        window.title = "LightView"
        container.onOpenURLs = { [weak self] urls in self?.open(urls) }
        thumbnails.onSelect = { [weak self] url in self?.selectImage(url) }
        browseButton.toolTip = L10n.text("folderAccess.message")
        browseButton.setAccessibilityIdentifier("browser.browseFolder")
        canvasMessage.textColor = .labelColor
        canvasMessage.drawsBackground = true
        canvasMessage.backgroundColor = .windowBackgroundColor
        canvasMessage.alignment = .center
        canvasMessage.maximumNumberOfLines = 5
        canvasMessage.setAccessibilityIdentifier("viewer.message")
        canvasMessage.isSelectable = true
        canvasMessage.isHidden = true
        canvas.onHigherResolutionRequest = { [weak self] targetPixelSize in
            self?.loadCurrentImage(at: targetPixelSize)
        }
        canvas.onMotionPlaybackChange = onMotionPlaybackChange
        canvas.makeContextMenu = { [weak self] in self?.makeImageContextMenu() }
        canvas.onPresentationChange = { [weak self] in self?.updatePresentationChrome() }
        window.contentView = container
        welcome.onOpen = { [weak self] in self?.onOpenPanelRequest() }
        session.navigationWraps = preferences.navigationWraps
        session.neighborPreloadCount = preferences.preloadLevel.neighborCount
        session.onStateChange = { [weak self] state in self?.present(state) }
        canvas.setMode(preferences.initialZoomMode.viewportMode)
        applyPreferences()
        showWelcome()
    }

    required init?(coder: NSCoder) { nil }

    var isAvailableForOpen: Bool { session.currentURL == nil && folderURL == nil }

    func open(_ urls: [URL]) {
        let selection = FolderCatalog(selection: urls)
        guard let first = selection.entries.first?.url else { return }
        stopSlideshow()
        scanGeneration &+= 1
        isScanning = false
        folderURL = nil
        openFolderURL = nil
        canvas.viewportState = ViewportState(mode: preferences.initialZoomMode.viewportMode)
        folderAccessLease = nil
        imageAccessLeases = []
        session.accessErrors = [:]
        session.catalog = nil

        if selection.entries.count > 1 {
            for entry in selection.entries { acquireImageAccess(entry.url) }
            session.catalog = selection
            updateBrowser(resetSearch: true)
            openImage(first)
            return
        }

        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            session.clear()
            folderURL = first
            openFolderURL = first
            do {
                let lease = try folderAccessProvider.authorizeFolder(at: first)
                scanFolder(first, using: lease, resetSearch: true)
            } catch {
                showFolderProblem(error.localizedDescription)
            }
        } else {
            folderURL = first.deletingLastPathComponent()
            acquireImageAccess(first)
            openImage(first)
            if let folderURL, let lease = try? folderAccessProvider.restorePersistedAccess(to: folderURL) {
                scanFolder(folderURL, using: lease, resetSearch: true)
            } else {
                updateBrowser(resetSearch: true)
            }
        }
    }

    private func acquireImageAccess(_ url: URL) {
        do {
            imageAccessLeases.append(try folderAccessProvider.accessImage(at: url))
        } catch let error as ImageLoadError {
            session.accessErrors[url] = error
        } catch {
            session.accessErrors[url] = .decodeFailed(error.localizedDescription)
        }
    }

    private func openImage(_ url: URL) {
        session.open(url, targetPixelSize: decodeTargetSize)
    }

    private func scanFolder(_ folder: URL, using lease: AccessLease, resetSearch: Bool = false,
                            navigateAfterScan direction: CatalogDirection? = nil) {
        scanGeneration &+= 1
        let generation = scanGeneration
        let sort = preferences.catalogSort
        isScanning = true
        folderAccessLease = lease
        updateBrowser(resetSearch: resetSearch)
        if session.currentURL == nil {
            embed(canvas)
            showCanvasMessage(L10n.text("browser.scanning"))
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = withExtendedLifetime(lease) { Result { try FolderCatalog(directoryURL: folder, sort: sort) } }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.scanGeneration else { return }
                self.isScanning = false
                switch result {
                case .success(var catalog):
                    let current = self.session.currentURL
                    if let current {
                        if catalog.index(of: current) != nil {
                            self.session.accessErrors.removeValue(forKey: current)
                        } else {
                            catalog = catalog.retaining(current, at: self.session.catalog?.index(of: current) ?? 0)
                        }
                    }
                    self.session.catalog = catalog
                    self.updateBrowser()
                    if current != nil {
                        if let direction { self.navigateManually(direction) }
                        self.updatePresentationChrome()
                    } else if let first = catalog.entries.first {
                        self.openImage(first.url)
                    } else {
                        self.showCanvasMessage(L10n.text("browser.emptyFolder"))
                    }
                case .failure(let error):
                    self.showFolderProblem(error.localizedDescription)
                }
            }
        }
    }

    @objc func browseFolder(_ sender: Any?) {
        requestFolderAccess()
    }

    private func requestFolderAccess(navigateAfterScan direction: CatalogDirection? = nil) {
        guard let folderURL, !isScanning else { return }
        if let folderAccessLease {
            scanFolder(folderURL, using: folderAccessLease, navigateAfterScan: direction)
        } else if let lease = onFolderAuthorizationRequest(folderURL) {
            scanFolder(folderURL, using: lease, navigateAfterScan: direction)
        }
    }

    @objc func refreshFolder(_ sender: Any?) {
        guard !isScanning, session.catalog?.directoryURL != nil else { return }
        requestFolderAccess()
    }

    @objc func toggleThumbnails(_ sender: Any?) {
        thumbnailsRequested.toggle()
        if thumbnailsRequested { embed(canvas) }
        updateBrowserVisibility()
        window?.makeFirstResponder(canvas)
    }

    @objc func jumpToFilename(_ sender: Any?) {
        guard session.catalog != nil else { return }
        thumbnailsRequested = true
        embed(canvas)
        updateBrowserVisibility()
        thumbnails.focusSearch()
    }

    private func selectImage(_ url: URL) {
        stopSlideshow()
        if url != session.currentURL || canvas.superview == nil { openImage(url) }
        window?.makeFirstResponder(canvas)
    }

    private func updateBrowser(resetSearch: Bool = false) {
        thumbnails.accessLeases = imageAccessLeases + [folderAccessLease].compactMap { $0 }
        thumbnails.setCatalog(session.catalog, currentURL: session.currentURL, canRefresh: !isScanning, resetSearch: resetSearch)
        updateBrowserVisibility()
        viewerToolbar.refreshAvailability(using: self)
    }

    private func updateBrowserVisibility() {
        let visible = thumbnailsRequested && session.catalog != nil
        thumbnails.isHidden = !visible
        canvasBottom?.constant = visible ? -112 : 0
        if visible { thumbnails.resume() } else { thumbnails.suspend() }
        browseButton.isHidden = session.catalog != nil || folderURL == nil || isScanning
        browseButton.toolTip = L10n.text("folderAccess.message")
        browseButton.title = L10n.text(folderAccessLease == nil ? "browser.browseFolder" : "browser.refresh")
    }

    private func showFolderProblem(_ reason: String) {
        updateBrowser()
        browseButton.toolTip = reason
        if session.currentURL == nil {
            embed(canvas)
            canvas.clearImage()
            showCanvasMessage(reason)
        } else if let window {
            let alert = NSAlert()
            alert.messageText = L10n.text("browser.scanFailed")
            alert.informativeText = reason
            alert.beginSheetModal(for: window)
        }
    }

    private func showCanvasMessage(_ message: String?) {
        canvasMessage.stringValue = message ?? ""
        canvasMessage.isHidden = message == nil
    }

    func showWelcome() {
        stopSlideshow()
        stopAnimation()
        showCanvasMessage(nil)
        canvas.clearImage()
        canvas.setEXIFOverlay(rows: nil)
        embed(welcome.view)
        window?.title = "LightView"
    }

    func showEmptyCanvas() {
        stopSlideshow()
        stopAnimation()
        showCanvasMessage(nil)
        canvas.clearImage()
        canvas.setEXIFOverlay(rows: nil)
        embed(canvas)
        window?.title = "LightView"
        window?.makeFirstResponder(canvas)
    }

    @objc func previousImage(_ sender: Any?) { navigateManually(.previous) }
    @objc func nextImage(_ sender: Any?) { navigateManually(.next) }
    @objc func firstImage(_ sender: Any?) {
        if let entry = session.catalog?.entries.first { selectImage(entry.url) }
    }
    @objc func lastImage(_ sender: Any?) {
        if let entry = session.catalog?.entries.last { selectImage(entry.url) }
    }
    @objc func zoomIn(_ sender: Any?) { canvas.zoom(by: preferences.zoomStep) }
    @objc func zoomOut(_ sender: Any?) { canvas.zoom(by: 1 / preferences.zoomStep) }
    @objc func fitToWindow(_ sender: Any?) { canvas.setMode(.fit) }
    @objc func fillWindow(_ sender: Any?) { canvas.setMode(.fill) }
    @objc func actualSize(_ sender: Any?) { canvas.setMode(.actualSize) }
    @objc func toggleEXIFOverlay(_ sender: Any?) {
        guard !currentEXIFRows.isEmpty else { return }
        exifOverlayRequested.toggle()
        updatePresentationChrome()
    }
    @objc func rotateLeft(_ sender: Any?) { canvas.rotate(by: -90) }
    @objc func rotateRight(_ sender: Any?) { canvas.rotate(by: 90) }
    @objc func flipHorizontal(_ sender: Any?) { canvas.viewportState.isFlippedHorizontally.toggle() }
    @objc func flipVertical(_ sender: Any?) { canvas.viewportState.isFlippedVertically.toggle() }
    @objc func toggleViewerFullScreen(_ sender: Any?) { window?.toggleFullScreen(sender) }
    @objc func reloadImage(_ sender: Any?) {
        guard let url = session.currentURL else { return }
        if session.accessErrors.removeValue(forKey: url) != nil { acquireImageAccess(url) }
        openImage(url)
    }
    @objc func toggleAnimationPlayback(_ sender: Any?) {
        performAnimationCommand(.toggle)
    }
    @objc func previousAnimationFrame(_ sender: Any?) {
        stopAnimationTimer()
        performAnimationCommand(.stepBackward)
    }
    @objc func nextAnimationFrame(_ sender: Any?) {
        stopAnimationTimer()
        performAnimationCommand(.stepForward)
    }
    @objc func decreaseAnimationSpeed(_ sender: Any?) {
        setAnimationSpeed(animationSpeed / 2)
    }
    @objc func normalAnimationSpeed(_ sender: Any?) {
        setAnimationSpeed(1)
    }
    @objc func increaseAnimationSpeed(_ sender: Any?) {
        setAnimationSpeed(animationSpeed * 2)
    }
    @objc func toggleSlideshow(_ sender: Any?) {
        if slideshowController.state == .stopped {
            startSlideshow(direction: .next)
        } else {
            stopSlideshow()
        }
    }
    @objc func startReverseSlideshow(_ sender: Any?) {
        startSlideshow(direction: .previous)
    }
    @objc func toggleSlideshowPause(_ sender: Any?) {
        switch slideshowController.state {
        case .running: slideshowController.pause()
        case .paused: slideshowController.resume()
        case .stopped: break
        }
    }
    private func makeImageContextMenu() -> NSMenu? {
        guard session.currentURL != nil else { return nil }
        let menu = NSMenu()
        let commands: [(String, Selector)] = [
            ("context.fit", #selector(fitToWindow(_:))),
            ("context.actualSize", #selector(actualSize(_:))),
            ("context.information", #selector(showImageInformation(_:))),
            ("context.reveal", #selector(revealImageInFinder(_:))),
            ("context.copyFile", #selector(copyCurrentFile(_:))),
        ]
        for (index, command) in commands.enumerated() {
            if index == 2 { menu.addItem(.separator()) }
            let item = NSMenuItem(title: L10n.text(command.0), action: command.1, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    @objc private func copyCurrentFile(_ sender: Any?) {
        guard let url = session.currentURL, FileManager.default.isReadableFile(atPath: url.path) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    @objc func revealImageInFinder(_ sender: Any?) {
        guard let url = session.currentURL else { return }
        systemIntegration.revealInFinder(url)
    }
    @objc func openImageWith(_ sender: Any?) {
        guard let url = session.currentURL else { return }
        let restoresSlideshow = suspendSlideshowForModalPanel()
        defer { restoreSlideshowAfterModalPanel(ifNeeded: restoresSlideshow) }
        let panel = NSOpenPanel()
        panel.title = "Choose an Application"
        panel.prompt = "Open With"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let applicationURL = panel.url,
              applicationURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return }
        systemIntegration.openWith(url, applicationURL: applicationURL)
    }
    @objc func showImageInformation(_ sender: Any?) {
        guard let model = informationModel else { return }
        onShowInformation(self, model)
    }

    private var informationModel: ImageInformationModel? {
        guard let url = session.currentURL, let asset = session.currentAsset else { return nil }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return ImageInformationModel(
            url: url,
            format: asset.format,
            frameCount: asset.frameCount,
            metadata: asset.metadata,
            creationDate: values?.creationDate,
            modificationDate: values?.contentModificationDate
        )
    }
    func showImageInformationWhenReady() {
        guard session.currentAsset == nil else {
            showImageInformation(nil)
            return
        }
        showsInformationAfterNextPresentation = true
    }
    override func cancelOperation(_ sender: Any?) {
        guard window?.styleMask.contains(.fullScreen) == false else { return }
        close()
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        refreshForDisplayChange()
    }

    func windowDidChangeScreen(_ notification: Notification) {
        window?.colorSpace = window?.screen?.colorSpace
        refreshForDisplayChange()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        canvas.motion.isWindowActive = true
        bindViewerMenuTargets(in: NSApplication.shared.mainMenu)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true {
            if resumesAnimationAfterOcclusion {
                resumesAnimationAfterOcclusion = false
                performAnimationCommand(.play)
            } else {
                startAnimationTimerIfVisible()
            }
        } else {
            if preferences.animationEnergySaving, animationIsPlaying {
                resumesAnimationAfterOcclusion = true
                performAnimationCommand(.pause)
            }
            stopAnimationTimer()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        canvas.motion.isWindowActive = false
    }

    func windowWillClose(_ notification: Notification) {
        canvas.motion.select(nil)
        slideshowController.stop()
        scanGeneration &+= 1
        thumbnails.suspend()
        stopAnimation()
        session.onStateChange = nil
        session.clear()
        onClose(self)
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        let imageActions: Set<Selector> = [
            #selector(previousImage(_:)), #selector(nextImage(_:)), #selector(firstImage(_:)),
            #selector(lastImage(_:)), #selector(zoomIn(_:)), #selector(zoomOut(_:)),
            #selector(fitToWindow(_:)), #selector(fillWindow(_:)), #selector(actualSize(_:)),
            #selector(rotateLeft(_:)), #selector(rotateRight(_:)), #selector(flipHorizontal(_:)),
            #selector(flipVertical(_:)), #selector(reloadImage(_:)),
            #selector(revealImageInFinder(_:)), #selector(openImageWith(_:)),
            #selector(showImageInformation(_:)),
        ]
        let animationActions: Set<Selector> = [
            #selector(toggleAnimationPlayback(_:)), #selector(previousAnimationFrame(_:)),
            #selector(nextAnimationFrame(_:)), #selector(decreaseAnimationSpeed(_:)),
            #selector(normalAnimationSpeed(_:)), #selector(increaseAnimationSpeed(_:)),
        ]
        let slideshowActions: Set<Selector> = [
            #selector(toggleSlideshow(_:)), #selector(startReverseSlideshow(_:)),
            #selector(toggleSlideshowPause(_:)),
        ]
        guard let action = item.action else { return true }
        if action == #selector(browseFolder(_:)) { return folderURL != nil && !isScanning && session.catalog == nil }
        if action == #selector(refreshFolder(_:)) { return session.catalog?.directoryURL != nil && !isScanning }
        if action == #selector(toggleThumbnails(_:)) {
            if let menuItem = item as? NSMenuItem {
                menuItem.title = L10n.text(thumbnailsRequested ? "browser.hideThumbnails" : "browser.showThumbnails")
                menuItem.state = thumbnailsRequested ? .on : .off
            }
            return session.catalog != nil
        }
        if action == #selector(jumpToFilename(_:)) { return session.catalog != nil }
        if action == #selector(copyCurrentFile(_:)) {
            return session.currentURL.map { FileManager.default.isReadableFile(atPath: $0.path) } ?? false
        }
        if action == #selector(reloadImage(_:)) || action == #selector(revealImageInFinder(_:)) {
            return session.currentURL != nil
        }
        if action == #selector(toggleAnimationPlayback(_:)), let menuItem = item as? NSMenuItem {
            menuItem.title = animationIsPlaying ? "Pause Animation" : "Play Animation"
        }
        if animationActions.contains(action) { return animationWorker != nil }
        if action == #selector(toggleEXIFOverlay(_:)) {
            let hasEXIF = !currentEXIFRows.isEmpty
            if let menuItem = item as? NSMenuItem {
                menuItem.title = exifOverlayRequested ? "Hide EXIF Overlay" : "Show EXIF Overlay"
                menuItem.state = exifOverlayRequested && hasEXIF ? .on : .off
            }
            return hasEXIF
        }
        if action == #selector(toggleSlideshow(_:)), let menuItem = item as? NSMenuItem {
            menuItem.title = slideshowController.state == .stopped ? "Start Slideshow" : "Stop Slideshow"
            menuItem.state = slideshowController.activeDirection == .next ? .on : .off
        }
        if action == #selector(startReverseSlideshow(_:)), let menuItem = item as? NSMenuItem {
            menuItem.state = slideshowController.activeDirection == .previous ? .on : .off
        }
        if action == #selector(toggleSlideshowPause(_:)), let menuItem = item as? NSMenuItem {
            menuItem.title = slideshowController.state == .paused ? "Resume Slideshow" : "Pause Slideshow"
            menuItem.state = slideshowController.state == .paused ? .on : .off
        }
        if slideshowActions.contains(action) {
            guard !thumbnails.isEditingSearch else { return false }
            if action == #selector(toggleSlideshowPause(_:)) {
                return slideshowController.state != .stopped
            }
            return slideshowController.state != .stopped || ((session.catalog?.entries.count ?? 0) > 1 && session.currentURL != nil)
        }
        if action == #selector(previousImage(_:)) || action == #selector(nextImage(_:)) {
            guard session.currentURL != nil, !thumbnails.isEditingSearch else { return false }
            return session.catalog.map { $0.entries.count > 1 } ?? !isScanning
        }
        if action == #selector(firstImage(_:)) || action == #selector(lastImage(_:)) {
            return !thumbnails.isEditingSearch && (session.catalog?.entries.count ?? 0) > 1 && session.currentURL != nil
        }
        return imageActions.contains(action) ? session.currentAsset != nil : true
    }

    private var decodeTargetSize: CGSize {
        let size = canvas.bounds.size == .zero ? CGSize(width: 1_280, height: 800) : canvas.bounds.size
        let scale = window?.backingScaleFactor ?? 1
        return DisplayRasterState(
            logicalViewportSize: size,
            backingScale: scale,
            imageSpaceCenter: .zero
        ).targetPixelSize
    }

    private func refreshForDisplayChange() {
        canvas.layer?.contentsScale = window?.backingScaleFactor ?? 1
        guard session.currentAsset != nil else { return }
        session.reload(targetPixelSize: decodeTargetSize)
    }

    private func present(_ state: ViewingState) {
        switch state {
        case .empty:
            onInformationChange(self, nil)
            showWelcome()
        case .loading(let url, _):
            canvas.motion.select(nil)
            stopAnimation()
            embed(canvas)
            showCanvasMessage(nil)
            thumbnails.select(url)
            canvas.clearImage()
            onInformationChange(self, nil)
            canvas.setEXIFOverlay(rows: nil)
            window?.title = "Loading \(url.lastPathComponent)…"
            viewerToolbar.refreshAvailability(using: self)
        case .presenting(let url, let asset, _):
            stopAnimation()
            showCanvasMessage(nil)
            resizeWindowIfNeeded(for: asset)
            switch asset {
            case .raster(let raster):
                canvas.asset = raster
                canvas.motion.select(url)
            case .animation(let animation):
                present(animation: animation)
            case .vector:
                canvas.clearImage()
            }
            embed(canvas)
            updatePresentationChrome()
            if window?.firstResponder is NSTextView == false {
                window?.makeFirstResponder(canvas)
            }
            onInformationChange(self, informationModel)
            if showsInformationAfterNextPresentation {
                showsInformationAfterNextPresentation = false
                showImageInformation(nil)
            }
        case .failed(let url, let error, _):
            showsInformationAfterNextPresentation = false
            onInformationChange(self, nil)
            stopAnimation()
            embed(canvas)
            canvas.clearImage()
            canvas.setEXIFOverlay(rows: nil)
            showCanvasMessage("\(url.lastPathComponent)\n\(error.userFacingDescription)")
            updatePresentationChrome()
            if window?.isKeyWindow == true { window?.makeFirstResponder(canvas) }
            if slideshowController.state != .stopped {
                recordSlideshowFailure(url)
                if slideshowController.state == .running, let direction = slideshowController.activeDirection,
                   !advanceSlideshow(direction) {
                    stopSlideshow()
                }
            }
        }
    }

    private var currentEXIFRows: [EXIFInformationRow] {
        EXIFInformationFormatter.rows(for: session.currentAsset?.metadata.exif)
    }

    private func updatePresentationChrome() {
        guard let url = session.currentURL, let asset = session.currentAsset else {
            canvas.setEXIFOverlay(rows: nil)
            if case .failed(let url, _, _) = session.state {
                let position = session.catalog.flatMap { catalog in
                    catalog.index(of: url).map { "\($0 + 1)/\(catalog.entries.count) · " }
                } ?? ""
                window?.title = position + url.lastPathComponent + " · " + L10n.text("error.openImage")
            }
            viewerToolbar.refreshAvailability(using: self)
            return
        }
        let catalog = session.catalog
        let index = catalog?.index(of: url)
        let scale = canvas.scaleForPresentation(of: asset.metadata.pixelSize) ?? 1
        window?.title = ViewerTitleFormatter.title(
            url: url,
            format: asset.format,
            metadata: asset.metadata,
            frameCount: asset.frameCount,
            index: index,
            totalCount: catalog?.entries.count,
            presentationScale: scale,
            rotationDegrees: canvas.viewportState.rotationDegrees
        )
        canvas.setEXIFOverlay(rows: exifOverlayRequested ? currentEXIFRows : nil)
        viewerToolbar.refreshAvailability(using: self)
    }

    private func loadCurrentImage(at targetPixelSize: CGSize) {
        guard let url = session.currentURL,
              case .raster = session.currentAsset else { return }
        session.refineCurrentRaster(at: url, targetPixelSize: targetPixelSize)
    }

    private func resizeWindowIfNeeded(for asset: DisplayAsset) {
        guard preferences.autoResizesWindow, let window, let screen = window.screen ?? NSScreen.main else { return }
        let imageSize: CGSize
        switch asset {
        case .raster(let raster): imageSize = raster.originalPixelSize
        case .animation(let animation): imageSize = animation.canvasPixelSize
        case .vector(let vector): imageSize = vector.intrinsicPixelSize ?? .zero
        }
        let available = CGSize(
            width: max(320, screen.visibleFrame.width - 80),
            height: max(240, screen.visibleFrame.height - 100)
        )
        guard let contentSize = ViewportGeometry.windowContentSize(
            imageSize: imageSize,
            availableSize: available,
            minimumSize: CGSize(width: 320, height: 240)
        ) else { return }
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        window.setContentSize(contentSize)
        window.setFrameTopLeftPoint(topLeft)
        window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: true)
    }

    func applyMotionPreference() {
        canvas.setMotionEnabled(preferences.motionPlaybackEnabled)
    }

    func applyPreferences() {
        applyMotionPreference()
        session.navigationWraps = preferences.navigationWraps
        session.neighborPreloadCount = preferences.preloadLevel.neighborCount
        canvas.allowsFitUpscaling = preferences.allowsFitUpscaling
        canvas.viewerBackgroundColor = preferences.viewerBackground.color(
            customHex: preferences.customBackgroundColorHex
        )
        viewerToolbar.isHidden = !preferences.showsViewerToolbar
    }

    func setBackgroundAsset(_ asset: RasterAsset?) {
        canvas.backgroundAsset = asset
    }

    func suspendSlideshowForModalPanel() -> Bool {
        guard slideshowController.state == .running else { return false }
        slideshowController.pause()
        return true
    }

    func restoreSlideshowAfterModalPanel(ifNeeded shouldRestore: Bool) {
        guard shouldRestore, slideshowController.state == .paused else { return }
        slideshowController.resume()
    }

    func stopSlideshow() {
        slideshowController.stop()
        reportSlideshowFailures()
    }

    private func navigateManually(_ direction: CatalogDirection) {
        stopSlideshow()
        if session.catalog == nil {
            requestFolderAccess(navigateAfterScan: direction)
        } else {
            session.targetPixelSize = decodeTargetSize
            session.navigate(direction)
        }
    }

    private func startSlideshow(direction: CatalogDirection) {
        guard (session.catalog?.entries.count ?? 0) > 1, let url = session.currentURL else { return }
        if slideshowController.state == .stopped {
            skippedImages.removeAll()
            if case .failed = session.state { recordSlideshowFailure(url) }
        }
        try? slideshowController.start(direction: direction, interval: preferences.slideshowInterval)
    }

    private func advanceSlideshow(_ direction: CatalogDirection) -> Bool {
        if case .loading = session.state { return true }
        session.targetPixelSize = decodeTargetSize
        return session.navigate(direction, skipping: skippedImages)
    }

    private func recordSlideshowFailure(_ url: URL) {
        if skippedImages.insert(url).inserted { slideshowFailures.append(url) }
    }

    private func reportSlideshowFailures() {
        defer {
            slideshowFailures.removeAll()
            skippedImages.removeAll()
        }
        guard !slideshowFailures.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("slideshow.skipped")
        let list = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
        list.isEditable = false
        list.font = .systemFont(ofSize: 12)
        list.string = slideshowFailures.map(\.path).joined(separator: "\n")
        let scroll = NSScrollView(frame: list.frame)
        scroll.hasVerticalScroller = true
        list.autoresizingMask = [.width]
        list.isVerticallyResizable = true
        list.textContainer?.widthTracksTextView = true
        scroll.documentView = list
        alert.accessoryView = scroll
        alert.beginSheetModal(for: window)
    }

    func bindViewerMenuTargets(in menu: NSMenu?) {
        guard let menu else { return }
        for item in menu.items {
            if let action = item.action, Self.viewerMenuActions.contains(action) {
                item.target = self
            }
            bindViewerMenuTargets(in: item.submenu)
        }
    }

    func releaseViewerMenuTargets(in menu: NSMenu?) {
        guard let menu else { return }
        for item in menu.items {
            if item.target === self {
                item.target = nil
            }
            releaseViewerMenuTargets(in: item.submenu)
        }
    }

    private static let viewerMenuActions: Set<Selector> = [
        #selector(previousImage(_:)), #selector(nextImage(_:)), #selector(firstImage(_:)),
        #selector(lastImage(_:)), #selector(zoomIn(_:)), #selector(zoomOut(_:)),
        #selector(fitToWindow(_:)), #selector(fillWindow(_:)), #selector(actualSize(_:)),
        #selector(toggleEXIFOverlay(_:)),
        #selector(rotateLeft(_:)), #selector(rotateRight(_:)), #selector(flipHorizontal(_:)),
        #selector(flipVertical(_:)), #selector(toggleViewerFullScreen(_:)),
        #selector(reloadImage(_:)), #selector(revealImageInFinder(_:)),
        #selector(refreshFolder(_:)), #selector(browseFolder(_:)),
        #selector(toggleThumbnails(_:)), #selector(jumpToFilename(_:)),
        #selector(openImageWith(_:)), #selector(showImageInformation(_:)),
        #selector(toggleAnimationPlayback(_:)), #selector(previousAnimationFrame(_:)),
        #selector(nextAnimationFrame(_:)), #selector(decreaseAnimationSpeed(_:)),
        #selector(normalAnimationSpeed(_:)), #selector(increaseAnimationSpeed(_:)), #selector(toggleSlideshow(_:)),
        #selector(startReverseSlideshow(_:)), #selector(toggleSlideshowPause(_:)),
    ]

    private func present(animation: AnimationAsset) {
        let worker = AnimationPlaybackWorker(
            provider: animation.provider,
            cacheByteLimit: 256 * 1_024 * 1_024
        )
        animationWorker = worker
        animationCanvasPixelSize = animation.canvasPixelSize
        animationIsPlaying = true
        animationSpeed = 1
        worker.perform(.play, at: ProcessInfo.processInfo.systemUptime) { [weak self, weak worker] result in
            Task { @MainActor in self?.handleAnimationResult(result, from: worker) }
        }
    }

    private func renderAnimationFrame(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let worker = animationWorker else { return }
        worker.advance(to: timestamp) { [weak self, weak worker] result in
            Task { @MainActor in self?.handleAnimationResult(result, from: worker) }
        }
    }

    private func setAnimationSpeed(_ speed: Double) {
        performAnimationCommand(.setSpeed(speed))
    }

    private func performAnimationCommand(_ command: AnimationPlaybackCommand) {
        guard let worker = animationWorker else { return }
        worker.perform(command, at: ProcessInfo.processInfo.systemUptime) { [weak self, weak worker] result in
            Task { @MainActor in self?.handleAnimationResult(result, from: worker) }
        }
    }

    private func handleAnimationResult(
        _ result: Result<AnimationPlaybackSnapshot, Error>,
        from worker: AnimationPlaybackWorker?
    ) {
        guard let worker, worker === animationWorker, let animationCanvasPixelSize else { return }
        switch result {
        case .success(let snapshot):
            animationIsPlaying = snapshot.isPlaying
            animationSpeed = snapshot.speed
            canvas.setAnimationFrame(snapshot.frame, canvasPixelSize: animationCanvasPixelSize)
            if snapshot.isComplete || !snapshot.isPlaying {
                stopAnimationTimer()
            } else {
                startAnimationTimerIfVisible()
            }
        case .failure(let error):
            session.failCurrentImage((error as? ImageLoadError) ?? .decodeFailed(error.localizedDescription))
        }
    }

    private func startAnimationTimerIfVisible() {
        guard animationTimer == nil,
              animationIsPlaying,
              animationWorker != nil,
              window?.occlusionState.contains(.visible) == true else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderAnimationFrame() }
        }
        animationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopAnimationTimer() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func stopAnimation() {
        stopAnimationTimer()
        animationWorker?.cancel()
        animationWorker = nil
        animationCanvasPixelSize = nil
        animationIsPlaying = false
        animationSpeed = 1
        resumesAnimationAfterOcclusion = false
    }

    private func embed(_ view: NSView) {
        if container.subviews.first === view {
            viewerToolbar.refreshAvailability(using: self)
            return
        }
        canvasBottom = nil
        container.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        let bottom = view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            bottom,
        ])
        guard view === canvas else {
            thumbnails.suspend()
            return
        }
        canvasBottom = bottom
        for overlay in [viewerToolbar, thumbnails, canvasMessage, browseButton] as [NSView] {
            overlay.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(overlay)
        }
        viewerToolbar.isHidden = !preferences.showsViewerToolbar
        NSLayoutConstraint.activate([
            viewerToolbar.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            viewerToolbar.bottomAnchor.constraint(equalTo: canvas.bottomAnchor, constant: -16),
            thumbnails.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            thumbnails.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            thumbnails.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            thumbnails.heightAnchor.constraint(equalToConstant: 112),
            canvasMessage.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 28),
            canvasMessage.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -28),
            canvasMessage.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
            browseButton.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -12),
            browseButton.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 12),
        ])
        updateBrowserVisibility()
        viewerToolbar.refreshAvailability(using: self)
    }
}

private extension ViewerBackgroundPreference {
    func color(customHex: String?) -> NSColor {
        switch self {
        case .black, .customImage: .black
        case .darkGray: NSColor(calibratedWhite: 0.12, alpha: 1)
        case .white: .white
        case .customColor: NSColor(lightViewHex: customHex) ?? .black
        }
    }
}

private extension InitialZoomMode {
    var viewportMode: ViewportMode {
        switch self {
        case .fit: .fit
        case .fill: .fill
        case .actualSize: .actualSize
        }
    }
}

@MainActor
private final class DropContainerView: NSView {
    var onOpenURLs: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let urls, !urls.isEmpty else { return false }
        onOpenURLs?(urls)
        return true
    }
}
