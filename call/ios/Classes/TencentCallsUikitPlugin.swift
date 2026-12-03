import Flutter
import UIKit
import RTCRoomEngine
import AVFoundation
import ImSDK_Plus
import TUICore

/// 提供通话振动、系统来电同步及摄像头查询，并向 VoIP 扩展转发宿主的 IM 登录。
public class TencentCallsUikitPlugin: NSObject, FlutterPlugin, VoIPDataSyncHandlerDelegate {
    let voIPDataSyncHandler: VoIPDataSyncHandler
    let channel: FlutterMethodChannel
    /// 单独缓冲系统来电及按钮动作，避免冷启动时被音频路由回调覆盖。
    private let voipActionChannel: FlutterMethodChannel
    
    init(channel: FlutterMethodChannel, voipActionChannel: FlutterMethodChannel) {
        voIPDataSyncHandler = VoIPDataSyncHandler()
        self.channel = channel
        self.voipActionChannel = voipActionChannel
        super.init()
        voIPDataSyncHandler.voipDataSyncHandlerDelegate = self
        // TUICore 弱引用服务对象，由插件持有处理器并接收系统来电操作。
        TUICore.registerService(TUICore_TUICallingService, object: voIPDataSyncHandler)
    }
    
    public static func register(with registrar: FlutterPluginRegistrar) {
        let messenger = registrar.messenger()
        let channel = FlutterMethodChannel(name: "tencent_calls_uikit", binaryMessenger: messenger)
        let actionChannel = FlutterMethodChannel(name: "tencent_calls_uikit/voip_actions", binaryMessenger: messenger)
        // Flutter 处理器就绪前可依次保留同一通来电提示、接听和结束操作。
        actionChannel.resizeBuffer(3)
        let instance = TencentCallsUikitPlugin(channel: channel, voipActionChannel: actionChannel)
                
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    /// 宿主启动时安装 PushKit 来电标识观察器。
    public static func installVoIPPushObserver() {
        VoIPDataSyncHandler.installPushObserver()
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "imLoginSuccess":
            // 拒绝换号后迟到的事件，VoIP token 必须绑定 SDK 当前已登录的账号。
            if let userID = call.arguments as? String,
               TUILogin.isUserLogined(),
               V2TIMManager.sharedInstance().getLoginUser() == userID {
                // Flutter 已完成 IM 登录，补发原生通知以触发 VoIP 扩展的 token 上报。
                NotificationCenter.default.post(name: .TUILoginSuccess, object: nil)
            }
            result(nil)
        case "finishVoIPCall":
            // Flutter 已确认通话结束，按原通话 ID 关闭相应的系统会话。
            if let callID = call.arguments as? String, !callID.isEmpty {
                voIPDataSyncHandler.finishVoIP(callID: callID)
            }
            result(nil)
        case "getCameraCount":
            // 按前后朝向去重，多枚后置镜头不能表示支持前后翻转。
            let devices = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified
            ).devices
            let positions = Set(devices.filter {
                $0.position == .front || $0.position == .back
            }.map { $0.position.rawValue })
            result(positions.count)
        case "startVibration":
            startVibration(call, result: result)
        case "stopVibration":
            stopVibration(call, result: result)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
    
    private func startVibration(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        CallingVibrator.startVibration()
        result(nil)
    }
    
    private func stopVibration(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        CallingVibrator.stopVibration()
        result(nil)
    }
}


// MARK: VoIPDataSyncHandlerDelegate
extension TencentCallsUikitPlugin {
    func callMethodVoipChangeMute(mute: Bool) {
        channel.invokeMethod("voipMute", arguments: ["mute": mute])
    }
    
    func callMethodVoipChangeAudioPlaybackDevice(audioPlaybackDevice: TUIAudioPlaybackDevice) {
        channel.invokeMethod("voipAudioPlaybackDevice", arguments: ["audioPlaybackDevice": audioPlaybackDevice.rawValue])
    }

    /// 在系统唤起 App 前准备同一场次的来电页。
    func callMethodVoipIncoming(callID: String) {
        voipActionChannel.invokeMethod("voipIncoming", arguments: callID)
    }
    
    /// 系统结束动作同时用于拒接和挂断，由 Flutter 按该场次的状态分流。
    func callMethodVoipHangup(callID: String) {
        voipActionChannel.invokeMethod("voipHangup", arguments: callID)
    }
    
    /// 将系统接听动作与推送携带的通话 ID 一并交给 Flutter。
    func callMethodVoipAccept(callID: String) {
        voipActionChannel.invokeMethod("voipAccept", arguments: callID)
    }

    /// 已接听系统电话时交给 Flutter 复核并结束监听所绑定的语音场次。
    func callMethodSystemPhoneConnected(callID: String) {
        channel.invokeMethod("systemPhoneConnected", arguments: callID)
    }
}
