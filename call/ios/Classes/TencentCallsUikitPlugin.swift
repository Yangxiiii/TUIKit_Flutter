import Flutter
import UIKit
import RTCRoomEngine
import TXLiteAVSDK_Professional
import AVFoundation
import AVKit
import ImSDK_Plus
import TUICore

/// 提供通话设备查询、音频路由、来电同步和振动，并向 VoIP 扩展转发宿主的 IM 登录。
public class TencentCallsUikitPlugin: NSObject, FlutterPlugin, VoIPDataSyncHandlerDelegate {
    let voIPDataSyncHandler: VoIPDataSyncHandler
    let channel: FlutterMethodChannel
    /// 单独缓冲系统来电及按钮动作，避免冷启动时被音频路由回调覆盖。
    private let voipActionChannel: FlutterMethodChannel

    /// 选中的音频路由属于通话，结束后归还给系统和 SDK。
    private let audioOutput = CallAudioOutput()

    /// 复用已经接通的场次通知，使锁屏、小窗和全屏共用同一音频会话生命周期。
    private let connectedAudioSession = ConnectedCallAudioSession()

    /// 仅当通话关闭了系统自动锁屏时负责恢复，保留宿主原有设置。
    private var ownsIdleTimer = false

    /// 仅在应用内被叫等待时持有锁定监听，每次换场先释放上一轮。
    private var incomingLockObserver: NSObjectProtocol?
    
    init(channel: FlutterMethodChannel, voipActionChannel: FlutterMethodChannel) {
        voIPDataSyncHandler = VoIPDataSyncHandler.shared
        self.channel = channel
        self.voipActionChannel = voipActionChannel
        super.init()
        // 锁屏冷启动时，系统动作可能先于 Flutter 插件注册。
        voIPDataSyncHandler.attachDelegate(self)
        // 系统中断与 SDK 主动切麦使用不同的停用规则，不依赖通话页是否可见。
        NotificationCenter.default.addObserver(
            self, selector: #selector(audioSessionInterrupted(_:)),
            name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance()
        )
    }
    
    public static func register(with registrar: FlutterPluginRegistrar) {
        let messenger = registrar.messenger()
        let channel = FlutterMethodChannel(name: "tencent_calls_uikit", binaryMessenger: messenger)
        let actionChannel = FlutterMethodChannel(name: "tencent_calls_uikit/voip_actions", binaryMessenger: messenger)
        // Flutter 处理器就绪前可依次保留同一通来电提示、接听和结束操作。
        actionChannel.resizeBuffer(3)
        let instance = TencentCallsUikitPlugin(channel: channel, voipActionChannel: actionChannel)
        // 路由观察与系统选择器共用同一个音频会话，设备插拔由系统通知驱动。
        let routes = VideoAudioRoutePickerFactory(channel: channel, output: instance.audioOutput)
        let routeType = "tencent_calls_uikit/video_audio_route"
        registrar.register(routes, withId: routeType)
        FlutterEventChannel(name: "tencent_calls_uikit/audio_outputs", binaryMessenger: messenger).setStreamHandler(routes)
                
        // 引擎提前销毁时也要收到解绑回调，释放本次通话申请的常亮。
        registrar.publish(instance)
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    /// 通话未正常结束就解绑引擎时，释放音频代理和常亮设置。
    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        observeIncomingScreenOff(nil)
        NotificationCenter.default.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        connectedAudioSession.trackConnectedCall(nil)
        setCallScreenOn(false)
    }

    /// 把锁定前的系统通知转交给发起监听的那一轮，迟到事件由通话层核对序号。
    private func observeIncomingScreenOff(_ generation: Int?) {
        let center = NotificationCenter.default
        if let observer = incomingLockObserver {
            center.removeObserver(observer)
            incomingLockObserver = nil
        }
        guard let generation, generation > 0 else { return }
        // 捕获当次序号，避免旧通知到达主线程时读到下一通的序号。
        incomingLockObserver = center.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.channel.invokeMethod("iosIncomingScreenOff", arguments: generation)
        }
    }

    /// 仅转交系统明确报告的中断状态，未知通知不得触发恢复。
    @objc private func audioSessionInterrupted(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        connectedAudioSession.setInterrupted(type == .began)
    }

    /// 在主线程随前台通话切换空闲计时器，不改变手动锁屏行为。
    private func setCallScreenOn(_ enabled: Bool) {
        let app = UIApplication.shared
        if enabled && !app.isIdleTimerDisabled {
            app.isIdleTimerDisabled = true
            ownsIdleTimer = true
        } else if !enabled && ownsIdleTimer {
            app.isIdleTimerDisabled = false
            ownsIdleTimer = false
        }
    }

    /// 宿主启动时安装 PushKit 来电标识观察器。
    public static func installVoIPPushObserver() {
        VoIPDataSyncHandler.installPushObserver()
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "observeIncomingScreenOff":
            observeIncomingScreenOff(call.arguments as? Int)
            result(nil)
        case "setCallScreenOn":
            setCallScreenOn(call.arguments as? Bool == true)
            result(nil)
        case "setRemoteCallMuted":
            // 只切换通话引擎的远端流，缺少布尔值时保留当前播放状态。
            if let muted = call.arguments as? Bool {
                let cloud = TUICallEngine.createInstance().getTRTCCloudInstance()
                cloud.muteAllRemoteAudio(muted)
                cloud.muteAllRemoteVideoStreams(muted)
            }
            result(nil)
        case "getCallAudioOutputs":
            result(audioOutput.snapshot())
        case "selectCallAudioOutput", "releaseCallAudioOutput":
            handleAudioOutput(call, result: result)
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
        case "dismissIncomingVoIP":
            // 应用内接听已成功，只撤下对应的系统横幅，保留通话及系统电话观察。
            if let callID = call.arguments as? String {
                voIPDataSyncHandler.dismissIncomingVoIP(callID: callID)
            }
            result(nil)
        case "joinIncomingVoIP":
            // 只加入与 Flutter 邀请同场的系统来电，空值表示走普通接听。
            guard let callID = call.arguments as? String, !callID.isEmpty else {
                result(nil)
                return
            }
            voIPDataSyncHandler.joinIncomingVoIP(callID: callID) { result($0) }
        case "failVoIPAnswer":
            // SDK 未接通时释放对应的系统动作，旧场次不能影响新的来电。
            if let callID = call.arguments as? String, !callID.isEmpty {
                voIPDataSyncHandler.failVoIPAnswer(callID: callID)
            }
            result(nil)
        case "confirmVoIPAnswer":
            // SDK 接听成功后同步系统会话，群通话不依赖单聊的音频等待入口。
            if let callID = call.arguments as? String, !callID.isEmpty {
                voIPDataSyncHandler.confirmVoIPAnswer(callID: callID)
            }
            result(nil)
        case "observeSystemPhoneDuring":
            // 两个原生观察共用接通场次。结束或登出时 Flutter 传空值。
            let callID = call.arguments as? String
            voIPDataSyncHandler.observeSystemPhone(during: callID)
            connectedAudioSession.trackConnectedCall(callID?.isEmpty == false ? callID : nil)
            result(nil)
        case "waitForVoIPAudio":
            // 等待同一场 VoIP 的系统音频回执，通话已结束或 ID 无效时不准备设备。
            guard let callID = call.arguments as? String, !callID.isEmpty else {
                result(false)
                return
            }
            voIPDataSyncHandler.waitForSystemAudio(callID: callID) { result($0) }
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

    /// 路由错误交给 Flutter 显示，界面从系统回读设备状态。
    private func handleAudioOutput(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        do {
            if call.method == "selectCallAudioOutput", let id = call.arguments as? String {
                try audioOutput.select(id)
            } else if call.method == "releaseCallAudioOutput" {
                try audioOutput.release()
            } else {
                result(FlutterError(code: "CALL_AUDIO_OUTPUT_FAILED", message: "无效的通话音频设备", details: nil))
                return
            }
            result(nil)
        } catch {
            result(FlutterError(code: "CALL_AUDIO_OUTPUT_FAILED", message: "无法操作通话音频设备", details: nil))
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

/// 观察系统通话路由并创建可直接点击的设备选择器，SDK 的两态枚举无法表示外设。
private final class VideoAudioRoutePickerFactory: NSObject, FlutterPlatformViewFactory, FlutterStreamHandler, AVRoutePickerViewDelegate {
    /// 复用通话命令通道通知 Flutter 保留已打开的系统路由选择。
    private let channel: FlutterMethodChannel
    /// 监听与路由命令共用设备标识，切换后可继续定位同一耳机。
    private let output: CallAudioOutput
    /// 仅在 Flutter 通话操作区有订阅者时接收路由变化。
    private var routeObserver: NSObjectProtocol?

    init(channel: FlutterMethodChannel, output: CallAudioOutput) {
        self.channel = channel
        self.output = output
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }

    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        let picker = VideoAudioRoutePicker(frame: frame)
        picker.delegate = self
        picker.tintColor = .white
        picker.accessibilityIdentifier = args as? String
        return picker
    }

    /// 打开面板即交由系统管理输出，接听过程不得再强制恢复默认扬声器。
    func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        channel.invokeMethod("videoAudioRoutePickerOpened", arguments: nil)
    }

    /// 先监听再发送首个快照，覆盖通话前已连接以及通话期间插拔的设备。
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        stopObserving()
        let session = AVAudioSession.sharedInstance()
        let publish = { [output] in events(output.snapshot()) }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
        ) { _ in publish() }
        publish()
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        stopObserving()
        return nil
    }

    private func stopObserving() {
        if let observer = routeObserver { NotificationCenter.default.removeObserver(observer) }
        routeObserver = nil
    }

    deinit { stopObserving() }
}

/// 直接承载系统按钮，由 iOS 维护可选设备列表、选中项及实际路由。
private final class VideoAudioRoutePicker: AVRoutePickerView, FlutterPlatformView {
    func view() -> UIView { self }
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

    /// 已接听系统电话时交给 Flutter 复核并结束监听所绑定的应用场次。
    func callMethodSystemPhoneConnected(callID: String, completion: @escaping () -> Void) {
        channel.invokeMethod("systemPhoneConnected", arguments: callID) { _ in
            completion()
        }
    }
}
