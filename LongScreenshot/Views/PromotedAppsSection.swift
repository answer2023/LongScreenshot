import SwiftUI

/// “作者的其他 App”。没有可显示的条目时整个区域不出现。
struct PromotedAppsSection: View {
    private let apps = PromotedApps.current

    var body: some View {
        if !apps.isEmpty {
            Section {
                ForEach(apps) { app in
                    if let url = app.url {
                        Link(destination: url) { row(app) }
                            .accessibilityHint(app.accessibilityHint)
                    } else {
                        row(app)
                            .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                Text("作者的其他 App").foregroundStyle(Palette.secondary)
            }
        }
    }

    private func row(_ app: PromotedApp) -> some View {
        HStack(spacing: 12) {
            Image(app.icon)
                .resizable()
                .scaledToFit()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: app.name).foregroundStyle(Color.primary)
                Text(verbatim: app.tagline).font(.footnote).foregroundStyle(Palette.secondary)
                if let status = app.statusLabel {
                    Text(verbatim: status).font(.caption).foregroundStyle(Palette.secondary)
                }
                if app.url == nil {
                    Text("占位").font(.caption).foregroundStyle(Palette.secondary)
                }
            }
        }
    }
}

/// 结果页最下面的一条推荐，关掉后不再出现。
struct ResultPromoCard: View {
    let dismiss: () -> Void
    private let app = PromotedApps.current.first

    var body: some View {
        if let app, let url = app.url {
            HStack(spacing: 12) {
                Link(destination: url) {
                    HStack(spacing: 12) {
                        Image(app.icon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("想留住这一张？可以放进今天的日记。")
                                .font(.subheadline)
                                .foregroundStyle(Color.primary)
                            Text(verbatim: app.name + "，我做的另一个 App。")
                                .font(.footnote)
                                .foregroundStyle(Palette.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(.rect)
                }
                .accessibilityHint(app.accessibilityHint)
                Button("不再显示", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            // 一行里有两个可点的东西，用 borderless 才各管各的。
            .buttonStyle(.borderless)
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 8)
            .background(Palette.card, in: .rect(cornerRadius: 14))
        }
    }
}
