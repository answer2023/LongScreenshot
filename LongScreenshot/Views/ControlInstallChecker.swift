import Observation
import WidgetKit

/// 控制中心里有没有加上本 App 的按钮。系统只让查、不让代加。
@MainActor
@Observable
final class ControlInstallChecker {
    enum State: Equatable { case unsupported, unknown, added, missing }

    /// 要和控件扩展里的 kind 一致。
    nonisolated static let kind = "com.clearsky.longscreenshot.scroll"

    /// 控件扩展只在 iOS 27 提供。
    static var isAvailable: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }

    private(set) var state: State
    private let installedKinds: @Sendable () async throws -> [String]

    init(isSupported: Bool = ControlInstallChecker.isAvailable,
         installedKinds: @escaping @Sendable () async throws -> [String] = {
             try await ControlCenter.shared.currentControls().map(\.kind)
         }) {
        state = isSupported ? .unknown : .unsupported
        self.installedKinds = installedKinds
    }

    func refresh() async {
        guard state != .unsupported else { return }
        do {
            state = try await installedKinds().contains(Self.kind) ? .added : .missing
        } catch {
            state = .unknown
        }
    }
}
