//
//  VoIPDataSyncHandler.swift
//  Pods
//
//  Created by vincepzhang on 2025/9/22.
//

import RTCRoomEngine
import TUICore
import CallKit

protocol VoIPDataSyncHandlerDelegate: NSObject {
    func callMethodVoipChangeMute(mute: Bool)
    func callMethodVoipChangeAudioPlaybackDevice(audioPlaybackDevice: TUIAudioPlaybackDevice)
    func callMethodVoipHangup()
    func callMethodVoipAccept()
    func callMethodSystemPhoneConnected()
}

/// 在通话引擎、Flutter 与系统来电界面之间同步操作和状态。
class VoIPDataSyncHandler: NSObject, TUIServiceProtocol, TUICallObserver, CXCallObserverDelegate {
    let TUICore_TUICore_TUIVoIPExtensionNotify_MuteSubKey_IsMuteKey = "TUICore_TUICore_TUIVoIPExtensionNotify_MuteSubKey_IsMuteKey"
    let TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_InviterIdKey = "TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_InviterIdKey"
    let TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_InviteeListKey = "TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_InviteeListKey"
    let TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_GroupIDKey = "TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_GroupIDKey"
    let TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_MediaTypeKey = "TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_MediaTypeKey"

    let TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute = "TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute"
    let TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice = "TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice"
    let TUICore_TUICallingService_ShowCallingViewMethod_UserIDsKey = "TUICore_TUICallingService_ShowCallingViewMethod_UserIDsKey"
    let TUICore_TUICallingService_ShowCallingViewMethod_CallTypeKey = "TUICore_TUICallingService_ShowCallingViewMethod_CallTypeKey"
    
    weak var voipDataSyncHandlerDelegate: VoIPDataSyncHandlerDelegate?

    /// 观察已接通语音期间新出现的系统来电，排除进入房间前已有的 CallKit 来电。
    private let phoneObserver = CXCallObserver()
    /// 只在本场语音接通后处理新的电话状态。
    private var monitoringPhone = false
    /// 按 UUID 关联同一个来电的响铃与接通事件。
    private var ringingPhoneCalls = Set<UUID>()
    
    override init() {
        super.init()
        TUICallEngine.createInstance().addObserver(self)
    }
    
    func onCall(_ method: String, param: [AnyHashable : Any]) {
        if method == TUICore_TUICallingService_SetAudioPlaybackDeviceMethod {
            guard let audioPlaybackDevice = param[TUICore_TUICallingService_SetAudioPlaybackDevice_AudioPlaybackDevice]
                    as? TUIAudioPlaybackDevice else { return }
            if self.voipDataSyncHandlerDelegate != nil && ((self.voipDataSyncHandlerDelegate?.responds(to: Selector(("callMethodVoipChangeAudioPlaybackDevice")))) != nil) {
                self.voipDataSyncHandlerDelegate?.callMethodVoipChangeAudioPlaybackDevice(audioPlaybackDevice: audioPlaybackDevice)
            }
        } else if method == TUICore_TUICallingService_SetIsMicMuteMethod {
            guard let isMicMute = param[TUICore_TUICallingService_SetIsMicMuteMethod_IsMicMute]
                    as? Bool else { return }
            if self.voipDataSyncHandlerDelegate != nil && ((self.voipDataSyncHandlerDelegate?.responds(to: Selector(("callMethodVoipChangeMute")))) != nil) {
                self.voipDataSyncHandlerDelegate?.callMethodVoipChangeMute(mute: isMicMute)
            }
        }
        
        else if method == TUICore_TUICallingService_HangupMethod {
            if self.voipDataSyncHandlerDelegate != nil && ((self.voipDataSyncHandlerDelegate?.responds(to: Selector(("callMethodVoipHangup")))) != nil) {
                self.voipDataSyncHandlerDelegate?.callMethodVoipHangup()
            }
        } else if method == TUICore_TUICallingService_AcceptMethod {
            if self.voipDataSyncHandlerDelegate != nil && ((self.voipDataSyncHandlerDelegate?.responds(to: Selector(("callMethodVoipAccept")))) != nil) {
                self.voipDataSyncHandlerDelegate?.callMethodVoipAccept()
            }
        }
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
    
    func updateVoIPInfo(callerId: String, calleeList: [String], groupId: String, mediaType: TUICallMediaType) {
        TUICore.notifyEvent(TUICore_TUIVoIPExtensionNotify,
                            subKey: TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey,
                            object: nil,
                            param: [TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_InviterIdKey: callerId,
                                    TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_InviteeListKey: calleeList,
                                    TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_GroupIDKey: groupId,
                                    TUICore_TUICore_TUIVoIPExtensionNotify_UpdateInfoSubKey_MediaTypeKey: mediaType.rawValue])
    }
    
    func onCallReceived(callerId: String, calleeIdList: [String], groupId: String?, callMediaType: TUICallMediaType, userData: String?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { return }
            self.updateVoIPInfo(callerId: callerId, calleeList: calleeIdList, groupId: groupId ?? "", mediaType: callMediaType)
        }
    }
    
    func onCallCancelled(callerId: String) {
        closeVoIP()
    }

    /// 其他设备接听属于本端未接通场景，需要关闭已展示的系统来电。
    func onCallNotConnected(
        callId: String,
        mediaType: TUICallMediaType,
        reason: TUICallEndReason,
        userId: String,
        info: TUICallObserverExtraInfo
    ) {
        if reason == .otherDeviceAccepted {
            closeVoIP()
        }
    }
    
    func onCallEnd(roomId: TUIRoomId, callMediaType: TUICallMediaType, callRole: TUICallRole, totalTime: Float) {
        DispatchQueue.main.async { [weak self] in self?.stopObservingPhone() }
        closeVoIP()
    }
    
    func onCallBegin(roomId: TUIRoomId, callMediaType: TUICallMediaType, callRole: TUICallRole) {
        connectVoIP()
        guard callMediaType == .audio else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.monitoringPhone = true
            self.phoneObserver.setDelegate(self, queue: .main)
        }
    }

    /// 响铃后接通才结束应用语音，直接挂断或拒接只丢弃该系统来电的凭据。
    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        guard monitoringPhone && !call.isOutgoing else { return }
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
        monitoringPhone = false
        ringingPhoneCalls.removeAll()
        phoneObserver.setDelegate(nil, queue: nil)
    }
}
