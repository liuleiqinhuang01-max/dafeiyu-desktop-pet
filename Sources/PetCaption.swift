import AppKit

/// Passive feedback in the flipped pet view. Does not create a window,
/// change the hit region or take focus from the user's current application.
final class PetCaption {
    private var message = ""
    private var started: TimeInterval = 0
    private var duration: TimeInterval = 0
    private var layoutSize = CGSize.zero
    private var pages: [NSAttributedString] = []
    private var textBox = CGRect.zero

    func show(_ message: String, seconds: Double) {
        self.message = seconds > 0 ? String(message.prefix(512)).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        started = ProcessInfo.processInfo.systemUptime
        duration = seconds
        layoutSize = .zero
        pages.removeAll(keepingCapacity: true)
    }

    private func layout(_ size: CGSize) {
        layoutSize = size
        pages.removeAll(keepingCapacity: true)
        let w = size.width, h = size.height
        let font = NSFont.systemFont(ofSize: min(16, max(12, w / 36)), weight: .medium)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byCharWrapping
        let text = NSAttributedString(string: message, attributes: [
            .font: font, .paragraphStyle: style,
            .foregroundColor: NSColor(srgbRed: 0.08, green: 0.19, blue: 0.35, alpha: 1)
        ])
        // Short cues sit beside the hair. Longer replies use the top strip
        // only, paging automatically so the eyes and hands remain visible.
        let width = min(floor(w * 0.84) - 20, ceil(text.size().width) + 2)
        let limit = min(4 * ceil(font.pointSize * 1.4), floor(h * 0.30) - 24)
        guard width > 0, limit > 0 else { return }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var height: CGFloat = 0
        while true {
            let box = NSTextContainer(size: CGSize(width: width, height: limit))
            box.lineFragmentPadding = 0
            layout.addTextContainer(box)
            let range = layout.characterRange(forGlyphRange: layout.glyphRange(for: box), actualGlyphRange: nil)
            guard range.length > 0 else { break }
            pages.append(text.attributedSubstring(from: range))
            height = max(height, ceil(layout.usedRect(for: box).height))
            if NSMaxRange(range) == text.length { break }
        }
        let x = max(16, w * 0.32 - width - 10)
        let y = min(h * 0.13, h * 0.30 - height - 16)
        textBox = CGRect(x: floor(x), y: floor(y), width: width, height: height)
    }

    func draw(in bounds: CGRect) {
        guard !message.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let age = ProcessInfo.processInfo.systemUptime - started
        guard age < duration else { show("", seconds: 0); return }
        if bounds.size != layoutSize { layout(bounds.size) }
        guard !pages.isEmpty else { return }
        let page = min(pages.count - 1, Int(age / duration * Double(pages.count)))
        let text = textBox.offsetBy(dx: bounds.minX, dy: bounds.minY)
        let bubble = text.insetBy(dx: -10, dy: -6)
        let tail = min(bubble.maxX - 15, bounds.minX + bounds.width * 0.34)
        let shape = NSBezierPath(roundedRect: bubble, xRadius: 12, yRadius: 12)
        shape.move(to: CGPoint(x: tail, y: bubble.maxY - 2))
        shape.line(to: CGPoint(x: tail + 3, y: bubble.maxY + 7))
        shape.line(to: CGPoint(x: tail - 10, y: bubble.maxY - 2))
        shape.close()
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(min(1, (duration - age) / 0.18))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 4,
                          color: NSColor(srgbRed: 0.05, green: 0.16, blue: 0.36, alpha: 0.45).cgColor)
        NSColor(srgbRed: 0.93, green: 0.99, blue: 1, alpha: 1).setFill()
        shape.fill()
        context.restoreGState()
        pages[page].draw(with: text, options: [.usesLineFragmentOrigin])
        context.endTransparencyLayer()
    }
}
