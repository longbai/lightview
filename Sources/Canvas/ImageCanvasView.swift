import AVFoundation
import AppKit
import LightViewCore

@MainActor
final class ImageCanvasView: NSView {
    var onHigherResolutionRequest: ((CGSize) -> Void)?
    var onPresentationChange: (() -> Void)?
    var makeContextMenu: (() -> NSMenu?)?
    var asset: RasterAsset? {
        didSet {
            hasRequestedHigherResolution = false
            animationImage = nil
            animationPixelSize = nil
            needsDisplay = true
            onPresentationChange?()
            requestHigherResolutionIfNeeded()
        }
    }
    var viewportState = ViewportState() {
        didSet {
            layoutMotion()
            needsDisplay = true
            onPresentationChange?()
        }
    }
    var allowsFitUpscaling = false {
        didSet {
            guard oldValue != allowsFitUpscaling else { return }
            needsDisplay = true
            onPresentationChange?()
            requestHigherResolutionIfNeeded()
        }
    }
    var viewerBackgroundColor: NSColor = .black {
        didSet { needsDisplay = true }
    }
    var backgroundAsset: RasterAsset? {
        didSet { needsDisplay = true }
    }

    let motion = MotionPlayback()
    var onMotionPlaybackChange: ((Bool) -> Void)?
    private let liveSwitch = NSSwitch()
    private let liveBadge = NSStackView()
    private var isDetailZoomed = false
    private var dragOrigin: CGPoint?
    private var translationAtDragStart = CGPoint.zero
    private var animationImage: CGImage?
    private var animationPixelSize: CGSize?
    private var hasRequestedHigherResolution = false
    private let exifOverlay = EXIFOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let liveLabel = NSTextField(labelWithString: "◉ LIVE")
        liveLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        liveLabel.textColor = .white
        liveSwitch.controlSize = .small
        liveSwitch.target = self
        liveSwitch.action = #selector(toggleMotion(_:))
        liveSwitch.setAccessibilityIdentifier("viewer.motionPlayback")
        liveSwitch.setAccessibilityLabel(L10n.text("motion.playback"))
        liveSwitch.toolTip = L10n.text("motion.help")
        liveBadge.orientation = .horizontal
        liveBadge.alignment = .centerY
        liveBadge.spacing = 8
        liveBadge.edgeInsets = NSEdgeInsets(top: 5, left: 9, bottom: 5, right: 8)
        liveBadge.addArrangedSubview(liveLabel)
        liveBadge.addArrangedSubview(liveSwitch)
        liveBadge.wantsLayer = true
        liveBadge.layer?.cornerRadius = 7
        liveBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        liveBadge.isHidden = true
        liveBadge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(liveBadge)
        motion.onAvailabilityChange = { [weak self] available in
            self?.liveBadge.isHidden = !available
        }
        motion.onPlaybackStart = { [weak self] video in
            guard let self else { return }
            self.layer?.insertSublayer(video, at: 0)
            self.layoutMotion()
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("viewer.canvas")
        exifOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(exifOverlay)
        NSLayoutConstraint.activate([
            liveBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            liveBadge.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            exifOverlay.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            exifOverlay.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            exifOverlay.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    func setMotionEnabled(_ enabled: Bool) {
        liveSwitch.state = enabled ? .on : .off
        motion.isEnabled = enabled
    }

    @objc private func toggleMotion(_ sender: NSSwitch) {
        onMotionPlaybackChange?(sender.state == .on)
    }

    private func layoutMotion() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let video = motion.videoLayer, let size = displayedPixelSize,
              let scale = presentationScale(for: size) else { return }
        video.position = CGPoint(x: bounds.midX + viewportState.translation.x,
                                 y: bounds.midY + viewportState.translation.y)
        video.bounds = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        video.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(viewportState.rotationDegrees) * .pi / 180)
            .scaledBy(x: viewportState.isFlippedHorizontally ? -1 : 1,
                      y: viewportState.isFlippedVertically ? -1 : 1))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutMotion()
        onPresentationChange?()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutMotion()
        layer?.contentsScale = window?.backingScaleFactor ?? 1
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        viewerBackgroundColor.setFill()
        dirtyRect.fill()
        drawBackgroundImageIfNeeded()
        guard let displayedImage,
              let displayedPixelSize,
              let scale = presentationScale(for: displayedPixelSize),
              let context = NSGraphicsContext.current?.cgContext else { return }

        context.saveGState()
        context.translateBy(
            x: bounds.midX + viewportState.translation.x,
            y: bounds.midY + viewportState.translation.y
        )
        context.rotate(by: CGFloat(viewportState.rotationDegrees) * .pi / 180)
        context.scaleBy(
            x: viewportState.isFlippedHorizontally ? -1 : 1,
            y: viewportState.isFlippedVertically ? -1 : 1
        )
        let width = displayedPixelSize.width * scale
        let height = displayedPixelSize.height * scale
        context.interpolationQuality = scale >= 1 ? .none : .high
        context.draw(displayedImage, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
        context.restoreGState()
    }

    private func drawBackgroundImageIfNeeded() {
        guard let backgroundAsset,
              let context = NSGraphicsContext.current?.cgContext,
              let scale = ViewportGeometry.fillScale(
                  imageSize: backgroundAsset.originalPixelSize,
                  viewportSize: bounds.size
              ) else { return }
        let size = CGSize(
            width: backgroundAsset.originalPixelSize.width * scale,
            height: backgroundAsset.originalPixelSize.height * scale
        )
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(
            backgroundAsset.image,
            in: CGRect(
                x: bounds.midX - size.width / 2,
                y: bounds.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        )
        context.restoreGState()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        makeContextMenu?()
    }

    override func magnify(with event: NSEvent) {
        guard let displayedPixelSize else { return }
        isDetailZoomed = false
        let currentScale = presentationScale(for: displayedPixelSize) ?? viewportState.magnification
        zoom(from: currentScale, to: currentScale * (1 + event.magnification),
             anchor: convert(event.locationInWindow, from: nil))
    }

    private func zoom(from currentScale: CGFloat, to targetScale: CGFloat, anchor: CGPoint) {
        let result = ViewportGeometry.anchoredZoom(
            from: currentScale,
            to: targetScale,
            translation: viewportState.translation,
            anchor: anchor,
            viewportSize: bounds.size
        )
        var state = viewportState
        state.mode = .manual
        state.magnification = result.scale
        state.translation = result.translation
        viewportState = state
        requestHigherResolutionIfNeeded()
    }

    private func toggleDetailZoom(at anchor: CGPoint) {
        guard let size = displayedPixelSize, let currentScale = presentationScale(for: size) else { return }
        if isDetailZoomed {
            setMode(.fit)
            return
        }
        let targetScale = ViewportGeometry.detailZoomScale(currentScale: currentScale,
                                                           backingScale: window?.backingScaleFactor ?? 1)
        guard targetScale > currentScale else {
            setMode(.fit)
            return
        }
        isDetailZoomed = true
        zoom(from: currentScale, to: targetScale, anchor: anchor)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let displayedPixelSize else { return }
        viewportState.translation.x += event.scrollingDeltaX
        viewportState.translation.y -= event.scrollingDeltaY
        viewportState.translation = ViewportGeometry.clampedTranslation(
            imageSize: displayedPixelSize,
            viewportSize: bounds.size,
            scale: presentationScale(for: displayedPixelSize) ?? viewportState.magnification,
            rotationDegrees: viewportState.rotationDegrees,
            proposed: viewportState.translation
        ) ?? .zero
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            dragOrigin = nil
            toggleDetailZoom(at: point)
            return
        }
        dragOrigin = point
        translationAtDragStart = viewportState.translation
        motion.beginPress()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let displayedPixelSize, let dragOrigin else { return }
        let point = convert(event.locationInWindow, from: nil)
        if motion.isEnabled && motion.isAvailable {
            guard hypot(point.x - dragOrigin.x, point.y - dragOrigin.y) >= 3 else { return }
            motion.stop()
        }
        let proposed = CGPoint(
            x: translationAtDragStart.x + point.x - dragOrigin.x,
            y: translationAtDragStart.y + point.y - dragOrigin.y
        )
        viewportState.translation = ViewportGeometry.clampedTranslation(
            imageSize: displayedPixelSize,
            viewportSize: bounds.size,
            scale: presentationScale(for: displayedPixelSize) ?? viewportState.magnification,
            rotationDegrees: viewportState.rotationDegrees,
            proposed: proposed
        ) ?? .zero
    }

    override func mouseUp(with event: NSEvent) {
        motion.stop()
        dragOrigin = nil
    }

    func setMode(_ mode: ViewportMode) {
        isDetailZoomed = false
        viewportState.mode = mode
        viewportState.translation = .zero
        requestHigherResolutionIfNeeded()
    }

    func zoom(by factor: CGFloat) {
        guard let displayedPixelSize else { return }
        isDetailZoomed = false
        let current = presentationScale(for: displayedPixelSize) ?? viewportState.magnification
        viewportState.mode = .manual
        viewportState.magnification = ViewportGeometry.clampedMagnification(current * factor)
        requestHigherResolutionIfNeeded()
    }

    func rotate(by degrees: Int) {
        viewportState.rotationDegrees = ViewportGeometry.normalizedRotation(viewportState.rotationDegrees + degrees)
        viewportState.translation = .zero
    }

    func setAnimationFrame(_ frame: AnimationFrame, canvasPixelSize: CGSize) {
        asset = nil
        animationImage = frame.image
        animationPixelSize = canvasPixelSize
        needsDisplay = true
        onPresentationChange?()
    }

    func clearImage() {
        motion.select(nil)
        if isDetailZoomed { setMode(.fit) }
        asset = nil
        animationImage = nil
        animationPixelSize = nil
        needsDisplay = true
        onPresentationChange?()
    }

    func setEXIFOverlay(rows: [EXIFInformationRow]?) {
        exifOverlay.update(rows: rows ?? [])
        setAccessibilityChildren(exifOverlay.isHidden ? [] : [exifOverlay])
    }

    func scaleForPresentation(of imageSize: CGSize) -> CGFloat? {
        presentationScale(for: imageSize)
    }

    private var displayedImage: CGImage? { animationImage ?? asset?.image }
    private var displayedPixelSize: CGSize? { animationPixelSize ?? asset?.originalPixelSize }

    private func presentationScale(for imageSize: CGSize) -> CGFloat? {
        let rotation = viewportState.rotationDegrees
        let orientedSize = rotation == 90 || rotation == 270
            ? CGSize(width: imageSize.height, height: imageSize.width) : imageSize
        return switch viewportState.mode {
        case .fit:
            ViewportGeometry.fitScale(imageSize: orientedSize, viewportSize: bounds.size, allowsUpscaling: allowsFitUpscaling)
                .map { min($0, ViewportGeometry.magnificationRange.upperBound / 2) }
        case .fill:
            ViewportGeometry.fillScale(imageSize: orientedSize, viewportSize: bounds.size)
        case .actualSize:
            ViewportGeometry.actualSizeScale(backingScale: window?.backingScaleFactor ?? 1)
        case .manual:
            viewportState.magnification
        }
    }

    private func requestHigherResolutionIfNeeded() {
        guard !hasRequestedHigherResolution, let asset,
              let scale = presentationScale(for: asset.originalPixelSize),
              ViewportGeometry.requiresHigherResolution(
                  originalPixelSize: asset.originalPixelSize,
                  decodedPixelSize: asset.decodedPixelSize,
                  presentationScale: scale,
                  backingScale: window?.backingScaleFactor ?? 1
              ) else { return }
        let backingScale = window?.backingScaleFactor ?? 1
        let requiredScale = max(0, scale * backingScale)
        let targetPixelSize = CGSize(
            width: min(asset.originalPixelSize.width, ceil(asset.originalPixelSize.width * requiredScale)),
            height: min(asset.originalPixelSize.height, ceil(asset.originalPixelSize.height * requiredScale))
        )
        guard targetPixelSize.width > asset.decodedPixelSize.width * 1.05
                || targetPixelSize.height > asset.decodedPixelSize.height * 1.05 else { return }
        hasRequestedHigherResolution = true
        onHigherResolutionRequest?(targetPixelSize)
    }
}

@MainActor
private final class EXIFOverlayView: NSVisualEffectView {
    private var displayedRows: [EXIFInformationRow] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("viewer.exifOverlay")
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(rows: [EXIFInformationRow]) {
        guard rows != displayedRows else { return }
        displayedRows = rows
        subviews.forEach { $0.removeFromSuperview() }
        guard !rows.isEmpty else {
            isHidden = true
            return
        }

        let heading = NSTextField(labelWithString: "EXIF")
        heading.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        heading.textColor = .labelColor
        let gridRows = rows.map { row -> [NSView] in
            let label = NSTextField(labelWithString: row.label)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.alignment = .right
            let value = NSTextField(labelWithString: row.value)
            value.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            value.textColor = .labelColor
            value.lineBreakMode = .byTruncatingMiddle
            return [label, value]
        }
        let grid = NSGridView(views: gridRows)
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        grid.rowSpacing = 4
        grid.columnSpacing = 10
        let stack = NSStackView(views: [heading, grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
        ])
        let accessibilityRows: [NSView] = gridRows.flatMap { $0 }
        setAccessibilityChildren([heading] + accessibilityRows)
        isHidden = false
        setAccessibilityLabel("EXIF metadata")
    }
}
