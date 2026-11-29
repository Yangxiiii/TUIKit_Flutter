//
//  VoIPDataSyncHandler.swift
//  Pods
//
//  Created by vincepzhang on 2025/9/22.
//

import CallKit
import Foundation
import ImSDK_Plus
import ObjectiveC.runtime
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
    func callMethodSystemPhoneConnected()
}

/// 同步系统来电界面和 Flutter 通话状态，并协调已接通语音被系统电话中断。
class VoIPDataSyncHandler: NSObject, TUIServiceProtocol, TUICallObserver, CXCallObserverDelegate {
    /// 腾讯扩展当前展示的来电标识。读取和写入均在主线程执行。
    private static var pushedCallID: String?

    /// 已转交接听动作的场次，迟到的推送资料不得再次把系统会话改成待接听。
    private static var forwardedAcceptCallID: String?

    /// 只准备 App 的来电页面，由原有系统接听动作决定何时接通。
    private static let incomingPageMethod = "voipIncoming"

    /// 腾讯扩展的 TUICore 接听和结束事件没有通话 ID，在 PushKit 回调中补齐。
    static func installPushObserver() {
        _ = pushObserver
    }

    /// 仅安装一次扩展回调观察，SDK 提供带通话 ID 的动作回调后即可移除。
    private static let pushObserver: Void = {
        let selector = #selector(PKPushRegistryDelegate.pushRegistry(_:didReceiveIncomingPushWith:for:completion:))
        guard let receiver = NSClassFromString("TUIVoIPExtension.PushKitReceiver"),
              let method = class_getInstanceMethod(receiver, selector),
              method_getNumberOfArguments(method) == 6 else { return }

        typealias PushCompletion = @convention(block) () -> Void
        typealias ReceivePush = @convention(c) (
            AnyObject, Selector, PKPushRegistry, PKPushPayload, PKPushType, PushCompletion
        ) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: ReceivePush.self)
        let observe: @convention(block) (
            AnyObject, PKPushRegistry, PKPushPayload, PKPushType, PushCompletion
        ) -> Void = { receiver, registry, payload, pushType, completion in
            let invitation = pushType == .voIP
                ? VoIPDataSyncHandler.readPushInvitation(payload.dictionaryPayload) : nil
            if let invitation {
                // 腾讯的 PushKit 回调返回前可能等待数秒，先让 Flutter 准备匹配的来电页面。
                DispatchQueue.main.async {
                    VoIPDataSyncHandler.pushedCallID = invitation.id
                    guard UIApplication.shared.applicationState != .active else { return }
                    TUICore.callService(
                        TUICore_TUICallingService,
                        method: VoIPDataSyncHandler.incomingPageMethod,
                        param: ["callId": invitation.id]
                    )
                }
                // 给扩展留出同步解析载荷的时间，避免等系统界面上报完成才初始化待接听状态。
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) {
                    VoIPDataSyncHandler.syncPushInvitation(invitation)
                }
            }
            // 保留腾讯原始上报、系统界面展示及 PushKit completion 的处理顺序。
            original(receiver, selector, registry, payload, pushType, completion)
            guard let invitation else { return }
            // 若提前通知赶在腾讯解析前，原回调返回后补齐当前场次的资料。
            DispatchQueue.main.async {
                VoIPDataSyncHandler.syncPushInvitation(invitation)
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(observe))
    }()

    /// 推送提供系统界面的初始资料，接听已发出或场次已切换时保留当前状态。
    private static func syncPushInvitation(
        _ invitation: (id: String, callerID: String?, mediaType: TUICallMediaType?)
    ) {
        guard pushedCallID == invitation.id,
              forwardedAcceptCallID != invitation.id,
              let callerID = invitation.callerID,
              let mediaType = invitation.mediaType else { return }
        let userID = V2TIMManager.sharedInstance().getLoginUser()
        let calleeIDs = userID.map { $0.isEmpty ? [] : [$0] } ?? []
        updateVoIPInfo(callerId: callerID, calleeList: calleeIDs, groupId: "", mediaType: mediaType)
    }

    /// 从腾讯来电 ext 读取通话 ID 和系统界面的待接听信息。
    private static func readPushInvitation(_ payload: [AnyHashable: Any]) -> (
        id: String, callerID: String?, mediaType: TUICallMediaType?
    )? {
        guard let ext = payload["ext"] as? String,
              let content = readJSONObject(ext),
              let voip = content["voip_ext"] as? [String: Any],
              voip["voip_type"] as? String == "call",
              let callID = content["call_id"] as? String, !callID.isEmpty else { return nil }
        // extra_info 是独立的 JSON 字符串，完整群组资料随后由通话引擎提供。
        let extraInfo = (content["extra_info"] as? String).flatMap(readJSONObject)
        let callerID = (extraInfo?["inviterId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let mediaType: TUICallMediaType?
        switch voip["voip_media_type"] as? String {
        case "audio": mediaType = .audio
        case "video": mediaType = .video
        default: mediaType = nil
        }
        return (callID, callerID, mediaType)
    }

    /// 仅接收 JSON 对象，非法或缺失的扩展字段交由引擎来电补齐。
    private static func readJSONObject(_ source: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(source.utf8))) as? [String: Any]
    }

    let TUICore_TUICore_TUIVoIPExtensionNotify_MuteSubKey_IsMuteKey = "TUICore_TUICore_TUIVoIPExtensionNotify_MuteSubKey_IsMuteKey"
    /// 腾讯扩展使用此键读取媒体类型，当前 TUICore 头文件未公开该常量。
    private static let mediaTypeKey = "TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_MediaTypeKey"

    let TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute = "TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute"
    let TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice = "TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice"
    let TUICore_TUICallingService_ShowCallingViewMethod_UserIDsKey = "TUICore_TUICallingService_ShowCallingViewMethod_UserIDsKey"
    let TUICore_TUICallingService_ShowCallingViewMethod_CallTypeKey = "TUICore_TUICallingService_ShowCallingViewMethod_CallTypeKey"
    
    weak var voipDataSyncHandlerDelegate: VoIPDataSyncHandlerDelegate?

    /// 观察已接通语音期间新出现的系统来电，排除进入房间前已有的 CallKit 来电。
    private let phoneObserver = CXCallObserver()
    /// 当前观察系统电话的语音场次，避免上一通结束时移除下一通的观察器。
    private var phoneObservedCallID: String?
    /// 按 UUID 关联同一个来电的响铃与接通事件。
    private var ringingPhoneCalls = Set<UUID>()
    
    override init() {
        super.init()
        TUICallEngine.createInstance().addObserver(self)
    }
    
    /// 接收 TUICore 的系统通话请求。操作异步交给 Flutter，服务无需同步返回值。
    func onCall(_ method: String, param: [AnyHashable: Any]?) -> Any? {
        let handleAction = { [weak self] in
            guard let self, let delegate = self.voipDataSyncHandlerDelegate else { return }
            switch method {
            case TUICore_TUICallingService_SetAudioPlaybackDeviceMethod:
                guard let audioPlaybackDevice = param?[self.TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice]
                    as? TUIAudioPlaybackDevice else { return }
                delegate.callMethodVoipChangeAudioPlaybackDevice(audioPlaybackDevice: audioPlaybackDevice)
            case TUICore_TUICallingService_SetIsMicMuteMethod:
                guard let isMicMute = param?[self.TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute]
                    as? Bool else { return }
                delegate.callMethodVoipChangeMute(mute: isMicMute)
            case Self.incomingPageMethod:
                guard let callID = param?["callId"] as? String, !callID.isEmpty else { return }
                delegate.callMethodVoipIncoming(callID: callID)
            case TUICore_TUICallingService_HangupMethod:
                guard let callID = Self.pushedCallID else { return }
                delegate.callMethodVoipHangup(callID: callID)
            case TUICore_TUICallingService_AcceptMethod:
                guard let callID = Self.pushedCallID else { return }
                Self.forwardedAcceptCallID = callID
                delegate.callMethodVoipAccept(callID: callID)
            default:
                return
            }
        }
        // 在主线程上立即读取本次系统动作的通话 ID，避免被后到的 PushKit 回调覆盖。
        if Thread.isMainThread {
            handleAction()
        } else {
            DispatchQueue.main.async(execute: handleAction)
        }
        return nil
    }
    
    func setVoIPMute(_ mute: Bool) {
        TUICore.notifyEvent(TUICore_TUIVoIPExtensionNotify,
                            subKey: TUICore_TUICore_TUIVoIPExtensionNotify_MuteSubKey,
                            object: nil,
                            param: [TUICore_TUICore_TUIVoIPExtensionNotify_MuteSubKey_IsMuteKey: mute])
    }
    
    func closeVoIP() {
        TUICore.notifyEvent(TUICore_TUIVoIPExtensionNotify,
                            subKey: TUICore_TUICore_TUIVoIPExtensionNotify_EndSubKey,
                            object: nil,
                            param: nil)
    }
    
    func connectVoIP() {
        TUICore.notifyEvent(TUICore_TUIVoIPExtensionNotify,
                            subKey: TUICore_TUICore_TUIVoIPExtensionNotify_ConnectedKey,
                            object: nil,
                            param: nil)
    }
    
    /// 结束与接听按钮的转发依赖扩展内的待接听状态。
    private static func updateVoIPInfo(callerId: String, calleeList: [String], groupId: String, mediaType: TUICallMediaType) {
        TUICore.notifyEvent(TUICore_TUIVoIPExtensionNotify,
                            subKey: TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey,
                            object: nil,
                            param: [TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_InviterIdKey: callerId,
                                    TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_InviteeListKey: calleeList,
                                    TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_GroupIDKey: groupId,
                                    mediaTypeKey: mediaType.rawValue])
    }
    
    /// 引擎补齐同一场次的成员和群组资料；上一通的迟到回调不得更新系统界面。
    func onCallReceived(
        _ callId: String, callerId: String, calleeIdList: [String],
        mediaType: TUICallMediaType, info: TUICallObserverExtraInfo
    ) {
        DispatchQueue.main.async {
            guard Self.pushedCallID == callId, Self.forwardedAcceptCallID != callId else { return }
            Self.updateVoIPInfo(
                callerId: callerId, calleeList: calleeIdList,
                groupId: info.chatGroupId ?? "", mediaType: mediaType
            )
        }
    }
    
    /// 原生与 Flutter 可先后收到结束事件，同一通话只请求关闭一次。
    func finishVoIP(callID: String) {
        DispatchQueue.main.async { [weak self] in
            guard Self.pushedCallID == callID else { return }
            // 先清除匹配关系，系统关闭随后触发的挂断动作无需再次发往通话引擎。
            Self.pushedCallID = nil
            Self.forwardedAcceptCallID = nil
            self?.closeVoIP()
        }
    }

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
        DispatchQueue.main.async { [weak self] in
            guard let self, self.phoneObservedCallID == callId else { return }
            self.stopObservingPhone()
        }
    }

    /// 系统来电按通话 ID 更新；所有已接通语音都继续响应系统电话中断。
    func onCallBegin(callId: String, mediaType: TUICallMediaType, info: TUICallObserverExtraInfo) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if Self.pushedCallID == callId {
                self.connectVoIP()
            }
            guard mediaType == .audio, self.phoneObservedCallID != callId else { return }
            self.stopObservingPhone()
            self.phoneObservedCallID = callId
            self.phoneObserver.setDelegate(self, queue: .main)
        }
    }

    /// 响铃后接通才结束应用语音，直接挂断或拒接只丢弃该系统来电的凭据。
    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        guard phoneObservedCallID != nil && !call.isOutgoing else { return }
        if call.hasEnded {
            ringingPhoneCalls.remove(call.uuid)
        } else if !call.hasConnected {
            ringingPhoneCalls.insert(call.uuid)
        } else if ringingPhoneCalls.remove(call.uuid) != nil {
            stopObservingPhone()
            voipDataSyncHandlerDelegate?.callMethodSystemPhoneConnected()
        }
    }

    /// 通话结束后撤销委托并清除本场留下的系统来电状态。
    private func stopObservingPhone() {
        phoneObservedCallID = nil
        ringingPhoneCalls.removeAll()
        phoneObserver.setDelegate(nil, queue: nil)
    }
}
