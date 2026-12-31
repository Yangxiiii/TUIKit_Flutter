part of 'group_control_controller.dart';

/// 管理本次入会的逐人请求、结果和去重，旧版握手只用于接收尚未升级的 App 请求。
final class _GroupControlPeers {
  _GroupControlPeers(this._call);

  /// 场次、已接通名单和本机入会标识以所属通话为准。
  final GroupControlController _call;

  /// 等接通默认操作入队后再允许控制，避免默认开启覆盖远端关闭。
  bool _started = false;

  /// 本机观察到的最近一次接通时间，不使用同场重入后不变的通话开始时间。
  final _joined = <String, int>{};

  /// 同一对端的同一设备分别维护收发时间，不能跨账号比较设备时钟。
  final _sent = <(String, GroupControlDevice), int>{};

  /// 接收侧仅推进已受理的时间，过期包不能抢占新的操作。
  final _received = <(String, GroupControlDevice), int>{};

  /// 与 PC 约定的最大时钟超前量，不能让远期请求阻塞后续控制。
  static const _skewMs = 2000;

  /// 仅在当前场次按真实发送者与操作标识缓存，处理中不重复弹窗，完成后可补发结果。
  final _requests = <(String, String), _PeerReceipt>{};

  /// 仅用于兼容旧 App，最低支持版本统一到 v2 后可移除许可与签发序号。
  /// 接收侧每位成员每种设备仅保留最近一次握手许可，不能跨设备或跨入会使用。
  final _offers = <(String, GroupControlDevice), GroupControlMessage>{};

  /// 由设备所属端统一分配序号，用于比较不同成员先后发出的操作。
  int _revision = 0;

  /// 同一设备最后受理的序号，发起人离开也不能让更早的指令重新生效。
  final _applied = <GroupControlDevice, int>{};

  /// 记录正在等待本人确认或系统授权的操作，发起人离场后原同意失效。
  final _active = <GroupControlDevice, (String, GroupControlMessage)>{};

  /// 默认操作已入队，开始接收设备请求。
  void start() => _started = true;

  /// 只在新进入已接通名单时记时，名单顺序和设备状态更新不影响接通边界。
  void updateMembers(List<String> members) {
    final now = _call._now().millisecondsSinceEpoch;
    for (final id in members) {
      _joined.putIfAbsent(id, () => now);
    }
  }

  /// 点击后只发一次请求，不等待入会握手，也不在超时后改发旧版。
  Future<GroupControlResult> request(
    String user,
    GroupControlDevice device,
    GroupControlAction action,
  ) async {
    final key = (user, device);
    final now = _call._now().millisecondsSinceEpoch;
    final time = max(now, (_sent[key] ?? 0) + 1);
    _sent[key] = time;
    final message = GroupControlMessage.peer(
      kind: GroupControlMessageKind.peerRequest,
      callId: _call.callId,
      groupId: _call.groupId,
      commandId: const Uuid().v4(),
      targetUserId: user,
      device: device,
      action: action,
      sentAtMs: time,
    );
    final pending = _call._beginPending(user, device);
    final outcome = await _call._sendAndWait(message);
    _call._finishPending(pending, outcome);
    return GroupControlResult({user: outcome});
  }

  /// 外层已核对场次、目标、群和真实发送者，结果还要与原动作完全匹配。
  void receive(String sender, GroupControlMessage packet) {
    if (sender == _call.selfId || !_joined.containsKey(_call.selfId)) {
      return;
    }
    if (packet.kind == GroupControlMessageKind.peerResult) {
      _call._receiveAck(sender, packet);
      return;
    }
    if (!_started) return;
    if (packet.kind == GroupControlMessageKind.peerRequest) {
      _receiveRequest(sender, packet);
      return;
    }

    // 仅答复旧端主动发起的握手，不能以旧端回包触发本机发送指令。
    final remaining = _call._remaining(packet);
    if (_call._retiredSessions.contains('$sender/${packet.senderSessionId}') ||
        remaining > const Duration(seconds: 45)) {
      return;
    }
    if (packet.kind == GroupControlMessageKind.peerHello) {
      if (remaining > Duration.zero) _answer(sender, packet);
      return;
    }
    if (packet.kind != GroupControlMessageKind.peerCommand ||
        packet.targetSessionId != _call.sessionId) {
      return;
    }

    // 命令必须带回本机发出的许可。重复投递由控制器查缓存，只补回执。
    final offer = _offers[(sender, packet.device!)];
    if (offer == null ||
        offer.targetSessionId != packet.senderSessionId ||
        offer.commandId != packet.commandId ||
        offer.version != packet.version ||
        _call._remaining(offer) == Duration.zero) {
      return;
    }
    _call._receiveCommand(sender, packet);
  }

  /// 同一发送者只按本设备的时间戳排序，不使用其他成员的时钟推断先后。
  void _receiveRequest(String sender, GroupControlMessage packet) {
    final key = (sender, packet.commandId);
    final now = _call._now().millisecondsSinceEpoch;
    _requests.removeWhere((_, item) => item.keepUntil <= now);
    final known = _requests[key];
    if (known != null) {
      // 同一标识改动动作、设备或发送时间均视为冲突，不复用前一条的结果。
      final result = known.result;
      if (known.request.device == packet.device &&
          known.request.action == packet.action &&
          known.request.sentAtMs == packet.sentAtMs &&
          result != null) {
        _call._send(result).ignore();
      }
      return;
    }

    final device = packet.device!;
    final sent = packet.sentAtMs!;
    final order = (sender, device);
    final remaining = _call._remaining(packet);
    // 时间戳由对端填写，超前过多不能推进本机顺序。旧包也不能抢占当前确认。
    if (sent > now + _skewMs ||
        remaining == Duration.zero ||
        sent < _joined[_call.selfId]! ||
        sent < _joined[sender]! ||
        sent <= (_received[order] ?? 0)) {
      _call
          ._send(
            _call._replyMessage(
              sender,
              packet,
              _call._actual(GroupControlStatus.expired),
            ),
          )
          .ignore();
      return;
    }
    _received[order] = sent;
    // 保留至最长请求时限并覆盖允许的时钟偏差，防止同一标识改动作再次执行。
    final receipt = _PeerReceipt(
      packet,
      now + GroupControlController._openRequestTimeout.inMilliseconds + _skewMs,
    );
    _requests[key] = receipt;
    unawaited(_execute(sender, receipt));
  }

  /// 注册后才进入异步确认。旧操作被替代时仍回过期，离场后不向新入会发送结果。
  Future<void> _execute(String sender, _PeerReceipt receipt) async {
    final packet = receipt.request;
    final device = packet.device!;
    GroupControlOutcome result;
    if (packet.action == GroupControlAction.requestOpen &&
        !_call._canOpen(device)) {
      result = _call._actual(GroupControlStatus.denied);
    } else {
      _active[device] = (sender, packet);
      final owner = _call._beginPending(_call.selfId, device);
      try {
        result = await _call._apply(packet, owner);
      } catch (_) {
        result = _call._actual(GroupControlStatus.failed);
      }
      finish(packet);
      _call._finishPending(owner, result);
    }
    if (_call._disposed ||
        !identical(_requests[(sender, packet.commandId)], receipt)) {
      return;
    }
    final reply = _call._replyMessage(sender, packet, result);
    receipt.result = reply;
    _call._send(reply).ignore();
  }

  /// 同一握手重复投递时沿用原许可及有效期，不能作废已在途的指令。
  void _answer(String sender, GroupControlMessage hello) {
    final key = (sender, hello.device!);
    var offer = _offers[key];
    if (offer == null ||
        offer.commandId != hello.commandId ||
        offer.targetSessionId != hello.senderSessionId) {
      offer = _call._message(
        GroupControlMessageKind.peerReady,
        sender,
        commandId: hello.commandId,
        targetSession: hello.senderSessionId,
        device: hello.device,
        peerRevision: ++_revision,
      );
      _offers[key] = offer;
    }
    // 响应丢失时由发起方结束等待，此处不能代替对方发起设备操作。
    unawaited(_call._send(offer).catchError((Object _) {}));
  }

  /// 通过回执去重和过期检查后消费序号，阻止迟到的开启覆盖后受理的关闭。
  bool acceptCommand(String sender, GroupControlMessage packet) {
    final device = packet.device!;
    if (packet.version <= (_applied[device] ?? 0)) return false;
    _applied[device] = packet.version;
    _active[device] = (sender, packet);
    return true;
  }

  /// 本人同意或系统权限返回时，再次确认原请求仍有效。
  bool isCurrent(GroupControlMessage packet) =>
      identical(_active[packet.device]?.$2, packet);

  /// 结束旧任务只释放它自己的操作权，不能撤销后来者的确认。
  void finish(GroupControlMessage packet) {
    if (isCurrent(packet)) _active.remove(packet.device);
  }

  /// 任一方离场立即撤销许可与确认，异步结果不得送达同账号新设备。
  void cancel([String? user]) {
    _active.removeWhere((device, entry) {
      if (user != null && entry.$1 != user) return false;
      _call._cancelConfirmation(device);
      return true;
    });
    _offers.removeWhere((key, _) => user == null || key.$1 == user);
    _joined.removeWhere((id, _) => user == null || id == user);
    _requests.removeWhere((key, _) => user == null || key.$1 == user);
    _received.removeWhere((key, _) => user == null || key.$1 == user);
  }
}

/// 绑定不可变请求与首次执行的结果，避免重复投递再次操作设备。
final class _PeerReceipt {
  _PeerReceipt(this.request, this.keepUntil);

  /// 用于识别同一操作标识下的冲突内容。
  final GroupControlMessage request;

  /// 覆盖合法重投窗口，使用本机毫秒时间。
  final int keepUntil;

  /// 空值表示处理中，发送失败也须保留已确定的结果。
  GroupControlMessage? result;
}
