import Flutter
import UIKit
import AlbumPicker
import AlbumPickerCore
import Photos
import AVFoundation

/// 桥接腾讯相册，并将选择资料和本地导出进度回传给 Flutter。
class AlbumPickerHandler: NSObject {
    fileprivate weak var registrar: FlutterPluginRegistrar?
    private var eventSink: ((Any) -> Void)?
    private var pendingResult: FlutterResult?
    private var delegateProxies: [String: AlbumPickerDelegateProxy] = [:]

    /// Supports both traditional AppDelegate.window and UIScene lifecycle.
    fileprivate var viewController: UIViewController? {
        var rootVC: UIViewController?
        if #available(iOS 15.0, *) {
            for scene in UIApplication.shared.connectedScenes {
                if let windowScene = scene as? UIWindowScene,
                   let keyWindow = windowScene.keyWindow {
                    rootVC = keyWindow.rootViewController
                    break
                }
            }
        }
        if rootVC == nil {
            for scene in UIApplication.shared.connectedScenes {
                if let windowScene = scene as? UIWindowScene,
                   let window = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first {
                    rootVC = window.rootViewController
                    break
                }
            }
        }
        if rootVC == nil {
            rootVC = UIApplication.shared.delegate?.window??.rootViewController
        }
        guard var topVC = rootVC else { return nil }
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        return topVC
    }

    init(registrar: FlutterPluginRegistrar?, eventSink: @escaping (Any) -> Void) {
        self.registrar = registrar
        self.eventSink = eventSink
        super.init()
    }

    // MARK: - Public Entry

    /// 直接打开相册预览使用的原生编辑器，取消时返回空结果。
    func handleEditImage(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let path = args["imagePath"] as? String,
              path.hasPrefix("/"),
              let image = UIImage(contentsOfFile: path) else {
            result(FlutterError(code: "ALBUM_EDIT_INPUT", message: "无法读取图片", details: nil))
            return
        }
        guard let presenter = viewController, !(presenter is AlbumImageEditController) else {
            result(FlutterError(code: "ALBUM_EDIT_UNAVAILABLE", message: "无法打开图片编辑", details: nil))
            return
        }
        let controller = AlbumImageEditController(image: image, result: result)
        controller.modalPresentationStyle = .fullScreen
        presenter.present(controller, animated: true)
    }

    /// 读取本次入口的相册和导出选项，已有选择会话先完成清理。
    func handlePickMedia(call: FlutterMethodCall, result: @escaping FlutterResult) {
        print("[AlbumPickerHandler] handlePickMedia called")

        completePreviousSessionIfNeeded()

        guard let args = call.arguments as? [String: Any] else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            return
        }

        pendingResult = result

        let config = buildConfig(from: args)
        let theme = buildTheme(from: args)
        let sessionId = args["sessionId"] as? String ?? ""

        print("[AlbumPickerHandler] Config - style: \(config.style),"
              + " mediaFilter: \(config.mediaFilter),"
              + " maxCount: \(config.maxSelectionCount ?? 0),"
              + " gridCount: \(config.itemsPerRow ?? 0),"
              + " sessionId: \(sessionId)")

        presentAlbumPicker(config: config, theme: theme, sessionId: sessionId,
                           includeSourceMetadata: args["includeSourceMetadata"] as? Bool == true,
                           cameraPrompt: args["cameraPermissionPrompt"] as? [String: String])
    }

    // MARK: - Argument Parsing

    /// 在初始化选择器前解析 PhotoKit 类型，仅在省略新参数时兼容旧开关。
    private func parseInitialAlbumSubtype(from args: [String: Any]) -> PHAssetCollectionSubtype? {
        switch args["iosInitialAlbum"] {
        case let name as String where name == "smartAlbumRecentlyAdded":
            return .smartAlbumRecentlyAdded
        case nil:
            return (args["preferRecentAlbum"] as? Bool == true) ? .smartAlbumRecentlyAdded : nil
        default:
            // 无法识别的类型由 SDK 决定默认相册。
            return nil
        }
    }

    /// 将平台通道参数转换为选择器配置，缺省项继续使用选择器默认值。
    private func buildConfig(from args: [String: Any]) -> AlbumPickerConfig {
        var config = AlbumPickerConfig()
        config.initialAlbumSubtype = parseInitialAlbumSubtype(from: args)

        if let pickModeInt = args["pickMode"] as? Int {
            switch pickModeInt {
            case 0:  config.mediaFilter = .imageOnly
            case 1:  config.mediaFilter = .videoOnly
            default: config.mediaFilter = .imageAndVideo
            }
        }
        if let styleInt = args["style"] as? Int {
            config.style = (styleInt == 1) ? .likeWhatsApp : .likeWeChat
        }
        if let maxCount = args["maxCount"] as? Int {
            config.maxSelectionCount = maxCount
        }
        if let gridCount = args["gridCount"] as? Int {
            config.itemsPerRow = gridCount
        }
        if let showsCameraItem = args["showsCameraItem"] as? Bool {
            config.showsCameraItem = showsCameraItem
        }
        if let language = parseLanguage(args["language"] as? Int) {
            config.language = language
        }
        if let compressQualityInt = args["compressQuality"] as? Int {
            config.compressQuality = (compressQualityInt == 1) ? .high : .standard
        }
        if let maxVideoDuration = args["maxVideoDurationInSeconds"] as? Int {
            config.maxVideoDurationInSeconds = maxVideoDuration
        }
        if let maxOutputFileSize = args["maxOutputFileSizeInMB"] as? Int {
            config.maxOutputFileSizeInMB = maxOutputFileSize
        }
        config.originalPreflightLimitBytes = (args["originalPreflightLimitBytes"] as? NSNumber)?.int64Value

        return config
    }

    private func buildTheme(from args: [String: Any]) -> AlbumPickerTheme {
        return AlbumPickerTheme(
            currentPrimaryColor: parseColor(args["primaryColor"] as? String),
            backgroundColor: parseColor(args["backgroundColor"] as? String),
            backgroundColorSecondary: parseColor(args["backgroundColorSecondary"] as? String),
            textColor: parseColor(args["textColor"] as? String),
            textColorSecondary: parseColor(args["textColorSecondary"] as? String),
            confirmButtonIcon: loadFlutterAssetImage(args["confirmButtonIconAsset"] as? String),
            bigFontSize: (args["bigFontSize"] as? Double).map { CGFloat($0) },
            normalFontSize: (args["normalFontSize"] as? Double).map { CGFloat($0) },
            smallFontSize: (args["smallFontSize"] as? Double).map { CGFloat($0) },
            bigRadius: (args["bigRadius"] as? Double).map { CGFloat($0) },
            normalRadius: (args["normalRadius"] as? Double).map { CGFloat($0) },
            smallRadius: (args["smallRadius"] as? Double).map { CGFloat($0) }
        )
    }

    // MARK: - Presentation

    /// 在主线程初始化带本次相册配置的选择器，再呈现全屏宿主。
    private func presentAlbumPicker(config: AlbumPickerConfig, theme: AlbumPickerTheme, sessionId: String,
                                    includeSourceMetadata: Bool, cameraPrompt: [String: String]?) {
        print("[AlbumPickerHandler] presentAlbumPicker sessionId=\(sessionId)")
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let viewController = self.viewController else {
                self?.completeWithError(code: "NO_VIEW_CONTROLLER", message: "No view controller available")
                return
            }

            if Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") == nil {
                let alert = UIAlertController(
                    title: "Configuration Error",
                    message: "NSPhotoLibraryUsageDescription is not declared in Info.plist. Please add this key with a usage description to access the photo library.",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                viewController.present(alert, animated: true)
                self.completeWithError(code: "MISSING_PERMISSION_DESCRIPTION",
                                       message: "NSPhotoLibraryUsageDescription is not declared in Info.plist")
                return
            }

            let albumPickerView = AlbumPickerView()

            let proxy = AlbumPickerDelegateProxy(
                sessionId: sessionId,
                handler: self,
                includeSourceMetadata: includeSourceMetadata
            )
            self.delegateProxies[sessionId] = proxy
            albumPickerView.delegate = proxy

            var pickerConfig = config
            if config.showsCameraItem, let cameraPrompt {
                let cameraPermission = AlbumCameraPermission(prompt: cameraPrompt)
                pickerConfig.authorizeCamera = cameraPermission.request(from:onGranted:)
            }
            albumPickerView.initialize(config: pickerConfig, theme: theme)
            let hostVC = AlbumPickerHostViewController(albumPickerView: albumPickerView)
            hostVC.modalPresentationStyle = .fullScreen
            viewController.present(hostVC, animated: true)
        }
    }

    // MARK: - Session Lifecycle

    private func completePreviousSessionIfNeeded() {
        guard let oldResult = pendingResult else { return }
        print("[AlbumPickerHandler] Completing previous pending result before starting new session")
        oldResult(nil)
        pendingResult = nil
    }

    fileprivate func completeSession(sessionId: String) {
        delegateProxies.removeValue(forKey: sessionId)
        let resultToComplete = pendingResult
        pendingResult = nil
        DispatchQueue.main.async {
            resultToComplete?(nil)
        }
    }

    private func completeWithError(code: String, message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.pendingResult?(FlutterError(code: code, message: message, details: nil))
            self?.pendingResult = nil
        }
    }

    // MARK: - Event Sending

    fileprivate func sendEvent(_ event: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            self?.eventSink?(event)
        }
    }

    /// 确认和导出事件共用 Flutter 相册结果格式，视频时长统一使用毫秒。
    fileprivate func buildMediaDataDict(albumMedia: AlbumMedia) -> [String: Any] {
        let mediaPath = albumMedia.mediaPath ?? ""
        let mediaTypeInt = (albumMedia.mediaType == .video) ? 1 : 0
        let fileExtension = mediaPath.isEmpty ? "" : (mediaPath as NSString).pathExtension.lowercased()

        // 确认阶段可能还没有本地文件，导出后再回传沙盒文件大小。
        var fileSize: Int64 = 0
        if !mediaPath.isEmpty,
           let attributes = try? FileManager.default.attributesOfItem(atPath: mediaPath),
           let size = attributes[.size] as? Int64 {
            fileSize = size
        }

        // 相册素材优先保留 PhotoKit 的小数秒，相机素材沿用原生相册返回的秒数。
        let durationSeconds = albumMedia.asset?.duration ?? Double(albumMedia.duration)
        let durationMs = albumMedia.mediaType == .video && durationSeconds > 0
            ? (Int(exactly: (durationSeconds * 1000).rounded()) ?? 0)
            : 0

        var dict: [String: Any] = [
            "id": Int(albumMedia.id),
            "uri": albumMedia.asset?.localIdentifier ?? "",
            "mediaType": mediaTypeInt,
            "mediaPath": mediaPath,
            "fileExtension": fileExtension,
            "fileSize": fileSize,
            "duration": durationMs,
            "isOriginal": albumMedia.isOriginal,
        ]
        if let thumbnail = albumMedia.videoThumbnailPath {
            dict["videoThumbnailPath"] = thumbnail
        }
        return dict
    }

    // MARK: - Thumbnail Generation

    fileprivate func generateThumbnailForMedia(_ media: AlbumMedia) -> String? {
        if let mediaPath = media.mediaPath, !mediaPath.isEmpty {
            let result: String?
            if media.mediaType == .video {
                result = generateThumbnailFromVideoFile(at: mediaPath)
            } else {
                result = generateThumbnailFromImageFile(at: mediaPath)
            }
            if result != nil { return result }
        }

        if let asset = media.asset {
            if let path = generateThumbnailFromAsset(asset) {
                return path
            }
        }

        return nil
    }

    private func generateThumbnailFromImageFile(at path: String) -> String? {
        guard let image = UIImage(contentsOfFile: path) else { return nil }
        let thumbnailImage = scaledImage(image, maxEdge: 540)
        guard let data = thumbnailImage.jpegData(compressionQuality: 0.8) else { return nil }
        return saveThumbnailToCache(data: data, identifier: "\(path.hashValue)")
    }

    private func generateThumbnailFromVideoFile(at path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        let asset = AVAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 540, height: 540)

        let time = CMTime(seconds: 0, preferredTimescale: 600)
        guard let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
        let image = UIImage(cgImage: cgImage)
        guard let data = image.jpegData(compressionQuality: 0.8) else { return nil }
        return saveThumbnailToCache(data: data, identifier: "\(path.hashValue)")
    }

    private func generateThumbnailFromAsset(_ asset: PHAsset) -> String? {
        let semaphore = DispatchSemaphore(value: 0)
        var resultPath: String?

        let targetSize = CGSize(width: 540, height: 540)
        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast

        PHImageManager.default().requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFit,
            options: options
        ) { [weak self] image, _ in
            defer { semaphore.signal() }
            guard let self = self,
                  let image = image,
                  let data = image.jpegData(compressionQuality: 0.8) else { return }
            resultPath = self.saveThumbnailToCache(data: data, identifier: "\(asset.localIdentifier.hashValue)")
        }

        semaphore.wait()
        return resultPath
    }

    private func scaledImage(_ image: UIImage, maxEdge: CGFloat) -> UIImage {
        let size = image.size
        let maxDimension = max(size.width, size.height)
        guard maxDimension > maxEdge else { return image }

        let scale = maxEdge / maxDimension
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        UIGraphicsBeginImageContextWithOptions(newSize, true, 1.0)
        image.draw(in: CGRect(origin: .zero, size: newSize))
        let scaledImage = UIGraphicsGetImageFromCurrentImageContext() ?? image
        UIGraphicsEndImageContext()
        return scaledImage
    }

    private func saveThumbnailToCache(data: Data, identifier: String) -> String? {
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("album_picker_thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let fileName = "\(identifier)_\(Int(Date().timeIntervalSince1970 * 1000))_thumb.jpg"
        let filePath = cacheDir.appendingPathComponent(fileName)

        do {
            try data.write(to: filePath)
            return filePath.path
        } catch {
            print("[AlbumPickerHandler] Failed to save thumbnail: \(error)")
            return nil
        }
    }

    // MARK: - Utilities

    private func parseLanguage(_ value: Int?) -> AlbumPickerLanguage? {
        guard let value = value else { return nil }
        switch value {
        case 0: return .system
        case 1: return .en
        case 2: return .zhHans
        case 3: return .zhHant
        case 4: return .ar
        default: return nil
        }
    }

    private func parseColor(_ colorStr: String?) -> UIColor? {
        guard let colorStr = colorStr, !colorStr.isEmpty else { return nil }

        var hex = colorStr
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "0X", with: "")
            .replacingOccurrences(of: "#", with: "")

        if hex.count == 8 {
            hex = String(hex.dropFirst(2))
        }

        guard hex.count == 6, let rgbValue = UInt64(hex, radix: 16) else {
            print("[AlbumPickerHandler] Failed to parse color: \(colorStr)")
            return nil
        }

        return UIColor(
            red: CGFloat((rgbValue >> 16) & 0xFF) / 255.0,
            green: CGFloat((rgbValue >> 8) & 0xFF) / 255.0,
            blue: CGFloat(rgbValue & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    private func loadFlutterAssetImage(_ assetPath: String?) -> UIImage? {
        guard let assetPath = assetPath, !assetPath.isEmpty,
              let registrar = self.registrar else { return nil }
        let key = registrar.lookupKey(forAsset: assetPath)
        guard let path = Bundle.main.path(forResource: key, ofType: nil) else { return nil }
        return UIImage(contentsOfFile: path)
    }
}

// MARK: - AlbumPickerDelegateProxy

/// 保持单次相册确认与导出事件的先后顺序。
class AlbumPickerDelegateProxy: NSObject, AlbumPickerDelegate {
    let sessionId: String
    private weak var handler: AlbumPickerHandler?
    private let serialQueue: DispatchQueue
    /// 只有聊天分流需要查询原件，其他入口沿用原有回调。
    private let includeSourceMetadata: Bool

    init(sessionId: String, handler: AlbumPickerHandler, includeSourceMetadata: Bool) {
        self.sessionId = sessionId
        self.handler = handler
        self.serialQueue = DispatchQueue(label: "com.albumpicker.event-queue.\(sessionId)", qos: .userInitiated)
        self.includeSourceMetadata = includeSourceMetadata
        super.init()
    }

    /// 并行读取本地照片资料；云端原件或超时不阻塞相册导出。
    private func sourceMetadata(_ media: [AlbumMedia]) -> [UInt64: [String: Any]] {
        let group = DispatchGroup()
        let lock = NSLock()
        var metadata: [UInt64: [String: Any]] = [:]
        for item in media {
            guard let asset = item.asset else { continue }
            let id = item.id
            if let name = PHAssetResource.assetResources(for: asset).first?.originalFilename {
                lock.lock()
                metadata[id, default: [:]]["sourceFileName"] = name
                lock.unlock()
            }
            let options = PHContentEditingInputRequestOptions()
            options.isNetworkAccessAllowed = false
            group.enter()
            asset.requestContentEditingInput(with: options) { input, _ in
                defer { group.leave() }
                let url = input?.fullSizeImageURL ?? (input?.audiovisualAsset as? AVURLAsset)?.url
                guard let url = url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                    return
                }
                lock.lock()
                metadata[id, default: [:]]["sourceFileSize"] = size
                lock.unlock()
            }
        }
        // 等待时间只影响确认事件，资料未就绪时由导出文件大小兜底。
        _ = group.wait(timeout: .now() + .milliseconds(500))
        lock.lock()
        defer { lock.unlock() }
        return metadata
    }

    /// 读取选择器确认时记录的原图状态，并在导出前回传分流所需的资料。
    func onPickConfirm(pickedAlbumMedias: [AlbumMedia], textMessage: String?) {
        print("[AlbumPickerHandler] onPickConfirm: \(pickedAlbumMedias.count) items, sessionId=\(sessionId)")

        DispatchQueue.main.async { [weak handler] in
            handler?.viewController?.dismiss(animated: true)
        }

        serialQueue.async { [weak self] in
            guard let self = self else { return }

            let source = self.includeSourceMetadata
                ? self.sourceMetadata(pickedAlbumMedias.filter(\.isOriginal))
                : [:]
            // 先回传分流依据，封面准备随后仍在同一队列完成。
            var event: [String: Any] = [
                "type": "onPickConfirm",
                "sessionId": self.sessionId,
                "pickedAlbumMedias": pickedAlbumMedias.map { media in
                    let data = self.handler?.buildMediaDataDict(albumMedia: media) ?? [:]
                    return data.merging(source[media.id] ?? [:]) { current, _ in current }
                },
            ]
            if let textMessage = textMessage {
                event["textMessage"] = textMessage
            }
            print("[AlbumPickerHandler] onPickConfirm dispatching to Flutter, sessionId=\(self.sessionId)")
            self.handler?.sendEvent(event)

            for media in pickedAlbumMedias {
                guard media.videoThumbnailPath == nil else { continue }
                if let path = self.handler?.generateThumbnailForMedia(media) {
                    media.videoThumbnailPath = path
                }
            }

            if pickedAlbumMedias.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.handler?.completeSession(sessionId: self.sessionId)
                }
            }
        }
    }

    func onMediaProcessing(albumMedia: AlbumMedia, progress: Float, error: Bool) {
        print("[AlbumPickerHandler] onMediaProcessing:"
              + " progress=\(progress),"
              + " error=\(error),"
              + " path=\(albumMedia.mediaPath ?? "nil"),"
              + " sessionId=\(sessionId)")

        serialQueue.async { [weak self] in
            guard let self = self else { return }
            self.handler?.sendEvent([
                "type": "onMediaProcessing",
                "sessionId": self.sessionId,
                "data": self.handler?.buildMediaDataDict(albumMedia: albumMedia) ?? [:],
                "progress": Double(progress),
                "error": error,
            ])
        }
    }

    func onMediaProcessed() {
        print("[AlbumPickerHandler] onMediaProcessed, sessionId=\(sessionId)")

        serialQueue.async { [weak self] in
            guard let self = self else { return }
            self.handler?.sendEvent([
                "type": "onMediaProcessed",
                "sessionId": self.sessionId,
            ])
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.handler?.completeSession(sessionId: self.sessionId)
            }
        }
    }

    func onCancel() {
        print("[AlbumPickerHandler] onCancel, sessionId=\(sessionId)")
        handler?.sendEvent([
            "type": "onCancel",
            "sessionId": sessionId,
        ])

        DispatchQueue.main.async { [weak handler] in
            handler?.viewController?.dismiss(animated: true)
        }
        handler?.completeSession(sessionId: sessionId)
    }
}

// MARK: - AlbumPickerHostViewController

/// 全屏承载已按入口参数初始化的原生相册选择器。
/// 全屏承载腾讯相册，保留当前 Flutter 路由和聊天草稿。
private class AlbumPickerHostViewController: UIViewController {
    private let albumPickerView: AlbumPickerView

    init(albumPickerView: AlbumPickerView) {
        self.albumPickerView = albumPickerView
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.addSubview(albumPickerView)
        albumPickerView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            albumPickerView.topAnchor.constraint(equalTo: view.topAnchor),
            albumPickerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            albumPickerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            albumPickerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

}


/// 全屏承载腾讯相册编辑视图，并在关闭后把独立副本的路径回传给 Flutter。
private final class AlbumImageEditController: UIViewController, ImageEditDelegate {
    private let image: UIImage
    private let brushPalette = AlbumPreviewBrushPalette()
    private let textPalette = AlbumPreviewTextPalette()

    /// 关闭或完成时消费一次，避免系统退出和 SDK 回调重复提交。
    private var result: FlutterResult?

    init(image: UIImage, result: @escaping FlutterResult) {
        self.image = image
        self.result = result
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func loadView() {
        let editor = ImageEditView(sourceImage: image)
        editor.editDelegate = self
        view = editor
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self, selector: #selector(textDidBegin(_:)), name: UITextView.textDidBeginEditingNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(textDidEnd(_:)), name: UITextView.textDidEndEditingNotification, object: nil
        )
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        brushPalette.apply(to: view)
        textPalette.apply(to: view)
    }

    /// 键盘可能在编辑器完成布局后取得焦点，此时也需配置同一文字面板。
    @objc private func textDidBegin(_ notification: Notification) {
        guard let input = notification.object as? UITextView, input.isDescendant(of: view) else { return }
        textPalette.apply(to: view)
    }

    /// SDK 结束编辑后才收起面板，待它更新显隐再释放本次选色状态。
    @objc private func textDidEnd(_ notification: Notification) {
        guard let input = notification.object as? UITextView, input.isDescendant(of: view) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.textPalette.apply(to: self.view)
        }
    }

    override var prefersStatusBarHidden: Bool { true }

    func imageEditView(_ editView: ImageEditView, didCompleteWithImage editedImage: UIImage) {
        guard result != nil else { return }
        // 相册组件导出独立的缓存副本，原消息路径不交给写入接口。
        let path = AlbumPickerStore.saveImageToCache(editedImage)
        if let path = path {
            complete(path)
        } else {
            complete(FlutterError(code: "ALBUM_EDIT_OUTPUT", message: "无法导出编辑图片", details: nil))
        }
    }

    func imageEditViewDidCancel(_ editView: ImageEditView) {
        complete(nil)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed {
            let callback = result
            result = nil
            callback?(nil)
        }
    }

    /// 先关闭原生界面，再允许 Flutter 恢复搜索预览的全屏状态。
    private func complete(_ value: Any?) {
        guard let callback = result else { return }
        result = nil
        dismiss(animated: true) { callback(value) }
    }
}

/// 适配独立预览的 AlbumPickerCore 1.0.8 文字面板，保留 SDK 的文字图层和手势。
@MainActor
private final class AlbumPreviewTextPalette {
    /// 文字面板有独立的色块入口，与同时存在的画笔色板区分。
    private let selectColor = NSSelectorFromString("colorTapped:")
    private weak var activeInput: UITextView?
    private weak var redSwatch: UIView?

    /// 只在可见文字面板重排原有色块，使用原回调使选中色同步到导出结果。
    func apply(to editor: UIView) {
        guard let panel = editor.subviews.last(where: {
                  !$0.isHidden && $0.alpha > 0 && $0.responds(to: selectColor)
              }),
              let input = panel.subviews.compactMap({ $0 as? UITextView }).first
        else {
            activeInput = nil
            return
        }
        input.tintColor = .systemBlue
        input.accessibilityIdentifier = "atomic.album.editor.text.input"

        // 色块 tag 仍指向 SDK 的原始色号，交换显示顺序时保留手势和选中约束。
        guard let scroll = panel.subviews.compactMap({ $0 as? UIScrollView }).first(where: { $0 !== input }),
              let row = scroll.subviews.compactMap({ $0 as? UIStackView }).first
        else { return }
        let swatches = row.arrangedSubviews
        let red = redSwatch?.superview === row
            ? redSwatch
            : swatches.first { isRed($0.backgroundColor) || $0.subviews.contains { isRed($0.backgroundColor) } }
        guard let red,
              Set(swatches.map(\.tag)).count == swatches.count,
              swatches.allSatisfy({ $0.gestureRecognizers?.contains { $0 is UITapGestureRecognizer } == true }),
              let tap = red.gestureRecognizers?.compactMap({ $0 as? UITapGestureRecognizer }).first
        else { return }
        redSwatch = red
        red.accessibilityIdentifier = "atomic.album.editor.text.color.red"
        if swatches.first !== red {
            row.removeArrangedSubview(red)
            row.insertArrangedSubview(red, at: 0)
            scroll.setContentOffset(CGPoint(x: -scroll.adjustedContentInset.left, y: scroll.contentOffset.y),
                                    animated: false)
        }
        // SDK 在键盘取得焦点前会填回历史文字及颜色，只对空白新图层选择红色。
        if input.isFirstResponder && activeInput !== input {
            activeInput = input
            if input.text.isEmpty {
                _ = panel.perform(selectColor, with: tap)
            }
        }
    }

    /// 兼容 SDK 色值的红色深浅，排除橙色和洋红。
    private func isRed(_ color: UIColor?) -> Bool {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        return color?.getRed(&red, green: &green, blue: &blue, alpha: &alpha) == true &&
            alpha > 0.5 && red > 0.7 && green < red * 0.42 && blue < red * 0.42
    }
}

/// 在独立预览重排 AlbumPickerCore 1.0.8 的现有画笔色块，并通过原有回调选择颜色。
@MainActor
private final class AlbumPreviewBrushPalette: NSObject {
    /// SDK 的色块点击入口同时更新选中态与实际笔迹。
    private let selectColor = NSSelectorFromString("onColorTapped:")
    /// 一次编辑可能重建工具栏，后续继续使用手动选中的原始色号。
    private var selectedTag: Int?
    private weak var palette: UIStackView?

    /// 确认工具栏和色块结构符合当前 SDK 后，首次布局时同步色序及笔迹。
    func apply(to editor: UIView) {
        guard let toolbar = editor.subviews.reversed().first(where: { $0.responds(to: selectColor) }),
              let scroller = toolbar.subviews.compactMap({ $0 as? UIScrollView }).first,
              let row = scroller.subviews.compactMap({ $0 as? UIStackView }).first,
              row !== palette else { return }

        let swatches = row.arrangedSubviews
        guard swatches.count > 2,
              swatches.enumerated().allSatisfy({ $0.offset == $0.element.tag }),
              let red = swatches.first(where: { $0.subviews.first?.backgroundColor == .red })
        else { return }
        let taps = swatches.compactMap { $0.gestureRecognizers?.first as? UITapGestureRecognizer }
        guard taps.count == swatches.count else { return }

        // SDK 使用原始 tag 查找颜色。只移动色块，不修改 tag 或替换手势。
        palette = row
        if swatches.first !== red {
            row.removeArrangedSubview(red)
            row.insertArrangedSubview(red, at: 0)
        }
        // 保留 SDK 的点击处理，同时记住手动选色供工具栏重建时恢复。
        for tap in taps {
            tap.addTarget(self, action: #selector(rememberColor(_:)))
        }
        let tag = selectedTag ?? red.tag
        let selectedTap = taps.first { $0.view?.tag == tag } ?? taps[red.tag]
        _ = toolbar.perform(selectColor, with: selectedTap)
    }

    @objc private func rememberColor(_ tap: UITapGestureRecognizer) {
        selectedTag = tap.view?.tag
    }
}
