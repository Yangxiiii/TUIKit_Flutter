import 'package:app_core/app_core.dart' show formatCallDuration;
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

/// SDK 已在当前设备确认的接通事实，仅用于聊天气泡和会话摘要。
final class CallMessageDeviceState {
  const CallMessageDeviceState({
    this.connectedCallId,
    this.connectedAttempt,
    this.invitedAccounts = const {},
    this.acceptedElsewhereAttempts = const {},
  });

  /// 本机当前接通的 SDK 场次 ID，空值表示本机未参会。
  final String? connectedCallId;

  /// 本机已接通场次对应的原始邀请标识，供接听回调缺少透传时匹配发起气泡。
  final String? connectedAttempt;

  /// 收到 SDK 邀请的场次及当时的登录账号，旧版邀请也可用于判断群横幅。
  final Map<String, String> invitedAccounts;

  /// SDK 确认被同账号另一端接听的邀请标识，调用方应提供不可变集合。
  final Set<String> acceptedElsewhereAttempts;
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

  /// 缺失或空白标识不能作为同一次通话的依据，保留历史气泡。
  static String? _validId(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  String _content = '';
  bool _isCallingSignal = false;

  /// OA 个人终态含完整多人身份，两人临时通话也不会被识别为普通单聊。
  GroupCallRecordData? _personalRecord;

  /// 已校验的发起状态，升级前的发起消息可以缺少请求标识。
  ({String? attemptId})? _callStart;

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
      ? _personalRecord!.isLocalOnly ||
          direction == CallMessageDirection.outcoming
      : isOutgoingC2c;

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

  /// 只有待接听气泡及仍在场的定向记录需要监听本机参与状态。
  bool get usesDeviceState =>
      attemptId != null ||
      _personalRecord?.outcome == GroupCallRecordOutcome.joined;

  /// 气泡和摘要共用本机接听状态，真实终态仍取 IM 正文。
  String contentForAcceptedAttempt(String? acceptedAttempt,
      {CallMessageDeviceState? deviceState}) {
    final attempt = attemptId;
    if (attempt != null &&
        (attempt == acceptedAttempt ||
            attempt == deviceState?.connectedAttempt)) {
      return '已接听';
    }
    final record = _personalRecord;
    // 定向参会消息证明该账号正在通话，本机同场接通才显示「已接听」。
    if (deviceState != null &&
        ((attempt != null &&
                deviceState.acceptedElsewhereAttempts.contains(attempt)) ||
            (record != null &&
                record.outcome == GroupCallRecordOutcome.joined &&
                record.callId != deviceState.connectedCallId))) {
      return '已在其它设备接听';
    }
    return content;
  }

  /// 单聊摘要保留媒体类型，并与气泡共用实时接通状态。
  String conversationPreview(
      [String? acceptedAttempt, CallMessageDeviceState? deviceState]) {
    final text =
        contentForAcceptedAttempt(acceptedAttempt, deviceState: deviceState);
    if (text.isEmpty || participantType != CallParticipantType.c2c) return text;
    final video = streamMediaType == CallStreamMediaType.video;
    final label = atomicLocale.resolve(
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
      if (signal._isSdkGroupCallSignal) {
        hidden.add(message);
        continue;
      }
      if (message.conversationType != ConversationType.c2c ||
          message.to.isEmpty ||
          signal.protocolType != CallProtocolType.reject ||
          signal.isTemporaryMultiParty ||
          (message.status != MessageStatus.sendSuccess &&
              message.status != MessageStatus.localImported)) {
        continue;
      }
      signal._setExcludeFromHistory();
      if (signal.excludeFromHistory) {
        hidden.add(message);
        continue;
      }
      final invite = signal._inviteId;
      if (invite == null) continue;
      final key = (message.to, invite);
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
    // 安卓 SDK 会在被叫端本地写入超时记录，原发起人仍是单聊对端。
    // 其他单聊气泡仅在 SDK 明确排除未读时补计，取消等正常来信由 SDK 计数。
    final signal = CallingMessageDataProvider._(message);
    if (!signal._readSignalEnvelope() ||
        !signal.isCallingSignal ||
        signal._groupID.isNotEmpty ||
        signal.protocolType == CallProtocolType.unknown) {
      return null;
    }
    signal._setParticipantType();
    signal._setCallerId();
    signal._setExcludeFromHistory(
        excludedFromLastMessage: excludedFromLastMessage,
        excludedFromUnread: excludedFromUnread);
    if (signal.excludeFromHistory) return null;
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
        _callStart = (attemptId: record.attemptId);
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
      _protocolType = switch (record.outcome) {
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
    _callStart = (attemptId: start.attemptId);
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
