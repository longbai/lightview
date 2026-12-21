import AppKit
import LightViewCore

@MainActor
final class ThumbnailStripView: NSVisualEffectView, NSSearchFieldDelegate {
    var onSelect: ((URL) -> Void)?
    var accessLeases: [AccessLease] = []

    private static let itemWidth: CGFloat = 100
    private let scroll = NSScrollView()
    private let document = NSView()
    private let search = NSSearchField()
    private let noMatches = NSTextField(labelWithString: L10n.text("browser.noMatches"))
    private let queue = OperationQueue()
    private let cache = NSCache<NSURL, NSImage>()
    private var entries: [CatalogEntry] = []
    private var results: [CatalogEntry] = []
    private var indices: [URL: Int] = [:]
    private var currentURL: URL?
    private var cells: [Int: Cell] = [:]
    private var needsFilter = true
    private let refresh: NSButton

    private struct Cell {
        let button: NSButton
        let cancellation: DecodeCancellation
        let operation: Operation?
    }

    init(target: ViewerWindowController) {
        refresh = NSButton(title: L10n.text("browser.refresh"), target: target,
                           action: #selector(ViewerWindowController.refreshFolder(_:)))
        super.init(frame: .zero)
        material = .windowBackground
        blendingMode = .withinWindow
        state = .active
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        cache.countLimit = 128

        search.placeholderString = L10n.text("browser.search")
        search.setAccessibilityIdentifier("browser.search")
        search.delegate = self
        refresh.setAccessibilityIdentifier("browser.refresh")
        let close = NSButton(title: L10n.text("browser.hide"), target: target,
                             action: #selector(ViewerWindowController.toggleThumbnails(_:)))
        let controls = NSStackView(views: [search, refresh, close])
        controls.spacing = 6
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.horizontalScrollElasticity = .none
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.setAccessibilityIdentifier("browser.thumbnails")
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(visibleBoundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        noMatches.translatesAutoresizingMaskIntoConstraints = false
        addSubview(noMatches)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            controls.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 3),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            noMatches.centerXAnchor.constraint(equalTo: centerXAnchor),
            noMatches.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func setCatalog(_ catalog: FolderCatalog?, currentURL: URL?, canRefresh: Bool, resetSearch: Bool = false) {
        entries = catalog?.entries ?? []
        self.currentURL = currentURL
        refresh.isHidden = catalog?.directoryURL == nil
        refresh.isEnabled = canRefresh
        if resetSearch { search.stringValue = "" }
        cache.removeAllObjects()
        needsFilter = true
        if !isHidden, window != nil { filterEntries(revealSelection: true) }
    }

    func select(_ url: URL?) {
        guard url != currentURL else { return }
        currentURL = url
        guard !isHidden, !needsFilter else { return }
        revealSelection()
        updateVisibleCells()
    }

    var isEditingSearch: Bool { search.currentEditor() != nil }

    func focusSearch() {
        window?.makeFirstResponder(search)
    }

    func resume() {
        if needsFilter { filterEntries(revealSelection: true) }
        revealSelection()
        updateVisibleCells()
    }

    func suspend() {
        removeCells()
    }

    override func layout() {
        super.layout()
        updateVisibleCells()
    }

    func controlTextDidChange(_ notification: Notification) {
        filterEntries(revealSelection: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            commitSearch(search)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            search.stringValue = ""
            filterEntries(revealSelection: true)
            return true
        default:
            return false
        }
    }

    private func commitSearch(_ sender: NSSearchField) {
        let query = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let match = results.first else { return }
        let exact = results.first { $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame }
        selectResult((exact ?? match).url)
    }

    private func filterEntries(revealSelection: Bool) {
        needsFilter = false
        removeCells()
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        results = query.isEmpty ? entries : entries.filter { $0.name.localizedStandardContains(query) }
        indices = Dictionary(uniqueKeysWithValues: results.enumerated().map { ($0.element.url, $0.offset) })
        noMatches.isHidden = !results.isEmpty
        document.setFrameSize(NSSize(width: CGFloat(results.count) * Self.itemWidth, height: 76))
        if revealSelection, let currentURL, indices[currentURL] != nil {
            self.revealSelection()
        } else {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        updateVisibleCells()
    }

    private func revealSelection() {
        guard let currentURL, let index = indices[currentURL] else { return }
        document.scrollToVisible(NSRect(x: CGFloat(index) * Self.itemWidth, y: 0, width: Self.itemWidth, height: 1))
    }

    @objc private func visibleBoundsChanged(_ notification: Notification) { updateVisibleCells() }

    private func removeCells() {
        for cell in cells.values {
            cell.cancellation.cancel()
            cell.operation?.cancel()
            cell.button.removeFromSuperview()
        }
        cells.removeAll()
    }

    private func updateVisibleCells() {
        guard !needsFilter, !isHidden, window != nil, !results.isEmpty else { return }
        let visible = scroll.contentView.documentVisibleRect
        guard visible.width > 0 else { return }
        let start = min(results.count, max(0, Int(floor(visible.minX / Self.itemWidth))))
        let end = max(start, min(results.count, Int(ceil(visible.maxX / Self.itemWidth))))
        let range = start..<end
        for index in Array(cells.keys) where !range.contains(index) {
            guard let cell = cells.removeValue(forKey: index) else { continue }
            cell.cancellation.cancel()
            cell.operation?.cancel()
            cell.button.removeFromSuperview()
        }
        for index in range {
            if cells[index] == nil { addCell(at: index) }
            cells[index]?.button.state = results[index].url == currentURL ? .on : .off
        }
    }

    private func addCell(at index: Int) {
        let entry = results[index]
        let button = NSButton(title: entry.name, target: self, action: #selector(selectCell(_:)))
        button.tag = index
        button.frame = NSRect(x: CGFloat(index) * Self.itemWidth + 2, y: 2, width: Self.itemWidth - 4, height: 72)
        button.bezelStyle = .texturedRounded
        button.setButtonType(.pushOnPushOff)
        button.imagePosition = .imageAbove
        button.imageScaling = .scaleProportionallyDown
        button.font = .systemFont(ofSize: 10)
        button.lineBreakMode = .byTruncatingMiddle
        button.toolTip = entry.url.path
        button.setAccessibilityLabel(entry.name)
        document.addSubview(button)

        let cancellation = DecodeCancellation()
        let url = entry.url
        let operation: Operation?
        if let cached = cache.object(forKey: url as NSURL) {
            button.image = cached
            operation = nil
        } else {
            let leases = accessLeases
            let task = BlockOperation { [weak self] in
                let image = withExtendedLifetime(leases) {
                    try? ImageDecoderRouter().decode(
                        DecodeRequest(url: url, targetPixelSize: CGSize(width: 160, height: 160),
                                      requiresFullResolution: false, generation: 0),
                        cancellation: cancellation
                    ).image
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.cells[index]?.cancellation === cancellation else { return }
                    let preview: NSImage
                    if let image {
                        let scale = min(78 / CGFloat(image.width), 46 / CGFloat(image.height))
                        preview = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) * scale,
                                                                      height: CGFloat(image.height) * scale))
                    } else {
                        preview = NSImage(named: NSImage.cautionName) ?? NSImage()
                    }
                    self.cache.setObject(preview, forKey: url as NSURL)
                    self.cells[index]?.button.image = preview
                }
            }
            operation = task
            queue.addOperation(task)
        }
        cells[index] = Cell(button: button, cancellation: cancellation, operation: operation)
    }

    @objc private func selectCell(_ sender: NSButton) {
        guard results.indices.contains(sender.tag) else { return }
        selectResult(results[sender.tag].url)
    }

    private func selectResult(_ url: URL) {
        onSelect?(url)
        if !search.stringValue.isEmpty {
            search.stringValue = ""
            filterEntries(revealSelection: true)
        } else {
            updateVisibleCells()
        }
    }
}
