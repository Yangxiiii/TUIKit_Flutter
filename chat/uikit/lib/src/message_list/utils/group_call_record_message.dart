import 'dart:convert';

import 'package:app_api/app_api_models.dart';
import 'package:atomic_x_core/atomicxcore.dart';

/// 校验通话记录的发送身份和会话范围，为每次呼叫选出一条可见记录。
abstract final class GroupCallRecordMessage {
  /// 畸形的已知协议也不回退为普通自定义消息，避免暴露原始参与者载荷。
  static bool isMessage(MessageInfo message) {
    final payload = message.messagePayload;
    return payload is CustomMessagePayload &&
        GroupCallRecordData.isRecord(payload.customData);
  }

  /// 校验升级前发起气泡的真实发件人及受邀范围，供历史消息合并。
  static GroupCallStartData? startFromMessage(
      MessageInfo message, String viewerId) {
    final payload = message.messagePayload;
    final group = message.conversationType == ConversationType.group;
    if (payload is! CustomMessagePayload ||
        message.status == MessageStatus.deleted ||
        message.status == MessageStatus.revoked ||
        message.status == MessageStatus.violation ||
        (!group && message.conversationType != ConversationType.c2c)) {
      return null;
    }
    final start = GroupCallStartData.parse(payload.customData,
        senderId: message.from.userID, groupId: group ? message.to : '');
    if (start == null ||
        (group && start.groupId.isEmpty) ||
        (viewerId != start.callerId && !start.inviteeIds.contains(viewerId))) {
      return null;
    }
    return group ||
            message.to == start.callerId ||
            message.to == start.inviteeIds.single
        ? start
        : null;
  }

  /// 校验消息归属和查看权限，只返回可以展示给当前账号的通话记录。
  static GroupCallRecordData? fromMessage(
      MessageInfo message, String viewerId) {
    final payload = message.messagePayload;
    if (payload is! CustomMessagePayload ||
        viewerId.isEmpty ||
        message.status == MessageStatus.deleted ||
        message.status == MessageStatus.revoked ||
        message.status == MessageStatus.violation) {
      return null;
    }
    final record = GroupCallRecordData.parse(payload.customData,
        senderId: message.from.userID);
    if (record == null || !record.participantIds.contains(viewerId)) {
      return null;
    }
    if (record.reporterId != viewerId &&
        !record.isAttendance &&
        !_isDirectCalleeResult(record)) {
      final outcome = outcomeForViewer(record, viewerId);
      // 群内和临时多人的被叫均等待本人结果，避免把主叫时长当成被叫的。
      if (outcome == GroupCallRecordOutcome.completed ||
          outcome == GroupCallRecordOutcome.interrupted) {
        return null;
      }
    }
    if (record.groupId.isNotEmpty) {
      // 受邀者可查看主叫发起状态，结束后只显示本人结果或主叫给出的邀请结果。
      if (!record.isVisibleInGroup(viewerId)) {
        return null;
      }
      return message.conversationType == ConversationType.group &&
              message.to == record.groupId
          ? record
          : null;
    }
    final pair = {record.callerId, record.calleeId};
    return message.conversationType == ConversationType.c2c &&
            pair.contains(viewerId) &&
            pair.contains(message.to)
        ? record
        : null;
  }

  /// 从已送达的同群同场结果恢复参会资格，发起和未接听记录不授予重入资格。
  static bool hasJoinedGroupCall(Iterable<MessageInfo> messages,
      {required String viewerId,
      required String groupId,
      required String callId}) {
    return messages.any((message) {
      final importedHere = message.status == MessageStatus.localImported &&
          message.isSentBySelf && message.from.userID == viewerId;
      if (message.conversationType != ConversationType.group ||
          message.to != groupId ||
          (message.status != MessageStatus.sendSuccess && !importedHere) ||
          !isMessage(message)) {
        return false;
      }
      final record = fromMessage(message, viewerId);
      if (record == null ||
          record.groupId != groupId ||
          record.callId != callId) {
        return false;
      }
      // 定向参会记录只在主叫确认对应成员实际入会后生成。
      if (record.isAttendance) return record.calleeId == viewerId;
      // 本人导入的单人结果只用于 SDK 已确认接通但原主叫未知的情况。
      if (record.isLocalOnly) return importedHere;
      if (record.reporterId != viewerId) {
        return record.outcomesByUserId[viewerId] ==
            GroupCallRecordOutcome.completed;
      }
      return switch (record.outcome) {
        GroupCallRecordOutcome.completed ||
        GroupCallRecordOutcome.otherDeviceAccepted => true,
        // 无时长的普通中断记录也可能发生在接通前。
        GroupCallRecordOutcome.interrupted => record.durationSeconds > 0,
        _ => false,
      };
    });
  }

  /// 仅真实主叫发给本人的临时多人响铃推动单聊，旧协议缺少请求标识时按消息去重。
  static String? incomingDirectStartKey(MessageInfo message, String viewerId) {
    if (message.conversationType != ConversationType.c2c ||
        message.status != MessageStatus.sendSuccess ||
        message.msgID.isEmpty ||
        message.isSentBySelf ||
        viewerId.isEmpty ||
        viewerId == message.to ||
        message.from.userID != message.to) {
      return null;
    }
    final record = fromMessage(message, viewerId);
    final legacy = record == null ? startFromMessage(message, viewerId) : null;
    if (record?.isStarted != true && legacy == null) return null;
    final attempt = record?.attemptId ?? legacy?.attemptId;
    return attempt == null
        ? message.msgID
        : jsonEncode(['attempt', message.to, attempt]);
  }

  /// 识别实际投递给本人的单聊终态，供去除 SDK 已计入的同场重复未读。
  static GroupCallRecordData? incomingDirectResult(
      MessageInfo message, String viewerId) {
    final payload = message.messagePayload;
    if (message.conversationType != ConversationType.c2c ||
        message.status != MessageStatus.sendSuccess ||
        message.msgID.isEmpty ||
        message.isSentBySelf ||
        viewerId.isEmpty ||
        viewerId == message.to ||
        message.from.userID != message.to ||
        payload is! CustomMessagePayload) {
      return null;
    }
    final record = GroupCallRecordData.parse(payload.customData,
        senderId: message.from.userID);
    if (record == null || record.isStarted || record.groupId.isNotEmpty) {
      return null;
    }
    // 即使聊天页优先展示本机的个人时长，旧发送端的同场副本仍可能计入原生未读。
    final recipient = record.reporterId == record.callerId
        ? record.calleeId
        : record.callerId;
    return recipient == viewerId ? record : null;
  }

  /// 判断终态是否应覆盖当前会话摘要里的发起气泡，兼容升级前的发起协议。
  static bool replacesStart(
      MessageInfo start, MessageInfo result, String viewerId) {
    final record = fromMessage(result, viewerId);
    if (record == null || record.isStarted || record.attemptId == null) {
      return false;
    }
    return _startKey(start, viewerId) == _recordAttemptKey(record);
  }

  /// 仅在线窗口需要找回被隐藏的发起行。终态仍由原有权限、个人时长和版本规则选定。
  static Map<MessageInfo, MessageInfo> startPositions(
      List<MessageInfo> source, List<MessageInfo> rows, String viewerId) {
    if (source.length == rows.length) return const {};
    final results = <String, MessageInfo>{};
    for (final row in rows) {
      if (row.messagePayload is! CustomMessagePayload) continue;
      final record = fromMessage(row, viewerId);
      if (record != null && !record.isStarted && record.attemptId != null) {
        results[_recordAttemptKey(record)] = row;
      }
    }
    if (results.isEmpty) return const {};

    // 只匹配当前会话、主被叫和同一请求。重发时沿用原有的成功副本优先规则。
    final positions = <MessageInfo, MessageInfo>{};
    for (final message in source) {
      if (message.messagePayload is! CustomMessagePayload) continue;
      final result = results[_startKey(message, viewerId)];
      if (result == null) continue;
      final old = positions[result];
      if (old == null ||
          (old.status != MessageStatus.sendSuccess &&
              message.status == MessageStatus.sendSuccess)) {
        positions[result] = message;
      }
    }
    return positions;
  }

  /// 旧版发起和新版等待记录共用相同的会话配对规则。
  static String? _startKey(MessageInfo start, String viewerId) {
    final pending = fromMessage(start, viewerId);
    return pending != null && pending.isStarted
        ? _recordAttemptKey(pending)
        : _legacyAttemptKey(start, viewerId);
  }

  /// 同场只展示一条，个人终态优先于发起状态，保留真实结果消息用于历史和操作。
  static List<MessageInfo> visibleMessages(
      Iterable<MessageInfo> messages, String viewerId) {
    final visible = <MessageInfo>[];
    final removed = <int>{};
    // 各报告人独立递增版本，先分别取最新版，再比较主叫汇总与个人记录。
    final selected = <String, ({int index, GroupCallRecordData record})>{};
    final summaries = <String, ({int index, GroupCallRecordData record})>{};
    final attendance = <String, ({int index, GroupCallRecordData record})>{};
    final pending = <String, int>{};
    final finished = <String>{};
    // 先按真实场次合并个人报告，同时收集已结束请求，兼容收发及缓存加载乱序。
    for (final message in messages) {
      final payload = message.messagePayload;
      if (payload is! CustomMessagePayload) {
        visible.add(message);
        continue;
      }
      final isRecord = isMessage(message);
      final record = isRecord ? fromMessage(message, viewerId) : null;
      if (record == null || record.isStarted) {
        if (record == null && !GroupCallStartData.isStart(payload.customData)) {
          if (!isRecord) visible.add(message);
          continue;
        }
        final startKey = record != null
            ? _recordAttemptKey(record)
            : _legacyAttemptKey(message, viewerId);
        if (startKey == null) continue;
        final oldIndex = pending[startKey];
        if (oldIndex != null) {
          // 同次请求重发时，已发送的气泡优先于本地失败或在途副本。
          if (visible[oldIndex].status == MessageStatus.sendSuccess ||
              message.status != MessageStatus.sendSuccess) {
            continue;
          }
          removed.add(oldIndex);
        }
        pending[startKey] = visible.length;
        visible.add(message);
        continue;
      }
      if (record.attemptId != null) finished.add(_recordAttemptKey(record));
      final key = record.conversationRecordKey;
      final records = record.isAttendance
          ? attendance
          : record.reporterId == record.callerId
              ? summaries
              : selected;
      final old = records[key];
      if (old == null) {
        records[key] = (index: visible.length, record: record);
        visible.add(message);
      } else if (_preferRevision(record, old.record)) {
        // 更新后的记录保留自己的真实时间位置，不能移动到旧报告所在的日期分组。
        removed.add(old.index);
        records[key] = (index: visible.length, record: record);
        visible.add(message);
      }
    }
    // 群主叫只看整场结果。其他情况优先被叫本人，主叫明确记录了后续未接时补齐。
    for (final entry in summaries.entries) {
      final summary = entry.value;
      final personal = selected[entry.key];
      if (personal == null) {
        selected[entry.key] = summary;
        continue;
      }
      final record = summary.record;
      final target = record.groupId.isEmpty ? record.calleeId : viewerId;
      final missed = _missed.contains(record.outcomesByUserId[target]);
      if ((record.groupId.isNotEmpty && record.callerId == viewerId) ||
          (missed && record.endedAtMs > personal.record.endedAtMs)) {
        removed.add(personal.index);
        selected[entry.key] = summary;
      } else {
        removed.add(summary.index);
      }
    }
    // 主叫定向的中途记录与个人报告分开计时，最后再选择一条。
    for (final entry in attendance.entries) {
      final other = selected[entry.key];
      if (other == null) continue;
      final attended = entry.value;
      final preferred = preferredAttendanceRecord(
          attended.record, other.record, viewerId);
      removed.add(identical(preferred, other.record) ? attended.index : other.index);
    }
    // 只压掉同群或同主被叫配对中的发起消息，相邻重呼和其他被叫单聊独立展示。
    for (final key in finished) {
      if (pending[key] case final index?) removed.add(index);
    }
    return [
      for (final (index, message) in visible.indexed)
        if (!removed.contains(index)) message
    ];
  }

  /// 终态按真实场次去重，发起阶段按请求标识与会话配对关联。
  static String _recordAttemptKey(GroupCallRecordData record) => jsonEncode(
      [record.groupId, record.callerId, record.calleeId, record.attemptId]);

  /// 旧消息缺少请求标识时保留原气泡，避免误合并同一主叫的多次历史呼叫。
  static String? _legacyAttemptKey(MessageInfo message, String viewerId) {
    final start = startFromMessage(message, viewerId);
    if (start == null) return null;
    if (start.attemptId == null) return jsonEncode([message.msgID]);
    return jsonEncode([
      start.groupId,
      start.callerId,
      start.groupId.isEmpty ? start.inviteeIds.single : '',
      start.attemptId,
    ]);
  }

  /// 为气泡和摘要选择同场中途成员的结果，非本人和定向记录的配对不参与比较。
  static GroupCallRecordData? preferredAttendanceRecord(
      GroupCallRecordData first, GroupCallRecordData second, String viewerId) {
    if (first.isAttendance == second.isAttendance) return null;
    final attendance = first.isAttendance ? first : second;
    final own = first.isAttendance ? second : first;
    if (attendance.calleeId != viewerId ||
        own.reporterId != viewerId ||
        own.groupId != attendance.groupId ||
        own.callId != attendance.callId ||
        own.isLocalOnly ||
        own.mediaType != attendance.mediaType) {
      return null;
    }
    // 重入期间保留当前接通状态。主叫先离场时本人仍可继续计时，旧客户端也可能误报中断。
    if (attendance.outcome == GroupCallRecordOutcome.joined) return attendance;
    // 两端版本号无关。已离场后本人的新邀请结局可替代旧时长，旧未接不能覆盖后续接通。
    if (_missed.contains(own.outcome)) {
      return own.endedAtMs > attendance.endedAtMs ? own : attendance;
    }
    if (own.outcome != GroupCallRecordOutcome.completed &&
        !(own.outcome == GroupCallRecordOutcome.interrupted &&
            own.durationSeconds > 0)) {
      return null;
    }
    if (own.durationSeconds > attendance.durationSeconds ||
        (own.durationSeconds == attendance.durationSeconds &&
            own.outcome != attendance.outcome)) {
      return own;
    }
    return attendance;
  }

  /// 同一报告人先比较版本，避免旧接通时长盖过后续拒绝或超时。
  static bool _preferRevision(
      GroupCallRecordData next, GroupCallRecordData old) {
    // 另一台设备的真实个人结果优先于本机的接听提示，即使 IM 送达顺序颠倒。
    final elsewhere =
        next.outcome == GroupCallRecordOutcome.otherDeviceAccepted;
    final wasElsewhere =
        old.outcome == GroupCallRecordOutcome.otherDeviceAccepted;
    if (elsewhere != wasElsewhere) return !elsewhere;
    if (next.reporterId == old.reporterId && next.revision != old.revision) {
      return next.revision > old.revision;
    }
    return next.endedAtMs > old.endedAtMs;
  }

  /// 最后一轮未能接通时只展示对应原因，保留载荷中的历史累计时长。
  static const _missed = {
    GroupCallRecordOutcome.unanswered,
    GroupCallRecordOutcome.rejected,
    GroupCallRecordOutcome.busy,
    GroupCallRecordOutcome.cancelled,
  };

  /// 临时多人单聊只在对应配对中使用被叫本人报告的接通结果。
  static bool _isDirectCalleeResult(GroupCallRecordData record) =>
      record.groupId.isEmpty &&
      record.reporterId == record.calleeId &&
      (record.outcome == GroupCallRecordOutcome.completed ||
          record.outcome == GroupCallRecordOutcome.interrupted);

  /// 根据已授权的记录展示累计时长，临时多人单聊双方共用该被叫的实际时长。
  static String content(GroupCallRecordData record, String viewerId) {
    final caller = record.callerId == viewerId;
    final showsDuration = record.reporterId == viewerId ||
        (caller && _isDirectCalleeResult(record)) ||
        (record.isAttendance && record.calleeId == viewerId);
    final outcome = outcomeForViewer(record, viewerId);
    // 历史记录保留累计时长，并按文档补足小时位。
    final duration = Duration(seconds: record.durationSeconds);
    final time = [
      if (duration.inHours > 0) duration.inHours,
      duration.inMinutes % 60,
      duration.inSeconds % 60,
    ].map((part) => part.toString().padLeft(2, '0')).join(':');
    return switch (outcome) {
      GroupCallRecordOutcome.cancelled => caller ? '已取消' : '对方已取消',
      GroupCallRecordOutcome.started => '发起通话',
      GroupCallRecordOutcome.joined => '已接听',
      GroupCallRecordOutcome.unanswered => caller ? '无人接听' : '未接听',
      GroupCallRecordOutcome.rejected => caller ? '对方已拒绝' : '已拒绝',
      GroupCallRecordOutcome.otherDeviceAccepted => caller ? '已接听' : '已在其它设备接听',
      GroupCallRecordOutcome.busy => '忙线未接听',
      GroupCallRecordOutcome.completed => showsDuration ? '通话时长 $time' : '',
      GroupCallRecordOutcome.interrupted => showsDuration ? '通话中断 $time' : '',
    };
  }

  /// 按查看人和会话对端确定展示结果，供通话气泡、图标及会话摘要共用。
  static GroupCallRecordOutcome outcomeForViewer(
      GroupCallRecordData record, String viewerId) {
    if (record.reporterId != viewerId) {
      return record.outcomesByUserId[viewerId] ?? record.outcome;
    }
    // 主叫与其他人接通过，当前单聊的被叫仍可能未接通。
    // 只用明确的未接通原因替换整场时长，旧记录缺少个人结果时沿用原值。
    if (record.groupId.isEmpty &&
        record.callerId == viewerId &&
        (record.outcome == GroupCallRecordOutcome.completed ||
            record.outcome == GroupCallRecordOutcome.interrupted)) {
      final peer = record.outcomesByUserId[record.calleeId];
      if (peer != null && _missed.contains(peer)) return peer;
    }
    return record.callerId == viewerId && record.participantIds.length > 2
        ? _callerFailureOutcome(record)
        : record.outcome;
  }

  /// 仅汇总由超时、拒绝或忙线结束的多人邀请，保留接通与主动取消的结果。
  static GroupCallRecordOutcome _callerFailureOutcome(
      GroupCallRecordData record) {
    const priority = [
      GroupCallRecordOutcome.unanswered,
      GroupCallRecordOutcome.rejected,
      GroupCallRecordOutcome.busy,
    ];
    final inviteeOutcomes = record.outcomesByUserId.values;
    // 只有受邀结果均落在可比较的未接通状态，才用它们覆盖 SDK 的单个结束原因。
    if (!priority.contains(record.outcome) ||
        inviteeOutcomes.isEmpty ||
        !inviteeOutcomes.every(priority.contains)) {
      return record.outcome;
    }
    return priority.firstWhere(inviteeOutcomes.contains);
  }
}
