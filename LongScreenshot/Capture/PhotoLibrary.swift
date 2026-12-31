import Photos
import Synchronization

/// 存进相册，和删掉相册里的原图。
enum PhotoLibrary {
    enum Deletion: Equatable, Sendable {
        case deleted, cancelled, denied
        /// 用户只允许了部分照片，要删的不在里面。
        case limited
        case failed(String)
    }

    /// 只需要“添加照片”权限。返回新照片在相册里的编号，和 urls 一一对应，拿不到的是 nil。
    static func add(_ urls: [URL]) async throws -> [String?] {
        let ids = Mutex<[String?]>([])
        try await PHPhotoLibrary.shared().performChanges {
            let new = urls.map { url in
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: url, options: nil)
                return request.placeholderForCreatedAsset?.localIdentifier
            }
            ids.withLock { $0 = new }
        }
        return ids.withLock { $0 }
    }

    /// 需要读写权限，没问过就先问。系统还会再让用户确认一次。
    static func delete(_ ids: [String]) async -> Deletion {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return .denied }
        let found = assets(ids).count
        if let early = outcome(found: found, wanted: Set(ids).count, isLimited: status == .limited) { return early }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets(ids))
            }
            return .deleted
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return .cancelled
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// 连“已隐藏”相簿一起找，不然会把还在的图当成删过了。
    private static func assets(_ ids: [String]) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        return PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
    }

    /// 不用再动相册就能定下的结果，nil 表示照常去删。
    static func outcome(found: Int, wanted: Int, isLimited: Bool) -> Deletion? {
        // 看不全时一张都不删，免得以为都删掉了。
        if isLimited, found < wanted { return .limited }
        // 能看到全部照片却找不到，说明已经删过了。
        return found == 0 ? .deleted : nil
    }
}
