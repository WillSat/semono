import SwiftUI

/// Group tiles have no filesystem identity. Always choose one real path.
struct StorageTrashView: View {
    let report: StorageReport
    let indexes: [Int]
    let chinese: Bool
    let move: (Int) -> Void
    @State private var selection: Int?
    @Environment(\.dismiss) private var dismiss

    private func t(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    private var index: Int? {
        if indexes.count == 1 { return indexes.first }
        guard let selection, indexes.contains(selection) else { return nil }
        return selection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(t("移入废纸篓？", "Move to Trash?"), systemImage: "trash").font(.title2.bold())
            if indexes.count > 1 {
                Text(t("这是聚合块，请选择一个项目。", "Choose one item from this group."))
                List(indexes, id: \.self, selection: $selection) { i in
                    let item = report.items[i]
                    HStack {
                        Label(item.url.lastPathComponent, systemImage: item.directory ? "folder" : "doc").lineLimit(1)
                        Spacer()
                        if let hint = item.suggestion {
                            Circle().fill(.green).frame(width: 8, height: 8).help(hint.reason(chinese))
                        }
                        if !item.canTrash { Image(systemName: "lock") }
                        Text(StorageTreemap.format(item.logical)).monospacedDigit()
                    }.tag(i)
                }.frame(height: 200)
            }
            if let index {
                let item = report.items[index]
                Text(item.url.path).textSelection(.enabled).lineLimit(5).truncationMode(.middle)
                if let hint = item.suggestion { Text(hint.reason(chinese)).foregroundStyle(.secondary) }
                if !item.canTrash {
                    Text(t("项目受保护、含未扫描的内容或无法验证。", "This item is protected, incomplete or cannot be verified."))
                        .foregroundStyle(.orange)
                } else if item.directory {
                    Text(
                        t("将移动整个文件夹，包括筛选隐藏的内容。", "This moves the entire folder, including items hidden by the filter."))
                }
                Text(t("可在访达的废纸篓中选择「放回」。", "Use Put Back in Finder’s Trash to restore it.")).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("移入废纸篓", "Move to Trash"), role: .destructive) {
                    guard let index, report.items[index].canTrash else { return }
                    dismiss()
                    move(index)
                }.disabled(index.map { !report.items[$0].canTrash } ?? true)
            }
        }.padding(22).frame(width: 490)
    }
}
