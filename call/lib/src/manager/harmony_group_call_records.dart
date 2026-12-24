import 'dart:convert';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimSignalingListener.dart';

import '../state/group_call_metadata.dart';
import '../state/group_call_snapshot.dart';
import 'call_message_device_tracker.dart';
import 'group_call_attendance_tracker.dart';
import 'group_call_result_tracker.dart';

/// 将鸿蒙原生事件还原为群或临时多人的 SDK 场次，复用接通展示、计时与结果发布。
final class HarmonyGroupCallRecords {
  HarmonyGroupCallRecords(
    this._accountId,
    this._accepted,
    this._attendance,
    this._deviceTracker,
  ) {
    results = GroupCallResultTracker(
      session: _session,
      accountId: _accountId,
      now: () => _eventTime,
    );
  }

  /// 读取当前原生登录账号，切号后旧场次立即失效。
  final String Function() _accountId;

  /// 聊天气泡与摘要订阅的本机接通标识。
  final ValueNotifier<String?> _accepted;

  /// 原主叫依据同场成员的实际加入与离场，更新定向参会记录。
  final GroupCallAttendanceTracker _attendance;

  /// 同场原生接通快照进入与 Android、iOS 共用的聊天展示状态。
  final CallMessageDeviceTracker _deviceTracker;

  /// 只接受原生 SDK 的场次事件，与 Flutter 引擎的展示状态隔离。
  final _session = GroupCallSession();

  /// 采用原生事件发生时间，后台排队不会缩短或延长本人实际参与区间。
  DateTime _eventTime = DateTime.now();

  /// 当前原生账号的个人结果发布器，离开和同场重入累计到同一份记录。
  late final GroupCallResultTracker results;

  /// 主叫首次发起的受邀者，后续的在场变化只用于计算中途参与。
  Set<String> _initialInvitees = {};

  /// 当前 SDK 媒体房间，用于把带房间信息的 IM 邀请回执绑定到同一场次。
  String _room = '';

  /// 已由当前通话载荷确认的 IM 邀请，超时回调可能只返回该标识。
  final _signalIds = <String>{};

  /// 上一份原生等待名单，只有重新出现才可能是同一成员的下一轮邀请。
  Set<String> _waiting = {};

  /// 每位成员当前的信令标识，用于隔离同场不同轮次的回执。
  final _invitationIds = <String, String>{};

  /// 已被新邀请替代的成员与信令配对，不能影响同一信令下的其他成员。
  final _expiredInvitations = <(String, String)>{};

  /// 当前 OA 初始邀请的到期时间，只用于解释缺少细分原因的 SDK 结束回调。
  DateTime? _ringDeadline;

  /// 横幅重入沿用原场次，未能重新入会时不能据此判定原邀请未接听。
  bool _isRejoin = false;

  /// 本机收到本次邀请的超时回执，即使 SDK 随后只返回通用结束码也能正确结算。
  bool _selfTimedOut = false;

  /// 鸿蒙通话 Store 不提供逐人的拒绝、忙线事件，使用当前场次的 IM 邀请回执补齐。
  late final signals = V2TimSignalingListener(
    onReceiveNewInvitation: (id, inviter, group, users, raw) {
      final current = _session.value;
      if (current == null ||
          current.inviterId != inviter ||
          (inviter != _accountId() && !users.contains(_accountId())) ||
          _signalIds.contains(id) ||
          _matchSignal(id, raw) == null) {
        return;
      }
      // 新信令可能早于原生名单，重复推送不能把拒绝还原为等待。
      if (inviter == _accountId()) {
        for (final user in users) {
          _beginInvitation(user, id: id);
        }
      }
    },
    onInviteeAccepted: (id, user, raw) {
      // 只绑定信令，不据此推断已接通。名单确认接通后再邀时可排除旧超时。
      if (_matchSignal(id, raw) != null &&
          _session.value?.inviterId == _accountId() &&
          !_expiredInvitations.contains((user, id))) {
        _invitationIds[user] ??= id;
      }
    },
    onInviteeRejected: (id, user, raw) {
      final data = _matchSignal(id, raw);
      if (data == null ||
          _session.value?.inviterId != _accountId() ||
          !_acceptReply(user, id)) {
        return;
      }
      _session.updateMember(
        user,
        data['line_busy'] != null
            ? GroupCallMemberStatus.busy
            : GroupCallMemberStatus.rejected,
      );
    },
    onInvitationTimeout: (id, users) {
      final call = _session.value;
      if (call == null ||
          call.ended ||
          (id != call.callId && !_signalIds.contains(id))) {
        return;
      }
      if (call.inviterId != _accountId()) {
        if (users.contains(_accountId())) _selfTimedOut = true;
        return;
      }
      for (final user in users) {
        if (_acceptReply(user, id)) {
          _session.updateMember(user, GroupCallMemberStatus.noResponse);
        }
      }
    },
  );

  /// 已在场的人不重新振铃。同一轮先到的信令与后到的名单只登记一次。
  void _beginInvitation(String user, {String? id}) {
    final member = _session.value?.members.where((m) => m.id == user).firstOrNull;
    if (user.isEmpty ||
        user == _accountId() ||
        member?.status == GroupCallMemberStatus.joined) {
      return;
    }
    if (id == null && _waitingFor(user)) return;
    final previous = _invitationIds.remove(user);
    if (previous != null && previous != id) {
      _expiredInvitations.add((user, previous));
    }
    if (id != null) {
      _invitationIds[user] = id;
      _waiting.add(user);
    }
    _session.updateMember(user, GroupCallMemberStatus.waiting);
  }

  /// 仅有名单时以首份匹配回执绑定本轮标识，已过期的回执不得重新绑定。
  bool _acceptReply(String user, String id) {
    if (!_waitingFor(user) || _expiredInvitations.contains((user, id))) {
      return false;
    }
    return (_invitationIds[user] ??= id) == id;
  }

  /// 换场或退出后丢弃本场信令和名单，防止同一账号的新邀请被误过滤。
  void _resetInvitations() {
    _signalIds.clear();
    _invitationIds.clear();
    _expiredInvitations.clear();
    _waiting = {};
  }

  /// 将通话信令绑定到当前场次，旧邀请即便复用房间也不能覆盖本次呼叫。
  Map? _matchSignal(String id, String raw) {
    final call = _session.value;
    if (call == null ||
        call.ended ||
        id.isEmpty) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map ||
        !const {'av_call', 'rtc_call'}.contains(decoded['businessID'])) {
      return null;
    }
    final data = decoded['data'];
    final nested = data is Map ? data : const {};
    final declared =
        decoded['call_id'] ??
        decoded['callId'] ??
        nested['call_id'] ??
        nested['callId'];
    final room = decoded['room_id'] ?? nested['room_id'];
    final matched = declared != null
        ? declared == call.callId
        : id == call.callId ||
              _signalIds.contains(id) ||
              (_room.isNotEmpty && room?.toString() == _room);
    if (!matched) return null;
    _signalIds.add(id);
    return decoded;
  }

  /// 同一邀请的重复或迟到回执不得覆盖已经接通、离场或已确认的终态。
  bool _waitingFor(String user) =>
      _session.value?.members.any(
        (m) => m.id == user && m.status == GroupCallMemberStatus.waiting,
      ) ==
      true;

  /// 仅处理当前登录账号的有效事件。普通单聊及无初始邀请的横幅加入不生成个人报告。
  Future<void> handle(
    String account,
    String id,
    String status,
    String userData,
    Map details,
  ) async {
    if (id.isEmpty || account.isEmpty || account != _accountId()) return;
    final at = details['atMs'];
    _eventTime = at is num && at > 0 && at <= 8640000000000000
        ? DateTime.fromMillisecondsSinceEpoch(at.toInt())
        : DateTime.now();
    if (status == 'groupBegin') {
      _begin(account, id, userData, details);
      return;
    }
    final current = _session.value;
    if (current == null || current.callId != id || current.ended) return;
    if (status == 'groupProgress') _progress(account, current, details);
    if (status == 'groupResult') await _end(account, current, details);
  }

  /// 来电由 SDK 确认原始主叫，横幅重入只有曾经受邀的账号可继续累计个人结果。
  void _begin(String account, String id, String userData, Map details) {
    final group = details['group'];
    final inviter = details['caller'];
    final invitees = details['invitees'];
    if (group is! String ||
        inviter is! String ||
        invitees is! List ||
        details['video'] is! bool) {
      return;
    }
    final rejoin = details['rejoin'] == true;
    final caller = rejoin ? results.callerForCall(id) : inviter;
    if (caller == null || caller.isEmpty) return;
    final ids = invitees.whereType<String>().toSet();
    // 部分旧来电仅提供主叫，原生已确认收到邀请的本机仍须报告自己的结果。
    final previous = _session.value;
    if (previous?.callId == id && previous?.ended == false) return;
    if (previous != null && !previous.ended) {
      _deviceTracker.ended(previous.callId);
      _attendance.finish(previous.callId, observedAt: _eventTime);
    }
    // 只有带请求标识的初始邀请可按本机收到邀请的时间估算等待期限。
    _isRejoin = rejoin;
    _ringDeadline = !rejoin && GroupCallMetadata.attemptId(userData) != null
        ? _eventTime.add(const Duration(seconds: 45))
        : null;
    _selfTimedOut = false;
    _initialInvitees = ids;
    _resetInvitations();
    _waiting = {...ids};
    _room = '';
    _accepted.value = null;
    _session.begin(
      callId: id,
      groupId: group,
      groupName: '',
      inviterId: caller,
      mediaType: details['video'] == true
          ? CallMediaType.video
          : CallMediaType.audio,
      memberIds: {caller, account, ...ids},
      attemptId:
          GroupCallMetadata.attemptId(userData) ??
          (rejoin ? results.attemptForCall(id) : null),
    );
  }

  /// 将校验过的同场名单用于接听展示、本人计时及原主叫定向参会记录。
  void _progress(String account, GroupCallSnapshot current, Map details) {
    final id = current.callId;
    final joined = details['joined'];
    final waiting = details['waiting'];
    if (joined is! List || waiting is! List || details['connected'] is! bool) {
      return;
    }
    if (details['room'] case final String room when room.isNotEmpty) {
      _room = room;
    }
    final present = joined.whereType<String>().toSet()..remove(account);
    final connected = details['connected'] == true;
    if (connected) present.add(account);
    final previous = _session.joinedIdsFromSdkEvents(id).toSet();
    for (final user in present.difference(previous)) {
      _session.updateMember(user, GroupCallMemberStatus.joined);
    }
    // 结束回调中的 SDK 名单可能已被清空，未确认离场的成员交由结束原因结算。
    if (details['ending'] == true) present.addAll(previous);
    for (final user in previous.difference(present)) {
      _session.updateMember(user, GroupCallMemberStatus.left);
    }
    // 同一份快照可能同时包含离场和再邀，先结束旧区间，再开启新一轮等待。
    final pending = waiting.whereType<String>().toSet()..removeAll(present);
    for (final user in pending.difference(_waiting)) {
      _beginInvitation(user);
    }
    _waiting = pending;
    if (connected) {
      // 原生可能先确认本机接通。临时多人气泡还要从该快照匹配每位实际在场的被叫。
      final attempt = _session.attemptId;
      final isCaller = current.inviterId == account;
      _deviceTracker.connected(
        id,
        outgoingMulti: isCaller && current.groupId.isEmpty && attempt != null
            ? (
                accountId: account,
                attemptId: attempt,
                peerIds: present.difference({account}),
              )
            : null,
      );
      _accepted.value = attempt;
      if (isCaller) {
        _attendance.observe(
          callId: id,
          groupId: current.groupId,
          callerId: account,
          mediaType: current.mediaType,
          inviteeIds: _initialInvitees,
          joinedIds: present,
          observedAt: _eventTime,
        );
      }
    }
  }

  /// 把原生结束原因交给共享结算逻辑，先保存成员的已知结局，再提交本人结果。
  Future<void> _end(
    String account,
    GroupCallSnapshot current,
    Map details,
  ) async {
    final id = current.callId;
    // 使用原生 SDK 的固定结束码，未知新值仍按异常处理。
    var reason = switch (details['reason']) {
      1 => CallEndReason.hangup,
      2 => CallEndReason.reject,
      3 => CallEndReason.noResponse,
      4 => CallEndReason.offline,
      5 => CallEndReason.lineBusy,
      6 => CallEndReason.canceled,
      7 => CallEndReason.otherDeviceAccepted,
      8 => CallEndReason.otherDeviceReject,
      9 => CallEndReason.endByServer,
      _ => CallEndReason.unknown,
    };
    final actor = details['user'];
    final isCaller = current.inviterId == account;
    final localJoined = current.members.any(
      (m) => m.id == account && m.joinOrder > 0,
    );
    final expired =
        _ringDeadline != null && !_eventTime.isBefore(_ringDeadline!);
    // 群视频结束时原生来电状态可能已清空，超时回执也可能晚到。只认本人入会记录，
    // 其他人已接通或本人接通不足一秒时，整场状态和时长都无法判断本人是否接听。
    final groupVideoInvitation = !_isRejoin &&
        current.groupId.isNotEmpty &&
        current.mediaType == CallMediaType.video;
    // 仅对 SDK 已定义的通用结束码放宽超时证据要求，缺失或新增的原因仍沿用原处理。
    final timedOut = details['missed'] == true || _selfTimedOut || expired;
    final canInferMissed = switch (reason) {
      CallEndReason.unknown =>
        timedOut || (groupVideoInvitation && details['reason'] == 0),
      CallEndReason.endByServer || CallEndReason.hangup =>
        timedOut || groupVideoInvitation,
      _ => false,
    };
    if (!isCaller && !localJoined && canInferMissed) {
      reason = CallEndReason.noResponse;
    }
    if (isCaller) {
      // 仅一位被叫时，整场拒接或忙线可唯一归属；多人时必须匹配 SDK 明确指出的成员。
      final peer = actor is String && _waitingFor(actor) && actor != account
          ? actor
          : _initialInvitees.length == 1
          ? _initialInvitees.single
          : null;
      final status = switch (reason) {
        CallEndReason.reject ||
        CallEndReason.otherDeviceReject => GroupCallMemberStatus.rejected,
        CallEndReason.lineBusy => GroupCallMemberStatus.busy,
        CallEndReason.noResponse ||
        CallEndReason.offline => GroupCallMemberStatus.noResponse,
        _ => null,
      };
      if (status != null && peer != null && _waitingFor(peer)) {
        _session.updateMember(peer, status);
      }
    }
    _accepted.value = null;
    _attendance.finish(id, reason: reason, observedAt: _eventTime);
    _session.end(id, reason, isCaller: isCaller);
    // 原生缺失或新增的原因也会映射到 unknown，不能仅凭其他人在场推断本人超时。
    await results.onEnded(
      id,
      reason,
      allowPendingInvite: !_isRejoin &&
          (reason != CallEndReason.unknown || details['reason'] == 0),
    );
  }

  /// 注销即作废累计时长及邀请关联，迟到的结束回调不能写入新账号。
  void clear() {
    _accepted.value = null;
    _session.clear();
    results.clear();
    _attendance.clear();
    _initialInvitees = {};
    _isRejoin = false;
    _ringDeadline = null;
    _selfTimedOut = false;
    _resetInvitations();
    _room = '';
  }
}
