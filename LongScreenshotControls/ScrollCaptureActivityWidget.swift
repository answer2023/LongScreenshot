import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 27.0, *)
struct ScrollCaptureActivityWidget: Widget {
    /// 点活动打开 App，有刚完成的结果就进预览。
    private static let openURL = URL(string: "longscreenshot://result")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ScrollActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.and.down.text.horizontal").accessibilityHidden(true)
                    Text(verbatim: AppName.text)
                }
                .font(.footnote)
                .foregroundStyle(Palette.secondary)
                detail(context, warning: Palette.warning).font(.headline)
                stopButton(context, tint: Palette.button)
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            // 锁屏上最高 160，超出会被系统裁掉停止按钮。
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .activityBackgroundTint(Palette.card)
            .activitySystemActionForegroundColor(Palette.accent)
            .widgetURL(Self.openURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        icon(context)
                        Text(verbatim: AppName.text)
                    }
                    .font(.subheadline)
                    .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(verbatim: context.isStale ? "已结束"
                        : context.state.step == .capturing ? context.state.screens : context.state.compactText)
                        .font(.subheadline)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        detail(context, warning: Palette.islandWarning).font(.subheadline)
                        stopButton(context, tint: Palette.islandButton)
                    }
                }
            } compactLeading: {
                icon(context)
            } compactTrailing: {
                Text(verbatim: context.isStale ? "已结束" : context.state.compactText)
                    .monospacedDigit()
                    .foregroundStyle(needsSlowDown(context) ? Palette.islandWarning : Color.primary)
            } minimal: {
                icon(context)
            }
            .widgetURL(Self.openURL)
        }
    }

    /// 灵动岛里的图标。
    private func icon(_ context: ActivityViewContext<ScrollActivityAttributes>) -> some View {
        Image(systemName: "arrow.up.and.down.text.horizontal")
            .foregroundStyle(needsSlowDown(context) ? Palette.islandWarning : Palette.islandAccent)
    }

    private func detail(_ context: ActivityViewContext<ScrollActivityAttributes>, warning: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if needsSlowDown(context) {
                Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            }
            Text(verbatim: context.isStale ? "这次长截图已经结束" : context.state.detailText)
                // 有停止按钮时只占一行，放不下就缩小。
                .lineLimit(context.state.step == .capturing ? 1 : 3)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(needsSlowDown(context) ? warning : Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func needsSlowDown(_ context: ActivityViewContext<ScrollActivityAttributes>) -> Bool {
        context.state.needsSlowDown && !context.isStale
    }

    @ViewBuilder private func stopButton(_ context: ActivityViewContext<ScrollActivityAttributes>,
                                         tint: Color) -> some View {
        if context.state.step == .capturing, !context.isStale {
            Button(intent: StopScrollCaptureIntent()) {
                Label("停止并保存", systemImage: "stop.fill")
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
        }
    }
}
