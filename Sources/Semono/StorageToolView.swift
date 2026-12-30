import SwiftUI

struct StorageToolView: View {
    @ObservedObject var model: StorageModel
    @ObservedObject private var locale = LocaleManager.shared

    private func t(_ zh: String, _ en: String) -> String {
        locale.currentLanguage.usesChineseTechnicalLabels ? zh : en
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                DetailHeading(
                    icon: "rectangle.split.3x3", tint: .teal, title: locale.localized("Storage Viewer"),
                    subtitle: t(
                        "矩形面积代表占用空间。右键点击项目可在访达中显示或删除。", "Area shows size. Right-click to reveal or delete an item."))
                Toggle(t("对比重复文件", "Compare duplicates"), isOn: $model.duplicates)
                    .disabled(model.running || model.moving)
                    .help(t("下次扫描时读取支持的本地文件并逐字节比对。", "Read and compare supported files during the next scan."))
            }
            if let root = model.root {
                HStack {
                    Menu {
                        scopeShortcuts
                        Button(t("其他文件夹…", "Other folder…")) { model.choose() }
                    } label: {
                        Label(t("更换范围", "Change folder"), systemImage: "folder")
                    }.fixedSize().disabled(model.running)
                    Text(root.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).textSelection(
                        .enabled
                    ).help(root.path)
                    Spacer()
                    if !model.ignored.isEmpty {
                        Button(t("重置忽略", "Clear exclusions") + " (\(model.ignored.count))") { model.ignore(nil) }
                            .disabled(model.running)
                    }
                    if model.running {
                        Button(t("取消", "Cancel")) { model.cancel() }
                    } else {
                        Button(t("重新扫描", "Rescan")) { model.scan() }
                    }
                }.disabled(model.moving)
            }
            if model.moving || model.running {
                ProgressView(model.moving ? t("正在核对项目…", "Verifying item…") : t("正在本机扫描…", "Scanning locally…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report = model.report {
                StorageMapView(
                    report: report, ignore: { model.ignore($0) }, trash: { model.trash($0, scanID: report.id) }
                )
                .id(report.id)
                Text(
                    t(
                        "仅统计已扫描项目。共享块、压缩和快照会影响实际占用，数值不代表可释放空间。",
                        "Measured entries only. Shared blocks, compression and snapshots affect disk usage. Reclaimable space is unknown."
                    )
                )
                .font(.caption).foregroundStyle(.secondary)
            } else {
                startView
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .alert(
            t("无法移入废纸篓", "Could not move to Trash"),
            isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })
        ) {
            Button(t("好", "OK")) { model.failure = nil }
        } message: {
            Text(model.failure ?? "")
        }
    }

    private var startView: some View {
        VStack(spacing: 12) {
            Image(systemName: "externaldrive.fill")
                .font(.system(size: 48, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
            Text(t("选择要检查的文件夹", "Choose a folder to inspect"))
                .font(.title2.weight(.semibold))
            Text(t("查看各个文件夹的占用空间，逐层查找大文件。", "Compare folder sizes and explore what takes up space."))
                .foregroundStyle(.secondary)
            Button {
                model.choose()
            } label: {
                Label(t("选择文件夹…", "Choose Folder…"), systemImage: "folder")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 6)
            HStack(spacing: 18) {
                scopeShortcuts
            }
            .buttonStyle(.borderless).foregroundStyle(Color.accentColor).padding(.top, 2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var scopeShortcuts: some View {
        Button(t("下载", "Downloads")) { model.choose(StoragePolicy.downloads) }
        Button(t("日志", "Logs")) { model.choose(StoragePolicy.library?.appendingPathComponent("Logs")) }
        Button(t("应用缓存", "Caches")) { model.choose(StoragePolicy.library?.appendingPathComponent("Caches")) }
    }

}
