//
//  VoIPDataSyncHandler.swift
//  Pods
//
//  Created by vincepzhang on 2025/9/22.
//

import AVFoundation
import CallKit
import Foundation
import LiveCommunicationKit
import ObjectiveC.runtime
import os
import PushKit
import RTCRoomEngine
import TUICore
import UIKit

/// 把 iOS 系统界面上的操作转交给 Flutter 通话桥。
protocol VoIPDataSyncHandlerDelegate: NSObject {
    func callMethodVoipChangeMute(mute: Bool)
    func callMethodVoipChangeAudioPlaybackDevice(audioPlaybackDevice: TUIAudioPlaybackDevice)
    func callMethodVoipIncoming(callID: String)
    func callMethodVoipHangup(callID: String)
    func callMethodVoipAccept(callID: String)
    /// Flutter 完成原场挂断处理后回执，允许释放系统授予的后台执行时间。
    func callMethodSystemPhoneConnected(callID: String, completion: @escaping () -> Void)
}

/// 同步系统来电界面和 Flutter 通话状态，并协调已接通音视频被系统电话中断。
class VoIPDataSyncHandler: NSObject, TUIServiceProtocol, TUICallObserver, CXCallObserverDelegate {
    /// 系统可在场景创建前唤醒进程，提前注册由进程持有的 TUICore 服务。
    static let shared: VoIPDataSyncHandler = {
        let handler = VoIPDataSyncHandler()
        TUICore.registerService(TUICore_TUICallingService, object: handler)
        return handler
    }()

    /// 在腾讯扩展注册推送前准备系统会话。可识别的 OA 通话由本应用上报并接收系统动作。
    static func installPushObserver() {
        if #available(iOS 17.4, *) {
            // 冷启动时初始化 LCK 可能触发系统 IPC，必须在首个推送回调之前完成。
            _ = VoIPSystemConversation.shared
        }
        _ = shared
        _ = pushObserver
    }

    /// 复用当前版本的腾讯 PushKit 接收入口，其他推送保留扩展原有处理。
    private static let pushObserver: Void = {
        let selector = #selector(PKPushRegistryDelegate.pushRegistry(_:didReceiveIncomingPushWith:for:completion:))
        guard let receiver = NSClassFromString("TUIVoIPExtension.PushKitReceiver"),
              let method = class_getInstanceMethod(receiver, selector),
              method_getNumberOfArguments(method) == 6 else { return }

        typealias PushCompletion = @convention(block) () -> Void
        typealias ReceivePush = @convention(c) (
            AnyObject, Selector, PKPushRegistry, PKPushPayload, PKPushType, @escaping PushCompletion
        ) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: ReceivePush.self)
        let observe: @convention(block) (
            AnyObject, PKPushRegistry, PKPushPayload, PKPushType, @escaping PushCompletion
        ) -> Void = { receiver, registry, payload, pushType, completion in
            guard #available(iOS 17.4, *), pushType == .voIP,
                  let invitation = VoIPSystemInvitation(payload.dictionaryPayload) else {
                original(receiver, selector, registry, payload, pushType, completion)
                return
            }
            // PushKit 会检查本次回调的来电上报，首个上报步骤不能排到主队列尾部。
            VoIPSystemConversation.shared.report(invitation, completion: completion)
        }
        method_setImplementation(method, imp_implementationWithBlock(observe))
    }()

    let TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute = "TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute"
    let TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice = "TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice"
    
    /// Flutter 插件就绪后接管操作；冷启动中收到的系统按钮动作暂存于原生。
    private weak var voipDataSyncHandlerDelegate: VoIPDataSyncHandlerDelegate?
    /// 只保留当前系统来电的最后一次按钮操作，结束可以覆盖尚未转交的接听。
    private var pendingSystemAction: (callID: String, accept: Bool)?
    /// 锁屏点击后留出系统授予的执行时间，等待通话引擎完成同一场次的操作。
    private var systemActionTask = UIBackgroundTaskIdentifier.invalid
    /// 锁屏后台任务绑定的通话，旧场次的结果不能释放新任务。
    private var systemActionCallID: String?

    /// 每个已接通的应用场次创建独立观察器，旧观察器的迟到通知不能作用于新通话。
    private var phoneObserver: CXCallObserver?
    /// 当前观察系统电话的应用场次，避免上一通结束时移除下一通的观察器。
    private var phoneObservedCallID: String?
    /// 排除开始监听时已经存在的系统会话，包括本应用通过 CallKit 上报的来电。
    private var existingPhoneCalls = Set<UUID>()
    /// 外部电话接通和应用终止共享本场挂断标记，换场时清除。
    private var phoneHangupRequested = false
    /// 外部来电期间仅保留系统授予的短时后台执行，等待接听结果和挂断回执。
    private var phoneBackgroundTask = UIBackgroundTaskIdentifier.invalid
    
    private override init() {
        super.init()
        TUICallEngine.createInstance().addObserver(self)
        NotificationCenter.default.addObserver(
            self, selector: #selector(hangupOnTermination(_:)),
            name: UIApplication.willTerminateNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(rescanSystemPhoneCalls(_:)),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    /// 场景创建后把仍有效的来电与操作转交给同一个 Flutter 通话桥。
    func attachDelegate(_ delegate: VoIPDataSyncHandlerDelegate) {
        voipDataSyncHandlerDelegate = delegate
        let action = pendingSystemAction
        pendingSystemAction = nil
        if let action {
            forwardSystemAction(callID: action.callID, accept: action.accept)
        }
        if #available(iOS 17.4, *), let callID = VoIPSystemConversation.shared.incomingCallID {
            prepareSystemIncoming(callID: callID)
        }
    }

    /// 后台来电为匹配的 SDK 邀请准备应用页面。
    fileprivate func prepareSystemIncoming(callID: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        voipDataSyncHandlerDelegate?.callMethodVoipIncoming(callID: callID)
    }

    /// 接收由系统 UUID 精确匹配的操作，即使引擎的邀请仍在恢复也要保留。
    fileprivate func handleSystemAction(callID: String, accept: Bool) {
        keepSystemActionRunning(callID: callID)
        forwardSystemAction(callID: callID, accept: accept)
    }

    /// 系统静音按钮沿用真实通话的设备入口。
    fileprivate func setSystemMute(_ mute: Bool) {
        voipDataSyncHandlerDelegate?.callMethodVoipChangeMute(mute: mute)
    }

    /// 应用内接听已通过权限校验，等待 iOS 接管对应场次的接听动作。
    func joinIncomingVoIP(callID: String, completion: @escaping (Bool?) -> Void) {
        guard #available(iOS 17.4, *) else {
            completion(nil)
            return
        }
        VoIPSystemConversation.shared.join(callID: callID, completion: completion)
    }

    /// 应用内接听失败只释放尚未确认的系统动作，业务邀请由 SDK 管理。
    func failVoIPAnswer(callID: String) {
        if #available(iOS 17.4, *) {
            VoIPSystemConversation.shared.failConnection(callID: callID)
        }
    }

    /// 将 SDK 确认的同场接通同步给系统，原生监听和 Flutter 回包可先后到达。
    func confirmVoIPAnswer(callID: String) {
        if #available(iOS 17.4, *) {
            VoIPSystemConversation.shared.confirmConnection(callID: callID)
        }
    }

    /// Flutter 已收到 SDK 接听成功回执。确认系统动作后等待同一场的录音会话。
    func waitForSystemAudio(callID: String, completion: @escaping (Bool) -> Void) {
        guard #available(iOS 17.4, *) else {
            completion(false)
            return
        }
        let conversation = VoIPSystemConversation.shared
        conversation.confirmConnection(callID: callID)
        conversation.waitForAudio(callID: callID, completion: completion)
    }

    /// 兼容 TUICore 的旧设备事件，系统接听和结束由会话代理按 UUID 处理。
    func onCall(_ method: String, param: [AnyHashable: Any]?) -> Any? {
        let handleAction = { [weak self] in
            guard let self else { return }
            let delegate = self.voipDataSyncHandlerDelegate
            switch method {
            case TUICore_TUICallingService_SetAudioPlaybackDeviceMethod:
                guard let audioPlaybackDevice = param?[self.TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice]
                    as? TUIAudioPlaybackDevice else { return }
                delegate?.callMethodVoipChangeAudioPlaybackDevice(audioPlaybackDevice: audioPlaybackDevice)
            case TUICore_TUICallingService_SetIsMicMuteMethod:
                guard let isMicMute = param?[self.TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute]
                    as? Bool else { return }
                delegate?.callMethodVoipChangeMute(mute: isMicMute)
            default:
                return
            }
        }
        // 设备状态由 Flutter 在主线程更新。
        if Thread.isMainThread {
            handleAction()
        } else {
            DispatchQueue.main.async(execute: handleAction)
        }
        return nil
    }

    /// 系统挂断与拒接共用按钮，Flutter 根据同一场次的实时状态决定调用哪个接口。
    private func forwardSystemAction(callID: String, accept: Bool) {
        guard let delegate = voipDataSyncHandlerDelegate else {
            pendingSystemAction = (callID, accept)
            return
        }
        if accept {
            delegate.callMethodVoipAccept(callID: callID)
        } else {
            delegate.callMethodVoipHangup(callID: callID)
        }
    }

    /// 系统按钮回调返回后，继续处理等待中的邀请和通话信令。
    private func keepSystemActionRunning(callID: String) {
        guard UIApplication.shared.applicationState != .active, systemActionCallID != callID else { return }
        releaseSystemActionTask()
        systemActionCallID = callID
        systemActionTask = UIApplication.shared.beginBackgroundTask(withName: "OA VoIP action") { [weak self] in
            // 旧任务到期时不能释放后来场次的执行时间。
            guard let self, self.systemActionCallID == callID else { return }
            self.releaseSystemActionTask()
        }
    }

    /// SDK 确认接通、结束、回到前台或系统时间用完后归还后台任务。
    private func releaseSystemActionTask() {
        let task = systemActionTask
        systemActionCallID = nil
        systemActionTask = .invalid
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
    }

    /// 原生与 Flutter 可先后收到结束事件，同一通话只请求关闭一次。
    func finishVoIP(callID: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.phoneObservedCallID == callID {
                self.stopObservingPhone()
            }
            if self.systemActionCallID == callID {
                self.releaseSystemActionTask()
            }
            self.dismissIncomingVoIP(callID: callID)
        }
    }

    /// 只关闭匹配的系统界面，保留已在应用内接通的业务通话。
    func dismissIncomingVoIP(callID: String) {
        if pendingSystemAction?.callID == callID { pendingSystemAction = nil }
        if systemActionCallID == callID { releaseSystemActionTask() }
        if #available(iOS 17.4, *) {
            VoIPSystemConversation.shared.dismiss(callID: callID)
        }
    }

    #if DEBUG
    /// 复用系统通话观察者定位原生来电是否到达，提示与接听仍由原有路径处理。
    func onCallReceived(
        _ callId: String,
        callerId: String,
        calleeIdList: [String],
        mediaType: TUICallMediaType,
        info: TUICallObserverExtraInfo
    ) {
        // 只标记到达时间，不输出账号、通话标识或邀请内容。
        NSLog("OA来电诊断 iOS 原生收到来电")
    }
    #endif

    /// 被拒绝、取消、超时或由其他设备处理后，结束对应的系统来电。
    func onCallNotConnected(
        callId: String,
        mediaType: TUICallMediaType,
        reason: TUICallEndReason,
        userId: String,
        info: TUICallObserverExtraInfo
    ) {
        finishVoIP(callID: callId)
    }

    /// 接通后的结束事件分别清理系统电话观察和匹配的 VoIP 会话。
    func onCallEnd(
        callId: String, mediaType: TUICallMediaType, reason: TUICallEndReason,
        userId: String, totalTime: Float, info: TUICallObserverExtraInfo
    ) {
        finishVoIP(callID: callId)
    }

    /// SDK 接通后完成原系统接听动作，锁屏和 App 内两个入口沿用同一个 UUID。
    func onCallBegin(callId: String, mediaType: TUICallMediaType, info: TUICallObserverExtraInfo) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.confirmVoIPAnswer(callID: callId)
            if self.systemActionCallID == callId { self.releaseSystemActionTask() }
        }
    }

    /// 只有本机接通的音视频才绑定了场次。终止时直接提交，不排队或申请后台时间。
    @objc private func hangupOnTermination(_: Notification) {
        guard phoneObservedCallID != nil, !phoneHangupRequested else { return }
        // 与系统电话接通共用一次挂断机会，避免重复通知再次提交。
        phoneHangupRequested = true
        TUICallEngine.createInstance().hangup(succ: {}, fail: { code, _ in
            NSLog("退出挂断失败，错误码为 %d", code)
        })
    }

    /// Flutter 确认接通时绑定系统来电监听，场次切换或传空时撤销旧观察。
    func observeSystemPhone(during callID: String?) {
        guard phoneObservedCallID != callID else { return }
        stopObservingPhone()
        guard let callID, !callID.isEmpty else { return }
        let observer = CXCallObserver()
        phoneObservedCallID = callID
        phoneObserver = observer
        existingPhoneCalls = Set(observer.calls.map(\.uuid))
        observer.setDelegate(self, queue: .main)
    }

    /// 只处理本场之后出现的外部来电，已接通过的终态仍可补发挂断。
    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        guard let callID = phoneObservedCallID,
              callObserver === phoneObserver, !phoneHangupRequested, !call.isOutgoing,
              !existingPhoneCalls.contains(call.uuid) else { return }
        if #available(iOS 17.4, *), VoIPSystemConversation.shared.owns(call.uuid) { return }
        if !call.hasConnected {
            // 响铃时先留出后台处理时间，拒接或未接来电只清理申请。
            if !call.hasEnded {
                beginPhoneBackgroundTask()
            } else if !callObserver.calls.contains(where: {
                !$0.hasEnded && !$0.isOutgoing && !existingPhoneCalls.contains($0.uuid)
            }) {
                endPhoneBackgroundTask()
            }
            return
        }
        guard let delegate = voipDataSyncHandlerDelegate else { return }
        beginPhoneBackgroundTask()
        phoneHangupRequested = true
        delegate.callMethodSystemPhoneConnected(callID: callID) { [weak self, weak callObserver] in
            // Flutter 回执可能晚于换场，旧回执不能释放新场次的后台执行时间。
            guard let self, let callObserver, self.phoneObserver === callObserver else { return }
            self.endPhoneBackgroundTask()
        }
    }

    /// 回到前台时释放锁屏操作的后台任务，并补查暂停时可能漏掉的系统电话接通通知。
    @objc private func rescanSystemPhoneCalls(_: Notification) {
        releaseSystemActionTask()
        guard let observer = phoneObserver else { return }
        for call in observer.calls {
            callObserver(observer, callChanged: call)
        }
    }

    /// 在来电切走 App 前申请执行时间，系统到期时立即归还。
    private func beginPhoneBackgroundTask() {
        guard phoneBackgroundTask == .invalid else { return }
        phoneBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "OA system phone handoff") { [weak self] in
            self?.endPhoneBackgroundTask()
        }
    }

    /// 请求完成、来电结束或场次撤销时归还同一项后台任务。
    private func endPhoneBackgroundTask() {
        guard phoneBackgroundTask != .invalid else { return }
        let task = phoneBackgroundTask
        phoneBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    /// 通话结束后撤销委托并清除本场留下的系统来电状态。
    private func stopObservingPhone() {
        phoneObservedCallID = nil
        existingPhoneCalls.removeAll()
        phoneObserver?.setDelegate(nil, queue: nil)
        phoneObserver = nil
        phoneHangupRequested = false
        endPhoneBackgroundTask()
    }
}

/// 读取腾讯来电推送，展示资料与后续引擎身份校验分别处理。
private struct VoIPSystemInvitation {
    /// 腾讯通话标识，系统按钮转发及 SDK 回调都按此匹配。
    let callID: String
    /// 来电显示名。推送缺少可读昵称时使用本地化应用名。
    let displayName: String
    /// 系统来电是否提供视频能力，缺失时按语音展示。
    let isVideo: Bool

    init?(_ payload: [AnyHashable: Any]) {
        guard let ext = payload["ext"] as? String, let content = Self.readObject(ext),
              let voip = content["voip_ext"] as? [String: Any],
              voip["voip_type"] as? String == "call",
              let callID = content["call_id"] as? String, !callID.isEmpty else { return nil }
        self.callID = callID
        // 顶层字段是显示昵称，过滤可能被服务端填入的通话 ID、账号 ID 和损坏文本。
        let extraInfo = (content["extra_info"] as? String).flatMap(Self.readObject)
        let callerID = Self.nonempty(extraInfo?["inviterId"])
        let appName = Self.nonempty(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName")) ?? "来电"
        if let name = Self.nonempty(payload["voip_caller_name"]),
           name != callerID, name != callID, UUID(uuidString: name) == nil, !name.contains("\u{FFFD}") {
            displayName = name
        } else {
            displayName = appName
        }
        isVideo = voip["voip_media_type"] as? String == "video"
    }

    /// 仅接受 JSON 对象，普通推送及无法取得通话 ID 的载荷交回腾讯扩展。
    private static func readObject(_ source: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(source.utf8))) as? [String: Any]
    }

    /// 空展示字段与未提供等价，避免系统显示空来电人。
    private static func nonempty(_ value: Any?) -> String? {
        let trimmed = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// 推送回调开始系统来电上报，在主队列处理按钮及媒体状态，跨队列只共享场次关联。
@available(iOS 17.4, *)
private final class VoIPSystemConversation: ConversationManagerDelegate {
    /// 进程内复用同一系统会话桥，来电上报和按钮回调使用同一个管理器。
    static let shared = VoIPSystemConversation()

    /// 启动时创建的系统会话管理器，避免首次推送等待初始化。
    private let manager: ConversationManager

    private init() {
        // 系统语音和视频来电共用主包中的 OA 铃声，未打包该资源的宿主沿用系统默认音。
        let ringtoneName = Bundle.main.url(forResource: "oa_voip_incoming", withExtension: "caf")?.lastPathComponent
        // OA 同时处理一场通话，系统最近通话列表由普通电话自身管理。
        manager = ConversationManager(configuration: .init(
            ringtoneName: ringtoneName, iconTemplateImageData: nil,
            maximumConversationGroups: 1, maximumConversationsPerConversationGroup: 1,
            includesConversationInRecents: false, supportsVideo: true, supportedHandleTypes: [.generic]
        ))
        manager.delegate = self
    }

    private struct CallRegistration {
        /// 系统 UUID 对应的腾讯通话标识。
        let callID: String
        /// 同一场可能收到重复推送，每次都要单独交给系统上报。
        var pendingReports = 1
        /// 已成功上报的关联保留到场次结束，后续重复上报失败也可处理按钮。
        var reported = false
    }

    /// PushKit 队列先登记场次，主队列按 UUID 处理按钮；锁内只读写关联。
    private let callIDs = OSAllocatedUnfairLock(initialState: [UUID: CallRegistration]())
    /// 接听由 SDK 确认后回执，拒接或超时可以取消仍待确认的接听。
    private var pendingJoins: [UUID: JoinConversationAction] = [:]
    /// 应用内接听等待系统代理接管，动作 ID 防止迟到的失败回调结束新的重试。
    private var pendingAppJoins: [UUID: (actionID: UUID, completion: (Bool?) -> Void)] = [:]
    /// 系统同时激活一场通话的录音会话，等待中的设备操作只能作用于对应 UUID。
    private var answerAudio: (uuid: UUID, ready: Bool, waiters: [(Bool) -> Void])?

    /// Flutter 冷启动时仅补准备系统仍显示的待接听或接通过渡页面。
    var incomingCallID: String? {
        let callIDs = callIDs.withLock { $0 }
        guard !callIDs.isEmpty else { return nil }
        return manager.conversations.first(where: {
            callIDs[$0.uuid] != nil && ($0.state == .idle || $0.state == .joining)
        }).flatMap { callIDs[$0.uuid]?.callID }
    }

    /// 避免将 OA 自己上报的来电识别为打断通话的外部电话。
    func owns(_ uuid: UUID) -> Bool { callIDs.withLock { $0[uuid] != nil } }

    /// 先关联 UUID 再上报，保证系统最早一次接听或拒接也能找到原场次。
    func report(_ invitation: VoIPSystemInvitation, completion: @escaping () -> Void) {
        let uuid = callIDs.withLock { callIDs in
            if let existing = callIDs.first(where: { $0.value.callID == invitation.callID })?.key {
                callIDs[existing]?.pendingReports += 1
                return existing
            }
            let uuid = UUID()
            callIDs[uuid] = CallRegistration(callID: invitation.callID)
            return uuid
        }
        // 系统可能展示 Handle 的任一字段，两个字段都使用相同的可读名称。
        let handle = Handle(type: .generic, value: invitation.displayName, displayName: invitation.displayName)
        let update = Conversation.Update(
            members: [handle], capabilities: invitation.isVideo ? [.video] : []
        )
        let report = { [self] in
            // 上报结果先交还 PushKit。Flutter 页面准备允许稍后在主队列执行。
            do {
                try await manager.reportNewIncomingConversation(uuid: uuid, update: update)
            } catch {
                finishReport(uuid, succeeded: false)
                NSLog("上报 iOS 系统来电失败：%@", error.localizedDescription)
                completion()
                return
            }
            finishReport(uuid, succeeded: true)
            completion()
            await MainActor.run {
                if owns(uuid) {
                    VoIPDataSyncHandler.shared.prepareSystemIncoming(callID: invitation.callID)
                } else {
                    // SDK 结束与系统上报可能交错，已撤销的场次不得继续响铃。
                    endConversation(uuid)
                }
            }
        }
        if #available(iOS 18.0, *) {
            Task(executorPreference: VoIPReportExecutor(), operation: report)
        } else {
            // iOS 17.4 至 17.x 使用已预初始化的管理器，直接提交原生异步上报。
            Task.detached(priority: .userInitiated, operation: report)
        }
    }

    /// 所有上报都失败时才清掉新关联；迟到结果不能恢复已结束的 UUID。
    private func finishReport(_ uuid: UUID, succeeded: Bool) {
        callIDs.withLock { callIDs in
            guard var call = callIDs[uuid] else { return }
            call.pendingReports -= 1
            call.reported = call.reported || succeeded
            callIDs[uuid] = call.reported || call.pendingReports > 0 ? call : nil
        }
    }

    /// SDK 结束或旧入口清理横幅时撤下系统界面，避免生成新的用户挂断动作。
    func dismiss(callID: String) {
        // 先移除关联，仍在执行的上报完成后会撤下同一场来电。
        let uuid = callIDs.withLock { callIDs in
            let uuid = callIDs.first(where: { $0.value.callID == callID })?.key
            if let uuid { callIDs.removeValue(forKey: uuid) }
            return uuid
        }
        guard let uuid else { return }
        pendingAppJoins.removeValue(forKey: uuid)?.completion(false)
        pendingJoins.removeValue(forKey: uuid)?.fail()
        resetAnswerAudio(uuid)
        endConversation(uuid)
    }

    /// 对已上报的来电提交系统接听，等代理配置完音频类别后才交回 Flutter。
    func join(callID: String, completion: @escaping (Bool?) -> Void) {
        guard let (uuid, registration) = callIDs.withLock({ $0.first(where: { $0.value.callID == callID }) }) else {
            completion(nil)
            return
        }
        if pendingJoins[uuid] != nil {
            // 用户同时点了锁屏接听，复用系统已接管的同一个动作。
            completion(true)
            return
        }
        let systemCall = manager.conversations.first(where: { $0.uuid == uuid })
        // 接听失败后系统可能已撤下界面；SDK 若仍保留邀请，可用普通接听重试。
        if systemCall?.state == .left || (systemCall == nil && registration.reported) {
            completion(nil)
            return
        }
        guard pendingAppJoins[uuid] == nil, systemCall?.state == .idle else {
            completion(false)
            return
        }
        let action = JoinConversationAction(conversationUUID: uuid)
        pendingAppJoins[uuid] = (action.uuid, completion)
        Task { @MainActor in
            // 系统按钮或来电结束可能先到，只有仍待提交的动作才能交给系统。
            guard pendingAppJoins[uuid]?.actionID == action.uuid else { return }
            do {
                try await manager.perform([action])
            } catch {
                // 系统可能已结束原场次，迟到错误不能消费另一场接听或重试。
                guard pendingAppJoins[uuid]?.actionID == action.uuid else { return }
                NSLog("iOS VoIP 系统接听请求失败：%@", String(describing: error))
                pendingAppJoins.removeValue(forKey: uuid)?.completion(false)
            }
        }
    }

    /// 仅失败仍在等待 SDK 确认的接听动作，保留关联用于后续结束或重试。
    func failConnection(callID: String) {
        guard let uuid = callIDs.withLock({ $0.first(where: { $0.value.callID == callID })?.key }),
              let join = pendingJoins.removeValue(forKey: uuid) else { return }
        join.fail()
        resetAnswerAudio(uuid)
    }

    /// SDK 确认接通后为原 UUID 上报已连接，再完成待处理的系统接听操作。
    func confirmConnection(callID: String) {
        guard let uuid = callIDs.withLock({ $0.first(where: { $0.value.callID == callID })?.key }),
              let join = pendingJoins.removeValue(forKey: uuid) else { return }
        let connectedAt = Date()
        // 系统界面状态和接听动作回执分别更新，同场 SDK 重复回包不会再次上报。
        if let conversation = activeConversation(uuid) {
            manager.reportConversationEvent(.conversationConnected(connectedAt), for: conversation)
        }
        join.fulfill(dateConnected: connectedAt)
    }

    /// 接听信令和音频激活是两个独立回调，开麦只等待同一场次的系统音频。
    func waitForAudio(callID: String, completion: @escaping (Bool) -> Void) {
        guard let audio = answerAudio, callIDs.withLock({ $0[audio.uuid]?.callID }) == callID else {
            completion(false)
            return
        }
        if audio.ready {
            completion(true)
        } else {
            answerAudio?.waiters.append(completion)
        }
    }

    /// 拒接、挂断或重置时释放原场次的等待，旧回执不能再启动设备。
    private func resetAnswerAudio(_ uuid: UUID) {
        guard let audio = answerAudio, audio.uuid == uuid else { return }
        answerAudio = nil
        audio.waiters.forEach { $0(false) }
    }

    /// 向系统报告通话结束，已退出的界面无需再次报告。
    private func endConversation(_ uuid: UUID) {
        guard let call = activeConversation(uuid) else { return }
        manager.reportConversationEvent(.conversationEnded(Date(), .remoteEnded), for: call)
    }

    /// 各状态上报只作用于相同 UUID，忽略已经离场或正在离场的系统会话。
    private func activeConversation(_ uuid: UUID) -> Conversation? {
        manager.conversations.first { $0.uuid == uuid && $0.state != .left && $0.state != .leaving }
    }

    /// 两个接听入口均按系统 UUID 配置音频，只有一个入口提交信令。
    func conversationManager(_ manager: ConversationManager, perform action: ConversationAction) {
        DispatchQueue.main.async {
            let uuid = action.conversationUUID
            guard let callID = self.callIDs.withLock({ $0[uuid]?.callID }) else {
                action.fail()
                return
            }
            switch action {
            case let end as EndConversationAction:
                // 先移除页面关联和未完成的接听，再投递拒接或挂断。
                self.callIDs.withLock { _ = $0.removeValue(forKey: uuid) }
                self.pendingAppJoins.removeValue(forKey: uuid)?.completion(false)
                self.pendingJoins.removeValue(forKey: uuid)?.fail()
                self.resetAnswerAudio(uuid)
                VoIPDataSyncHandler.shared.handleSystemAction(callID: callID, accept: false)
                end.fulfill(dateEnded: Date())
            case let join as JoinConversationAction:
                guard self.answerAudio?.uuid != uuid else {
                    join.fail()
                    return
                }
                // 系统负责激活音频，先声明通话类别，让锁屏接听可以建立媒体。
                let audio = AVAudioSession.sharedInstance()
                if audio.category != .playAndRecord {
                    try? audio.setCategory(.playAndRecord, mode: .voiceChat)
                }
                if let oldAudio = self.answerAudio { self.resetAnswerAudio(oldAudio.uuid) }
                self.answerAudio = (uuid, false, [])
                self.pendingJoins[uuid] = join
                // 系统收到 App 的接听动作后先停止来电响铃，等待 SDK 确认接通。
                if let conversation = self.activeConversation(uuid) {
                    manager.reportConversationEvent(.conversationStartedConnecting(Date()), for: conversation)
                }
                if let appJoin = self.pendingAppJoins.removeValue(forKey: uuid) {
                    // Flutter 的应用内接听已在等待回包，回推系统按钮事件会重复进入同一接听任务。
                    appJoin.completion(true)
                } else {
                    VoIPDataSyncHandler.shared.handleSystemAction(callID: callID, accept: true)
                }
            case let mute as MuteConversationAction:
                VoIPDataSyncHandler.shared.setSystemMute(mute.isMuted)
                mute.fulfill()
            default:
                action.fail()
            }
        }
    }

    /// 系统接听超时后释放原操作，迟到的 SDK 回包不再完成该系统动作。
    func conversationManager(_ manager: ConversationManager, timedOutPerforming action: ConversationAction) {
        DispatchQueue.main.async {
            let uuid = action.conversationUUID
            if self.pendingAppJoins[uuid]?.actionID == action.uuid {
                self.pendingAppJoins.removeValue(forKey: uuid)?.completion(false)
            }
            guard self.pendingJoins[uuid]?.uuid == action.uuid else { return }
            self.pendingJoins.removeValue(forKey: uuid)
            self.resetAnswerAudio(uuid)
        }
    }

    /// 系统重置后废弃旧 UUID，后续按钮只能匹配新上报的来电。
    func conversationManagerDidReset(_ manager: ConversationManager) {
        DispatchQueue.main.async {
            self.callIDs.withLock { $0.removeAll() }
            let appJoins = self.pendingAppJoins.values
            self.pendingAppJoins.removeAll()
            appJoins.forEach { $0.completion(false) }
            self.pendingJoins.removeAll()
            if let audio = self.answerAudio { self.resetAnswerAudio(audio.uuid) }
        }
    }

    func conversationManagerDidBegin(_ manager: ConversationManager) {}
    func conversationManager(_ manager: ConversationManager, conversationChanged conversation: Conversation) {}
    /// 只有系统正式激活录音后才允许接听流程准备设备。
    func conversationManager(_ manager: ConversationManager, didActivate audioSession: AVAudioSession) {
        DispatchQueue.main.async {
            guard let audio = self.answerAudio else { return }
            self.answerAudio = (audio.uuid, true, [])
            audio.waiters.forEach { $0(true) }
        }
    }

    /// 系统音频暂停后，随后到达的设备准备继续等待下一次激活。
    func conversationManager(_ manager: ConversationManager, didDeactivate audioSession: AVAudioSession) {
        DispatchQueue.main.async {
            self.answerAudio?.ready = false
        }
    }
}

/// 在 PushKit 回调所在线程启动首段上报，挂起后的续体交给并发队列。
@available(iOS 18.0, *)
private final class VoIPReportExecutor: TaskExecutor {
    /// 每次上报单独创建执行器，仅第一个任务片段需要在回调返回前运行。
    private let hasStarted = OSAllocatedUnfairLock(initialState: false)

    func enqueue(_ job: consuming ExecutorJob) {
        let startsHere = hasStarted.withLock {
            guard !$0 else { return false }
            $0 = true
            return true
        }
        if startsHere {
            job.runSynchronously(on: asUnownedTaskExecutor())
        } else {
            let job = UnownedJob(job)
            DispatchQueue.global(qos: .userInitiated).async {
                job.runSynchronously(on: self.asUnownedTaskExecutor())
            }
        }
    }
}
