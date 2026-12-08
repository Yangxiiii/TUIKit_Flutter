import AVFoundation
import Flutter
import UIKit

/// TencentChatUikitPlugin
///
/// Hosts the chat-business native handlers that previously lived in
/// AtomicXPlugin. Module/handler ownership matches the Dart-side migration:
///   audio_player, audio_recoder, file_picker, video_player, video_recorder.
///
/// 托管之前在 AtomicXPlugin 中的聊天业务原生处理程序。模块/处理程序的归属与 Dart
/// 端迁移一致：audio_player、audio_recoder、file_picker、video_player、video_recorder。
public class TencentChatUikitPlugin: NSObject, FlutterPlugin {
  private var videoRecorder: AtomicVideoRecorderPlugin?
  private var audioRecorder: AtomicAudioRecorderPlugin?
  private var audioPlayer: AtomicAudioPlayerPlugin?
  private var filePicker: AtomicFilePickerPlugin?
  private var videoPlayer: AtomicVideoPlayerPlugin?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "tencent_chat_uikit",
      binaryMessenger: registrar.messenger()
    )
    let instance = TencentChatUikitPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    let videoFrameChannel = FlutterMethodChannel(
      name: "tencent_chat_uikit/video_frame",
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: videoFrameChannel)

    instance.videoRecorder = AtomicVideoRecorderPlugin(registrar: registrar)
    instance.audioRecorder = AtomicAudioRecorderPlugin(registrar: registrar)
    instance.audioPlayer = AtomicAudioPlayerPlugin(registrar: registrar)
    instance.filePicker = AtomicFilePickerPlugin(registrar: registrar)
    instance.videoPlayer = AtomicVideoPlayerPlugin.register(with: registrar) as? AtomicVideoPlayerPlugin
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getPlatformVersion":
      result("iOS " + UIDevice.current.systemVersion)
    case "readFirstFrame":
      readRemoteVideoFrame(call.arguments as? String, result: result)
    case "readVideoMetadata":
      readRemoteVideoMetadata(call.arguments as? String, result: result)
    case "canPlayLocalVideo":
      guard let path = call.arguments as? String, !path.isEmpty else {
        result(false)
        return
      }
      checkLocalVideo(path, result: result)
    case "writeMessageClipboard":
      guard let args = call.arguments as? [String: String],
            let text = args["text"], let token = args["token"] else {
        result(FlutterError(code: "INVALID_ARGUMENT", message: nil, details: nil))
        return
      }
      // 同一个条目提供公开文字和随机身份，其他应用读取到的文字不会包含格式。
      UIPasteboard.general.items = [[
        "public.utf8-plain-text": text,
        "com.tencent.cloud.tuichatkit.clip-token": Data(token.utf8),
      ]]
      result(nil)
    case "readMessageClipboardToken":
      let data = UIPasteboard.general.data(forPasteboardType: "com.tencent.cloud.tuichatkit.clip-token")
      result(data.flatMap { String(data: $0, encoding: .utf8) })
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// 原生异步读取 HTTP(S) 视频首帧，并在主线程向 Flutter 返回缩小后的 JPEG。
  private func readRemoteVideoFrame(_ source: String?, result: @escaping FlutterResult) {
    guard let url = remoteVideoURL(source) else {
      result(nil)
      return
    }
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 512, height: 512)
    generator.requestedTimeToleranceBefore = .zero
    generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: .zero)]) {
      [generator] _, frame, _, status, _ in
      // 持有生成器直到回调完成，避免异步取帧提前取消。
      let data = withExtendedLifetime(generator) {
        status == .succeeded ? frame.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.85) } : nil
      }
      DispatchQueue.main.async {
        result(data.map { FlutterStandardTypedData(bytes: $0) })
      }
    }
  }

  /// 异步读取粘贴视频的实际显示尺寸和毫秒时长，主线程回传 Flutter。
  private func readRemoteVideoMetadata(_ source: String?, result: @escaping FlutterResult) {
    guard let url = remoteVideoURL(source) else {
      result(nil)
      return
    }
    let asset = AVURLAsset(url: url)
    asset.loadValuesAsynchronously(forKeys: ["tracks", "duration"]) {
      var metadata: [String: Int] = [:]
      // 使用视频轨的显示变换，竖屏视频不能沿用未旋转的编码宽高。
      if asset.statusOfValue(forKey: "tracks", error: nil) == .loaded,
         let track = asset.tracks(withMediaType: .video).first {
        let size = track.naturalSize.applying(track.preferredTransform)
        if let width = Int(exactly: abs(size.width).rounded()), width > 0,
           let height = Int(exactly: abs(size.height).rounded()), height > 0 {
          metadata["width"] = width
          metadata["height"] = height
        }
      }
      if asset.statusOfValue(forKey: "duration", error: nil) == .loaded,
         let durationMs = Int(exactly: (CMTimeGetSeconds(asset.duration) * 1000).rounded()),
         durationMs > 0 {
        metadata["durationMs"] = durationMs
      }
      DispatchQueue.main.async { result(metadata) }
    }
  }

  /// 首帧和视频信息读取共用地址校验，完整保留查询参数。
  private func remoteVideoURL(_ source: String?) -> URL? {
    guard let source = source, let url = URL(string: source),
          let scheme = url.scheme, ["http", "https"].contains(scheme),
          let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
      return nil
    }
    return url
  }

  /// 加载本地文件的可播状态及视频轨；结果回 Flutter 前切回主线程。
  private func checkLocalVideo(_ path: String, result: @escaping FlutterResult) {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let keys = ["playable", "tracks"]
    asset.loadValuesAsynchronously(forKeys: keys) {
      let loaded = keys.allSatisfy { asset.statusOfValue(forKey: $0, error: nil) == .loaded }
      let playable = loaded && asset.isPlayable && !asset.tracks(withMediaType: .video).isEmpty
      DispatchQueue.main.async { result(playable) }
    }
  }

  deinit {
    videoRecorder?.dispose()
    audioRecorder?.dispose()
    audioPlayer?.dispose()
    filePicker?.dispose()
  }
}
