import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart' show CallMessageDeviceState;
import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'bridge/bootloader/bootloader.dart';
import 'control/group_control_transport.dart';
import 'manager/call_manager.dart' show CallManager;
import 'manager/group_call_result_tracker.dart' show GroupCallResultHandler;
import 'manager/group_call_recording.dart' show GroupCallRecordingHandler;
import 'state/group_call_metadata.dart'
    show EndGroupCallIfLastConnected, GroupCallStartedHandler;
import 'manager/group_call_attendance_tracker.dart' show GroupCallAttendanceHandler;
import 'manager/outgoing_call_status.dart'
    show CallNetworkPrecheck, OutgoingCallStatus;

export 'manager/group_call_recording.dart' show GroupCallRecordingHandler;
export 'manager/call_message_device_tracker.dart' show RemoteCallOccupancy;
export 'manager/outgoing_call_status.dart'
    show
        CallNetworkPrecheck,
        CallNetworkPrecheckResult,
        OutgoingCallDecision,
        OutgoingCallStatus;

/// 当前已选联系人的通话资料；本人、呼叫中和通话中的联系人锁定。
typedef GroupCallPickerContact = ({
  String id,
  String name,
  String? avatar,
  bool locked,
});

/// 宿主选人入口；返回可编辑名单，固定联系人仅供展示，取消返回空值。
/// groupId 为空表示独立多人，maxInvitees 为扣除固定成员后的可编辑人数。
typedef GroupMemberPicker = Future<List<String>?> Function(BuildContext context,
    String? groupId, List<GroupCallPickerContact> contacts, int maxInvitees);

/// 宿主按当前登录账号查询真实机构岗位副标题；返回键必须是请求中的腾讯用户 ID。
typedef GroupMemberSubtitleLoader = Future<Map<String, String>> Function(
    String accountId, List<String> userIds);

/// 向宿主提供通话及外观接入点，媒体和信令由腾讯 SDK 管理。
abstract class TUICallKit {
  static final TUICallKit _instance = TUICallKitImpl.instance;
  static TUICallKit get instance => _instance;

  /// 宿主按当前登录装配通话前网络自检；未设置时保持原有流程。
  static void setNetworkPrecheck(CallNetworkPrecheck? precheck) {
    CallManager.instance.networkPrecheck = precheck;
  }

  /// 群聊和临时多人均按真实在房成员判断。邀请中、重复成员和空账号不能凑足三人。
  static bool matchesTransferRoom(
    CallState state, {
    required String account,
    required String callId,
    required String roomId,
  }) {
    final call = state.activeCall.value;
    final self = state.selfInfo.value;
    if (account.isEmpty || callId.isEmpty || roomId.isEmpty ||
        call.callId != callId || call.roomId != roomId ||
        self.id != account || self.status != CallParticipantStatus.accept) {
      return false;
    }
    return state.allParticipants.value
        .where((user) => user.status == CallParticipantStatus.accept)
        .map((user) => user.id)
        .where((id) => id.isNotEmpty && id != account)
        .toSet().length >= 2;
  }

  /// 只允许已接通的多人房间主动离场。服务端离场需另行核验。
  static Future<bool> leaveGroupForTransfer({
    required String account,
    required String callId,
    required String roomId,
  }) {
    if (usesNativeHarmonyCallKit ||
        !matchesTransferRoom(CallStore.shared.state,
            account: account, callId: callId, roomId: roomId)) {
      return Future.value(false);
    }
    // 与用户按下退出按钮共用防重、主持交接和录制收尾。核验与提交之间不能异步等待。
    return CallManager.instance.hangup();
  }

  /// 鸿蒙由原生 CallKit 持有通话状态，通话页面使用原生窗口或鸿蒙展示层。
  static bool get usesNativeHarmonyCallKit =>
      Platform.operatingSystem == 'ohos';

  /// 鸿蒙无需启动 Android 和 iOS 使用的 Flutter 通话路由监听。
  static NavigatorObserver navigatorObserver = usesNativeHarmonyCallKit
      ? NavigatorObserver()
      : Bootloader.instance;

  /// login TUICallKit
  ///
  /// @param sdkAppId      sdkAppId
  /// @param userId        userId
  /// @param userSig       userSig
  ///
  /// 登录 TUICallKit
  ///
  /// @param sdkAppId sdkAppId @param userId 用户ID @param userSig 用户签名
  Future<CompletionHandler> login(
    int sdkAppId,
    String userId,
    String userSig,
  ) async {
    // TODO: implement login
    //
    // TODO：实现登录
    throw UnimplementedError();
  }

  /// 宿主已登录聊天时，仅启动通话引擎并返回结果，由宿主决定是否提示。
  Future<CompletionHandler> loginCallOnly(
    int sdkAppId,
    String userId,
    String userSig,
  );

  /// 结束当前通话后释放引擎和监听，Flutter 聊天的退出由宿主负责。
  Future<void> logoutCallOnly();

  /// Android 推送唤醒时恢复当前账号通话引擎的 Dart 回调绑定。
  void restoreAndroidCallCallbacks(String userId);

  /// logout TUICallKit
  ///
  ///
  /// 登出 TUICallKit
  Future<void> logout() async {
    // TODO: implement logout
    //
    // TODO：实现登出
    throw UnimplementedError();
  }

  /// Set user profile
  ///
  /// @param nickname User name, which can contain up to 500 bytes
  /// @param avatar   User profile photo URL, which can contain up to 500 bytes
  ///                 For example: https://liteav.sdk.qcloud.com/app/res/picture/voiceroom/avatar/user_avatar1.png
  /// @param callback Set the result callback
  ///
  /// 设置用户资料
  ///
  /// @param nickname 用户名，最多可包含500字节 @param avatar 用户头像URL，最多可包含500字节
  ///
  /// @param callback 设置结果回调
  Future<CompletionHandler> setSelfInfo(String nickname, String avatar) async {
    // TODO: implement setSelfInfo
    //
    // TODO: 实现 setSelfInfo
    throw UnimplementedError();
  }

  /// Make a call
  ///
  /// @param userIdList    List of userId
  /// @param callMediaType Call type
  /// @param params        Call extension parameters
  ///
  /// 发起通话
  ///
  /// @param userIdList 用户ID列表 @param callMediaType 通话类型 @param params 通话扩展参数
  Future<CompletionHandler> calls(
    List<String> userIdList,
    CallMediaType callMediaType, [
    CallParams? params,
  ]) async {
    // TODO: implement calls
    //
    // TODO: 实现 calls
    throw UnimplementedError();
  }

  /// 用户主动拨号时先授权并在呼叫页展示准备状态，宿主校验成功才发送邀请。
  /// [validate] 可核对业务权限，失败信息由收起呼叫浮层后的统一提示展示。
  Future<void> startOutgoingCall(
    List<String> ids,
    CallMediaType mediaType, {
    CallParams? params,
    Future<void> Function()? validate,
  });

  /// 使用服务端分配的 [callId] 加入当前通话。
  /// 鸿蒙群入口可传 [mediaType]，以便在加入前申请对应设备权限。
  Future<void> join(String callId, {CallMediaType? mediaType});

  /// Set the ringtone (preferably shorter than 30s)
  ///
  /// First introduce the ringtone resource into the project
  /// Then set the resource as a ringtone
  ///
  /// @param filePath Callee ringtone path
  ///
  /// 设置铃声（最好不超过30秒）
  ///
  /// 先将铃声资源导入项目，然后将该资源设置为铃声
  ///
  /// @param filePath 被叫铃声路径
  Future<void> setCallingBell(String assetName) async {
    // TODO: implement setCallingBell
    //
    // TODO: 实现 setCallingBell
    throw UnimplementedError();
  }

  ///Enable the mute mode (the callee doesn't ring)
  ///
  /// 启用静音模式（被叫不响铃）
  Future<void> enableMuteMode(bool enable) async {
    // TODO: implement enableMuteMode
    //
    // TODO: 实现 enableMuteMode
    throw UnimplementedError();
  }

  ///Enable the floating window
  ///
  /// 启用悬浮窗口
  Future<void> enableFloatWindow(bool enable) async {
    // TODO: implement enableFloatWindow
    //
    // 待办：实现 enableFloatWindow
    throw UnimplementedError();
  }

  Future<void> enableVirtualBackground(bool enable) async {
    // TODO: implement enableVirtualBackground
    //
    // 待办：实现 enableVirtualBackground
    throw UnimplementedError();
  }

  /// Enable AI Transcriber
  ///
  /// 启用 AI 转录功能
  Future<void> enableAITranscriber(bool enable) async {
    // TODO: implement enableAITranscriber
    //
    // 待办：实现 enableAITranscriber
    throw UnimplementedError();
  }

  void enableIncomingBanner(bool enable);

  /// 注册群与独立多人通话的追加选人入口；返回 null 表示取消。
  void setGroupMemberPicker(GroupMemberPicker? picker);

  /// 为单聊对端及多人通话成员注册机构岗位来源；传 null 清除展示资料。
  void setGroupMemberSubtitleLoader(GroupMemberSubtitleLoader? loader);

  /// 注册已登录 IM 的在线会控通道；null 立即撤销旧 session 并清理待执行命令。
  void setGroupControlTransport(GroupControlTransport? transport);

  /// IM 重连成功后请求当前策略，不从聊天历史重放旧设备命令。
  void syncGroupControlPolicy();

  /// 注册本人通话结果发布器，发送失败传播为记录失败，不影响 SDK 媒体清理。
  void setGroupCallResultHandler(GroupCallResultHandler? handler);

  /// 由原主叫上报中途参会变化，宿主使用同一条群通话消息维护结果。
  void setGroupCallAttendanceHandler(GroupCallAttendanceHandler? handler);

  /// 注册群通话和临时多人发起通知发布器，随宿主登录装配和清除。
  void setGroupCallStartedHandler(GroupCallStartedHandler? handler);

  /// 按宿主登录会话接入主叫准备和接通绑定，退出时传空值撤销旧请求。
  void setOutgoingCallStatus(OutgoingCallStatus? status);

  /// 注册 Android 和 iOS 最后离会时的原场次关闭请求，null 清除会话绑定。
  void setEndGroupCallIfLastConnected(EndGroupCallIfLastConnected? handler);

  /// 绑定已登录宿主的云端录制时间接口，传 null 禁用入口并清理本端片段状态。
  void setGroupCallRecordingHandler(GroupCallRecordingHandler? handler);

  /// 当前已由 SDK 确认接通的 OA 群或多人呼叫，用于更新原发起气泡。
  ValueListenable<String?> get acceptedCallAttempt;

  /// 当前登录会话中可用于聊天展示的本机参与和跨设备接听状态。
  ValueListenable<CallMessageDeviceState> get callMessageDeviceState;

  /// 设置已由宿主读取的群名称，供群通话标题展示。
  void setGroupCallTitle(String groupId, String title);

  /// Call experimental interface
  ///
  /// @param jsonObject
  ///
  /// 调用实验接口
  Future<void> callExperimentalAPI(String json) async {
    // TODO: implement callExperimentalAPI
    //
    // 待办：实现 callExperimentalAPI
    throw UnimplementedError();
  }
}
