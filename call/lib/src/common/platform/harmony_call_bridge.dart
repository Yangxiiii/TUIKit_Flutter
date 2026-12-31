import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/services.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show queryHasActiveGroupCall;
import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:tuikit_atomic_x/base_component/utils/tui_event_bus.dart';

import '../../manager/call_push_channel.dart';
import '../../manager/outgoing_call_status.dart';
import '../../state/group_call_metadata.dart';
import '../../tui_call_kit.dart' show GroupMemberSubtitleLoader;
import '../utils/error_parser.dart';

/// 管理鸿蒙原生通话登录及呼叫入口，兼容由宿主独立管理 Flutter 聊天的模式。
final class HarmonyCallBridge implements TUIObserver {
  HarmonyCallBridge(
    this._logger, {
    required ActionGuard guard,
    LoginStore? chatLoginStore,
    MethodChannel channel = const MethodChannel('tencent_calls_uikit'),
    MethodChannel organizationChannel = const MethodChannel(
      'tencent_calls_uikit/harmony_organization',
    ),
  }) : _guard = guard,
       _chatLoginStore = chatLoginStore ?? LoginStore.shared,
       _channel = channel,
       _organizationChannel = organizationChannel;

  final AppLogger _logger;

  /// 与鸿蒙插件共用方法名和参数格式；媒体采集与渲染在原生侧。
  final MethodChannel _channel;

  /// 原生窗口只请求当前来电人的组织副标题，不通过通道共享业务凭证。
  final MethodChannel _organizationChannel;

  /// 聊天和原生通话使用两个 Store，登录代次须一致。
  final LoginStore _chatLoginStore;

  /// 聊天事件与宿主多人入口共用同一个原生准入过程。
  final ActionGuard _guard;

  /// 原生成功发起多人通话后，由当前宿主会话发布通话起始消息。
  GroupCallStartedHandler? onGroupCallStarted;

  /// 与原生接通事件配对，只有本轮主叫成功后才允许绑定。
  final outgoingBinding = OutgoingCallBinding();

  /// 原生尚未完成的主叫请求，防止重拨复用已取消请求的通道回执。
  OutgoingCallCancellation? _submitting;

  /// 原生持有实际通话状态，清理前只检查忙线，不重新请求媒体权限。
  Future<OutgoingCallDecision> prepareOutgoingStatus(
    String account,
    bool Function() isCurrent,
  ) async {
    if (!isCurrent()) return OutgoingCallDecision.stop;
    final epoch = _sessionEpoch;
    // 原生接收撤销指令后会立即关页，重拨还要等待腾讯确认旧邀请已撤销。
    bool? confirmed;
    try {
      confirmed = await _channel.invokeMethod<bool>('harmonyWaitForHangup');
    } on MissingPluginException {
      // 旧插件没有独立回执，仍使用原来的本机忙线和群占用校验。
    }
    if (!isCurrent() || epoch != _sessionEpoch || account != _accountId) {
      return OutgoingCallDecision.stop;
    }
    if (confirmed == false) throw StateError('上一通挂断未确认，请稍后重试');
    final status = outgoingBinding.service;
    if (status == null) return OutgoingCallDecision.ready;
    return status.prepare(
      account,
      () => isCurrent() && epoch == _sessionEpoch && account == _accountId,
      () async =>
          await _channel.invokeMethod<bool>('harmonyAuthorizeOutgoingMedia', {
            'checkOnly': true,
          }) == true,
    );
  }

  /// 已接入宿主界面时，聊天和联系人事件沿用呼叫页的准备状态。
  Future<void> Function(List<String>, CallMediaType, CallParams)?
  onOutgoingCall;

  /// 使用当前登录的异端接听状态，防止本机撤铃后直接提交另一场加入。
  bool Function(String account, String target)? blocksOtherCall;

  /// 仅当前成功登录代次可接收聊天呼叫事件。
  bool _subscribed = false;

  /// 原生登录所属账号；登出后不允许迟到的选人结果发起呼叫。
  String? _accountId;

  /// 仅成功登录后提供账号，登出开始即撤销原生通话记录的写入资格。
  String? get accountId => _accountId;

  /// 判断准备期是否发生同账号重登，避免旧请求只凭账号一致而放行。
  int get sessionEpoch => _sessionEpoch;

  /// 登录和登出共同递增，迟到的原生登录不能恢复旧账号或订阅。
  int _sessionEpoch = 0;

  /// 仅当前登录代次可使用的主叫资料，提交失败恢复上一份，重呼重新生成整场标识。
  ({
    List<String> ids,
    CallMediaType mediaType,
    CallParams params,
    String? attemptId,
  })? _lastGroupCall;

  /// 仅供主叫等待正式场次号时使用，重呼参数保留原文，避免把旧轮次带入新通话。
  String? waitingAttempt(String groupId, CallMediaType media) {
    final last = _lastGroupCall;
    if (last == null ||
        last.params.chatGroupId != groupId ||
        last.mediaType != media) {
      return null;
    }
    return last.attemptId;
  }

  /// 更换宿主查询器时，旧数据来源不再交付已发起的请求。
  GroupMemberSubtitleLoader? _organizationLoader;

  /// 串行原生会话操作，保证登出发生在已经开始的登录完成后，避免原生状态逆序。
  Future<void> _sessionChanges = Future<void>.value();

  /// 为原生窗口注册宿主资料查询，换号和登出后拒绝旧账号的结果。
  void setOrganizationLoader(GroupMemberSubtitleLoader? loader) {
    if (identical(loader, _organizationLoader)) return;
    _organizationLoader = loader;
    _organizationChannel.setMethodCallHandler(
      loader == null ? null : (event) => _loadOrganization(event, loader),
    );
    // 原生已有可见资料时先清理，再由当前窗口按新配置重新请求。
    unawaited(
      _channel
          .invokeMethod<void>('harmonyResetPeerOrganization')
          .catchError((Object _) {}),
    );
  }

  /// 只有当前已登录账号可以查询指定对端，查不到时返回空副标题。
  Future<String> _loadOrganization(
    MethodCall event,
    GroupMemberSubtitleLoader loader,
  ) async {
    if (event.method != 'loadPeerOrganization') {
      throw MissingPluginException(event.method);
    }
    final arguments = event.arguments;
    if (arguments is! Map) return '';
    final account = _accountId;
    final userId = arguments['userId'];
    if (account == null ||
        arguments['accountId'] != account ||
        userId is! String ||
        userId.isEmpty ||
        userId == account) {
      return '';
    }
    final epoch = _sessionEpoch;
    try {
      final result = await loader(account, [userId]);
      return epoch == _sessionEpoch &&
              account == _accountId &&
              identical(loader, _organizationLoader)
          ? result[userId]?.trim() ?? ''
          : '';
    } on Object {
      // 查询失败只省略组织，原生接听、拒绝及媒体操作独立运行。
      return '';
    }
  }

  /// 同步原生通话并开放呼叫入口；宿主已管理聊天时仅操作原生 Store。
  Future<CompletionHandler> login({
    required int sdkAppId,
    required String userId,
    required String userSig,
    bool includeChat = true,
  }) async {
    final epoch = ++_sessionEpoch;
    _clearLoginState();
    final operation = _sessionChanges.then((_) async {
      // 等待旧操作结束后只处理最新代次，避免过期凭证登录原生。
      _checkSession(epoch);
      if (includeChat) {
        final chatResult = await _chatLoginStore.login(
          sdkAppID: sdkAppId,
          userID: userId,
          userSig: userSig,
        );
        _checkSession(epoch);
        if (!chatResult.isSuccess) return chatResult;
      }
      try {
        await _channel.invokeMethod<void>('harmonyLogin', {
          'sdkAppId': sdkAppId,
          'userId': userId,
          'userSig': userSig,
          if (xiaomiCallChannelId.isNotEmpty)
            'xiaomiChannelID': xiaomiCallChannelId,
        });
      } catch (_) {
        // 原生登录失败时回收本次聊天登录；已有新操作排队时由新操作接管。
        if (includeChat && epoch == _sessionEpoch) {
          try {
            await _logoutChat();
          } catch (error, stack) {
            _logger.error('鸿蒙通话登录失败后的聊天登出失败', error: error, stackTrace: stack);
          }
        }
        rethrow;
      }
      // 两侧均已就绪才开放入口，迟到的结果不能恢复旧账号订阅。
      _checkSession(epoch);
      _accountId = userId;
      TUIEventBus.shared.subscribe('call.startCall', null, this);
      TUIEventBus.shared.subscribe('call.startJoin', null, this);
      _subscribed = true;
      return CompletionHandler();
    });
    // 当前调用保留失败结果，队尾吸收失败仅为了让后续登出或新登录仍可执行。
    _sessionChanges = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  /// 撤销呼叫入口并清理原生会话，按登录模式决定是否退出 Flutter 聊天。
  Future<void> logout({bool includeChat = true}) async {
    ++_sessionEpoch;
    _clearLoginState();
    final operation = _sessionChanges.then((_) async {
      // 联合登录模式下，即使原生登出失败也要退出由桥管理的聊天。
      try {
        await _channel.invokeMethod<void>('harmonyLogout');
      } finally {
        if (includeChat) await _logoutChat();
      }
    });
    _sessionChanges = operation.catchError((Object _) {});
    await operation;
  }

  /// 保留 Flutter 聊天登出的真实错误，供宿主会话清理感知。
  Future<void> _logoutChat() async {
    final result = await _chatLoginStore.logout();
    if (!result.isSuccess) {
      throw StateError(
        '腾讯云 IM 登出失败：${result.errorCode} ${result.errorMessage}',
      );
    }
  }

  /// 拒绝上一账号或上一次登录代次迟到的操作结果。
  void _checkSession(int epoch) {
    if (epoch != _sessionEpoch) throw StateError('通话登录状态已变更');
  }

  /// 立即禁止业务呼叫并解除订阅，不等待原生登录或登出的异步返回。
  void _clearLoginState() {
    _submitting = null;
    outgoingBinding.end();
    _accountId = null;
    _lastGroupCall = null;
    if (_subscribed) {
      TUIEventBus.shared.unsubscribe('call.startCall', null, this);
      TUIEventBus.shared.unsubscribe('call.startJoin', null, this);
      _subscribed = false;
    }
  }

  /// 直接呼叫返回真实平台结果；群标识和邀请时限传给同一原生 CallKit。
  Future<void> calls(
    List<String> userIds,
    CallMediaType mediaType, [
    CallParams? params,
  ]) =>
      _startCalls(userIds, mediaType, params ?? CallParams(), prepared: false);

  /// 仅向原生请求权限，不查询群属性或发送呼叫。
  Future<bool> authorizeOutgoingMedia(CallMediaType mediaType) async =>
      await _channel.invokeMethod<bool>('harmonyAuthorizeOutgoingMedia', {
        'mediaType': mediaType == CallMediaType.video ? 'video' : 'audio',
      }) ==
      true;

  /// 复用准备阶段的群占用结果，原生继续检查权限、登录代次和本机忙线。
  Future<void> callsPrepared(
    List<String> ids,
    CallMediaType mediaType,
    CallParams params, {
    OutgoingCallCancellation? cancellation,
  }) async {
    if (_submitting?.canceled == true) throw _callBusyError();
    _submitting = cancellation;
    try {
      await _startCalls(ids, mediaType, params,
          prepared: true, cancellation: cancellation);
    } finally {
      if (identical(_submitting, cancellation)) _submitting = null;
    }
  }

  /// 准备页尚无原生展示编号，按本次发起标识取消，不能改用无条件挂断。
  Future<void> _cancelOutgoing(String requestId) async {
    try {
      await _channel.invokeMethod<void>('harmonyCancelOutgoing', {
        'requestId': requestId,
      });
    } on Object {
      // 旧宿主或通道关闭时不能用下一场的展示编号重放挂断。
      _logger.warning('鸿蒙准备页取消呼叫未确认');
    }
  }

  Future<void> _startCalls(
    List<String> ids,
    CallMediaType mediaType,
    CallParams params, {
    required bool prepared,
    OutgoingCallCancellation? cancellation,
  }) => _guard.singleFlight(
    'tim.call.admission',
    () => _calls(ids, mediaType, params,
        prepared: prepared, cancellation: cancellation),
  );

  /// 有编辑结果时使用保存后的名单，沿用原场次参数重新走通话准入和权限检查。
  Future<void> retryGroupCall(
    String groupId,
    CallMediaType mediaType, {
    List<String>? selectedUserIds,
    bool Function()? isCurrent,
  }) =>
      _guard.singleFlight('tim.call.admission', () async {
        final last = _lastGroupCall;
        if (last == null ||
            last.mediaType != mediaType ||
            last.params.chatGroupId != groupId) {
          throw StateError('原通话资料已失效');
        }
        await _calls(
          selectedUserIds ?? last.ids,
          last.mediaType,
          last.params,
          retryCurrent: () => last == _lastGroupCall && (isCurrent?.call() ?? true),
        );
      });

  /// 去重并确认群占用后调用原生通话，真实错误交还调用方。
  Future<void> _calls(
    List<String> userIds,
    CallMediaType mediaType,
    CallParams params, {
    bool prepared = false,
    OutgoingCallCancellation? cancellation,
    bool Function()? retryCurrent,
  }) async {
    final account = _accountId;
    final epoch = _sessionEpoch;
    // SDK 去重后最多容纳八位受邀者和主叫，不能把本人计入受邀名单。
    final ids = List<String>.unmodifiable(userIds.toSet());
    if (account == null) throw StateError('通话未登录');
    if (ids.isEmpty ||
        ids.length > 8 ||
        ids.any(
          (id) => id.trim().isEmpty || id != id.trim() || id == account,
        )) {
      throw ArgumentError('通话成员无效');
    }
    final groupId = params.chatGroupId;
    final userData = params.userData;
    final onStarted = onGroupCallStarted;
    // 有真实群标识时，即使只选中一人也仍然是群呼。
    final isTemporaryMulti = GroupCallMetadata.isTemporaryMulti(userData);
    final isGroup = groupId.isNotEmpty || ids.length > 1 || isTemporaryMulti;
    // 重呼和旧直拨没有准备浮层。结果页超时或查询失败时静默返回，直拨仍交付失败结果。
    if (!prepared && outgoingBinding.service != null) {
      final decision = await prepareOutgoingStatus(
        account,
        retryCurrent ?? () => epoch == _sessionEpoch,
      );
      if (decision == OutgoingCallDecision.stop) {
        if (retryCurrent != null) return;
        throw PlatformException(code: 'CALL_STATUS_UNAVAILABLE');
      }
      if (decision == OutgoingCallDecision.busy) throw _callBusyError();
    }
    // 保留透传原文，重呼需为新场次生成新的发起消息标识。
    final retryParams = isGroup
        ? (CallParams()
            ..chatGroupId = groupId
            ..roomId = params.roomId
            ..userData = userData
            ..isEphemeralCall = params.isEphemeralCall
            ..cloudRecordPolicy = params.cloudRecordPolicy
            ..offlinePushTitle = params.offlinePushTitle
            ..offlinePushDescription = params.offlinePushDescription)
        : null;
    if (!prepared && groupId.isNotEmpty) {
      // 先检查其他成员的场次，再交给原生校验本机忙线和媒体权限。
      final active = await queryHasActiveGroupCall(groupId);
      _checkSession(epoch);
      if (active == null) {
        throw PlatformException(code: '-3301', message: '无法确认群通话状态，请稍后重试');
      }
      if (active) throw _callBusyError();
    }
    if (retryCurrent?.call() == false) return;
    final outgoingParams = retryParams ?? params;
    final attemptId = onStarted != null && isGroup
        ? GroupCallMetadata.newAttemptId()
        : null;
    // 仅追加到通话组件拥有的元数据，其他调用方的透传内容须原样保存。
    final outgoingUserData =
        attemptId != null && (userData.isEmpty || isTemporaryMulti)
        ? GroupCallMetadata.withAttempt(userData, attemptId)
        : userData;
    // 权限弹窗可能跨越账号切换；原生二次校验后，Flutter 还要校验发布消息的代次。
    // 标识只在本机两侧传递，不改变腾讯信令和历史消息。
    if (cancellation?.canceled == true) return;
    final requestId = cancellation == null ? null : GroupCallMetadata.newAttemptId();
    if (requestId != null) {
      cancellation!.onCancel = () async {
        if (epoch != _sessionEpoch || account != _accountId) return;
        outgoingBinding.end();
        // 撤销可能晚于发起回执，重拨须等原生处理完本次取消再查本机忙线。
        await _cancelOutgoing(requestId);
      };
    }
    final arguments = {
      'requestId': ?requestId,
      'userIds': ids,
      'mediaType': mediaType == CallMediaType.video ? 'video' : 'audio',
      'chatGroupId': groupId,
      'timeout': 45,
      'roomId': outgoingParams.roomId,
      'userData': outgoingUserData,
      // 宿主已接管多人历史时，关闭 SDK 自动记录，普通单聊继续沿用请求参数。
      'isEphemeralCall':
          outgoingParams.isEphemeralCall || outgoingUserData != userData,
      'cloudRecordPolicy': outgoingParams.cloudRecordPolicy.name,
      'offlinePushTitle': outgoingParams.offlinePushTitle,
      'offlinePushDescription': callPushDescription(
        account,
        mediaType,
        description: outgoingParams.offlinePushDescription,
        loginStore: _chatLoginStore,
      ),
    };
    // 原生等待界面可能早于发起回包，此时追加邀请也必须使用本次呼叫的标识。
    final previous = _lastGroupCall;
    _lastGroupCall = retryParams == null
        ? null
        : (
            ids: ids,
            mediaType: mediaType,
            params: retryParams,
            attemptId: GroupCallMetadata.attemptId(outgoingUserData),
          );
    var submitted = false;
    final complete = outgoingBinding.begin(
      account,
      () => epoch == _sessionEpoch && account == _accountId,
    );
    try {
      await _channel.invokeMethod<void>('harmonyCalls', arguments);
      if (cancellation?.canceled == true) return;
      submitted = true;
    } on PlatformException catch (error) {
      if (cancellation?.canceled == true) return;
      cancellation?.onCancel = null;
      _checkSession(epoch);
      // 原生通道可能用 CALL_FAILED 包装 SDK 错误，仍可按明确的账号占用消息识别。
      if (ErrorParser.isAccountBusy(int.tryParse(error.code), error.message)) {
        throw _callBusyError();
      }
      // 其余失败须复核到同群场次才归为占用，单聊保留原错误。
      if (groupId.isNotEmpty) {
        final active = await queryHasActiveGroupCall(groupId);
        _checkSession(epoch);
        if (active == true) throw _callBusyError();
      }
      rethrow;
    } finally {
      complete(submitted);
      // 切号已经清空发起资料，迟到的失败不能恢复原账号的重呼参数。
      if (!submitted && epoch == _sessionEpoch) _lastGroupCall = previous;
    }
    _checkSession(epoch);
    if (attemptId != null && onStarted != null) {
      // SDK 接受呼叫后才发群消息，消息发送失败不改变本次通话结果。
      unawaited(
        Future.sync(
          () => onStarted(groupId, account, mediaType, ids, attemptId),
        ).catchError((Object error, StackTrace stack) {
          _logger.error('群通话发起消息发送失败', error: error, stackTrace: stack);
        }),
      );
    }
  }

  /// 将原生忙线和已确认的群占用统一返回给聊天发起及重呼入口。
  PlatformException _callBusyError() => PlatformException(
    code: '-1203',
    message: '当前正在通话中，无法发起新通话',
  );

  /// 加入或恢复真实场次，由原生结合群属性参会账号与本端状态决定提示。
  Future<void> join(
    String callId,
    CallMediaType? mediaType, {
    String? activeParticipantAccount,
    ({String account, int revision})? confirmedDeparture,
  }) => _guard.singleFlight('tim.call.admission', () async {
    if (_accountId == null) throw StateError('通话未登录');
    if (callId.isEmpty || callId != callId.trim()) {
      throw ArgumentError('通话场次无效');
    }
    final epoch = _sessionEpoch;
    if (confirmedDeparture != null &&
        confirmedDeparture.account != _accountId) {
      throw StateError('通话账号已切换');
    }
    if (blocksOtherCall?.call(_accountId!, callId) == true) {
      throw PlatformException(code: '-1203', message: ErrorParser.joinBusyMessage);
    }
    // 媒体用于权限申请，离场账号及代次由原生与当前登录和接听记录再次核对。
    await _channel.invokeMethod<void>('harmonyJoin', {
      'callId': callId,
      if (mediaType != null)
        'mediaType': mediaType == CallMediaType.video ? 'video' : 'audio',
      'activeParticipantAccount': ?activeParticipantAccount,
      if (confirmedDeparture != null) ...{
        'departureAccount': confirmedDeparture.account,
        'departureRevision': confirmedDeparture.revision,
      },
    });
    _checkSession(epoch);
  });

  /// 事件没有 Future 返回通道，因此在受保护过程内提示一次平台失败。
  Future<void> _joinFromEvent(
    String callId,
    CallMediaType mediaType,
    String? activeParticipantAccount,
    ({String account, int revision})? confirmedDeparture,
  ) => _guard.singleFlight(('tim.call.join.event', callId), () async {
    final epoch = _sessionEpoch;
    try {
      await join(
        callId,
        mediaType,
        activeParticipantAccount: activeParticipantAccount,
        confirmedDeparture: confirmedDeparture,
      );
    } catch (error, stackTrace) {
      _logger.error('HarmonyOS 加入通话失败', error: error, stackTrace: stackTrace);
      // 退出账号后旧场次结果只记录，不在新账号页面展示迟到提示。
      if (epoch == _sessionEpoch && _accountId != null) {
        // 原生透传明确的账号占用码，兼容仅带错误消息的旧通道；一般失败仍可重试。
        final busy = error is PlatformException &&
            ErrorParser.isAccountBusy(int.tryParse(error.code), error.message);
        AppToast.show(busy ? ErrorParser.joinBusyMessage : '加入通话失败，请稍后重试');
      }
    }
  });

  @override
  void onNotify(String event, String? key, NotifyParams? params) {
    final data = params?.data;
    if (event == 'call.startJoin') {
      final callId = data?['callId'];
      final mediaType = data?['mediaType'];
      final account = data?['activeParticipantAccount'];
      final departure = data?['confirmedDeparture'];
      if (callId is! String ||
          mediaType is! CallMediaType ||
          (departure != null &&
              departure is! ({String account, int revision})) ||
          (account != null && account is! String)) {
        _logger.error('HarmonyOS 加入通话参数不完整');
        return;
      }
      unawaited(
        _joinFromEvent(
          callId,
          mediaType,
          account as String?,
          departure as ({String account, int revision})?,
        ),
      );
      return;
    }
    if (event != 'call.startCall') return;
    final participants = data?['participantIds'];
    final mediaType = data?['mediaType'];
    final groupId = data?['chatGroupId'];
    if (participants is! List ||
        participants.isEmpty ||
        participants.any((id) => id is! String) ||
        mediaType is! CallMediaType ||
        (groupId != null && groupId is! String)) {
      _logger.error('HarmonyOS 呼叫参数不完整');
      return;
    }

    // 宿主先展示准备态；独立桥接调用保持原有原生发起方式。
    final ids = participants.cast<String>();
    final callParams = CallParams(
      chatGroupId: groupId is String ? groupId : '',
    );
    if (onOutgoingCall case final start?) {
      unawaited(start(ids, mediaType, callParams));
      return;
    }
    unawaited(
      calls(ids, mediaType, callParams).catchError((
        Object error,
        StackTrace stackTrace,
      ) {
        _logger.error('HarmonyOS 发起通话失败', error: error, stackTrace: stackTrace);
        // 单聊从事件总线发起呼叫，没有页面调用方负责展示原生忙碌错误。
        if (error is PlatformException && error.code == '-1203') {
          AppToast.show('当前正在通话中，无法发起新通话');
        }
      }),
    );
  }
}
