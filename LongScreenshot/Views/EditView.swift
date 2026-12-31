import SwiftUI

/// 打码和标注的全屏编辑页。
struct EditView: View {
    let image: CGImage
    let fullImage: CGImage
    let top: Int
    let done: (EditHistory) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var session: EditSession
    @State private var textPoint: CGPoint?
    @State private var text = ""
    @State private var confirmsDiscard = false

    init(image: CGImage, fullImage: CGImage, top: Int, history: EditHistory,
         done: @escaping (EditHistory) -> Void) {
        self.image = image
        self.fullImage = fullImage
        self.top = top
        self.done = done
        _session = State(initialValue: EditSession(
            history: history, imageWidth: fullImage.width,
            area: CGRect(x: 0, y: top, width: image.width, height: image.height)))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                EditCanvas(session: session, image: image, fullImage: fullImage, top: top) {
                    text = ""
                    textPoint = $0
                }
                .background(Palette.secondaryCard)
                .clipped()
                VStack(spacing: 8) {
                    options
                    tools
                }
                .padding(.vertical, 8)
                .barBackground()
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .pageBackground()
            .navigationTitle("打码标注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if session.hasChanges { confirmsDiscard = true } else { dismiss() }
                    }
                    .confirmationDialog("放弃这次的修改？", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                        Button("放弃修改", role: .destructive) { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        done(session.history)
                        dismiss()
                    }
                }
            }
            .alert("添加文字", isPresented: Binding(get: { textPoint != nil }, set: { if !$0 { textPoint = nil } })) {
                TextField("文字内容", text: $text)
                Button("取消", role: .cancel) {}
                Button("添加") {
                    if let textPoint { session.addText(text, at: textPoint) }
                }
            }
        }
    }

    /// 撤销、重做固定在左边，右边随工具和选中项变化。
    private var options: some View {
        HStack(spacing: 0) {
            iconButton("撤销", icon: "arrow.uturn.backward") { session.undo() }
                .disabled(!session.history.canUndo)
            iconButton("重做", icon: "arrow.uturn.forward") { session.redo() }
                .disabled(!session.history.canRedo)
            if session.selected != nil {
                iconButton("删除选中项", icon: "trash") { session.deleteSelection() }
                    .tint(Palette.alert)
            }
            Divider().frame(height: 24).padding(.horizontal, 4)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    if showsRedactStyles {
                        ForEach(RedactStyle.allCases, id: \.self) { style in
                            chip(style.title, isOn: session.currentRedactStyle == style) {
                                session.setRedactStyle(style)
                            }
                        }
                    } else if showsColors {
                        sizeMenu
                        ForEach(MarkColor.allCases, id: \.self) { color in
                            swatch(color)
                        }
                    } else {
                        Text("轻点已加的内容可移动或删除")
                            .font(.footnote)
                            .foregroundStyle(Palette.secondary)
                            .padding(.horizontal, 8)
                    }
                }
                .frame(minHeight: 44)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 8)
    }

    private var showsRedactStyles: Bool {
        session.selected?.isRedaction ?? (session.tool == .redact)
    }

    private var showsColors: Bool {
        if let selected = session.selected { return !selected.isRedaction }
        return session.tool != nil
    }

    private var tools: some View {
        ViewThatFits(in: .horizontal) {
            toolRow
            ScrollView(.horizontal) { toolRow }
        }
    }

    private var toolRow: some View {
        HStack(spacing: 4) {
            ForEach(EditTool.allCases, id: \.self) { tool in
                Button {
                    // 再点一次当前工具回到浏览状态。
                    session.tool = session.tool == tool ? nil : tool
                } label: {
                    VStack(spacing: 4) {
                        ToolIcon(name: tool.icon)
                        Text(verbatim: tool.title).font(.caption).lineLimit(1).fixedSize()
                    }
                    .padding(.vertical, 4)
                    .frame(minWidth: 56, maxWidth: .infinity, minHeight: 52)
                    .background(session.tool == tool ? Palette.selection : .clear,
                                in: .rect(cornerRadius: 10))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(session.tool == tool ? Palette.onSelection : Color.primary)
                .accessibilityAddTraits(session.tool == tool ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
    }

    private func iconButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel(title)
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.subheadline)
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .overlay { if isOn { Capsule().strokeBorder(Palette.accent, lineWidth: 1.5) } }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOn ? Palette.accent : Color.primary)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var sizeMenu: some View {
        Menu {
            Picker("粗细", selection: Binding(get: { session.currentSize }, set: { session.setSize($0) })) {
                ForEach(MarkSize.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
        } label: {
            Image(systemName: "lineweight").frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel("粗细")
        .accessibilityValue(session.currentSize.title)
    }

    private func swatch(_ color: MarkColor) -> some View {
        let isOn = (session.selected?.color ?? session.color) == color
        return Button {
            session.setColor(color)
        } label: {
            Circle()
                .fill(Color(color.uiColor))
                .stroke(Color(.separator), lineWidth: 1)
                .frame(width: 24, height: 24)
                .padding(4)
                .overlay { if isOn { Circle().stroke(Palette.accent, lineWidth: 2) } }
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 编辑和预览里的操作图标，高度跟着字号走，不顶出底色。
struct ToolIcon: View {
    let name: String
    @ScaledMetric(relativeTo: .title3) private var height = 24.0

    var body: some View {
        Image(systemName: name).font(.title3).frame(height: height)
    }
}
