part of 'group_control_controller.dart';

/// 管理本次入会的逐人设备握手，不写入主持会话、权限或通话截止时间。
final class _GroupControlPeers {
  _GroupControlPeers(this._call);

  /// 所有收发都绑定此控制器的真实场次、当前账号和在场名单。
  final GroupControlController _call;

  /// 旧端不识别直连握手，短暂等待后才可走原有转发路径。
  static const _probeTimeout = Duration(milliseconds: 1500);

  /// 未发出设备指令的请求，离场即取消，不能改投同账号重入后的设备。
  final _waiting =
      <
        String,
        ({
          String user,
          GroupControlDevice device,
          Completer<GroupControlMessage?> reply,
        })
      >{};

  /// 每名发送者的每种设备只保留最新一次许可，离场或消费时移除。
  final _offers = <(String, GroupControlDevice), GroupControlMessage>{};

  /// 接收端为每次握手分配递增序号，同一入会内不同成员的命令也能比较先后。
  int _revision = 0;

  /// 每种设备最后一次已受理的直连序号，防止迟到命令覆盖另一成员的新操作。
  final _applied = <GroupControlDevice, int>{};

  /// 本人确认及系统授权期间持续核对发起人，离场即使同账号重入也不恢复旧操作。
  final _active = <GroupControlDevice, (String, GroupControlMessage)>{};

  /// 只允许当前设备最新且发起人未离场的指令执行。
  bool isCurrent(GroupControlMessage packet) =>
      identical(_active[packet.device]?.$2, packet);

  /// 握手只核对对端本次入会。只有未收到握手响应时才尝试旧版协议。
  Future<GroupControlResult> request(
    String user,
    GroupControlDevice device,
    GroupControlAction action,
  ) async {
    final id = _call._newId();
    final pending = _call._beginPending(user, device);
    final reply = Completer<GroupControlMessage?>();
    _waiting[id] = (user: user, device: device, reply: reply);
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
      // 先登记再发送，允许同进程回包早于 IM 发送结果。
      final wait = _call.ackTimeout < _probeTimeout
          ? _call.ackTimeout
          : _probeTimeout;
      final ready = await _call
          ._send(hello)
          .then((_) => reply.future)
          .timeout(wait, onTimeout: () => null);
      if (_waiting.remove(id) == null ||
          _call._disposed ||
          !_call._members.contains(user) ||
          !_call._members.contains(_call.selfId)) {
        outcome = const GroupControlOutcome(GroupControlStatus.expired);
      } else if (ready == null) {
        // 旧端没有执行过探测消息。转发仍须通过原主持校验，不能自行授予权限。
        final legacy = await _call._legacyMemberDevice(user, device, action);
        outcome = legacy.outcomes[user];
        return legacy;
      } else {
        // 发出实际指令后即使丢失回执也不能再转发，否则会重复操作或弹窗。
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

  /// 调用前已校验真实 IM 发送者、群和场次，握手本身不会触发任何设备操作。
  void receive(String sender, GroupControlMessage packet) {
    final device = packet.device!;
    final key = (sender, device);
    final remaining = _call._remaining(packet);
    if (sender == _call.selfId ||
        !_call._members.contains(_call.selfId) ||
        _call._retiredSessions.contains('$sender/${packet.senderSessionId}') ||
        remaining == Duration.zero ||
        remaining > const Duration(seconds: 45)) {
      return;
    }
    if (packet.kind == GroupControlMessageKind.peerHello) {
      // 同一探测重复送达时复用序号，避免先到的响应被第二次签发作废。
      final previous = _offers[key];
      if (previous != null &&
          previous.commandId == packet.commandId &&
          previous.targetSessionId == packet.senderSessionId) {
        unawaited(_call._send(previous).catchError((Object _) {}));
        return;
      }
      final offer = _call._message(
        GroupControlMessageKind.peerReady,
        sender,
        commandId: packet.commandId,
        targetSession: packet.senderSessionId,
        device: device,
        peerRevision: ++_revision,
      );
      _offers[key] = offer;
      unawaited(_call._send(offer).catchError((Object _) {}));
      return;
    }
    if (packet.targetSessionId != _call.sessionId) return;
    if (packet.kind == GroupControlMessageKind.peerReady) {
      final pending = _waiting[packet.commandId];
      if (pending != null &&
          pending.user == sender &&
          pending.device == device &&
          !pending.reply.isCompleted) {
        pending.reply.complete(packet);
      }
      return;
    }

    // 收发双方的入会、设备、请求及目标分配的序号必须全部匹配，拒绝裸指令和重放。
    final offer = _offers[key];
    if (offer == null ||
        offer.targetSessionId != packet.senderSessionId ||
        offer.commandId != packet.commandId ||
        offer.version != packet.version ||
        _call._remaining(offer) == Duration.zero ||
        packet.version <= (_applied[device] ?? 0)) {
      return;
    }
    _offers.remove(key);
    _applied[device] = packet.version;
    _active[device] = (sender, packet);
    _call._receiveCommand(sender, packet);
  }

  /// 旧成员离场或本机退出时释放握手，防止后续响应作用到新入会。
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
