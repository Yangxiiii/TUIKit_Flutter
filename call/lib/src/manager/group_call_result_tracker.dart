import 'package:atomic_x_core/atomicxcore.dart';

import '../state/group_call_snapshot.dart';

/// 本人通话终态报告；不把本端无法确认的远端参与时长写成事实。
class GroupCallResultReport {
  GroupCallResultReport({
    required this.callId,
    required this.groupId,
    required this.callerId,
    this.callerName = '',
    this.callerAvatarURL = '',
    required this.reporterId,
    required List<String> participantIds,
    required Map<String, GroupCallMemberStatus> invitationResults,
    Set<String> joinedUserIds = const {},
    required this.mediaType,
    required this.outcome,
    required this.durationSeconds,
    required this.endedAtMs,
    required this.revision,
    this.attemptId,
  })  : participantIds = List.unmodifiable(participantIds),
        invitationResults = Map.unmodifiable(invitationResults),
        joinedUserIds = Set.unmodifiable(joinedUserIds);

  /// SDK真实场次，同场重入的报告沿用此标识。
  final String callId;

  /// 群来源；临时多人为空，不创建群聊。
  final String groupId;

  /// 真实发起人，主持权交接不改变收件人。
  final String callerId;

  /// SDK发起人资料，只影响记录头像和名称，不影响主持权限。
  final String callerName, callerAvatarURL;

  /// 当前登录的本人；宿主发送前必须再次核对账号。
  final String reporterId;

  /// 已知受邀成员的去重集合，包含本人及发起人。
  final List<String> participantIds;

  /// SDK已确认的各目标邀请结果，主叫用于生成分别面向被叫的结果。
  final Map<String, GroupCallMemberStatus> invitationResults;

  /// SDK曾确认加入的成员；仅有left状态不足以证明曾参与媒体。
  final Set<String> joinedUserIds;

  /// 本场真实媒体类型，不读取本地相机开关推断。
  final CallMediaType mediaType;

  /// 本人对应的终态，不由页面关闭或本地振铃倒计时伪造。
  final GroupCallResultOutcome outcome;

  /// 本人累计通话秒数；采用群聊重叠计时时只累计有其他成员同时在场的区间。
  final int durationSeconds;

  /// 结果生成时的UTC毫秒时间戳。
  final int endedAtMs;

  /// 同场同报告者重入后的递增版本。
  final int revision;

  /// 初始呼叫的气泡关联标识，未收到 SDK 透传时为空。
  final String? attemptId;
}

/// 与SDK结束事件对应的结果值；业务序列化在宿主边界处理。
enum GroupCallResultOutcome {
  cancelled,
  unanswered,
  rejected,
  busy,
  completed,
  interrupted,
}

/// 宿主按真实报告发布个人记录；失败须传播，不把发送失败当作已保存。
typedef GroupCallResultHandler = Future<void> Function(GroupCallResultReport);

/// 跟踪本人实际参与区间，结束时发布一次；同callId重入累加而非房间时长。
class GroupCallResultTracker {
  GroupCallResultTracker({
    required GroupCallSession session,
    required String Function() accountId,
    DateTime Function()? now,
    bool measureGroupOverlap = false,
  })  : _session = session,
        _accountId = accountId,
        _now = now ?? DateTime.now,
        _measureGroupOverlap = measureGroupOverlap {
    _session.addListener(_refresh);
  }

  final GroupCallSession _session;
  final String Function() _accountId;
  final DateTime Function() _now;

  /// Android 和 iOS 的真实群通话可依靠 SDK 接通及离场事件累计同场时长。
  final bool _measureGroupOverlap;

  /// 仅保留当前账号最近一小时内可重入的场次，不跨账号携带个人资料。
  final Map<String, _Participation> _calls = {};

  /// 累计区间所属账号；切号立即丢弃，不能跨账号复用。
  String _account = '';

  /// 账号只在新场次代次绑定；切号后同一旧快照不能重新绑定给另一用户。
  int _observedGeneration = -1;

  /// 同一SDK展示代次允许报告的唯一账号，失效后须等待新代次。
  String _generationAccount = '';

  /// 当前实际参与区间，切换场次或SDK清空时关闭计时。
  _Participation? _active;

  /// 同一展示代次的重复SDK结束回调只产生一份报告。
  int _lastEndedGeneration = -1;

  /// 当前宿主的真实消息发布器，替换时不补发历史结果。
  GroupCallResultHandler? _handler;

  /// 宿主替换发布器不补发旧账号的结果。
  void setHandler(GroupCallResultHandler? handler) => _handler = handler;

  /// 同一场重新加入时复用已校验的标识，新场次或账号不复用。
  String? attemptForCall(String callId) =>
      _account == _accountId() ? _calls[callId]?.attemptId : null;

  /// 横幅重入仅能恢复同账号此前已收到的邀请，首次旁听仍使用主叫的定向参会记录。
  String? callerForCall(String callId) =>
      _account == _accountId() ? _calls[callId]?.callerId : null;

  /// 每次SDK快照变化只维护计时，不在资料变化或重建时写聊天消息。
  void _refresh() {
    final account = _accountId();
    if (_observedGeneration != _session.generation) {
      if (account != _account) _clearParticipation();
      _observedGeneration = _session.generation;
      _generationAccount = account;
      _account = account;
    } else if (account != _generationAccount) {
      // 注销、切号或切回都不能消费上个账号尚未清理的SDK结束事件。
      _clearParticipation();
      _generationAccount = '';
      _account = '';
      return;
    }
    final now = _now();
    final snapshot = _session.value;
    if (snapshot == null ||
        snapshot.callId.isEmpty ||
        account.isEmpty ||
        !snapshot.members.any((member) => member.id == account)) {
      _active?.leave(now);
      _active = null;
      return;
    }
    // 只缓存可存续的一小时场次；历史聊天由IM存储承担，不让内存表无限增长。
    _calls.removeWhere((_, value) =>
        value != _active && now.difference(value.touchedAt).inHours >= 1);
    final entry =
        _calls.putIfAbsent(snapshot.callId, () => _Participation(now));
    if (_active != entry) _active?.leave(now);
    _active = entry;
    entry.touchedAt = now;
    entry.attemptId ??= _session.attemptId;
    if (snapshot.inviterId.isNotEmpty) entry.callerId = snapshot.inviterId;
    final self = snapshot.members.where((m) => m.id == account).firstOrNull;
    final hasJoinedPeer = snapshot.members.any(
      (member) =>
          member.id != account && member.status == GroupCallMemberStatus.joined,
    );
    // 主叫自身 waiting 不表示接通；必须有 SDK 确认的首次通话建立。
    final joined = !snapshot.ended &&
        snapshot.hasConnected &&
        (self?.status == GroupCallMemberStatus.joined ||
            (self?.status == GroupCallMemberStatus.waiting &&
                snapshot.inviterId == account &&
                hasJoinedPeer));
    // 只有本轮真正接通过才按挂断或中断结算。同场再邀保留累计时长及版本。
    if (joined) entry.joinedGeneration = _session.generation;
    // 最后一名对端离场后可能仍有待接邀请，独自留房的时间不计入群聊气泡。
    final measureOverlap = _measureGroupOverlap && snapshot.groupId.isNotEmpty;
    if (joined && (!measureOverlap || hasJoinedPeer)) {
      entry.enteredAt ??= now;
    } else {
      entry.leave(now);
    }
  }

  /// 多人场次冻结结束快照后发布本人记录。主动重入和无法识别的原生事件禁止推断来电未接。
  Future<void> onEnded(
    String callId,
    CallEndReason reason, {
    Future<bool>? groupEndConfirmation,
    bool allowPendingInvite = false,
  }) async {
    _refresh();
    final snapshot = _session.value;
    final entry = _calls[callId];
    if (snapshot == null ||
        !snapshot.ended ||
        snapshot.callId != callId ||
        entry == null ||
        _account.isEmpty ||
        _lastEndedGeneration == _session.generation) {
      return;
    }
    _lastEndedGeneration = _session.generation;
    final now = _now();
    entry.leave(now);
    // 其他设备接听只结束本端来电，实际参与通话的设备负责发布个人结果。
    if (reason == CallEndReason.otherDeviceAccepted) return;
    // 从群聊横幅主动加入通常没有来电事件，个人记录由原主叫按 SDK 在场事件维护。
    final callerId = entry.callerId;
    if (callerId.isEmpty) return;
    final ids = snapshot.members.map((m) => m.id).toSet()
      ..add(_account)
      ..add(callerId)
      ..remove('');
    if (ids.length < 2) return;
    // 固定原场次的报告人和累计区间，避免等待服务端时混入重拨或重入后的状态。
    final reporter = _account;
    final handler = _handler;
    final durationSeconds = entry.elapsed.inSeconds;
    final attemptId = entry.attemptId;
    final revision = ++entry.revision;
    final joined = entry.joinedGeneration == _session.generation;
    // SDK 的未应答来自最后一份待接邀请，不是已接通成员的通话中断。
    final otherMembers =
        snapshot.members.where((member) => member.id != reporter);
    final endedAfterInviteTimeout = joined &&
        reason == CallEndReason.noResponse &&
        otherMembers.any(
            (member) => member.status == GroupCallMemberStatus.noResponse) &&
        otherMembers.any((member) =>
            member.status == GroupCallMemberStatus.left &&
            member.joinOrder > 0) &&
        !otherMembers.any(
            (member) => member.status == GroupCallMemberStatus.joined);
    final completed = reason == CallEndReason.hangup ||
        endedAfterInviteTimeout ||
        (joined &&
            reason == CallEndReason.endByServer &&
            groupEndConfirmation != null &&
            await groupEndConfirmation);
    if (_accountId() != reporter || !identical(_handler, handler)) return;
    // 追加邀请可能没有初始请求标识，通用结束事件也可能先于超时回执。
    // 其他人已在通话时，本人仍可能在振铃。接通过的本人继续按实际结果结算，保留零秒中断。
    final self = snapshot.members.where((m) => m.id == reporter).firstOrNull;
    final missedInvite = reporter != callerId &&
        (self?.status == GroupCallMemberStatus.noResponse ||
            (allowPendingInvite &&
                self?.status == GroupCallMemberStatus.waiting &&
                otherMembers.any(
                    (m) => m.status == GroupCallMemberStatus.joined)));
    // 通用结束码优先使用本人本轮回执。主动重入失败没有新邀请，保留上次结局。
    final fallback = switch (self?.status) {
      GroupCallMemberStatus.rejected => GroupCallResultOutcome.rejected,
      GroupCallMemberStatus.busy => GroupCallResultOutcome.busy,
      _ when missedInvite => GroupCallResultOutcome.unanswered,
      _ when !allowPendingInvite => entry.lastOutcome,
      _ => null,
    };
    final outcome = joined
        ? (completed
            ? GroupCallResultOutcome.completed
            : GroupCallResultOutcome.interrupted)
        : switch (reason) {
            CallEndReason.reject ||
            CallEndReason.otherDeviceReject =>
              GroupCallResultOutcome.rejected,
            CallEndReason.noResponse ||
            CallEndReason.offline =>
              GroupCallResultOutcome.unanswered,
            CallEndReason.lineBusy => GroupCallResultOutcome.busy,
            CallEndReason.canceled => GroupCallResultOutcome.cancelled,
            CallEndReason.unknown ||
            CallEndReason.hangup ||
            CallEndReason.endByServer =>
              fallback ?? GroupCallResultOutcome.interrupted,
            _ => GroupCallResultOutcome.interrupted,
          };
    // 等待服务端确认时可能已开始下一轮，不允许旧回执回写最新结果。
    if (entry.revision == revision) entry.lastOutcome = outcome;
    // 每端只报告自己的时长，宿主按主被叫关系发布邀请结果。
    final caller = snapshot.members.where((m) => m.id == callerId).firstOrNull;
    final report = GroupCallResultReport(
      callId: callId,
      groupId: snapshot.groupId,
      callerId: callerId,
      callerName: caller?.name ?? '',
      callerAvatarURL: caller?.avatarURL ?? '',
      reporterId: reporter,
      participantIds: ids.toList(),
      invitationResults: {for (final m in snapshot.members) m.id: m.status},
      joinedUserIds: {
        for (final m in snapshot.members)
          if (m.joinOrder > 0 || m.status == GroupCallMemberStatus.joined) m.id
      },
      mediaType: snapshot.mediaType,
      outcome: outcome,
      durationSeconds: durationSeconds,
      endedAtMs: now.millisecondsSinceEpoch,
      revision: revision,
      attemptId: attemptId,
    );
    await handler?.call(report);
  }

  /// 注销时清空个人区间及代次；不会替其他账号发布旧通话记录。
  void clear() {
    _clearParticipation();
    _observedGeneration = _session.generation;
    _generationAccount = '';
    _account = '';
  }

  void _clearParticipation() {
    _calls.clear();
    _active = null;
    _lastEndedGeneration = -1;
  }

  /// 取消监听并丢弃所有本端计时资源。
  void dispose() {
    _session.removeListener(_refresh);
    clear();
  }
}

/// 单个场次内本人的累计区间，离开后保留供同callId重入。
class _Participation {
  _Participation(this.touchedAt);

  /// 同一 SDK 场次内保留，重新加入可继续更新原气泡。
  String? attemptId;

  /// 首次来电或接通时取得的主叫，供同账号同场次再次主动加入使用。
  String callerId = '';

  /// 最近SDK快照时间，用于一小时缓存淘汰。
  DateTime touchedAt;

  /// 当前实际加入的起点；null表示此刻没有参与媒体。
  DateTime? enteredAt;

  /// 已关闭区间的累计值，SDK重复通知不重复累计。
  Duration elapsed = Duration.zero;

  /// 最近实际接通的展示代次，零秒通话也算接通，下一轮邀请不能借用。
  int? joinedGeneration;

  /// 本人最近一次结算结果，仅供同场主动重入未成功时恢复。
  GroupCallResultOutcome? lastOutcome;

  /// 同场本人已发布结果的次数，重入后的报告递增。
  int revision = 0;

  void leave(DateTime now) {
    final start = enteredAt;
    if (start != null && !now.isBefore(start)) elapsed += now.difference(start);
    enteredAt = null;
  }
}
