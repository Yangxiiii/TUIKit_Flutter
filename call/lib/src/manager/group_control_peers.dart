part of 'group_control_controller.dart';

/// 管理本次入会的逐人握手。仅向目标发出设备指令，握手不会修改主持权限或媒体状态。
final class _GroupControlPeers {
  _GroupControlPeers(this._call);

  /// 场次、已接通名单和本机入会标识以所属通话为准。
  final GroupControlController _call;

  /// 等接通默认操作入队后再允许控制，避免默认开启覆盖远端关闭。
  bool _started = false;

  /// 发起侧按请求登记目标和设备，只有对应的握手响应能结束等待。
  final _waiting =
      <
        String,
        ({
          String user,
          GroupControlDevice device,
          Completer<GroupControlMessage?> reply,
        })
      >{};

  /// 接收侧每位成员每种设备仅保留最近一次握手许可，不能跨设备或跨入会使用。
  final _offers = <(String, GroupControlDevice), GroupControlMessage>{};

  /// 由设备所属端统一分配序号，用于比较不同成员先后发出的操作。
  int _revision = 0;

  /// 同一设备最后受理的序号，发起人离开也不能让更早的指令重新生效。
  final _applied = <GroupControlDevice, int>{};

  /// 记录正在等待本人确认或系统授权的操作，发起人离场后原同意失效。
  final _active = <GroupControlDevice, (String, GroupControlMessage)>{};

  /// 接通默认操作已入队，此后允许响应同场成员的握手。
  void start() => _started = true;

  /// 先向目标成员确认本轮入会，握手超时只向调用方返回一次失败结果。
  Future<GroupControlResult> request(
    String user,
    GroupControlDevice device,
    GroupControlAction action,
  ) async {
    final id = _call._newId();
    final pending = _call._beginPending(user, device);
    GroupControlOutcome? outcome;
    try {
      final hello = _call._message(
        GroupControlMessageKind.peerHello,
        user,
        commandId: id,
        targetSession: '',
        device: device,
        peerRevision: 0,
      );
      // 先登记再投递。有效响应可能先于 IM 发送回调，整个握手只等待一个期限。
      final reply = Completer<GroupControlMessage?>();
      _waiting[id] = (user: user, device: device, reply: reply);
      unawaited(
        _call._send(hello).catchError((Object error, StackTrace stack) {
          if (_waiting.containsKey(id) && !reply.isCompleted) {
            reply.completeError(error, stack);
          }
        }),
      );
      final ready = await reply.future.timeout(
        GroupControlController._peerHandshakeTimeout,
        onTimeout: () => null,
      );
      // 离场时即使响应已经到达但异步回调尚未恢复，也不能向重入后的设备发指令。
      if (_waiting.remove(id) == null || _call._disposed) {
        outcome = const GroupControlOutcome(GroupControlStatus.expired);
      } else if (ready == null ||
          _call._remaining(hello) == Duration.zero ||
          _call._remaining(ready) == Duration.zero) {
        outcome = const GroupControlOutcome(
          GroupControlStatus.failed,
          error: '会控失败',
        );
      } else {
        // 仅发送一次，设备回执超时也不能重放开启请求或改投主持人。
        outcome = await _call._sendAndWait(
          _call._message(
            GroupControlMessageKind.peerCommand,
            user,
            commandId: id,
            targetSession: ready.senderSessionId,
            device: device,
            action: action,
            peerRevision: ready.version,
          ),
        );
      }
    } catch (_) {
      outcome = const GroupControlOutcome(
        GroupControlStatus.failed,
        error: '控制消息发送失败',
      );
    } finally {
      _waiting.remove(id);
      _call._finishPending(pending, outcome);
    }
    return GroupControlResult({user: outcome});
  }

  /// 上层已核对真实 IM 发送者、目标账号、群和场次，逐人消息还需匹配本轮入会。
  void receive(String sender, GroupControlMessage packet) {
    final remaining = _call._remaining(packet);
    if (!_started ||
        sender == _call.selfId ||
        !_call._members.contains(_call.selfId) ||
        _call._retiredSessions.contains('$sender/${packet.senderSessionId}') ||
        remaining > const Duration(seconds: 45)) {
      return;
    }
    if (packet.kind == GroupControlMessageKind.peerHello) {
      if (remaining > Duration.zero) _answer(sender, packet);
      return;
    }
    if (packet.targetSessionId != _call.sessionId) return;
    if (packet.kind == GroupControlMessageKind.peerReady) {
      final pending = _waiting[packet.commandId];
      if (remaining > Duration.zero &&
          pending != null &&
          pending.user == sender &&
          pending.device == packet.device &&
          !pending.reply.isCompleted) {
        pending.reply.complete(packet);
      }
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

  /// 一方离场即撤销许可、确认及未完成的握手，旧响应不能控制新入会。
  void cancel([String? user]) {
    _active.removeWhere((_, entry) => user == null || entry.$1 == user);
    _offers.removeWhere((key, _) => user == null || key.$1 == user);
    _waiting.removeWhere((_, pending) {
      if (user != null && user != pending.user) return false;
      if (!pending.reply.isCompleted) pending.reply.complete(null);
      return true;
    });
  }
}
