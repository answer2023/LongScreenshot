import Photos
import SwiftUI

struct ResultView: View {
    let model: PreviewModel
    /// 用来拼的截图已从相册删掉，参数是它们的编号。
    var onDeleteScreenshots: ([String]) -> Void = { _ in }

    private enum SaveState: Equatable {
        case idle, saving, saved, denied
        case failed(String)
    }

    /// 同一时间只能弹一个。用一个状态管着，从通知点“分享”时会先收起正开着的那个。
    private enum Sheet: Identifiable, Hashable {
        case share, crop, adjust
        case pdf(URL)
        var id: Self { self }
    }

    @State private var session = ExportSession()
    @State private var exportError: String?
    @State private var saveState = SaveState.idle
    @State private var isDeleting = false
    /// 上一次删除原图的结果，图再改动时清掉。
    @State private var deletion: PhotoLibrary.Deletion?
    @State private var wasInBackground = false
    @State private var exportedRevision: Int?
    @State private var hasSaved = false
    @State private var sheet: Sheet?
    @State private var isEditing = false
    /// 编辑页从真的盖上来到完全收起都为 true，这期间不弹别的，也不算离开本页。
    @State private var isCovered = false
    @State private var confirmsRestore = false
    /// 还原确认框从打开到收完动画都为 true。它没有收起回调，只能等一小会儿。
    @State private var isConfirming = false
    @State private var pdfLayout: PDFLayout?
    /// 做好了还没弹出的 PDF：正在裁剪或编辑时先等着，不打断。
    @State private var readyPDF: URL?
    /// 分享过的 PDF。存到“文件”、隔空投送会在面板收起后继续读，留到做下一份或离开本页再删。
    @State private var sharedPDF: URL?
    @State private var pdfError: String?
    @AppStorage(PromotedApps.successKey) private var successes = 0
    @AppStorage(PromotedApps.dismissedKey) private var promoDismissed = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .caption) private var actionWidth: CGFloat = 64

    /// 图改过、新文件还没生成时不给旧文件。
    private var fileURL: URL? { exportedRevision == model.revision ? session.fileURL : nil }

    /// 状态区内容的实际高度。量出来之前先按一行估，免得长图跳一下。
    @State private var statusHeight: CGFloat = 44

    private var showsPromo: Bool {
        (model.isAlreadySaved || saveState == .saved)
            && PromotedApps.showsOnResult(successes: successes, dismissed: promoDismissed)
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                Group {
                    if let image = model.image {
                        ZoomableImageView(image: image, tile: model.previewTile(), margin: 12)
                            .id(model.revision)
                    } else if let message = model.errorMessage {
                        Text(verbatim: message)
                            .foregroundStyle(Palette.alert)
                            .padding()
                    } else {
                        ProgressView("正在读取长图…")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.secondaryCard)
                if model.fullImage != nil { actions }
                // 贴着内容的高度，超过一半才滚动。
                ScrollView {
                    status
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { statusHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(statusHeight, geometry.size.height * 0.5))
            }
        }
        .pageBackground()
        .navigationTitle(model.stitched == nil ? "长截图" : "拼接结果")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("分享", systemImage: "square.and.arrow.up") { if canPresent { sheet = .share } }
                    .disabled(fileURL == nil)
                Button {
                    Task { await save() }
                } label: {
                    Label("保存到相册", systemImage: "square.and.arrow.down")
                }
                .disabled(fileURL == nil || saveState == .saving || saveState == .saved)
            }
        }
        .onAppear { session.appear() }
        .onDisappear {
            // 全屏编辑页盖上来也可能触发这里，那时文件还要用。
            guard model.isClosed || !(isEditing || isCovered) else { return }
            session.disappear()
            discardReadyPDF()
            if let sharedPDF { ExportStore.remove(sharedPDF) }
            sharedPDF = nil
        }
        .task { await model.load() }
        .task(id: model.revision) { await export() }
        .task(id: pdfLayout) { await exportPDF() }
        // 图改了，正在做的和还没弹出的 PDF 都是旧内容，可能没打码，不能再分享。
        .onChange(of: model.revision) {
            pdfLayout = nil
            discardReadyPDF()
        }
        .fullScreenCover(isPresented: $isEditing, onDismiss: {
            isCovered = false
            presentPending()
        }) {
            if let image = model.image, let full = model.fullImage {
                EditView(image: image, fullImage: full, top: model.crop?.lowerBound ?? 0,
                         history: model.edits) { model.setEdits($0) }
                    .onAppear { isCovered = true }
            }
        }
        .onChange(of: model.wantsShare && fileURL != nil, initial: true) { presentPending() }
        // 去设置里给了权限再回来，可以接着删。
        .onChange(of: scenePhase) {
            if scenePhase == .background { wasInBackground = true }
            guard scenePhase == .active, wasInBackground else { return }
            wasInBackground = false
            guard deletion == .denied || deletion == .limited else { return }
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if status == .authorized || status == .limited { deletion = nil }
        }
        .onChange(of: readyPDF) { presentPending() }
        .onChange(of: isEditing) { presentPending() }
        .task(id: confirmsRestore) {
            guard !confirmsRestore, isConfirming else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            isConfirming = false
            presentPending()
        }
        .sheet(item: $sheet, onDismiss: presentPending) { sheet in
            switch sheet {
            case .share:
                if let fileURL { ShareSheet(url: fileURL).presentationDetents([.medium, .large]) }
            case .pdf(let url):
                ShareSheet(url: url)
                    .presentationDetents([.medium, .large])
            case .crop:
                if let image = model.fullImage {
                    CropView(image: image, crop: model.crop) { model.setCrop($0) }
                }
            case .adjust:
                if let stitched = model.stitched {
                    SeamView(plan: stitched.plan, shots: stitched.shots, clearsCrop: model.crop != nil,
                             clearsEdits: !model.edits.items.isEmpty) { plan in
                        Task { await model.apply(plan) }
                    }
                }
            }
        }
    }

    /// 弹出等着的分享面板。正在编辑或确认还原时先留着，等它们收起再弹。
    private func presentPending() {
        guard !isEditing, !isCovered, !isConfirming else { return }
        if model.wantsShare, fileURL != nil {
            model.wantsShare = false
            sheet = .share
        } else if sheet == nil, let url = readyPDF {
            readyPDF = nil
            if let sharedPDF { ExportStore.remove(sharedPDF) }
            sharedPDF = url
            sheet = .pdf(url)
        }
    }

    /// 没有别的弹窗时才开新的，免得两个撞在一起、后一个弹不出来。
    private var canPresent: Bool { sheet == nil && !isEditing && !isCovered && !isConfirming }

    private func discardReadyPDF() {
        if let readyPDF { ExportStore.remove(readyPDF) }
        readyPDF = nil
    }

    /// 图每换一次重新生成文件，并允许再存一次。
    private func export() async {
        let revision = model.revision
        if exportedRevision == revision, session.fileURL != nil { return }
        session.reset()
        saveState = .idle
        deletion = nil
        exportError = nil
        guard model.image != nil else { return }
        do {
            let url = try await model.export()
            guard !Task.isCancelled else { return ExportStore.remove(url) }
            // 导出途中离开页面时，finishExport 会立即删掉刚写好的文件。
            session.finishExport(url)
            exportedRevision = revision
        } catch {
            if !Task.isCancelled { exportError = "生成图片文件失败，请返回重试。" }
        }
    }

    private var sizeText: String? {
        model.image.map { String($0.width) + " × " + String($0.height) + " 像素" }
    }

    private var notes: [String] {
        var notes: [String] = []
        if model.crop != nil, let full = model.fullImage {
            notes.append("已裁剪，原尺寸 " + String(full.width) + " × " + String(full.height) + " 像素。")
        }
        if let stitched = model.stitched {
            if stitched.reversed { notes.append("检测到选择顺序是从下到上，已自动反序。") }
            if !stitched.skippedDuplicates.isEmpty {
                let list = stitched.skippedDuplicates.map { String($0 + 1) }.joined(separator: "、")
                notes.append("已跳过重复截图：第 " + list + " 张。")
            }
        }
        return notes
    }

    /// 进页面就看得见的一排操作，放不下时换行。
    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { actionButtons }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(actionWidth, 150)), spacing: 4)], spacing: 10) {
                actionButtons
            }
        }
        .tint(Palette.accent)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .barBackground()
        .disabled(saveState == .saving || isDeleting)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        // 挂在外层，换行切换时不会把开着的确认框弄没。
        .confirmationDialog("还原会清掉裁剪和打码标注。", isPresented: $confirmsRestore, titleVisibility: .visible) {
            Button("还原", role: .destructive) { model.restore() }
        }
    }

    @ViewBuilder private var actionButtons: some View {
        Button { if canPresent { sheet = .crop } } label: { actionLabel("裁剪", icon: "crop") }
        Button { if canPresent { isEditing = true } } label: { actionLabel("打码标注", icon: "pencil.tip.crop.circle") }
        Menu {
            ForEach(PDFLayout.allCases, id: \.self) { layout in
                Button(layout.title) { pdfLayout = layout }
            }
        } label: {
            actionLabel("导出 PDF", icon: "doc.richtext")
        }
        .disabled(pdfLayout != nil)
        if let plan = model.stitched?.plan, plan.seamCount > 0 {
            Button { if canPresent { sheet = .adjust } } label: {
                actionLabel("调整接缝", icon: "arrow.up.and.line.horizontal.and.arrow.down")
            }
        }
        Button {
            guard canPresent else { return }
            if model.edits.items.isEmpty {
                model.restore()
            } else {
                isConfirming = true
                confirmsRestore = true
            }
        } label: {
            actionLabel("还原", icon: "arrow.counterclockwise")
        }
        .disabled(model.crop == nil && model.edits.items.isEmpty)
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        VStack(spacing: 4) {
            ToolIcon(name: icon)
            Text(verbatim: title).font(.caption).lineLimit(1).fixedSize()
        }
        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 52)
        .contentShape(.rect)
    }

    private func exportPDF() async {
        guard let layout = pdfLayout else { return }
        let revision = model.revision
        pdfError = nil
        do {
            let url = try await model.exportPDF(layout)
            // 离开页面或图改过，刚写好的文件直接删掉。
            guard !Task.isCancelled, model.revision == revision else { return ExportStore.remove(url) }
            discardReadyPDF()
            readyPDF = url
        } catch {
            if !Task.isCancelled { pdfError = "生成 PDF 失败，请重试。" }
        }
        if !Task.isCancelled { pdfLayout = nil }
    }

    /// 主状态一行，下面是说明、进度和出错；存好以后最下面附一条推荐。
    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            summary
            ForEach(notes, id: \.self) { note($0) }
            if let message = model.errorMessage, model.image != nil {
                errorCard(message)
            }
            if model.isRedacted, saveState != .saved {
                note("打码只用在这里保存、分享和导出的图上，已经存进相册的原图不会改。"
                    + (model.originals == nil ? "" : "保存打码后的图，就能顺手删掉原图。"))
            }
            if pdfLayout != nil { progressRow("正在生成 PDF…") }
            if let pdfError { errorCard(pdfError) }
            if hasSaved, saveState == .idle {
                note("再次保存会另存为一张新图，不改动已经存进相册的那张。")
            }
            if fileURL == nil, exportError == nil, model.image != nil {
                progressRow("正在生成图片文件…")
            }
            if let exportError { errorCard(exportError) }
            switch saveState {
            case .idle:
                EmptyView()
            case .saving:
                progressRow("正在保存…")
            case .saved:
                // 没自动存过时，主状态那行已经写了；自动存过的，这里说的是改过的这张。
                if model.isAlreadySaved { savedLabel("改过的这张也保存了") }
            case .denied:
                card {
                    Text("没有保存到相册的权限。请在设置中允许“添加照片”。")
                        .foregroundStyle(Palette.alert)
                    Button("打开设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .frame(minHeight: 44)
                }
            case .failed(let message):
                errorCard("保存失败：" + message)
            }
            if saveState == .saved { originalsCard }
            if showsPromo {
                ResultPromoCard { promoDismissed = true }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    /// 存没存和尺寸。裁过的图和自动存的那张尺寸不同，分两行写。
    @ViewBuilder private var summary: some View {
        let saved = model.isAlreadySaved ? "已自动保存到相册" : saveState == .saved ? "已保存到相册" : nil
        if let saved, model.crop == nil, let sizeText {
            savedLabel(saved + " · " + sizeText)
        } else {
            if let saved { savedLabel(saved) }
            if let sizeText { note("尺寸 " + sizeText) }
        }
    }

    private func savedLabel(_ text: String) -> some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.success)
        }
        .font(.subheadline.weight(.semibold))
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(Palette.secondary)
    }

    private func progressRow(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(verbatim: text).font(.subheadline)
        }
    }

    private func errorCard(_ message: String) -> some View {
        card {
            Label {
                Text(verbatim: message)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .foregroundStyle(Palette.alert)
        }
    }

    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .font(.subheadline)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: .rect(cornerRadius: 14))
    }

    /// 新图存好以后，问要不要顺手删掉相册里的原图。
    @ViewBuilder private var originalsCard: some View {
        if let originals = model.originals {
            card {
                Text(verbatim: originals.title).fontWeight(.semibold)
                switch deletion {
                case .denied:
                    deletionProblem("没有访问照片的权限，这次请自己到相册里删。想以后一键删，就在设置里改成“完全访问”，App 会重新打开。")
                case .limited:
                    deletionProblem("你只允许了部分照片，要删的不在里面，这次请自己到相册里删。想以后一键删，就在设置里改成“完全访问”，App 会重新打开。")
                case .failed(let message):
                    Text(verbatim: "没删成：" + message).foregroundStyle(Palette.alert)
                case .cancelled, .deleted, nil:
                    note("第一次会请求访问照片，只用来删这几张。删掉的 30 天内能在“最近删除”里找回。")
                }
                if deletion != .denied, deletion != .limited {
                    Button {
                        Task { await delete(originals) }
                    } label: {
                        Label("删除原图", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.bordered)
                    .tint(Palette.accent)
                    .disabled(isDeleting)
                }
            }
        } else if deletion == .deleted {
            savedLabel("原图已删除")
        }
    }

    @ViewBuilder private func deletionProblem(_ message: String) -> some View {
        Text(verbatim: message).foregroundStyle(Palette.alert)
        Button("打开设置") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
        .frame(minHeight: 44)
    }

    private func delete(_ originals: PreviewModel.Originals) async {
        guard !isDeleting else { return }
        isDeleting = true
        let result = await PhotoLibrary.delete(originals.ids)
        isDeleting = false
        deletion = result
        guard result == .deleted else { return }
        model.didDelete(originals)
        if !originals.screenshots.isEmpty { onDeleteScreenshots(originals.screenshots) }
        if !originals.unredacted.isEmpty, let url = model.sourceURL { ScrollCaptureController.shared.discard(url) }
        AccessibilityNotification.Announcement("原图已删除").post()
    }

    private func save() async {
        guard let fileURL, saveState != .saving, saveState != .saved else { return }
        let isRedacted = model.isRedacted
        saveState = .saving
        session.beginSaving()
        defer { session.endSaving() }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            saveState = .denied
            AccessibilityNotification.Announcement("没有保存到相册的权限").post()
            return
        }
        do {
            let ids = try await PhotoLibrary.add([fileURL])
            model.didSave(ids.first ?? nil, isRedacted: isRedacted)
            saveState = .saved
            // 同一张改了再存只算一次。
            if !model.isAlreadySaved, !hasSaved { PromotedApps.recordSuccess() }
            hasSaved = true
        } catch {
            saveState = .failed(error.localizedDescription)
        }
        AccessibilityNotification.Announcement(saveState == .saved ? "已保存到相册" : "保存失败").post()
    }
}
