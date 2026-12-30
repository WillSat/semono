import SwiftUI

struct StorageMapView: View {
    let report: StorageReport
    @ObservedObject private var locale = LocaleManager.shared
    @State private var map: StorageTreemap?
    @State private var logical = false
    @State private var search = ""
    @State private var zooms = [StorageTreemap.Focus]()
    @State private var hovered: StorageTreemap.Tile?
    @State private var selected: StorageTreemap.Tile?
    let ignore: (URL) -> Void

    let trash: (Int) -> Void
    @State private var targets = [Int]()

    private struct Query: Equatable {
        let logical: Bool
        let search: String
    }

    private func t(_ zh: String, _ en: String) -> String {
        locale.currentLanguage.usesChineseTechnicalLabels ? zh : en
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button {
                    zooms.removeAll()
                } label: {
                    Image(systemName: "house")
                }
                .disabled(zooms.isEmpty).help(t("返回扫描根目录", "Return to scan root"))
                Button {
                    _ = zooms.popLast()
                } label: {
                    Image(systemName: "chevron.backward")
                }
                .disabled(zooms.isEmpty).help(t("返回上一级视图", "Previous view"))
                if let map {
                    let focus = zooms.last ?? map.root
                    let item = report.items[focus.folder]
                    Text(item.url.lastPathComponent).fontWeight(.semibold).lineLimit(1)
                        .truncationMode(.middle).help(item.url.path)
                    if focus.end != nil { Text(t("小项目", "Small items")) }
                    Text(map.sizeLabel(focus)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                Spacer()
                TextField(t("筛选文件和目录", "Filter files and folders"), text: $search)
                    .textFieldStyle(.roundedBorder).frame(width: 165)
                Picker("", selection: $logical) {
                    Text(t("实际占用", "Allocated")).tag(false)
                    Text(t("逻辑大小", "Logical")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if let map {
                let focus = zooms.last ?? map.root
                if map.children[focus.folder] != nil {
                    MapCanvas(
                        map: map, focus: focus, chinese: locale.currentLanguage.usesChineseTechnicalLabels,
                        hover: { hovered = $0 }, select: { selected = $0 },
                        zoom: { zooms.append($0) }, ignore: ignore, requestTrash: { targets = $0 }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    HStack(spacing: 6) {
                        if let tile = hovered ?? selected {
                            let item = report.items[tile.index]
                            Text(tile.count > 1 ? t("\(tile.count) 个小项目", "\(tile.count) small items") : item.url.path)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let hint = tile.hint(
                                in: report, chinese: locale.currentLanguage.usesChineseTechnicalLabels)
                            {
                                Text(hint).foregroundStyle(
                                    .green
                                ).lineLimit(1).layoutPriority(1)
                            }
                            if item.shared { Text(t("可能共享", "Possibly shared")) }
                            Text(StorageTreemap.format(tile.bytes)).monospacedDigit().fixedSize()
                        } else {
                            Circle().fill(Color.orange).frame(width: 8, height: 8)
                            Text(t("目录", "Folder"))
                            Circle().fill(Color.blue).frame(width: 8, height: 8)
                            Text(t("文件", "File"))
                            Circle().fill(Color.purple).frame(width: 8, height: 8)
                            Text(t("聚合", "Group"))
                            Circle().fill(Color.green).frame(width: 8, height: 8)
                            Text(t("可按需删除", "Optional removal"))
                                .help(
                                    t(
                                        "旧安装包、中断下载、旧日志、旧缓存和比对确认的重复文件。请先确认不再需要。",
                                        "Old installers, stalled downloads, logs, caches and verified duplicates. Check before deleting."
                                    ))
                            Spacer()
                        }
                        if report.skipped > 0 {
                            Text(t("未扫描 \(report.skipped)", "Skipped \(report.skipped)")).foregroundStyle(.secondary)
                        }
                    }.font(.callout).frame(height: 18)
                } else {
                    ContentUnavailableView(
                        search.isEmpty ? t("没有可绘制的占用数据", "No measured space") : t("没有匹配的项目", "No matches"),
                        systemImage: "rectangle.split.3x3",
                        description: Text(
                            report.total.issue?.rawValue
                                ?? t("零字节、受保护及占用未知的项目不分配面积。", "Zero-sized, protected or unknown items have no area."))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: Binding(get: { !targets.isEmpty }, set: { if !$0 { targets = [] } })) {
            StorageTrashView(
                report: report, indexes: targets, chinese: locale.currentLanguage.usesChineseTechnicalLabels,
                move: trash)
        }
        .onChange(of: zooms) {
            hovered = nil
            selected = nil
        }
        .task(id: Query(logical: logical, search: search)) {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { [logical, search] in
                try StorageTreemap(report: report, logical: logical, search: search)
            }
            let next = await withTaskCancellationHandler {
                try? await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            zooms = []
            hovered = nil
            selected = nil
            map = next
        }
    }
}

extension StorageTreemap.Tile {
    fileprivate func hint(in report: StorageReport, chinese: Bool) -> String? {
        guard suggestedCount > 0 else { return nil }
        if count > 1 {
            return chinese ? "其中 \(suggestedCount) 项可按需删除" : "\(suggestedCount) items to review"
        }
        return report.items[index].suggestion?.reason(chinese)
    }
}

extension StorageTreemap {
    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func sizeLabel(_ focus: Focus) -> String {
        let item = report.items[focus.folder]
        let bytes = weight(of: focus)
        if bytes == 0 && (item.partial || item.allocated == nil) { return "—" }
        return (item.partial || item.allocated == nil ? "≥ " : "") + Self.format(bytes)
    }
}

// A single native drawing surface avoids a view and a tracking area per file.
private struct MapCanvas: NSViewRepresentable {
    let map: StorageTreemap
    let focus: StorageTreemap.Focus
    let chinese: Bool
    let hover: (StorageTreemap.Tile?) -> Void
    let select: (StorageTreemap.Tile?) -> Void
    let zoom: (StorageTreemap.Focus) -> Void
    let ignore: (URL) -> Void

    let requestTrash: ([Int]) -> Void

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        let changed = view.input?.map.id != map.id || view.input?.focus != focus || view.input?.chinese != chinese
        view.input = self
        if changed { view.rebuild() }
    }

    final class Surface: NSView {
        override var isFlipped: Bool { true }
        var input: MapCanvas?
        private var tiles = [StorageTreemap.Tile]()
        private var hoverIndex: Int?
        private var selection: Int?
        private var tracking: NSTrackingArea?
        private var names = [String]()
        private var sizes = [String]()
        private var menuIndex: Int?

        override func setFrameSize(_ newSize: NSSize) {
            let old = frame.size
            super.setFrameSize(newSize)
            if newSize != old { rebuild() }
        }

        func rebuild() {
            guard let input else { return }
            hoverIndex = nil
            selection = nil
            menuIndex = nil
            tiles = input.map.tiles(in: bounds, focus: input.focus)
            names = tiles.map { tile in
                if tile.count > 1 { return input.chinese ? "\(tile.count) 个小项目" : "\(tile.count) smaller items" }
                return input.map.report.items[tile.index].url.lastPathComponent
            }
            sizes = tiles.map { StorageTreemap.format($0.bytes) }
            needsDisplay = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                owner: self)
            addTrackingArea(area)
            tracking = area
        }

        private func hit(_ event: NSEvent) -> Int? {
            let point = convert(event.locationInWindow, from: nil)
            return tiles.indices.reversed().first { tiles[$0].frame.contains(point) }
        }

        override func mouseMoved(with event: NSEvent) {
            let index = hit(event)
            guard index != hoverIndex else { return }
            hoverIndex = index
            input?.hover(index.map { tiles[$0] })
            needsDisplay = true
        }
        override func mouseExited(with event: NSEvent) {
            hoverIndex = nil
            input?.hover(nil)
            needsDisplay = true
        }

        override func mouseDown(with event: NSEvent) {
            guard let i = hit(event), let input else { return }
            let tile = tiles[i]
            if let focus = tile.zoom {
                if event.clickCount == 1 { input.zoom(focus) }
            } else if event.clickCount == 2 {
                NSWorkspace.shared.activateFileViewerSelecting([input.map.report.items[tile.index].url])
            } else {
                selection = i
                input.select(tile)
                needsDisplay = true
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let i = hit(event), let input else { return nil }
            menuIndex = i
            let menu = NSMenu()
            func add(_ zh: String, _ en: String, _ action: Selector) {
                menu.addItem(withTitle: input.chinese ? zh : en, action: action, keyEquivalent: "").target = self
            }
            let tile = tiles[i]
            if let hint = tile.hint(in: input.map.report, chinese: input.chinese) {
                menu.addItem(withTitle: hint, action: nil, keyEquivalent: "")
                menu.addItem(.separator())
            }
            if tiles[i].zoom != nil { add("放大", "Zoom in", #selector(zoomIn)) }
            if tiles[i].count == 1 {
                add("在访达中显示", "Reveal in Finder", #selector(reveal))
                add("忽略并重新扫描", "Exclude and rescan", #selector(exclude))
            }
            menu.addItem(.separator())
            let allowed = input.map.members(of: tile).contains { input.map.report.items[$0].canTrash }
            let title = input.chinese ? "删除…" : "Delete…"
            let action = menu.addItem(
                withTitle: title, action: allowed ? #selector(deleteTile) : nil, keyEquivalent: "")
            action.target = self
            action.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            if !allowed { action.toolTip = input.chinese ? "受保护或含未扫描内容" : "Protected or incomplete" }
            return menu
        }

        @objc private func deleteTile() {
            guard let menuIndex, let input else { return }
            let tile = tiles[menuIndex]
            let members = input.map.members(of: tile)
            guard members.contains(where: { input.map.report.items[$0].canTrash }) else { return }
            input.requestTrash(members)
        }

        @objc private func zoomIn() {
            if let menuIndex, let focus = tiles[menuIndex].zoom { input?.zoom(focus) }
        }
        @objc private func reveal() {
            if let menuIndex, let input {
                NSWorkspace.shared.activateFileViewerSelecting([input.map.report.items[tiles[menuIndex].index].url])
            }
        }
        @objc private func exclude() {
            if let menuIndex, let input { input.ignore(input.map.report.items[tiles[menuIndex].index].url) }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard input != nil else { return }
            NSColor.windowBackgroundColor.setFill()
            dirtyRect.fill()
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            for (i, tile) in tiles.enumerated() where tile.frame.intersects(dirtyRect) {
                let rect = tile.frame.insetBy(dx: 0.5, dy: 0.5)
                guard rect.width > 0, rect.height > 0 else { continue }
                let directory = tile.zoom != nil
                let hue: CGFloat = tile.count > 1 ? 0.72 : directory ? 0.088 : 0.568
                let variation = CGFloat(tile.depth % 4) * 0.032 + CGFloat(tile.index % 5) * 0.012
                let brightness = dark ? (directory ? 0.56 : 0.54) - variation : 0.97 - variation * 0.55
                NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.1).setFill()
                tile.frame.fill()
                NSColor(calibratedHue: hue, saturation: dark ? 0.56 : 0.32, brightness: brightness, alpha: 1).setFill()
                rect.fill()
                let marked = tile.suggestedCount > 0
                if marked && rect.width >= 10 && rect.height >= 10 {
                    let dot = NSBezierPath(ovalIn: CGRect(x: rect.maxX - 9, y: rect.minY + 2, width: 7, height: 7))
                    NSColor.systemGreen.setFill()
                    dot.fill()
                    NSColor.white.setStroke()
                    dot.stroke()
                }
                guard rect.width > 36, rect.height >= 14 else { continue }
                let title = names[i]
                let size = sizes[i]
                let centered = !tile.expanded
                let large = centered && rect.width > 116 && rect.height > 80
                let twoLines = centered && rect.height >= 34
                let line: CGFloat = large ? 18 : 14
                let style = NSMutableParagraphStyle()
                style.alignment = centered ? .center : .left
                style.lineBreakMode = .byTruncatingMiddle
                let ink: NSColor = dark ? .white : .black
                func label(_ text: String, at y: CGFloat, weight: NSFont.Weight, size: CGFloat) {
                    let box = CGRect(x: rect.minX + 4, y: y, width: rect.width - (marked ? 16 : 8), height: line)
                    (text as NSString).draw(
                        in: box,
                        withAttributes: [
                            .font: NSFont.systemFont(ofSize: size, weight: weight),
                            .paragraphStyle: style, .foregroundColor: ink,
                        ])
                }
                let y = centered ? rect.midY - (twoLines ? line : line / 2) : rect.minY + 2
                label(
                    twoLines || rect.width < 112 ? title : title + "  ·  " + size,
                    at: y, weight: directory || large ? .semibold : .regular, size: large ? 13 : 11)
                if twoLines { label(size, at: y + line, weight: .regular, size: large ? 12 : 10) }
            }
            if let active = hoverIndex ?? selection {
                let rect = tiles[active].frame.insetBy(dx: 1, dy: 1)
                let path = NSBezierPath(rect: rect)
                path.lineWidth = 2
                (dark ? NSColor.white : NSColor.black).setStroke()
                path.stroke()
            }
        }
    }
}
