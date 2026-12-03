//
// BackgroundScreenshotMonitor.swift
// DoudizhuCounter (Alpha v0.3.1 - Official Photos.framework screenshot observer during PiP background keepalive)
//
#if canImport(Photos) && canImport(UIKit)
import Combine
import Foundation
import Photos
import UIKit

@MainActor
final class BackgroundScreenshotMonitor: NSObject, ObservableObject {
    @Published private(set) var authorizationStatusText: String = "未请求"
    @Published private(set) var isMonitoring: Bool = false
    @Published private(set) var capturedCount: Int = 0
    @Published private(set) var lastCapturedSummary: String = "尚未监听到新截屏"

    var onNewScreenshot: ((UIImage, String) -> Void)?

    private var watchStartDate: Date = Date()
    private var fetchResult: PHFetchResult<PHAsset>?
    private var processedAssetIds: Set<String> = []
    private var inFlightAssetIds: Set<String> = []
    private var isRegisteredObserver: Bool = false

    override init() {
        super.init()
        refreshAuthorizationLabel(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    private func refreshAuthorizationLabel(_ status: PHAuthorizationStatus) {
        switch status {
        case .authorized:
            authorizationStatusText = "已授权（全部照片）"
        case .limited:
            authorizationStatusText = "已授权（部分照片）"
        case .denied:
            authorizationStatusText = "已拒绝（需在系统设置开启照片读取）"
        case .restricted:
            authorizationStatusText = "受系统限制"
        case .notDetermined:
            authorizationStatusText = "未请求"
        @unknown default:
            authorizationStatusText = "未知状态"
        }
    }

    func startMonitoring() {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        refreshAuthorizationLabel(current)
        if current == .authorized || current == .limited {
            activateObserver()
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshAuthorizationLabel(status)
                if status == .authorized || status == .limited {
                    self.activateObserver()
                } else {
                    self.isMonitoring = false
                    self.lastCapturedSummary = "相册权限未开放，后台截屏自动监听未启用"
                }
            }
        }
    }

    func stopMonitoring() {
        if isRegisteredObserver {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
            isRegisteredObserver = false
        }
        isMonitoring = false
        lastCapturedSummary = "已停止后台系统截屏监听"
    }

    private func activateObserver() {
        watchStartDate = Date().addingTimeInterval(-1.0)
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.fetchLimit = 20
        let initial = PHAsset.fetchAssets(with: options)
        fetchResult = initial
        processedAssetIds.removeAll()
        initial.enumerateObjects { asset, _, _ in
            self.processedAssetIds.insert(asset.localIdentifier)
        }
        if !isRegisteredObserver {
            PHPhotoLibrary.shared().register(self)
            isRegisteredObserver = true
        }
        isMonitoring = true
        lastCapturedSummary = "已就绪：开启 PiP 后游戏内系统截屏将自动入牌"
    }

    /// Fallback heartbeat poll executed every 1s while PiP keeps the process alive in background.
    func pollLatestScreenshotIfNeeded() {
        guard isMonitoring else { return }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.fetchLimit = 8
        let latest = PHAsset.fetchAssets(with: options)
        fetchResult = latest
        inspectFetchResult(latest)
    }

    private func handlePhotoLibraryChange(_ changeInstance: PHChange) {
        guard isMonitoring else { return }
        if let existing = fetchResult, let details = changeInstance.changeDetails(for: existing) {
            fetchResult = details.fetchResultAfterChanges
            for asset in details.insertedObjects {
                inspectSingleAsset(asset)
            }
        } else {
            pollLatestScreenshotIfNeeded()
        }
    }

    private func inspectFetchResult(_ result: PHFetchResult<PHAsset>) {
        result.enumerateObjects { asset, _, _ in
            self.inspectSingleAsset(asset)
        }
    }

    private func inspectSingleAsset(_ asset: PHAsset) {
        let id = asset.localIdentifier
        guard !processedAssetIds.contains(id), !inFlightAssetIds.contains(id) else { return }
        if let created = asset.creationDate, created < watchStartDate {
            processedAssetIds.insert(id)
            return
        }

        let isScreenshotSubtype = asset.mediaSubtypes.contains(.photoScreenshot)
        let aspect = asset.pixelHeight > 0 ? Double(asset.pixelWidth) / Double(asset.pixelHeight) : 0
        let looksLikeLandscapeScreenshot = abs(aspect - (2556.0 / 1179.0)) <= 0.04 && asset.pixelWidth >= 800
        guard isScreenshotSubtype || looksLikeLandscapeScreenshot else {
            processedAssetIds.insert(id)
            return
        }

        inFlightAssetIds.insert(id)
        let reqOptions = PHImageRequestOptions()
        reqOptions.isNetworkAccessAllowed = false
        reqOptions.isSynchronous = false
        reqOptions.deliveryMode = .highQualityFormat

        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: reqOptions) { data, _, _, info in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlightAssetIds.remove(id)
                guard let data, let image = UIImage(data: data) else {
                    if let err = info?[PHImageErrorKey] as? Error {
                        self.lastCapturedSummary = "读取系统截屏失败: \(err.localizedDescription)"
                    }
                    return
                }
                self.processedAssetIds.insert(id)
                self.capturedCount += 1
                self.lastCapturedSummary = "已自动捕获第 \(self.capturedCount) 张系统截屏 (\(asset.pixelWidth)×\(asset.pixelHeight))"
                self.onNewScreenshot?(image, "系统截屏#\(self.capturedCount)")
            }
        }
    }
}

extension BackgroundScreenshotMonitor: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            self?.handlePhotoLibraryChange(changeInstance)
        }
    }
}
#endif
