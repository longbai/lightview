import AppKit
import LightViewCore

@MainActor
final class ImageInfoWindowController: NSWindowController {
    private var model: ImageInformationModel?

    init(model: ImageInformationModel) {
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        window.becomesKeyOnlyIfNeeded = true
        window.title = L10n.text("info.title")
        window.center()
        window.setAccessibilityIdentifier("information.window")
        update(model: model)
    }

    required init?(coder: NSCoder) { nil }

    func clear() {
        model = nil
        window?.contentView = NSView()
    }

    func update(model: ImageInformationModel) {
        guard self.model != model else { return }
        self.model = model
        let fileHeading = sectionHeading("File & Image")
        let fileGrid = makeGrid(model.rows.map { ($0.field.rawValue, $0.value) })
        var arrangedViews: [NSView] = [fileHeading, fileGrid]
        if !model.exifRows.isEmpty {
            arrangedViews.append(sectionHeading("EXIF"))
            arrangedViews.append(makeGrid(model.exifRows.map { ($0.label, $0.value) }))
        }
        if model.value(for: .format) == "AVIF" {
            let formatNote = NSTextField(wrappingLabelWithString: L10n.text("info.avifRequirement"))
            formatNote.textColor = .secondaryLabelColor
            formatNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            formatNote.setAccessibilityIdentifier("information.avifRequirement")
            arrangedViews.append(formatNote)
        }
        let buttons = NSStackView(views: [
            copyButton("info.copyName", action: #selector(copyName(_:))),
            copyButton("info.copySize", action: #selector(copySize(_:))),
            copyButton("info.copyEXIF", action: #selector(copyEXIF(_:)), enabled: !model.exifRows.isEmpty),
        ])
        arrangedViews.insert(buttons, at: 0)

        let stack = NSStackView(views: arrangedViews)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(20, after: fileGrid)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let contentHeight = max(480, CGFloat(model.rows.count + model.exifRows.count) * 27 + 150)
        let document = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: 600, height: contentHeight))
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
        ])
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = document
        window?.contentView = scrollView
    }

    private func copyButton(_ key: String, action: Selector, enabled: Bool = true) -> NSButton {
        let button = NSButton(title: L10n.text(key), target: self, action: action)
        button.setAccessibilityIdentifier(key)
        button.isEnabled = enabled
        return button
    }

    @objc private func copyName(_ sender: Any?) { copy(model?.value(for: .name)) }
    @objc private func copySize(_ sender: Any?) { copy(model?.value(for: .pixelSize)) }
    @objc private func copyEXIF(_ sender: Any?) {
        guard let model, !model.exifRows.isEmpty else { return }
        copy(model.exifRows.map { "\($0.label): \($0.value)" }.joined(separator: "\n"))
    }

    private func copy(_ text: String?) {
        guard let text else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func sectionHeading(_ text: String) -> NSTextField {
        let heading = NSTextField(labelWithString: text)
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        return heading
    }

    private func makeGrid(_ rows: [(String, String)]) -> NSGridView {
        let views = rows.map { labelText, valueText -> [NSView] in
            let label = NSTextField(labelWithString: labelText)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            let value = NSTextField(wrappingLabelWithString: valueText)
            value.isSelectable = true
            value.setAccessibilityLabel(valueText)
            return [label, value]
        }
        let grid = NSGridView(views: views)
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 110
        grid.column(at: 1).xPlacement = .fill
        grid.column(at: 1).width = 420
        grid.rowSpacing = 7
        grid.columnSpacing = 14
        return grid
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
