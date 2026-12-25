import AppKit
import QuartzCore

/// One static bitmap for labels and separators. Each visible reading has an
/// independent layer whose contents are swapped without animation.
@MainActor
final class HUDView: NSView {
    private let panel = CALayer()
    private var cells: [Cell] = []
    private var style: HUDStyle
    private var pixelScale: CGFloat = 2
    private var font: NSFont
    private var labelFont: NSFont
    private var sample = Sampler.Sample()
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var cache = BitmapCache()

    /// Keep frequent values (e.g. percentages) cheap, but bound memory even
    /// when a network or disk counter produces a new string every tick.
    private struct BitmapCache {
        struct Key: Hashable {
            let width: Int
            let tint: HUDReading.Tint
            let text: String
            let segments: Int?
        }

        private var images: [Key: CGImage] = [:]
        private var keys: [Key] = []
        private var oldest = 0
        private let limit = 128

        mutating func insert(_ image: CGImage, for key: Key) {
            if keys.count == limit {
                images.removeValue(forKey: keys[oldest])
                keys[oldest] = key
                oldest = (oldest + 1) % limit
            } else {
                keys.append(key)
            }
            images[key] = image
        }

        subscript(key: Key) -> CGImage? { images[key] }
    }

    private struct Cell {
        let frame: CGRect
        let layer: CALayer
        var reading: HUDReading?
    }

    init(style: HUDStyle) {
        self.style = style
        font = Self.numberFont(style)
        labelFont = .monospacedSystemFont(ofSize: 8 * style.scale, weight: .medium)
        super.init(frame: CGRect(origin: .zero, size: style.size))
        layer = panel
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    private static func numberFont(_ style: HUDStyle) -> NSFont {
        let size = 11 * style.scale
        return HUDSystemFont.resolve(style.fontName, size: size)
    }

    func configure(_ next: HUDStyle) {
        guard next != style else { return }
        // Opacity belongs to the panel. Dragging its slider should leave
        // labels, glyphs and the cached bitmaps intact.
        style.opacity = next.opacity
        if next == style {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updatePanelColors()
            CATransaction.commit()
            return
        }
        style = next
        font = Self.numberFont(next)
        labelFont = .monospacedSystemFont(ofSize: 8 * next.scale, weight: .medium)
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
    }

    private func updateBackingScale() {
        guard let scale = window?.backingScaleFactor, scale != pixelScale else { return }
        pixelScale = scale
        rebuild()
    }

    private func updatePanelColors() {
        let ink = style.light ? NSColor.black : NSColor.white
        panel.borderColor = ink.withAlphaComponent(0.16 * style.opacity).cgColor
        let fill = NSColor(hex: style.light ? 0xF8FAFE : 0x10141D)
        panel.backgroundColor = fill.withAlphaComponent(style.opacity).cgColor
    }

    private func rebuild() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        cache = BitmapCache()
        panel.sublayers = nil
        panel.contents = nil
        panel.contentsScale = pixelScale
        panel.isHidden = style.columns.isEmpty
        panel.borderWidth = 1 / pixelScale
        updatePanelColors()
        cells.removeAll(keepingCapacity: true)
        var x = style.inset
        for column in style.columns {
            let width = style.width(column)
            let padding = (5 * style.scale).rounded()
            for row in 0..<3 {
                let frame = CGRect(x: x + padding, y: style.inset + CGFloat(2 - row) * style.rowHeight,
                                   width: width - padding * 2, height: style.rowHeight)
                let value = CALayer()
                value.contentsScale = pixelScale
                panel.addSublayer(value)
                cells.append(Cell(frame: frame, layer: value, reading: nil))
            }
            x += width
        }
        update(sample)
    }

    func update(_ next: Sampler.Sample) {
        defer { sample = next }
        var labelsChanged = false
        var drawing = false
        defer { if drawing { CATransaction.commit() } }
        for (columnIndex, column) in style.columns.enumerated() {
            guard cells[3 * columnIndex].reading == nil || column.changed(from: sample, to: next) else { continue }
            for (row, reading) in column.readings(next, blocks: style.blocks, continuousColors: style.continuousColors).enumerated() {
                let index = 3 * columnIndex + row
                let cell = cells[index]
                let old = cell.reading
                guard reading != old else { continue }
                cells[index].reading = reading
                if let segments = reading.segments, segments == old?.segments, reading.tint == old?.tint {
                    continue
                }
                if !drawing {
                    drawing = true
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                }
                let layer = cell.layer
                if reading.label != old?.label {
                    labelsChanged = true
                    let offset = labelWidth(reading.label, column: column)
                    layer.frame = CGRect(x: cell.frame.minX + offset, y: cell.frame.minY,
                                         width: cell.frame.width - offset, height: cell.frame.height)
                }
                layer.contents = image(for: reading, size: layer.bounds.size)
            }
        }
        if labelsChanged { drawLabels() }
    }

    override func accessibilityValue() -> Any? {
        cells.compactMap { cell in
            cell.reading.map { "\($0.label) \($0.value)" }
        }.joined(separator: ", ")
    }

    private func image(for reading: HUDReading, size: CGSize) -> CGImage? {
        let key = BitmapCache.Key(width: Int(size.width * pixelScale), tint: reading.tint,
                                  text: reading.segments == nil ? reading.value : "", segments: reading.segments)
        if let cached = cache[key] { return cached }
        let result = bitmap(size: size) { context, rect in
            drawValue(reading, in: rect, context: context)
        }
        if let result { cache.insert(result, for: key) }
        return result
    }

    private func drawLabels() {
        panel.contents = bitmap(size: style.size) { context, _ in
            let ink = style.light ? NSColor.black : NSColor.white
            let tint = NSColor(hex: style.light ? 0x505966 : 0xB3BDCA)
            let padding = (5 * style.scale).rounded()
            for (index, cell) in cells.enumerated() {
                let column = style.columns[index / 3]
                if index > 0 && index % 3 == 0 {
                    context.setFillColor(ink.withAlphaComponent(0.17).cgColor)
                    context.fill(CGRect(x: cell.frame.minX - padding, y: 4 * style.scale,
                                        width: 1 / pixelScale, height: style.size.height - 8 * style.scale))
                }
                guard let label = cell.reading?.label, !label.isEmpty else { continue }
                drawLabel(label, tint: tint, column: column, in: cell.frame, context: context)
            }
        }
    }

    private func labelWidth(_ label: String, column: HUDColumn) -> CGFloat {
        if column != .network { return (column.railWidth * style.scale).rounded() }
        if label.isEmpty { return 0 }
        return ((label == "WiFi" ? 22 : 11) * style.scale).rounded()
    }

    private func drawLabel(_ label: String, tint: NSColor, column: HUDColumn, in rect: CGRect, context: CGContext) {
        let up = label == "↑"
        if up || label == "↓" {
            context.saveGState()
            context.translateBy(x: rect.minX + 4 * style.scale, y: rect.midY)
            context.scaleBy(x: style.scale, y: up ? style.scale : -style.scale)
            context.setStrokeColor(tint.cgColor)
            context.setLineWidth(1.35)
            context.move(to: CGPoint(x: 0, y: -3.5))
            context.addLine(to: CGPoint(x: 0, y: 3.5))
            context.move(to: CGPoint(x: -2.7, y: 0.8))
            context.addLine(to: CGPoint(x: 0, y: 3.5))
            context.addLine(to: CGPoint(x: 2.7, y: 0.8))
            context.strokePath()
            context.restoreGState()
        } else {
            let labelRect = CGRect(x: rect.minX - 1.5 * style.scale, y: rect.minY,
                                   width: labelWidth(label, column: column), height: rect.height)
            drawText(label, font: labelFont, color: tint, in: labelRect, right: false, context: context)
        }
    }

    private func drawValue(_ reading: HUDReading, in rect: CGRect, context: CGContext) {
        let color: NSColor = switch reading.tint {
        case .ink: NSColor(hex: style.light ? 0x122032 : 0xF1F5FC)
        case .muted: NSColor(hex: style.light ? 0x35435A : 0xD5E0F3)
        case .missing: NSColor(hex: style.light ? 0x8490A2 : 0x728198)
        case .heat(let index): ColorScale.hudColor(index: index, light: style.light)
        }
        if let count = reading.segments {
            let inset = 2 * style.scale
            let step = (rect.width - inset) / 10
            for i in 0..<10 {
                let x = (CGFloat(i) * step * pixelScale).rounded() / pixelScale
                let end = (CGFloat(i + 1) * step * pixelScale).rounded() / pixelScale
                let bar = CGRect(x: inset + x, y: rect.midY - 3.5 * style.scale,
                                 width: max(0.5, end - x - 1 / pixelScale), height: 7 * style.scale)
                let track = style.light ? NSColor.black : NSColor.white
                context.setFillColor((i < count ? color : track.withAlphaComponent(0.16)).cgColor)
                context.fill(bar)
            }
        } else {
            drawText(reading.value.trimmingCharacters(in: .whitespaces), font: font, color: color,
                     in: rect, right: true, context: context)
        }
    }

    private func drawText(_ text: String, font: NSFont, color: NSColor, in rect: CGRect,
                          right: Bool, context: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [.font: font, .foregroundColor: color]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let fit = min(1, (rect.width - 0.5) / max(1, width))
        let x = right ? rect.maxX - width * fit : rect.midX - width * fit / 2
        let y = rect.midY - font.capHeight / 2
        context.saveGState()
        context.translateBy(x: (x * pixelScale).rounded() / pixelScale, y: (y * pixelScale).rounded() / pixelScale)
        context.scaleBy(x: fit, y: 1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func bitmap(size: CGSize, paint: (CGContext, CGRect) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(size.width * pixelScale),
                                      height: Int(size.height * pixelScale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: pixelScale, y: pixelScale)
        paint(context, CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}
