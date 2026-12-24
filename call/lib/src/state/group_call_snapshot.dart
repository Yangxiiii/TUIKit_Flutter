import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

/// 来自 SDK 事件的邀请结果，结束记录仅供展示，不能代替有效通话。
enum GroupCallMemberStatus { waiting, joined, rejected, noResponse, busy, left }

/// 保留 SDK 移出实时成员列表后的展示资料与邀请结果。
@immutable
class GroupCallMember {
  const GroupCallMember({
    required String id,
    required GroupCallMemberStatus status,
    String name = '',
    String avatarURL = '',
    int joinOrder = 0,
  }) : this._(
    id: id,
    status: status,
    name: name,
    avatarURL: avatarURL,
    joinOrder: joinOrder,
  );

  const GroupCallMember._({
    required this.id,
    required this.status,
    required this.name,
    required this.avatarURL,
    required this.joinOrder,
    bool awaitingRejoin = false,
  }) : _awaitingRejoin = awaitingRejoin || status == GroupCallMemberStatus.left;

  /// 腾讯用户 ID；同一场次按此字段去重。
  final String id;

  /// SDK 资料中的显示名称，空值由界面使用 ID 兜底。
  final String name;

  /// SDK 头像地址，不作为本地资源持久化。
  final String avatarURL;

  /// 最近一次真实成员事件；不由本地倒计时伪造超时。
  final GroupCallMemberStatus status;

  /// 本端收到真实加入事件的递增次序；零表示尚无该事件，不能推断跨端历史顺序。
  final int joinOrder;

  /// 离场后即使再次收到邀请，也要等到真实入会事件才能恢复在席。
  final bool _awaitingRejoin;
}

/// 合并 SDK 接听状态。离场后的旧快照可能仍为接听，需保留已确认的成员状态。
GroupCallMemberStatus resolveGroupCallMemberStatus(
  GroupCallMember? previous, {
  required bool sdkAccepted,
}) {
  if (sdkAccepted && previous?._awaitingRejoin != true) {
    return GroupCallMemberStatus.joined;
  }
  return previous?.status ?? GroupCallMemberStatus.waiting;
}

/// 群及临时多人通话的只读展示快照，不持有媒体或 SDK 会话资源。
@immutable
class GroupCallSnapshot {
  GroupCallSnapshot(
      {required this.callId,
      required this.groupId,
      required this.groupName,
      required this.inviterId,
      required this.mediaType,
      required List<GroupCallMember> members,
      Map<String, String> subtitleById = const {},
      this.hasConnected = false,
      this.ended = false,
      this.canRetry = false})
      : members = List.unmodifiable(members),
        subtitleById = Map.unmodifiable(subtitleById);

  /// SDK 通话 ID；首次发起的等待阶段允许尚未分配。
  final String callId;

  /// 群来源 ID，独立多人通话为空。
  final String groupId;

  /// 宿主或腾讯群资料提供的真实群名称；尚未获取时为空。
  final String groupName;

  /// SDK 确认的发起人 ID。主动加入未收到来电时可能为空。
  final String inviterId;

  /// 本场媒体类型，重呼使用相同选择发起新场次。
  final CallMediaType mediaType;

  /// 保持邀请顺序的成员快照，包含本人。
  final List<GroupCallMember> members;

  /// 宿主真实机构岗位资料，仅供显示；缺失时为空，不能作为角色或设备权限依据。
  final Map<String, String> subtitleById;

  /// 本端是否收到过真实接通确认。
  final bool hasConnected;

  /// SDK 已结束，仅允许展示结果及重新发起。
  final bool ended;

  /// 全场未接通结束且本端为原主叫时可重呼。
  final bool canRetry;
}

/// 根据 SDK 事件保留邀请结果；离开、拒接或超时不会删除成员的展示资料。
class GroupCallSession extends ValueNotifier<GroupCallSnapshot?> {
  GroupCallSession() : super(null);

  /// 新场次及清理递增，SDK 补填 callId 不改变此值，供迟到资料校验生命周期。
  int _generation = 0;

  /// 当前展示生命周期；不能用它替代腾讯场次 ID 或服务器入会资格。
  int get generation => _generation;

  /// SDK 在主叫接通前可能没有通话 ID，本地展示代次可提前绑定录制预约。
  String? get recordingReservationKey =>
      value?.ended == false ? 'flutter:$_generation' : null;

  /// 当前快照对应的主叫请求标识，供发起气泡与本人结果匹配。
  String? get attemptId => _attemptId;

  /// 每次新场次清空，接通回调只为当前场次补齐。
  String? _attemptId;

  /// 初始邀请缺少标识时，只允许当前场次的 SDK 接通事件补齐。
  void completeAttempt(String? attemptId) => _attemptId ??= attemptId;

  /// 每场加入事件的本地顺序，重新发起后从零开始，不使用接口列表顺序代替。
  int _joinSequence = 0;

  /// 用真实加入/离开事件去重，避免资料列表先更新时丢失再次加入的次序。
  final Set<String> _joinedEventUsers = {};

  /// 仅保存本场腾讯群属性确认的在席名单。无有效名单时沿用引擎事件。
  Set<String>? _roster;

  /// 群属性的服务端时间以秒计，同秒内允许连续退出和加入。
  int _rosterTime = 0;

  /// 离场成员又收到进房事件时先暂存，名单确认后才恢复头像和加入顺序。
  final Set<String> _pendingRejoins = {};

  /// 有进房事件尚未得到同场名单确认时，允许回查最新群属性。
  bool get hasPendingRejoin => _pendingRejoins.isNotEmpty;

  /// 待确认的进房不能用于触发接通、参会或录制逻辑。
  bool isPendingRejoin(String userId) => _pendingRejoins.contains(userId);

  /// 返回本场仍在席的 SDK 入会事件，供会控独立于资料加载确认成员。
  List<String> joinedIdsFromSdkEvents(String callId) =>
      value?.callId == callId && value?.ended == false
          ? List.unmodifiable(_joinedEventUsers)
          : const [];

  /// 会控沿用引擎和实时资料的并集，但不能让迟到的接听资料恢复已离场成员。
  Set<String> controlMemberIds(String callId, Iterable<String> accepted) {
    final current = value;
    final ids = {...joinedIdsFromSdkEvents(callId), ...accepted};
    if (_roster != null && current != null && current.callId == callId) {
      for (final member in current.members) {
        if (member._awaitingRejoin) ids.remove(member.id);
      }
    }
    return ids;
  }

  /// 仅接收当前群、同场且包含本人的完整名单。缺失、损坏或旧格式不能用来删除成员。
  bool applyGroupRoster(String groupId, String selfId, String raw) {
    final call = value;
    if (call == null ||
        call.ended ||
        call.callId.isEmpty ||
        groupId.isEmpty ||
        call.groupId != groupId ||
        selfId.isEmpty) {
      return false;
    }
    final Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      return false;
    }
    if (data is! Map<String, dynamic> ||
        data['business_type'] != 'callkit' ||
        data['call_id'] != call.callId ||
        data['group_id'] != groupId) {
      return false;
    }
    final time = data['time'];
    final users = data['user_list'];
    if (time is! int || time <= 0 || time < _rosterTime || users is! List) {
      return false;
    }
    final ids = <String>{};
    for (final user in users) {
      if (user is! Map<String, dynamic>) return false;
      final id = user['userid'];
      if (id is! String || id.isEmpty || id.trim() != id) return false;
      ids.add(id);
    }
    if (ids.length < 2 || !ids.contains(selfId)) return false;

    // 只认同场名单的减员，首次快照或尚未同步的新增成员不构成离场证据。
    final previous = _roster;
    _roster = ids;
    _rosterTime = time;
    if (kDebugMode) debugPrint('群通话名单核对：同场在席 ${ids.length} 人');
    var changed = false;
    for (final member in call.members) {
      if (member.id == selfId) continue;
      if (member.status == GroupCallMemberStatus.joined &&
          previous?.contains(member.id) == true &&
          !ids.contains(member.id)) {
        updateMember(member.id, GroupCallMemberStatus.left);
        changed = true;
      } else if (ids.contains(member.id) && _pendingRejoins.remove(member.id)) {
        // 名单不能单独授予在席身份，必须已有本轮引擎加入事件。
        updateMember(member.id, GroupCallMemberStatus.joined);
        changed = true;
      }
    }
    // 首份名单可能晚于离场事件，通知会控重新过滤仍标记为接听的旧资料。
    if (!changed &&
        previous == null &&
        call.members.any((m) => m._awaitingRejoin)) {
      notifyListeners();
    }
    return changed;
  }

  /// 账号或场次变化后不能沿用旧名单和未确认的进房事件。
  void _clearRoster() {
    _roster = null;
    _rosterTime = 0;
    _pendingRejoins.clear();
  }

  /// 新场次覆盖旧展示结果，参与者只接受非空且去重后的 ID。
  void begin(
      {required String callId,
      required String groupId,
      required String groupName,
      required String inviterId,
      required CallMediaType mediaType,
      required Iterable<String> memberIds,
      String? attemptId}) {
    _generation++;
    _attemptId = attemptId;
    _joinSequence = 0;
    _clearRoster();
    _joinedEventUsers.clear();
    value = GroupCallSnapshot(
        callId: callId,
        groupId: groupId,
        groupName: groupName,
        inviterId: inviterId,
        mediaType: mediaType,
        members: memberIds
            .where((id) => id.isNotEmpty)
            .toSet()
            .map((id) =>
                GroupCallMember(id: id, status: GroupCallMemberStatus.waiting))
            .toList());
  }

  /// 实时状态只补齐本场资料；SDK 清理后的空场次不覆盖已结束的展示快照。
  void sync(CallInfo call, Iterable<CallParticipantInfo> participants) {
    final previous = value;
    if (previous == null ||
        previous.ended ||
        call.mediaType == null ||
        (previous.callId.isNotEmpty && call.callId != previous.callId)) {
      return;
    }
    // 资料更新补齐昵称与头像；被 SDK 移除的结果继续保留，列表顺序不等于加入顺序。
    final members = {for (final member in previous.members) member.id: member};
    for (final participant in participants) {
      if (participant.id.isEmpty) continue;
      final old = members[participant.id];
      members[participant.id] = GroupCallMember._(
        id: participant.id,
        name: participant.name.isEmpty ? old?.name ?? '' : participant.name,
        avatarURL: participant.avatarURL.isEmpty
            ? old?.avatarURL ?? ''
            : participant.avatarURL,
        joinOrder: old?.joinOrder ?? 0,
        status: resolveGroupCallMemberStatus(
          old,
          sdkAccepted: participant.status == CallParticipantStatus.accept,
        ),
        awaitingRejoin: old?._awaitingRejoin ?? false,
      );
    }
    // 主动加入可能先收到成员状态，群 ID 随同场接通状态补齐。
    value = GroupCallSnapshot(
        callId: call.callId,
        groupId: previous.groupId.isEmpty ? call.chatGroupId : previous.groupId,
        groupName: previous.groupName,
        inviterId:
            previous.inviterId.isEmpty ? call.inviterId : previous.inviterId,
        mediaType: call.mediaType!,
        members: members.values.toList(),
        subtitleById: previous.subtitleById,
        hasConnected: previous.hasConnected || call.startTime > 0);
  }

  /// 邀请或加入可新增成员，其余无 callId 回调只更新当前存续场次中已知的成员。
  void updateMember(String userId, GroupCallMemberStatus status) {
    final previous = value;
    if (previous == null || previous.ended || userId.isEmpty) return;
    final members = {for (final member in previous.members) member.id: member};
    final old = members[userId];
    if (old == null &&
        status != GroupCallMemberStatus.waiting &&
        status != GroupCallMemberStatus.joined) {
      return;
    }
    // 成员回调没有轮次标识。旧离场不能改写已经结算的邀请，迟到的失败也不能踢掉在场成员。
    const failures = {
      GroupCallMemberStatus.rejected,
      GroupCallMemberStatus.noResponse,
      GroupCallMemberStatus.busy,
    };
    if ((status == GroupCallMemberStatus.left && failures.contains(old?.status)) ||
        (failures.contains(status) && old?.status == GroupCallMemberStatus.joined)) {
      return;
    }
    // 挂断后可能又收到同账号的媒体进房，等待同场名单确认，不能直接恢复在席。
    if (status == GroupCallMemberStatus.joined &&
        old?._awaitingRejoin == true &&
        _roster?.contains(userId) == false) {
      _pendingRejoins.add(userId);
      if (kDebugMode) debugPrint('群通话名单核对：暂缓恢复离场成员');
      return;
    }
    _pendingRejoins.remove(userId);
    // 只依赖真实加入事件分配序号，重复事件不改变次序，离开后重入获得新序号。
    final isNewJoin =
        status == GroupCallMemberStatus.joined && _joinedEventUsers.add(userId);
    if (status != GroupCallMemberStatus.joined) {
      _joinedEventUsers.remove(userId);
    }
    // 重复邀请可更新管理名单的等待状态，仅入会事件可以清除离场标记。
    members[userId] = GroupCallMember._(
      id: userId,
      name: old?.name ?? '',
      avatarURL: old?.avatarURL ?? '',
      joinOrder: isNewJoin ? ++_joinSequence : old?.joinOrder ?? 0,
      status: status,
      awaitingRejoin:
          status != GroupCallMemberStatus.joined &&
          old?._awaitingRejoin == true,
    );
    value = GroupCallSnapshot(
        callId: previous.callId,
        groupId: previous.groupId,
        groupName: previous.groupName,
        inviterId: previous.inviterId,
        mediaType: previous.mediaType,
        members: members.values.toList(),
        subtitleById: previous.subtitleById,
        hasConnected:
            previous.hasConnected || status == GroupCallMemberStatus.joined);
  }

  /// 群名称只更新对应群的展示资料，不修改成员、媒体或权限。
  void updateGroupTitle(String groupId, String title) {
    final previous = value;
    if (previous == null ||
        previous.groupId != groupId ||
        previous.groupName == title) {
      return;
    }
    value = GroupCallSnapshot(
        callId: previous.callId,
        groupId: previous.groupId,
        groupName: title,
        inviterId: previous.inviterId,
        mediaType: previous.mediaType,
        members: previous.members,
        subtitleById: previous.subtitleById,
        hasConnected: previous.hasConnected,
        ended: previous.ended,
        canRetry: previous.canRetry);
  }

  /// 替换本场成员副标题，忽略未受邀用户和空白资料，不改写 SDK 姓名或权限。
  void updateMemberSubtitles(Map<String, String> subtitles) {
    final previous = value;
    if (previous == null) return;
    // 宿主可批量返回缓存资料，但本场仅接收已知成员的非空副标题。
    final memberIds = previous.members.map((member) => member.id).toSet();
    final accepted = <String, String>{
      for (final entry in subtitles.entries)
        if (memberIds.contains(entry.key) && entry.value.trim().isNotEmpty)
          entry.key: entry.value.trim(),
    };
    if (mapEquals(accepted, previous.subtitleById)) return;
    // 只替换展示字段，邀请结果、接通状态及重呼资格全部沿用 SDK 快照。
    value = GroupCallSnapshot(
        callId: previous.callId,
        groupId: previous.groupId,
        groupName: previous.groupName,
        inviterId: previous.inviterId,
        mediaType: previous.mediaType,
        members: previous.members,
        subtitleById: accepted,
        hasConnected: previous.hasConnected,
        ended: previous.ended,
        canRetry: previous.canRetry);
  }

  /// 结束事件冻结展示结果，等待中的成员只按 SDK 的结束原因收敛。
  void end(String callId, CallEndReason reason, {required bool isCaller}) {
    final previous = value;
    if (previous == null ||
        previous.ended ||
        (previous.callId.isNotEmpty && callId != previous.callId)) {
      return;
    }
    _clearRoster();
    // 未接通结果仅由 SDK 结束原因收敛，本地没有振铃计时器或留房状态。
    final noAnswer =
        reason == CallEndReason.noResponse || reason == CallEndReason.offline;
    value = GroupCallSnapshot(
        callId: callId,
        groupId: previous.groupId,
        groupName: previous.groupName,
        inviterId: previous.inviterId,
        mediaType: previous.mediaType,
        subtitleById: previous.subtitleById,
        members: previous.members
            .map((member) => noAnswer &&
                    member.status == GroupCallMemberStatus.waiting &&
                    member.id != previous.inviterId
                ? GroupCallMember(
                    id: member.id,
                    name: member.name,
                    avatarURL: member.avatarURL,
                    joinOrder: member.joinOrder,
                    status: GroupCallMemberStatus.noResponse)
                : member)
            .toList(),
        hasConnected: previous.hasConnected,
        ended: true,
        canRetry: isCaller && !previous.hasConnected && noAnswer);
  }

  /// 新账号、新来电或用户关闭结果页后丢弃旧展示数据。
  void clear() {
    _generation++;
    _clearRoster();
    _attemptId = null;
    value = null;
  }
}
