part of 'group_control_controller.dart';

/// 同场成员预先交换本轮入会标识，逐人设备操作只发送指令并等待目标回执。
final class _GroupControlPeers {
  _GroupControlPeers(this._call);

  /// 场次、已接通名单和本端入会标识均以所属通话为准。
  final GroupControlController _call;

  /// 等候接通时的默认设备操作入队，防止其覆盖更早收到的远端关闭。
  bool _started = false;

  /// 逐人身份独立于主持注册表，不能用成员通知取得管理或交接权限。
  final _sessions = <String, String>{};

  /// 只有本端最近发出的有效通知，才能通过定向回复更正断线期间变化的身份。
  final _notices = <String, GroupControlMessage>{};

  /// 离场或断线期间被替换的逐人身份独立失效，不影响主持权限登记。
  final _retired = <(String, String)>{};

  /// 仅在缺失身份时限次补发入会通知，收到标识或离场后立即停止。
  final _retries = <String, Timer>{};

  /// 本轮入会内递增，重连不归零，和全员策略的版本相互独立。
  int _revision = 0;

  /// 同一发送者、同一设备只接受更新的指令，成员离场后丢弃其记录。
  final _applied = <(String, GroupControlDevice), int>{};

  /// 首次公布身份前，媒体队列已经包含等待页选择及接通默认操作。
  void start() {
    _started = true;
    announce(_call._members);
  }

  /// 只在入会、出现新成员或重连时通知。点击控制不发起身份查询。
  void announce(Iterable<String> users) {
    if (!_started ||
        _call._disposed ||
        !_call._members.contains(_call.selfId)) {
      return;
    }
    for (final user in users) {
      if (user != _call.selfId) _announce(user, 1);
    }
  }

  /// 在线通知可能先于对端名单到达，先登记补发任务以便同步回包也能取消。
  void _announce(String user, int attempt) {
    _retries.remove(user)?.cancel();
    if (!_sessions.containsKey(user) &&
        attempt < GroupControlController._maxSyncAttempts) {
      _retries[user] = Timer(
        GroupControlController._syncRetryInterval,
        () => _announce(user, attempt + 1),
      );
    }
    unawaited(_notify(user));
  }

  /// 标识发送失败只影响本次同步，不得触发设备操作或中断其他成员的通知。
  Future<void> _notify(String user, [GroupControlMessage? original]) async {
    final notice = _call._message(
      GroupControlMessageKind.peerSession,
      user,
      commandId: original?.commandId ?? _call._newId(),
      targetSession: original?.senderSessionId ?? '',
      peerRevision: 0,
    );
    if (original == null) _notices[user] = notice;
    try {
      await _call._send(notice);
    } catch (_) {
      // 缺失的标识由限次补发或 IM 重连恢复，不重放任何设备指令。
    }
  }

  /// 仅向操作发生时已知的这次入会发送一条指令，不跨重入补发。
  Future<GroupControlResult> request(
    String user,
    GroupControlDevice device,
    GroupControlAction action,
  ) async {
    final pending = _call._beginPending(user, device);
    final target = _sessions[user];
    final outcome = target == null
        ? const GroupControlOutcome(
            GroupControlStatus.unavailable,
            error: '暂未收到对方的通话状态，请稍后重试',
          )
        : await _call._sendAndWait(
            _call._message(
              GroupControlMessageKind.peerCommand,
              user,
              commandId: _call._newId(),
              targetSession: target,
              device: device,
              action: action,
              peerRevision: ++_revision,
            ),
          );
    _call._finishPending(pending, outcome);
    return GroupControlResult({user: outcome});
  }

  /// 上层已校验真实发送者、目标账号和场次。设备指令不能用于登记入会标识。
  void receive(String sender, GroupControlMessage packet) {
    if (!_started ||
        sender == _call.selfId ||
        !_call._members.contains(_call.selfId) ||
        _retired.contains((sender, packet.senderSessionId)) ||
        _call._retiredSessions.contains('$sender/${packet.senderSessionId}') ||
        _call._remaining(packet) > const Duration(seconds: 45)) {
      return;
    }
    if (packet.kind == GroupControlMessageKind.peerCommand) {
      // 重复指令和过期指令交给控制器统一处理回执，不重新执行。
      if (isCurrent(sender, packet)) _call._receiveCommand(sender, packet);
      return;
    }
    if (_call._remaining(packet) == Duration.zero) return;
    final registered = _sessions[sender];
    final directed = packet.targetSessionId.isNotEmpty;
    if (directed) {
      final notice = _notices[sender];
      if (packet.targetSessionId != _call.sessionId ||
          notice == null ||
          notice.commandId != packet.commandId ||
          _call._remaining(notice) == Duration.zero) {
        return;
      }
      _notices.remove(sender);
      // 断线期间可能漏掉对方离场和重入事件，只接受本轮通知对应的身份更正。
      if (registered != null && registered != packet.senderSessionId) {
        cancel(sender);
        _call._cancelPending(sender, peerOnly: true);
      }
    } else if (registered != null && registered != packet.senderSessionId) {
      // 主动通知可能是旧包，不能直接替换当前可用的身份。
      return;
    }
    _sessions[sender] = packet.senderSessionId;
    _retries.remove(sender)?.cancel();
    // 若对端上线较晚，补给它本端标识。定向通知不再回复，避免循环。
    if (!directed) unawaited(_notify(sender, packet));
  }

  /// 本人确认及系统授权返回时仍须是原来的两次入会。
  bool isCurrent(String sender, GroupControlMessage packet) =>
      packet.targetSessionId == _call.sessionId &&
      _sessions[sender] == packet.senderSessionId;

  /// 不同成员的序号不可比较，同一设备跨成员的操作按本机受理顺序生效。
  bool acceptRevision(String sender, GroupControlDevice device, int version) {
    final key = (sender, device);
    if (version <= (_applied[key] ?? 0)) return false;
    _applied[key] = version;
    return true;
  }

  /// 已离场身份不能被迟到的在线通知重新登记，本机退出时一并释放补发任务。
  void cancel([String? user]) {
    if (user != null) {
      _retries.remove(user)?.cancel();
      _notices.remove(user);
      final session = _sessions.remove(user);
      if (session != null) _retired.add((user, session));
      _applied.removeWhere((key, _) => key.$1 == user);
      return;
    }
    for (final timer in _retries.values) {
      timer.cancel();
    }
    _retries.clear();
    _notices.clear();
    _sessions.clear();
    _applied.clear();
  }
}
