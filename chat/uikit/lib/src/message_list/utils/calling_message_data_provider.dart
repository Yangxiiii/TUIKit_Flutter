import 'package:app_core/app_core.dart'
    show formatCallDuration, maxCallDurationSeconds;
import 'package:app_ui/app_ui.dart';
import 'dart:convert';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/cupertino.dart';
import 'package:app_api/app_api_models.dart';

import 'group_call_record_message.dart';

enum CallProtocolType {
  unknown,
  send,
  accept,
  reject,
  cancel,
  hangup,
  timeout,
  lineBusy,
  switchToAudio,
  switchToAudioConfirm
}

enum CallStreamMediaType { unknown, audio, video }

enum CallParticipantType { unknown, c2c, group }

enum CallParticipantRole { unknown, caller, callee }

enum CallMessageDirection { incoming, outcoming }

/// 单聊振铃快照。主叫等待 SDK 分配场次时 [callId] 可空，时间为 Unix 秒。
typedef DirectCallRinging = ({
  String callId,
  String accountId,
  String peerId,
  bool isCaller,
  bool isVideo,
  int startedAtSeconds,
});

/// 正式 IM 结果未到达时，气泡和摘要共用同一份单聊状态预览。
/// 本机接通与其它设备接听互斥，两者均为否时表示正在振铃。
typedef DirectCallPreview = ({
  DirectCallRinging call,
  bool connectedHere,
  bool acceptedElsewhere,
});

/// 同一被叫账号在另一设备完成的单聊操作。
enum DirectCallHandoff { accepted, rejected }

/// 本机 SDK 已确认的其它设备处理结果，按原始来电身份约束展示。
typedef DirectCallDeviceResult = ({
  String accountId,
  String peerId,
  DirectCallHandoff handoff,
});

/// 当前主叫发起的临时多人请求及 SDK 确认接通过的被叫，成员集合对外只读。
typedef OutgoingMultiCallAcceptance = ({
  String accountId,
  String attemptId,
  Set<String> peerIds,
});

/// 群通话的本机 SDK 快照，主叫振铃初期的场次 ID 可以为空。
typedef LocalGroupCallBanner = ({
  String groupId,
  String callId,
  String accountId,
  String callerId,
  CallMediaType mediaType,
  bool joined,
});

/// SDK 在当前设备确认的通话状态，供群横幅、聊天气泡和会话摘要使用。
final class CallMessageDeviceState {
  const CallMessageDeviceState({
    this.connectedCallId,
    this.connectedAttempt,
    this.invitedAccounts = const {},
    this.acceptedElsewhereAttempts = const {},
    this.outgoingMultiAcceptance,
    this.localGroupBanner,
    this.joinedGroupCalls = const {},
    this.pastGroupCalls = const {},
    this.groupAcceptedElsewhere = const {},
    this.remoteAcceptance,
    this.remoteBusy,
    this.recheckRemoteIdle,
    this.directRinging,
    this.directConnected,
    this.directResults = const {},
    this.directAccepted,
  });

  /// 本机当前接通的 SDK 场次 ID，空值表示本机未参会。
  final String? connectedCallId;

  /// 本机已接通场次对应的原始邀请标识，供接听回调缺少透传时匹配发起气泡。
  final String? connectedAttempt;

  /// 收到 SDK 邀请的场次及当时的登录账号，旧版邀请也可用于判断群横幅。
  final Map<String, String> invitedAccounts;

  /// SDK 确认被同账号另一端接听的邀请标识，调用方应提供不可变集合。
  final Set<String> acceptedElsewhereAttempts;

  /// 隶属当前接通场次的逐人接听事实，结束或切号时释放。
  final OutgoingMultiCallAcceptance? outgoingMultiAcceptance;

  /// 本机当前的群通话，群属性尚未同步时也能显示主叫或被叫的横幅。
  final LocalGroupCallBanner? localGroupBanner;

  /// 本机实际参加过的群场次，包含登录后恢复的时限内记录，供群横幅核对。
  final Map<String, ({String groupId, String accountId})> joinedGroupCalls;

  /// 超过重入时限的本机参会记录，仅修正历史文案，不代表当前仍在通话。
  final Map<String, ({String groupId, String accountId})> pastGroupCalls;

  /// 历史接听事实，远端离场后仍用于参会气泡和会话摘要。
  final Map<String, String> groupAcceptedElsewhere;

  /// 最近一次跨端接听的代次。相同场次再次受邀后，旧名单不能解除新一轮限制。
  final ({String account, String callId, int revision})? remoteAcceptance;

  /// 本轮异端接听尚未收到结束信令。按接听后的单调时长判断名单同步窗口与最长通话时间。
  final ({String? groupId, Duration Function() elapsed})? remoteBusy;

  /// 无原群可查且疑似漏收挂断时，仅核验本轮占用。空值表示无法确认。
  final Future<bool?> Function()? recheckRemoteIdle;

  /// 群来电在本机从未接通过也能核对原群，旧宿主仍可用同账号的参会记录定位。
  String? get remoteGroupId {
    final remote = remoteAcceptance;
    if (remote == null) return null;
    final group = remoteBusy?.groupId;
    if (group != null && group.isNotEmpty) return group;
    final source = joinedGroupCalls[remote.callId];
    return source != null &&
            source.accountId == remote.account &&
            source.groupId.isNotEmpty
        ? source.groupId
        : null;
  }

  /// 无群名单可查时，只有本次登录实际收到的异端接听能阻止加入另一场。
  bool blocksOtherCall(String? account, String target) {
    final remote = remoteAcceptance;
    final busy = remoteBusy;
    return remote != null &&
        remote.account == account &&
        remote.callId != target &&
        busy != null &&
        remoteGroupId == null &&
        busy.elapsed().inSeconds < maxCallDurationSeconds;
  }

  /// 旧宿主只有接听记录，仍需等待同场名单确认离场，但不向引擎透传旧代次。
  int? remoteRevision(String callId, String account) {
    final current = remoteAcceptance;
    if (current != null &&
        current.callId == callId &&
        current.account == account) {
      return current.revision;
    }
    return groupAcceptedElsewhere[callId] == account ? 0 : null;
  }

  /// 当前账号确认正在振铃的单聊，仅在同一会话显示临时气泡。
  final DirectCallRinging? directRinging;

  /// 本机接通的普通单聊，沿用振铃时的发起人、媒体和发起时间，结束即释放。
  final DirectCallRinging? directConnected;

  /// 按 SDK 场次 ID 保存当前账号近期的其它设备操作，仅本机可见。
  final Map<String, DirectCallDeviceResult> directResults;

  /// 最近一次在其它设备接通的来电，保留原时间和媒体，供 IM 结果接管前展示。
  final DirectCallRinging? directAccepted;

  /// 优先显示当前来电；同场已接听时保留同一条预览并更新状态。
  DirectCallPreview? directPreviewFor([String? peerId]) {
    final ringing = directRinging;
    final connected = directConnected;
    if (connected != null && (peerId == null || connected.peerId == peerId)) {
      return (call: connected, connectedHere: true, acceptedElsewhere: false);
    }
    final accepted = directAccepted;
    if (ringing != null &&
        (peerId == null || ringing.peerId == peerId) &&
        ringing.callId != accepted?.callId) {
      return (call: ringing, connectedHere: false, acceptedElsewhere: false);
    }
    if (accepted != null && (peerId == null || accepted.peerId == peerId)) {
      return (call: accepted, connectedHere: false, acceptedElsewhere: true);
    }
    return null;
  }
}

/// 只在当前在线窗口保留通话气泡的位置，消息操作和历史游标仍使用正式消息。
final class CallBubbleOrder {
  /// 本机结束回调可能早于时长消息，按账号、对端和场次保留已展示的预览时间。
  final _previews = <(String, String, String), int>{};

  /// 区分同场接管与真正的新消息，同时供时间分隔条读取原始展示时刻。
  final _updates = <String, int?>{};

  /// 只记录有明确场次的预览，未分配场次时不按联系人猜测归属。
  void remember(DirectCallRinging call) {
    if (call.callId.isEmpty || call.startedAtSeconds <= 0) return;
    _previews[(call.accountId, call.peerId, call.callId)] =
        call.startedAtSeconds;
  }

  /// 接管原位置的消息仍参与已读处理，但不推动聊天窗口滚动。
  bool isUpdate(MessageInfo message) =>
      message.msgID.isNotEmpty && _updates.containsKey(message.msgID);

  /// 仅覆盖展示时间，不改写 SDK 消息时间和序号。
  int? displayTime(MessageInfo message) => _updates[message.msgID];

  /// 输入按新到旧排列。先确定每场的真实结果，再恢复发起行和本机预览的原位置。
  List<MessageInfo> apply(List<MessageInfo> source, List<MessageInfo> rows,
      String viewerId, int? Function(MessageInfo) timestamp) {
    final positions = <MessageInfo, MessageInfo>{
      ...GroupCallRecordMessage.startPositions(source, rows, viewerId),
    };
    final previews = <MessageInfo, int>{};
    final visible = CallingMessageDataProvider.directCallRows(rows,
        onSelected: (id, first, result) {
      final time = _previews[(viewerId, result.to, id)];
      // 与正式发起同秒时沿用其精确顺序。仅有结束消息时仍须接管本机预览。
      if (time != null && (first == null || time < (first.timestamp ?? time))) {
        previews[result] = time;
      } else if (first != null && (first != result || time != null)) {
        positions[result] = first;
      }
    });

    // 上传、删除等局部刷新可能只传入已经合并的行，保留仍在窗口内的展示时间。
    if (_updates.isNotEmpty) {
      final ids = visible.map((row) => row.msgID).toSet();
      _updates.removeWhere((id, _) => !ids.contains(id));
    }
    if (positions.isEmpty && previews.isEmpty) return visible;

    // 按原行还原顺序，避免同秒文字和相邻重拨互换位置。合并通知沿用原 ID，
    // 暂无 ID 的本地行则按对象区分，不能互相覆盖。
    Object key(MessageInfo row) => row.msgID.isEmpty ? row : row.msgID;
    final slots = <Object, MessageInfo>{};
    for (final row in visible) {
      if (previews.containsKey(row)) continue;
      final start = positions[row];
      if (start != null && row.msgID.isNotEmpty) {
        _updates[row.msgID] = start.timestamp;
      }
      slots[key(start ?? row)] = row;
    }
    final ordered = [
      for (final row in source)
        if (slots.remove(key(row)) case final item?) item,
    ];
    // 无正式发起行的单聊与振铃预览使用完全相同的插入边界。
    for (final entry in previews.entries.toList().reversed) {
      if (entry.key.msgID.isNotEmpty) _updates[entry.key.msgID] = entry.value;
      final index = ordered.indexWhere(
          (row) => (displayTime(row) ?? timestamp(row) ?? 0) <= entry.value);
      ordered.insert(index < 0 ? ordered.length : index, entry.key);
    }
    return ordered;
  }
}

/// 解析腾讯通话信令与 OA 通话消息，为聊天气泡、会话摘要及历史过滤提供展示信息。
class CallingMessageDataProvider {
  Map<String, dynamic> _jsonData = {};
  String _groupID = '';
  List<dynamic> _inviteeList = [];
  int _actionType = 0;

  CallProtocolType _protocolType = CallProtocolType.unknown;
  CallStreamMediaType _streamMediaType = CallStreamMediaType.unknown;
  CallParticipantType _participantType = CallParticipantType.unknown;

  /// 当前查看者相对于原始呼叫的角色，用于气泡方向和结果文案。
  CallParticipantRole _participantRole = CallParticipantRole.unknown;
  CallMessageDirection _direction = CallMessageDirection.outcoming;
  bool _excludeFromHistory = false;

  /// 气泡代表的原始发起人，旧单聊缺少邀请人时取信令发送者。
  String _callerId = '';

  /// 信令外层保留原始邀请人，兼容业务数据未提供邀请人的记录。
  String _signalInviterId = '';

  /// 腾讯原始邀请标识，同一次拒接同步到不同设备时可对应不同的 IM 消息。
  String? _inviteId;

  /// 当前查看者账号，用于隔离其它登录账号的本机通话事实。
  String _viewerId = '';

  /// 缺失或空白标识不能作为同一次通话的依据，保留历史气泡。
  static String? _validId(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  String _content = '';
  bool _isCallingSignal = false;

  /// OA 个人终态含完整多人身份，两人临时通话也不会被识别为普通单聊。
  GroupCallRecordData? _personalRecord;

  /// 已校验的发起状态。仅临时多人单聊保存对应的唯一被叫，旧消息可缺少请求标识。
  ({String? attemptId, String? peerId})? _callStart;

  CallProtocolType get protocolType => _protocolType;

  // 媒体类型
  CallStreamMediaType get streamMediaType => _streamMediaType;

  // 通话类型
  CallParticipantType get participantType => _participantType;

  // 用户角色
  CallParticipantRole get participantRole => _participantRole;

  // 上屏信息的方向信息
  CallMessageDirection get direction => _direction;

  /// 单聊通话气泡是否展示在己方一侧，其他消息没有通话展示方向。
  bool? get isOutgoingC2c =>
      isCallingSignal && participantType == CallParticipantType.c2c
          ? direction == CallMessageDirection.outcoming
          : null;

  /// 群个人结果通常跟随发起人，只有本机的个人记录沿用报告者的气泡方向。
  bool? get isOutgoingCall => _personalRecord != null
      ? _recordIsOutgoing(_personalRecord!, _viewerId)
      : isOutgoingC2c;

  /// OA 个人结果以原发起人为准，本机导入的个人记录例外。
  static bool _recordIsOutgoing(GroupCallRecordData record, String viewerId) =>
      record.isLocalOnly || record.callerId == viewerId;

  /// 经发送身份与会话校验的个人报告，展示资料不能作为权限依据。
  GroupCallRecordData? get personalRecord => _personalRecord;

  /// 群聊及临时多人通话的初始待接听状态。
  bool get isCallStart => _callStart != null;

  /// 只有发起气泡随同场的 SDK 实时接通状态更新。
  String? get attemptId => _callStart?.attemptId;

  // 是否需要上屏
  bool get excludeFromHistory => _excludeFromHistory;

  // 主角ID
  String get callerId => _callerId;

  // 上屏内容
  String get content => _content;

  /// 原始场次标识来自业务信令，旧格式有时直接使用腾讯邀请标识。
  String? get _directCallId {
    final inner = _jsonData['data'];
    return _validId(_jsonData['call_id']) ??
        _validId(_jsonData['callId']) ??
        (inner is Map
            ? _validId(inner['call_id']) ?? _validId(inner['callId'])
            : null) ??
        _inviteId;
  }

  /// 仅被叫的普通单聊记录可匹配跨设备状态，挂断记录也要用于撤下临时预览。
  bool get _allowsDirectHandoff =>
      isCallingSignal &&
      participantType == CallParticipantType.c2c &&
      participantRole == CallParticipantRole.callee &&
      !isTemporaryMultiParty &&
      _directCallId != null &&
      (protocolType == CallProtocolType.send ||
          protocolType == CallProtocolType.accept ||
          protocolType == CallProtocolType.hangup ||
          protocolType == CallProtocolType.reject);

  /// 正式可见的同场记录能接管预览，隐藏信令不会让本端提前撤掉气泡。
  bool replacesDirectAcceptance(String callId) =>
      !excludeFromHistory &&
      _allowsDirectHandoff &&
      _directCallId == callId &&
      protocolType != CallProtocolType.reject;

  /// 只有当前账号的普通单聊可接管本机预览。缺标识的旧发起记录沿用振铃匹配条件。
  bool replacesLocalPreview(DirectCallRinging call) {
    if (excludeFromHistory ||
        !isCallingSignal ||
        participantType != CallParticipantType.c2c ||
        isTemporaryMultiParty ||
        call.accountId != _viewerId ||
        (messageInfo.to.isNotEmpty && messageInfo.to != call.peerId)) {
      return false;
    }
    // 有明确场次时禁止按时间猜测，防止重拨后旧场次挂断抢占新气泡。
    final id = _directCallId;
    if (id != null) {
      return id == call.callId &&
          (protocolType == CallProtocolType.send ||
              protocolType == CallProtocolType.accept ||
              protocolType == CallProtocolType.hangup);
    }
    return protocolType == CallProtocolType.send &&
        (messageInfo.timestamp ?? 0) >= call.startedAtSeconds &&
        callerId == (call.isCaller ? call.accountId : call.peerId) &&
        streamMediaType ==
            (call.isVideo
                ? CallStreamMediaType.video
                : CallStreamMediaType.audio);
  }

  /// 气泡和摘要对接听来源使用相同的接管条件，振铃时仍沿用各自的时间边界。
  bool replacesAcceptedPreview(DirectCallPreview preview) =>
      preview.connectedHere
          ? replacesLocalPreview(preview.call)
          : preview.acceptedElsewhere &&
              replacesDirectAcceptance(preview.call.callId);

  /// 单聊预览与会话摘要共用接听来源，跨设备提示只用于实际处理来电的其它设备。
  static String directPreviewLabel(
      AppLocalizedText locale, DirectCallPreview preview) {
    if (preview.connectedHere) return locale.acceptCall;
    return preview.acceptedElsewhere ? directAcceptedLabel : locale.startCall;
  }

  /// 其它设备接听后，临时预览和同场发起、接听消息共用此提示。
  static const directAcceptedLabel = '已在其它设备接听';

  /// 群聊和临时多人被叫均可能看到本人报告或主叫汇总中的跨设备接听结果。
  bool get _isMultiPartyHandoff {
    final record = _personalRecord;
    return record != null &&
        participantRole == CallParticipantRole.callee &&
        GroupCallRecordMessage.outcomeForViewer(record, _viewerId) ==
            GroupCallRecordOutcome.otherDeviceAccepted;
  }

  /// 接通回调可能晚于跨设备记录，气泡和摘要都需要监听本机状态。
  bool get usesDeviceState =>
      _allowsDirectHandoff ||
      (protocolType == CallProtocolType.send &&
          participantType == CallParticipantType.c2c &&
          !isTemporaryMultiParty) ||
      attemptId != null ||
      _personalRecord?.outcome == GroupCallRecordOutcome.joined ||
      _isMultiPartyHandoff;

  /// 气泡和摘要共用本机同场的设备证据，账号、对端和动作匹配后才覆盖正文。
  String contentForAcceptedAttempt(String? acceptedAttempt,
      {CallMessageDeviceState? deviceState}) {
    // 部分旧版有可见发起消息，本机接通后就地更新它，挂断时始终使用正式时长。
    final connected = deviceState?.directConnected;
    if (connected != null &&
        protocolType == CallProtocolType.send &&
        replacesLocalPreview(connected)) {
      return atomicLocale.acceptCall;
    }
    if (deviceState?.directResults[_directCallId] case final result?
        when _allowsDirectHandoff) {
      if (result.accountId == _viewerId && result.peerId == callerId) {
        if (result.handoff == DirectCallHandoff.rejected &&
            protocolType == CallProtocolType.reject) {
          return '已在其它设备拒绝';
        }
        // 本机接听提示可能保留到挂断之后，不能覆盖正式记录的时长或结束文案。
        if (result.handoff == DirectCallHandoff.accepted &&
            (protocolType == CallProtocolType.send ||
                protocolType == CallProtocolType.accept)) {
          return directAcceptedLabel;
        }
      }
    }
    final attempt = attemptId;
    // 临时多人的每个单聊共用请求标识，主叫只更新 SDK 确认过的对应被叫。
    if (participantRole == CallParticipantRole.caller &&
        participantType == CallParticipantType.c2c &&
        isCallStart) {
      final accepted = deviceState?.outgoingMultiAcceptance;
      return attempt != null &&
              accepted != null &&
              accepted.accountId == _viewerId &&
              accepted.attemptId == attempt &&
              accepted.peerIds.contains(_callStart?.peerId)
          ? '已接听'
          : content;
    }
    if (attempt != null &&
        (attempt == acceptedAttempt ||
            attempt == deviceState?.connectedAttempt)) {
      return '已接听';
    }
    final record = _personalRecord;
    if (record != null && deviceState != null && _isMultiPartyHandoff) {
      // 临时多人没有群参会历史。只修正本机正在接听的同账号、同场次记录。
      if (record.groupId.isEmpty) {
        final currentAttempt = deviceState.connectedAttempt ?? acceptedAttempt;
        // 旧记录可能没有邀请标识；双方都有时须一致，避免同场再邀覆盖前一次结果。
        final sameAttempt = record.attemptId == null ||
            currentAttempt == null ||
            record.attemptId == currentAttempt;
        return record.callId == deviceState.connectedCallId &&
                deviceState.invitedAccounts[record.callId] == _viewerId &&
                sameAttempt
            ? '已接听'
            : content;
      }
      // 当前本机在席优先。再次邀请由其他设备接听时，新回调优先于此前的本机参会记录。
      final local = deviceState.localGroupBanner;
      if (local != null &&
          local.joined &&
          record.callId == local.callId &&
          record.groupId == local.groupId &&
          _viewerId == local.accountId) {
        return '已接听';
      }
      // 冷启动没有实时横幅。只有本机实际接通过的同账号、同群、同场才能修正旧消息。
      final joined = deviceState.joinedGroupCalls[record.callId] ??
          deviceState.pastGroupCalls[record.callId];
      if (joined?.accountId == _viewerId &&
          joined?.groupId == record.groupId &&
          deviceState.groupAcceptedElsewhere[record.callId] != _viewerId) {
        return '已接听';
      }
    }
    // 定向参会消息只证明账号已接听。本机接通状态可能稍后到达，离场时也会清除。
    if (deviceState != null &&
        ((attempt != null &&
                deviceState.acceptedElsewhereAttempts.contains(attempt)) ||
            (record != null &&
                record.outcome == GroupCallRecordOutcome.joined &&
                record.callId != deviceState.connectedCallId &&
                deviceState.groupAcceptedElsewhere[record.callId] ==
                    _viewerId))) {
      return '已在其它设备接听';
    }
    return content;
  }

  /// 通用消息摘要沿用原有格式，群通话只返回状态，避免改变搜索等入口的文案。
  String conversationPreview(
      [String? acceptedAttempt, CallMessageDeviceState? deviceState]) {
    if (participantType == CallParticipantType.group) {
      return contentForAcceptedAttempt(acceptedAttempt,
          deviceState: deviceState);
    }
    return conversationListPreview(acceptedAttempt, deviceState);
  }

  /// 会话列表在实时状态或本人通话时长前标注音视频类型，空状态不单独显示标签。
  String conversationListPreview(
      [String? acceptedAttempt, CallMessageDeviceState? deviceState]) {
    final text =
        contentForAcceptedAttempt(acceptedAttempt, deviceState: deviceState);
    // 未识别的历史信令沿用原文，不能按默认媒体类型补成语音通话。
    if (text.isEmpty || participantType == CallParticipantType.unknown) {
      return text;
    }
    return directConversationPreview(atomicLocale, text,
        video: streamMediaType == CallStreamMediaType.video);
  }

  /// 实时振铃和历史通话共用同一套本地化类型前缀。
  static String directConversationPreview(AppLocalizedText locale, String text,
      {required bool video}) {
    final label = locale.resolve(
        video ? 'chat.uikit.callVideoPrefix' : 'chat.uikit.callAudioPrefix',
        video ? '[视频通话]' : '[语音通话]');
    return '$label $text';
  }

  // 是否Call信令
  bool get isCallingSignal => _isCallingSignal;

  /// 腾讯历史载荷明确包含多位受邀者时，禁止将多人记录当作单聊回拨。
  /// 两人临时场次的 userData 不进入历史记录，不能据此虚构多人身份。
  bool get isTemporaryMultiParty =>
      isCallingSignal &&
      _groupID.isEmpty &&
      (_personalRecord != null ||
          isCallStart ||
          _inviteeList.toSet().length > 1);

  late MessageInfo messageInfo;
  late AppLocalizedText atomicLocale;

  CallingMessageDataProvider._(this.messageInfo);

  /// 在线与离线摘要共用通话类型识别，无需登录状态或界面上下文。
  static bool isCallMessage(MessageInfo message) {
    final payload = message.messagePayload;
    if (payload is! CustomMessagePayload) return false;
    // OA 通话消息没有腾讯信令的外层结构，先检查业务标识。
    if (GroupCallStartData.isStart(payload.customData) ||
        GroupCallRecordMessage.isMessage(message)) {
      return true;
    }
    final signal = CallingMessageDataProvider._(message);
    return signal._readSignalEnvelope() && signal.isCallingSignal;
  }

  /// 识别腾讯群通话信令，聊天气泡使用 OA 通话记录展示。
  static bool isSdkGroupCallSignal(MessageInfo message) {
    if (message.messagePayload is! CustomMessagePayload) return false;
    final signal = CallingMessageDataProvider._(message);
    return signal._readSignalEnvelope() && signal._isSdkGroupCallSignal;
  }

  /// 同一次普通单聊拒接可在多端留下副本，搜索也需要原窗口来选代表消息。
  static bool canMergeSdkCallInHistory(MessageInfo message) {
    final signal = CallingMessageDataProvider._(message);
    return signal._readSignalEnvelope() &&
        signal.isCallingSignal &&
        signal._canMergeSdkRejection;
  }

  bool get _canMergeSdkRejection =>
      messageInfo.conversationType == ConversationType.c2c &&
      messageInfo.to.isNotEmpty &&
      protocolType == CallProtocolType.reject &&
      !isTemporaryMultiParty &&
      (messageInfo.status == MessageStatus.sendSuccess ||
          messageInfo.status == MessageStatus.localImported) &&
      _inviteId != null;

  /// 输入按最新到最旧排列，过滤腾讯群信令，每次普通单聊拒接保留一条真实消息。
  /// 无邀请标识的旧记录独立保留，同秒重呼或复用房间也不会合并不同邀请。
  static List<MessageInfo> visibleSdkCallHistory(List<MessageInfo> messages) {
    final hidden = <MessageInfo>{};
    final selected = <(String, String), CallingMessageDataProvider>{};
    // 先选时间在前的气泡，稍后同步的同等副本不移动气泡或改变消息操作的目标。
    for (final message in messages.reversed) {
      if (message.messagePayload is! CustomMessagePayload) continue;
      final signal = CallingMessageDataProvider._(message);
      if (!signal._readSignalEnvelope() || !signal.isCallingSignal) continue;
      signal._setExcludeFromHistory();
      if (signal.excludeFromHistory) {
        hidden.add(message);
        continue;
      }
      if (!signal._canMergeSdkRejection) continue;
      final key = (message.to, signal._inviteId!);
      final previous = selected[key];
      if (previous == null) {
        selected[key] = signal;
      } else if (signal._declaredInviter != null &&
          previous._declaredInviter == null) {
        // 保留写明原主叫的副本，让被叫在另一设备拒接后仍看到正确的气泡方向和文案。
        hidden.add(previous.messageInfo);
        selected[key] = signal;
      } else {
        hidden.add(message);
      }
    }
    return hidden.isEmpty
        ? messages
        : messages.where((m) => !hidden.contains(m)).toList();
  }

  /// 在线单聊窗口只展示同场进度最高的可见记录，保留原始消息供回拨、多选和定位。
  /// [onSelected] 在所有回执比较完成后，提供场次标识、可选的发起或接听行及最终消息。
  static List<MessageInfo> directCallRows(List<MessageInfo> visible,
      {void Function(String id, MessageInfo? first, MessageInfo result)?
          onSelected}) {
    final selected = <(String, String), ({int stage, MessageInfo message})>{};
    final starts = <(String, String), ({int stage, MessageInfo message})>{};
    final hidden = <MessageInfo>{};
    for (final message in visible) {
      // 仅处理已按会话过滤的正式单聊记录，缺少场次标识的旧消息不能按时间合并。
      if (message.messagePayload is! CustomMessagePayload ||
          message.conversationType != ConversationType.c2c ||
          message.to.isEmpty ||
          (message.status != MessageStatus.sendSuccess &&
              message.status != MessageStatus.localImported)) {
        continue;
      }
      final signal = CallingMessageDataProvider._(message);
      if (!signal._readSignalEnvelope() ||
          !signal.isCallingSignal ||
          signal.isTemporaryMultiParty ||
          signal._groupID.isNotEmpty) {
        continue;
      }
      final id = signal._directCallId;
      if (id == null) continue;

      // 同一邀请的结束结果覆盖等待状态，转语音等独立动作保留原行。
      final stage = switch (signal.protocolType) {
        CallProtocolType.send => 1,
        CallProtocolType.accept => 2,
        CallProtocolType.reject ||
        CallProtocolType.cancel ||
        CallProtocolType.timeout ||
        CallProtocolType.lineBusy => 3,
        CallProtocolType.hangup => 4,
        _ => 0,
      };
      if (stage == 0) continue;
      final key = (message.to, id);
      // 优先发起行，没有发起行时沿用接听行。同阶段重复投递保留最早的位置。
      if (stage <= 2 && stage <= (starts[key]?.stage ?? 2)) {
        starts[key] = (stage: stage, message: message);
      }
      final previous = selected[key];
      if (previous == null || previous.stage < stage) {
        if (previous != null) hidden.add(previous.message);
        selected[key] = (stage: stage, message: message);
      } else {
        hidden.add(message);
      }
    }
    // 结束消息和发起消息可能乱序，扫描完整个窗口后才能确定接管位置。
    for (final entry in selected.entries) {
      final result = entry.value.message;
      onSelected?.call(entry.key.$2, starts[entry.key]?.message, result);
    }
    return hidden.isEmpty
        ? visible
        : visible.where((m) => !hidden.contains(m)).toList();
  }

  /// 判断成功送达的单聊通话气泡是否显示在本人一侧，不依赖界面或本地化。
  static bool isOwnDirectBubble(MessageInfo message, String viewerId) {
    if (viewerId.isEmpty ||
        message.conversationType != ConversationType.c2c ||
        message.status != MessageStatus.sendSuccess) {
      return false;
    }
    final record = GroupCallRecordMessage.fromMessage(message, viewerId);
    if (record != null) return _recordIsOutgoing(record, viewerId);
    final signal = _visibleDirectSignal(message, viewerId);
    return signal?.isOutgoingCall == true;
  }

  /// 仅使用聊天页可见的腾讯单聊信令，并按气泡的原发起人规则计算方向。
  static CallingMessageDataProvider? _visibleDirectSignal(
    MessageInfo message,
    String viewerId, {
    bool? excludedFromUnread,
    bool? excludedFromLastMessage,
  }) {
    final signal = CallingMessageDataProvider._(message);
    if (!signal._readSignalEnvelope() ||
        !signal.isCallingSignal ||
        signal._groupID.isNotEmpty ||
        signal.protocolType == CallProtocolType.unknown) {
      return null;
    }
    signal._setParticipantType();
    signal._setCallerId();
    signal._setParticipantRole(viewerId);
    signal._setDirection();
    signal._setExcludeFromHistory(
        excludedFromLastMessage: excludedFromLastMessage,
        excludedFromUnread: excludedFromUnread);
    return signal.excludeFromHistory ? null : signal;
  }

  /// 返回 SDK 不计数的可见来电气泡标识，群邀请及其终态共用一次未读。
  /// 排除标记取自同一条 SDK 消息，用于区分隐形信令与需要补计的气泡。
  static String? supplementalUnreadKey(
    MessageInfo message,
    String viewerId, {
    required bool excludedFromUnread,
    required bool excludedFromLastMessage,
  }) {
    if (viewerId.isEmpty ||
        message.msgID.isEmpty ||
        message.status != MessageStatus.sendSuccess ||
        message.messagePayload is! CustomMessagePayload) {
      return null;
    }
    if (message.conversationType == ConversationType.group) {
      // 定向群消息由 SDK 排除未读，只补当前账号可见且来自对端的气泡。
      final record = GroupCallRecordMessage.fromMessage(message, viewerId);
      final start = GroupCallRecordMessage.startFromMessage(message, viewerId);
      if (message.isSentBySelf ||
          (record == null && start == null) ||
          (record?.callerId ?? start?.callerId) == viewerId) {
        return null;
      }
      final attempt = record?.attemptId ?? start?.attemptId;
      return attempt != null
          ? jsonEncode(
              ['attempt', record?.callerId ?? start?.callerId, attempt])
          : record?.conversationRecordKey ?? message.msgID;
    }
    if (message.conversationType != ConversationType.c2c ||
        message.to.isEmpty) {
      return null;
    }
    // 临时多人主叫的终态替换来电气泡；只有 SDK 排除原生未读时才进入本地补计。
    if (excludedFromUnread &&
        !message.isSentBySelf &&
        message.from.userID == message.to) {
      final record = GroupCallRecordMessage.fromMessage(message, viewerId);
      if (record != null &&
          !record.isStarted &&
          record.reporterId == record.callerId &&
          record.calleeId == viewerId) {
        final attempt = record.attemptId;
        return attempt == null
            ? record.conversationRecordKey
            : jsonEncode(['attempt', record.callerId, attempt]);
      }
    }
    // 安卓 SDK 会在被叫端本地写入超时记录，原发起人仍是单聊对端。
    // 其他单聊气泡仅在 SDK 明确排除未读时补计，取消等正常来信由 SDK 计数。
    final signal = _visibleDirectSignal(message, viewerId,
        excludedFromLastMessage: excludedFromLastMessage,
        excludedFromUnread: excludedFromUnread);
    if (signal == null || signal.isOutgoingCall != false) return null;
    final incoming = message.isSentBySelf
        ? signal.protocolType == CallProtocolType.timeout &&
            signal.callerId == message.to
        : excludedFromUnread && message.from.userID == message.to;
    return incoming ? message.msgID : null;
  }

  /// 仅在解析腾讯信令的分支中使用，OA 通话消息单独校验展示范围。
  bool get _isSdkGroupCallSignal => _isCallingSignal && _groupID.isNotEmpty;

  /// 优先解析 OA 通话气泡，其他消息再按腾讯原生信令识别。
  CallingMessageDataProvider(this.messageInfo, BuildContext context,
      {String? viewerId}) {
    atomicLocale = AppLocalization.of(context);
    final payload = messageInfo.messagePayload;
    if (payload is! CustomMessagePayload) return;
    // 冷启动离线时 IM 可能尚未登录，聊天仍应按宿主的当前账号判断左右侧。
    final account = viewerId ??
        AppUserAvatarScope.maybeOf(context)?.accountId ??
        LoginStore.shared.loginState.loginUserInfo?.userID ??
        '';
    _viewerId = account;
    // 升级前的发起气泡继续用受邀范围校验，兼容没有请求标识的历史消息。
    if (GroupCallStartData.isStart(payload.customData)) {
      _readCallStart(account);
      return;
    }
    if (GroupCallRecordMessage.isMessage(messageInfo)) {
      _isCallingSignal = true;
      final record = GroupCallRecordMessage.fromMessage(messageInfo, account);
      if (record == null) {
        _excludeFromHistory = true;
        return;
      }
      // 发起人就是 SDK 发送者，发起阶段沿用其头像和昵称。
      if (record.isStarted) {
        _callStart = (
          attemptId: record.attemptId,
          peerId: record.groupId.isEmpty ? record.calleeId : null,
        );
      } else {
        _personalRecord = record;
      }
      _groupID = record.groupId;
      _callerId = record.callerId;
      _streamMediaType = record.mediaType == 'video'
          ? CallStreamMediaType.video
          : CallStreamMediaType.audio;
      _participantType = _groupID.isEmpty
          ? CallParticipantType.c2c
          : CallParticipantType.group;
      _participantRole = account == record.callerId
          ? CallParticipantRole.caller
          : CallParticipantRole.callee;
      _setDirection();
      // 临时多人单聊图标与正文使用同一对端结果，群聊仍按原通话事件处理。
      final outcome = record.groupId.isEmpty
          ? GroupCallRecordMessage.outcomeForViewer(record, account)
          : record.outcome;
      _protocolType = switch (outcome) {
        GroupCallRecordOutcome.started => CallProtocolType.send,
        GroupCallRecordOutcome.cancelled => CallProtocolType.cancel,
        GroupCallRecordOutcome.unanswered => CallProtocolType.timeout,
        GroupCallRecordOutcome.rejected => CallProtocolType.reject,
        GroupCallRecordOutcome.busy => CallProtocolType.lineBusy,
        GroupCallRecordOutcome.joined ||
        GroupCallRecordOutcome.otherDeviceAccepted =>
          CallProtocolType.accept,
        GroupCallRecordOutcome.completed ||
        GroupCallRecordOutcome.interrupted =>
          CallProtocolType.hangup,
      };
      _content = record.isStarted
          ? atomicLocale.startCall
          : GroupCallRecordMessage.content(record, account);
      return;
    }
    if (!_readSignalEnvelope()) return;
    _setStreamMediaType();
    _setParticipantType();
    _setCallerId();
    _setParticipantRole(account);
    _setDirection();
    _setExcludeFromHistory();
    _setContent();
  }

  /// 以实际会话和发起人校验展示范围，原始载荷不提供入会入口。
  void _readCallStart(String account) {
    _isCallingSignal = true;
    final start = GroupCallRecordMessage.startFromMessage(messageInfo, account);
    if (start == null) {
      _excludeFromHistory = true;
      return;
    }
    _callStart = (
      attemptId: start.attemptId,
      peerId: start.groupId.isEmpty ? start.inviteeIds.single : null,
    );
    _groupID = start.groupId;
    _callerId = start.callerId;
    _participantType = start.groupId.isEmpty
        ? CallParticipantType.c2c
        : CallParticipantType.group;
    _participantRole = account == start.callerId
        ? CallParticipantRole.caller
        : CallParticipantRole.callee;
    _setDirection();
    _protocolType = CallProtocolType.send;
    _streamMediaType = start.mediaType == 'video'
        ? CallStreamMediaType.video
        : CallStreamMediaType.audio;
    _content = atomicLocale.startCall;
  }

  /// 从在线和离线共用的自定义载荷识别信令动作，供列表过滤与气泡展示使用。
  bool _readSignalEnvelope() {
    final payload = messageInfo.messagePayload;
    final raw = payload is CustomMessagePayload ? payload.customData : null;
    // 腾讯信令的内层 data 可能是 JSON 字符串，容器异常时按普通消息处理。
    try {
      if (raw == null || raw.isEmpty) return false;
      final outer = jsonDecode(raw);
      if (outer is! Map<String, dynamic>) return false;
      final inner = outer['data'];
      final decoded = inner is String ? jsonDecode(inner) : inner;
      if (decoded is! Map<String, dynamic>) return false;
      _jsonData = decoded;
      _inviteId = _validId(outer['inviteID']);
      _groupID = outer['groupID'] is String ? outer['groupID'] as String : '';
      final inviter = outer['inviter'];
      _signalInviterId = inviter is String ? inviter : '';
      _inviteeList = outer['inviteeList'] is List
          ? (outer['inviteeList'] as List).whereType<String>().toList()
          : [];
      _actionType = outer['actionType'] is int ? outer['actionType'] as int : 0;
      if (_jsonData['data'] != null &&
          _jsonData['data'] is! Map<String, dynamic>) {
        return false;
      }
    } on FormatException {
      return false;
    }

    _setIsCallingSignal();
    _setProtocolType();
    return true;
  }

  _setIsCallingSignal() {
    final businessID = _jsonData['businessID'];
    if (businessID != null &&
        (businessID == 'av_call' || businessID == 'rtc_call')) {
      _isCallingSignal = true;
    } else {
      _isCallingSignal = false;
    }
  }

  /// 把已校验的腾讯动作映射为展示状态，保留旧版无命令对象的通话记录。
  void _setProtocolType() {
    switch (_actionType) {
      case 1:
        // 发起和挂断复用动作 1；有命令对象时按命令区分，旧记录以时长识别挂断。
        final data = _jsonData['data'];
        if (data != null) {
          final cmd = data['cmd'];
          if (cmd != null) {
            if (cmd == 'switchToAudio') {
              _protocolType = CallProtocolType.switchToAudio;
            } else if (cmd == 'hangup') {
              _protocolType = CallProtocolType.hangup;
            } else if (cmd == 'videoCall') {
              _protocolType = CallProtocolType.send;
            } else if (cmd == 'audioCall') {
              _protocolType = CallProtocolType.send;
            } else {
              _protocolType = CallProtocolType.unknown;
            }
          } else {
            _protocolType = CallProtocolType.unknown;
          }
        } else {
          final callEnd = _jsonData['call_end'];
          if (callEnd != null) {
            _protocolType = CallProtocolType.hangup;
          } else {
            _protocolType = CallProtocolType.send;
          }
        }
        break;
      case 2:
        _protocolType = CallProtocolType.cancel;
        break;
      case 3:
        // 历史视频转语音的确认复用了接听动作，继续展示独立文案。
        final data = _jsonData['data'];
        if (data != null) {
          final cmd = data['cmd'];
          if (cmd != null) {
            if (cmd == 'switchToAudio') {
              _protocolType = CallProtocolType.switchToAudioConfirm;
            } else {
              _protocolType = CallProtocolType.accept;
            }
          } else {
            _protocolType = CallProtocolType.accept;
          }
        } else {
          _protocolType = CallProtocolType.accept;
        }
        break;
      case 4:
        // 兼容旧 SDK 的忙线字段及新信令的命令，避免被当作主动拒接。
        if (_jsonData['line_busy'] != null ||
            _jsonData['data']?['cmd'] == 'line_busy') {
          _protocolType = CallProtocolType.lineBusy;
        } else {
          _protocolType = CallProtocolType.reject;
        }
        break;
      case 5:
        _protocolType = CallProtocolType.timeout;
        break;
      default:
        _protocolType = CallProtocolType.unknown;
        break;
    }
  }

  _setStreamMediaType() {
    _streamMediaType = CallStreamMediaType.unknown;
    if (_protocolType == CallProtocolType.unknown) {
      _streamMediaType = CallStreamMediaType.unknown;
      return;
    }

    final callType = _jsonData['call_type'];
    if (callType != null) {
      if (callType == 1) {
        _streamMediaType = CallStreamMediaType.audio;
      } else if (callType == 2) {
        _streamMediaType = CallStreamMediaType.video;
      }
    }

    if (_protocolType == CallProtocolType.send) {
      final data = _jsonData['data'];
      if (data != null) {
        final cmd = data['cmd'];
        if (cmd != null) {
          if (cmd == 'audioCall') {
            _streamMediaType = CallStreamMediaType.audio;
          } else if (cmd == 'videoCall') {
            _streamMediaType = CallStreamMediaType.video;
          }
        }
      }
    } else if (_protocolType == CallProtocolType.switchToAudio ||
        _protocolType == CallProtocolType.switchToAudioConfirm) {
      _streamMediaType = CallStreamMediaType.video;
    }
  }

  _setParticipantType() {
    if (_protocolType == CallProtocolType.unknown) {
      _participantType = CallParticipantType.unknown;
      return;
    }

    if (_groupID.isNotEmpty) {
      _participantType = CallParticipantType.group;
    } else {
      _participantType = CallParticipantType.c2c;
    }
  }

  /// 优先使用业务信令记录的原主叫，旧版也可从外层邀请取得。
  String? get _declaredInviter =>
      _validId(_jsonData['data']?['inviter']) ?? _validId(_signalInviterId);

  /// 以原始邀请人决定展示身份，旧单聊缺少邀请人时沿用实际发送者。
  void _setCallerId() {
    if (_protocolType == CallProtocolType.unknown) return;

    final inviter = _declaredInviter;
    if (inviter != null) {
      _callerId = inviter;
    } else if (_participantType == CallParticipantType.c2c ||
        _protocolType == CallProtocolType.send) {
      _callerId = messageInfo.from.userID;
    }
  }

  /// 缺少账号的独立预览沿用单聊发送方向，已知发起人为对端时仍显示在对侧。
  void _setParticipantRole(String account) {
    final isCaller = account.isNotEmpty
        ? _callerId == account
        : _participantType == CallParticipantType.c2c &&
            messageInfo.isSentBySelf &&
            (_callerId.isEmpty || _callerId != messageInfo.to);
    _participantRole =
        isCaller ? CallParticipantRole.caller : CallParticipantRole.callee;
  }

  _setDirection() {
    if (_participantRole == CallParticipantRole.caller) {
      _direction = CallMessageDirection.outcoming;
    } else {
      _direction = CallMessageDirection.incoming;
    }
  }

  /// 群通话信令不生成会话摘要或独立消息项，单聊仍按 SDK 标志判断。
  void _setExcludeFromHistory(
      {bool? excludedFromLastMessage, bool? excludedFromUnread}) {
    // 在线历史和离线摘要使用同一可见性判断，补计未读时由宿主传入原消息的标记。
    // ignore: invalid_use_of_internal_member
    final raw = messageInfo.rawMessage;
    _excludeFromHistory = _isSdkGroupCallSignal ||
        (_protocolType != CallProtocolType.unknown &&
            (excludedFromLastMessage ??
                raw?.isExcludedFromLastMessage ??
                false) &&
            (excludedFromUnread ?? raw?.isExcludedFromUnreadCount ?? false));
  }

  /// 为当前查看者生成气泡正文，同时供会话摘要复用。
  void _setContent() {
    // SDK 隐藏的记录不能生成可见正文或会话摘要。
    if (_excludeFromHistory) {
      _content = '';
      return;
    }

    bool isCaller = _participantRole == CallParticipantRole.caller;

    if (_participantType == CallParticipantType.c2c) {
      if (_protocolType == CallProtocolType.reject) {
        _content = isCaller
            ? atomicLocale.callRejectCaller
            : atomicLocale.callRejectCallee;
      } else if (_protocolType == CallProtocolType.cancel) {
        _content = isCaller
            ? atomicLocale.callCancelCaller
            : atomicLocale.callCancelCallee;
      } else if (_protocolType == CallProtocolType.hangup) {
        // 旧记录可能不含有效秒数，此时沿用通用结束文案。
        final duration = _jsonData['call_end'];
        _content = duration is num && duration >= 0
            ? atomicLocale.stopCallTip(
                formatCallDuration(duration.toInt(), padHours: true))
            : atomicLocale.callEndedTheCall;
      } else if (_protocolType == CallProtocolType.timeout) {
        _content = isCaller
            ? atomicLocale.callTimeoutCaller
            : atomicLocale.callTimeoutCallee;
      } else if (_protocolType == CallProtocolType.lineBusy) {
        // 忙线仍按独立信令保留，只有被叫侧文案与未接听一致。
        _content = isCaller
            ? atomicLocale.callLineBusyCaller
            : atomicLocale.callTimeoutCallee;
      } else if (_protocolType == CallProtocolType.send) {
        _content = atomicLocale.startCall;
      } else if (_protocolType == CallProtocolType.accept) {
        _content = atomicLocale.acceptCall;
      } else if (_protocolType == CallProtocolType.switchToAudio) {
        _content = atomicLocale.callingSwitchToAudio;
      } else if (_protocolType == CallProtocolType.switchToAudioConfirm) {
        _content = atomicLocale.callingSwitchToAudioAccept;
      } else {
        _content = atomicLocale.unknownCall;
      }
    } else {
      _content = atomicLocale.unknownCall;
    }
  }
}
