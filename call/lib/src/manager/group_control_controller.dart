import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:app_core/app_core.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import '../control/group_control_media.dart';
import '../control/group_control_message.dart';
import '../control/group_control_transport.dart';
import '../state/group_control_state.dart';

part 'group_control_peers.dart';

/// 每次真实入会创建一个控制器；鉴权、设备执行与 ACK 都绑定此入会生命周期。
class GroupControlController extends ValueNotifier<GroupControlState> {
  GroupControlController({
    required this.callId,
    required this.selfId,
    required String inviterId,
    required this.groupId,
    required this.video,
    required GroupControlTransport transport,
    required GroupControlMedia media,
    required ActionGuard guard,
    Future<bool?> Function(GroupControlDevice, Future<void>)? confirmDeviceOpen,
    DateTime Function()? now,
    String Function()? newId,
    String? trustedHostId,
    int trustedHostEpoch = 0,
    int? connectedAtMs,
    int? deadlineMs,
    Set<GroupControlDevice> disabledWhileRinging = const {},
    Random? random,
    this.ackTimeout = const Duration(seconds: 8),
  })  : _transport = transport,
        _media = media,
        _guard = guard,
        _confirmDeviceOpen = confirmDeviceOpen,
        _now = now ?? DateTime.now,
        _newId = newId ?? _randomId,
        _random = random ?? Random.secure(),
        _isInviter = selfId == inviterId,
        _hostId = trustedHostId ?? inviterId,
        _hostEpoch = trustedHostEpoch,
        _connectedAtMs = connectedAtMs,
        _deadlineMs = deadlineMs,
        _startMicrophoneOff = disabledWhileRinging.contains(GroupControlDevice.microphone),
        _startCameraOff = disabledWhileRinging.contains(GroupControlDevice.camera),
        _selfCameraSelected = disabledWhileRinging.contains(GroupControlDevice.camera),
        sessionId = (newId ?? _randomId)(),
        super(
          GroupControlState(
            callId: callId,
            sessionId: '',
            selfId: selfId,
            hostId: trustedHostId ?? inviterId,
            policyKnown: false,
            version: 0,
            allowSelfUnmute: true,
            allowVideo: true,
            muteAll: false,
            cameraAllClosed: false,
            microphoneOn: media.microphoneOn,
            cameraOn: media.cameraOn,
          ),
        ) {
    _sessions[selfId] = sessionId;
    _subscription = _transport.messages.listen(_received);
    _media.changes.addListener(_onMediaChanged);
    _publish();
  }

  /// 腾讯真实场次及本端真实登录账号，不能由消息正文改写。
  final String callId, selfId;

  /// SDK 群来源；临时多人为空，不构造虚假群 ID。
  final String groupId;

  /// 本场真实媒体类型，语音场次不默认开启摄像头。
  final bool video;

  /// 本次入会唯一标识，重入创建新控制器，绝不重用旧命令或个人静音。
  final String sessionId;

  /// IM 发送和普通指令的等待上限，开启请求另留本人确认时间。
  final Duration ackTimeout;
  final GroupControlTransport _transport;
  final GroupControlMedia _media;
  final ActionGuard _guard;

  /// 仅通话界面能取得本人的开启同意；没有确认入口时保持设备关闭。
  final Future<bool?> Function(GroupControlDevice, Future<void>)? _confirmDeviceOpen;

  /// 开启请求给本人留出确认时间，其余指令沿用短超时。
  static const _openRequestTimeout = Duration(seconds: 30);

  /// 当前设备的本人确认。结束信号使通话页立即撤销失效的弹窗。
  final _confirmations = <GroupControlDevice, Completer<void>>{};

  /// 仅保留旧端发起握手时的许可时限，v2 没有准备阶段。
  static const _peerHandshakeTimeout = Duration(seconds: 5);

  /// 主持策略请求可能先于对端的入会事件，给 SDK 留出更新名单的时间。
  static const _syncRetryInterval = Duration(seconds: 1);

  /// 单轮同步包含首发，避免向不可达的客户端持续发送在线消息。
  static const _maxSyncAttempts = 5;

  /// 收到可信同步或销毁会话时唤醒等待，IM 发送成功不代表握手完成。
  Completer<void>? _syncResponse;

  /// 注入时间与随机源只用于可重复验证；生产有效期以本机墙钟判断。
  final DateTime Function() _now;
  final String Function() _newId;
  final Random _random;
  late final StreamSubscription<GroupControlInbound> _subscription;

  /// 初始主持来自 SDK inviter，后续只接收当前主持的真实 IM 交接。
  String _hostId;

  /// 每次可信交接递增，旧主持代次不得继续发布策略或全员设备命令。
  int _hostEpoch;

  /// 本端已验证的主持交接代次，仅供同账号重入保留可信主持来源。
  int get hostEpoch => _hostEpoch;

  /// 本场递增策略/命令序号，交接沿用已有版本，拒绝乱序设备指令。
  int _version = 0;

  /// 同一场次的可信时间锚点；仅初始主持首次接通创建，后续只接受完全相同的值。
  int? _connectedAtMs, _deadlineMs;

  /// 仅主持操作需要已验证的主持策略，逐人互控独立核对在席状态。
  bool _known = false;

  /// 权限与入会默认状态分别保存，个人设备命令不改变全员默认策略。
  bool _allowUnmute = true,
      _muteBlocksUnmute = false,
      _allowVideo = true,
      _muteAll = false,
      _cameraAllClosed = false;

  /// 当前主持代次已接收的各设备指令版本，避免另一个设备使本设备的指令失效。
  final Map<GroupControlDevice, int> _deviceVersions = {};

  /// 最近一次可信策略同步的版本；旧授权指令不能覆盖已同步的更新权限。
  int _policyVersion = -1;

  /// 成员收到的逐设备实际权限，优先于同步中的群体默认值。
  final Map<GroupControlDevice, bool> _memberPermissions = {};

  /// 本次入会本人已选择摄像头状态，迟到的允许策略不能替用户重新打开。
  bool _selfCameraSelected;

  /// 本人在等待阶段主动关闭麦克风时，接通初始化保留关闭状态。
  final bool _startMicrophoneOff;

  /// 等待期主动关闭的摄像头不参与接通时的默认开启。
  final bool _startCameraOff;

  /// 语音邀请中主动开启的摄像头在首次可信策略允许后恢复。
  bool _resumeRingingCamera = false;

  /// 交接只用于原始主叫，继任主持人不会获得等待页恢复资格。
  final bool _isInviter;

  /// 仅在语音主叫接通后的两秒内复核一次等待页镜头，不跨越本人或会控操作。
  DateTime? _ringingCameraHandoffUntil;

  /// 远端开启同意可能跨多个消息回调，执行中收到同 ID 时等待首个结果。
  final Set<String> _runningCommands = {};

  /// 计算本端实际开麦权限，解除全员静音后仍保留单独配置的限制。
  bool get _canMemberUnmute =>
      _memberPermissions[GroupControlDevice.microphone] ??
      (_allowUnmute && !_muteBlocksUnmute);

  /// 计算本端实际摄像头权限，逐人权限先于全员默认。
  bool get _canMemberOpenCamera =>
      _memberPermissions[GroupControlDevice.camera] ?? _allowVideo;

  /// SDK 确认的在场成员，调用方优先按真实加入事件排序，缺少事件不伪造序号。
  List<String> _members = [];

  /// 主持策略和交接使用的在场身份，由可信主持链登记，逐人互控单独维护。
  final Map<String, String> _sessions = {};

  /// 本轮主持按真实入会标识预读的群角色。未确认时按加入顺序选人，不重复查同一成员。
  final Map<String, bool> _administratorByMember = {};

  /// 逐人操作由实际在席名单校验，主持交接不改变同场成员的控制资格。
  late final _peers = _GroupControlPeers(this);

  /// 已离场的入会标识不能通过迟到的在线通知重新注册。
  final Set<String> _retiredSessions = {};

  /// 按原命令缓存 ACK，重传只回原结果，禁止再次打开设备。
  final Map<String, GroupControlMessage> _ackCache = {};

  /// 等待真实回执，以 commandId 唯一关联。
  final Map<String, _PendingControl> _pending = {};

  /// 按成员和设备保留等待所有权，空设备表示策略或交接。
  final Map<(String, GroupControlDevice?), Object> _pendingOwners = {};

  /// 最近一次实际执行/回执结果，绝不由发送成功推导设备成功。
  final Map<String, GroupControlOutcome> _results = {};

  /// 设备提示独立保存，某个设备的失败不覆盖另一个设备。
  final Map<(String, GroupControlDevice), GroupControlOutcome> _deviceResults =
      {};

  /// 可信命令和主持发送分别串行，ACK 接收不排队，避免等待自身回执死锁。
  Future<void> _receiving = Future.value(), _sending = Future.value();

  /// 同一设备按顺序执行，麦克风不必等待摄像头确认。
  final Map<GroupControlDevice, Future<void>> _mediaQueues = {};

  /// 结束/注销后使所有待返回设备、发送及 ACK 结果失效。
  bool _disposed = false;

  /// 入会和命令使用独立的 128 位随机标识，不能沿用用户 ID 或上次场次计数。
  static String _randomId() {
    final random = Random.secure();
    return List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }

  /// 成员名单必须来自 SDK 已加入事实；离开立即撤销 session 和等待中的回执。
  void updateMembers(List<String> members) {
    if (_disposed) return;
    final next = members.where((id) => id.isNotEmpty).toSet().toList();
    for (final id in _members.where((id) => !next.contains(id))) {
      _peers.cancel(id == selfId ? null : id);
      final session = _sessions.remove(id);
      _administratorByMember.remove(id);
      if (session != null) _retiredSessions.add('$id/$session');
      _cancelPending(id == selfId ? null : id);
    }
    _members = next;
    _peers.updateMembers(next);
    // 主持离场后撤销管理权限，保留已收到的设备限制和本机采集状态。
    if (_known && !_members.contains(_hostId)) {
      _known = false;
    }
    _publish();
  }

  /// 目标离场时结束对该成员的等待，本机离场则取消全部等待。
  void _cancelPending(String? user) {
    for (final pending in _pending.values) {
      if ((user != null && pending.userId != user) || pending.result.isCompleted) {
        continue;
      }
      pending.result.complete(const GroupControlOutcome(
        GroupControlStatus.unavailable,
        error: '成员已离开',
      ));
    }
  }

  /// 读取等待页最后一次成功选择，再按入会后的主持策略初始化设备。
  Future<void> start({
    Map<GroupControlDevice, bool> ringingDeviceChoices = const {},
  }) async {
    if (_disposed) return;
    final microphoneOff =
        ringingDeviceChoices[GroupControlDevice.microphone] == false ||
        _startMicrophoneOff;
    final cameraChoice = ringingDeviceChoices[GroupControlDevice.camera];
    final cameraOff = cameraChoice == false || _startCameraOff;
    _resumeRingingCamera = cameraChoice == true;
    _selfCameraSelected = _selfCameraSelected || cameraOff;
    if (_resumeRingingCamera &&
        !video &&
        !_selfCameraSelected &&
        _isInviter &&
        selfId == _hostId &&
        !_cameraAllClosed) {
      _ringingCameraHandoffUntil = _now().add(const Duration(seconds: 2));
    }
    if (_hostId == selfId) {
      _startHostPolicy();
    } else {
      unawaited(requestSync());
    }
    final preparing = Future.wait([
      // 同步版本变化时仍按实际麦克风策略校验，允许快照不取消本次开麦。
      if (microphoneOff || !_media.microphoneOn)
        _executeDevice(
          GroupControlDevice.microphone,
          !microphoneOff,
          isCommandCurrent: () => microphoneOff || !_muteAll,
        ),
      if (cameraOff)
        _executeDevice(GroupControlDevice.camera, false)
      else if (!_resumeRingingCamera || !_selfCameraSelected)
        _applyJoinCamera(),
    ]);
    // 接通默认操作已入队，后续逐人控制无需等待主持策略或系统授权完成。
    _peers.start();
    await preparing;
  }

  /// 只补齐同场 SDK 晚到的初始发起人，不能覆盖交接结果或重置已选择的设备。
  void resolveInviter(String inviterId, int connectedAtMs) {
    if (_disposed || _hostId.isNotEmpty || inviterId.isEmpty || _hostEpoch != 0) {
      return;
    }
    _hostId = inviterId;
    if (_hostId == selfId) {
      if (connectedAtMs > 0) _connectedAtMs ??= connectedAtMs;
      _startHostPolicy();
    } else {
      _publish();
      unawaited(requestSync());
    }
  }

  /// 首名被叫接通后初始主持才进入此阶段，SDK 时间缺失才取同一刻本机时间。
  void _startHostPolicy() {
    _connectedAtMs ??= _now().millisecondsSinceEpoch;
    _deadlineMs ??= _connectedAtMs! + 3600000;
    _known = true;
    _publish();
  }

  /// 入会及重连向可信主持请求同步。合并同会话的请求，只重试握手消息。
  Future<void> requestSync() => _guard.singleFlight(
        ('tim.call.control.sync', callId, sessionId),
        () async {
          final response = Completer<void>();
          _syncResponse = response;
          try {
            for (var attempt = 0;
                attempt < _maxSyncAttempts && !response.isCompleted;
                attempt++) {
              if (_disposed ||
                  _hostId.isEmpty ||
                  _hostId == selfId ||
                  !_members.contains(selfId)) {
                return;
              }
              // 每次使用新的有效期，保持同一个入会标识，避免迟到包绑定到其他设备。
              final hello = _message(
                GroupControlMessageKind.hello,
                _hostId,
                targetSession: '',
                commandId: _newId(),
              );
              final sent = Future<void>.sync(() => _send(hello))
                  .timeout(_syncRetryInterval)
                  .catchError((Object _) {});
              await Future.wait([
                sent,
                response.future.timeout(_syncRetryInterval, onTimeout: () {}),
              ]);
            }
          } finally {
            _syncResponse = null;
          }
        },
      );

  /// 收到有效策略或离场时唤醒等待，避免后续重发旧入会的握手。
  void _finishSyncRequest() {
    final response = _syncResponse;
    if (response != null && !response.isCompleted) response.complete();
  }

  /// 全员静音只作用于其他成员，允许自行开麦时下发单纯关麦。
  Future<GroupControlResult> muteAll({bool allowSelfUnmute = false}) =>
      _hostAction('muteAll', () async {
        _muteAll = true;
        _muteBlocksUnmute = !allowSelfUnmute;
        final allowed = _allowUnmute && !_muteBlocksUnmute;
        return _broadcastDevices({
          GroupControlDevice.microphone: allowed
              ? (GroupControlAction.close, null)
              : (GroupControlAction.setAllowed, false),
        });
      });

  /// 解除全员静音只恢复相应权限，保留单独限制，成员自行决定是否开麦。
  Future<GroupControlResult> unmuteAll() => _hostAction('unmuteAll', () async {
        _muteAll = false;
        _muteBlocksUnmute = false;
        return _broadcastDevices({
          GroupControlDevice.microphone: (
            GroupControlAction.setAllowed,
            _allowUnmute,
          ),
        });
      });

  /// 已接通成员可操作同场成员，开启由设备本人确认。
  Future<GroupControlResult> setMemberDevice(
    String userId,
    GroupControlDevice device,
    bool enabled,
  ) async {
    if (userId == selfId) {
      return GroupControlResult({selfId: await setSelfDevice(device, enabled)});
    }
    if (_disposed || !_members.contains(selfId) || !_members.contains(userId)) {
      return _denied();
    }
    final action =
        enabled ? GroupControlAction.requestOpen : GroupControlAction.close;
    return _guard.singleFlight(
      ('tim.call.control.peer', callId, sessionId, userId, device),
      () => _peers.request(userId, device, action),
    );
  }

  /// 发布逐设备权限；恢复时不启动采集，禁止时目标端同步关闭设备。
  Future<GroupControlResult> updatePolicy({
    bool? allowSelfUnmute,
    bool? allowVideo,
  }) =>
      _hostAction('policy', () async {
        _allowUnmute = allowSelfUnmute ?? _allowUnmute;
        _allowVideo = allowVideo ?? _allowVideo;
        if (allowSelfUnmute != null) _muteBlocksUnmute = false;
        return _broadcastDevices({
          if (allowSelfUnmute != null)
            GroupControlDevice.microphone: (
              GroupControlAction.setAllowed,
              _allowUnmute,
            ),
          if (allowVideo != null)
            GroupControlDevice.camera: (
              GroupControlAction.setAllowed,
              _allowVideo
            ),
        });
      });

  /// 全员摄像头动作保持开启权限，开启时逐人请求本人确认。
  Future<GroupControlResult> setAllCameras(bool enabled) =>
      _hostAction('cameras/$enabled', () async {
        _cameraAllClosed = !enabled;
        if (!enabled) _ringingCameraHandoffUntil = null;
        return _broadcastDevices({
          GroupControlDevice.camera: (
            enabled ? GroupControlAction.requestOpen : GroupControlAction.close,
            null,
          ),
        });
      });

  /// 本人默认可开关设备，收到明确的开启限制后按当前权限执行。
  Future<GroupControlOutcome> setSelfDevice(
    GroupControlDevice device,
    bool enabled,
  ) =>
      _guard.singleFlight(
        ('tim.call.control.self', callId, sessionId, device, enabled),
        () async {
          if (_disposed || (enabled && !_canOpen(device))) {
            const denied = GroupControlOutcome(
              GroupControlStatus.denied,
              error: '当前策略不允许开启设备',
            );
            _results[selfId] = denied;
            _deviceResults[(selfId, device)] = denied;
            _publish();
            return denied;
          }
          final isCamera = device == GroupControlDevice.camera;
          if (isCamera) _selfCameraSelected = true;
          final deviceVersion = _deviceVersions[device];
          final pending = _beginPending(selfId, device);
          try {
            // 同步允许策略不中断手动开关摄像头，新指令或禁止开启仍有效。
            final result = await _executeDevice(
              device,
              enabled,
              isCommandCurrent: isCamera
                  ? () => _deviceVersions[device] == deviceVersion
                  : null,
            );
            _finishPending(pending, result);
            return result;
          } finally {
            _finishPending(pending, null);
          }
        },
      );

  /// 只有已完成会控握手的在席成员能接收交接，顺序沿用真实加入顺序。
  List<String> get _successors => _members
      .where((id) => id != selfId && _sessions.containsKey(id))
      .toList();

  /// 仅群主持有多个候选时查询新增成员，避免挂断时再等待群资料。
  Future<void> _preloadAdministrators() async {
    if (_disposed || !value.canManage || groupId.isEmpty) return;
    final remaining = _successors;
    if (remaining.length < 2) return;
    final pending = {
      for (final id in remaining)
        if (!_administratorByMember.containsKey(id)) id: _sessions[id]!,
    };
    if (pending.isEmpty) return;

    // 握手可能连续到达，提交前登记本批成员。查询失败或尚未返回都不能认定为管理员。
    final epoch = _hostEpoch;
    for (final id in pending.keys) {
      _administratorByMember[id] = false;
    }
    try {
      final admins = await _transport
          .loadAdministrators(groupId, pending.keys.toList())
          .timeout(ackTimeout);
      // 离场、再次入会或主持换代后，旧查询不能为新身份提供角色。
      if (_disposed || !value.canManage || epoch != _hostEpoch) return;
      for (final entry in pending.entries) {
        if (_sessions[entry.key] == entry.value) {
          _administratorByMember[entry.key] = admins.contains(entry.key);
        }
      }
    } catch (_) {
      // 群资料只用于候选排序，查询失败不改变会控权限和本机离场。
    }
  }

  /// 可信管理员优先，缺少管理员时沿用当前在场名单中最早加入的成员。
  String _selectSuccessor(List<String> remaining, bool Function(String) admin) {
    final candidates = remaining.where(admin).toList();
    return candidates.isEmpty
        ? remaining.first
        : candidates[_random.nextInt(candidates.length)];
  }

  /// 手动挂断在本地退出前立即投递交接，不排队等待设备操作、群角色或成员回执。
  void prepareImmediateLeave() {
    if (_disposed || !value.canManage) return;
    final remaining = _successors;
    if (remaining.isEmpty) return;
    final successor = _selectSuccessor(
      remaining,
      (id) => _administratorByMember[id] == true,
    );

    // 为所有接收方固定同一版本、主持代次和成员身份，避免本地销毁清空会话表。
    _version++;
    final messages = [
      for (final id in remaining)
        _message(GroupControlMessageKind.transfer, id,
            commandId: _newId(), nextHost: successor),
    ];
    // 立即交出管理权限，但没有回执不能声称交接成功。迟到的回执不再更新本轮状态。
    _hostId = successor;
    _hostEpoch++;
    _known = false;
    _administratorByMember.clear();
    for (final message in messages) {
      // 单个目标同步或异步发送失败均不影响其他成员和本机 SDK 挂断。
      Future<void>.sync(() => _send(message)).ignore();
    }
    _publish();
  }

  /// 需要逐成员确认结果时按可信管理员名单交接，手动挂断使用立即离场入口。
  Future<GroupControlResult> prepareLeave() => _hostAction('leave', () async {
        final remaining = _members.where((id) => id != selfId).toList();
        if (remaining.isEmpty) {
          return GroupControlResult({
            selfId: const GroupControlOutcome(GroupControlStatus.success),
          });
        }
        Set<String> admins;
        try {
          admins = await _transport
              .loadAdministrators(groupId, remaining)
              .timeout(ackTimeout);
        } catch (_) {
          return GroupControlResult({
            selfId: const GroupControlOutcome(
              GroupControlStatus.unconfirmed,
              error: '无法确认管理员，主持交接未完成',
            ),
          });
        }
        if (_disposed || !value.canManage) return _denied();
        final stillPresent = remaining.where(_members.contains).toList();
        if (stillPresent.isEmpty) return _denied();
        final successor = _selectSuccessor(stillPresent, admins.contains);
        final result = await _broadcast(
          GroupControlMessageKind.transfer,
          targets: stillPresent,
          nextHost: successor,
        );
        // 本端随可信交接消息一同交出权限；未确认接收的成员不能被标为交接成功。
        _hostId = successor;
        _hostEpoch++;
        _administratorByMember.clear();
        _known = result.success;
        _publish();
        return result;
      });

  /// 同类重复操作合并，其他操作串行并复核排队前的主持身份、策略版本。
  Future<GroupControlResult> _hostAction(
    String action,
    Future<GroupControlResult> Function() execute,
  ) {
    // 确认时的权限快照随动作入队，等待其他主持动作后不能悄悄采用另一版策略。
    final expectedVersion = _version;
    final expectedHost = _hostId;
    return _guard.singleFlight(
      ('tim.call.control', callId, sessionId, action),
      () {
        final result = _sending.then((_) async {
          if (_disposed ||
              !value.canManage ||
              expectedHost != _hostId ||
              expectedVersion != _version) {
            return _denied();
          }
          // 同一主持操作只占一个版本，所有目标都接收同一策略快照。
          _version++;
          _results.clear();
          _publish();
          return execute();
        });
        _sending = result.then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        );
        return result;
      },
    );
  }

  GroupControlResult _denied() => GroupControlResult({
        selfId: const GroupControlOutcome(
          GroupControlStatus.denied,
          error: '会控权限或通话策略已变更',
        ),
      });

  /// 每种设备独立等待回执，汇总时为每位成员保留失败，当前策略另行同步。
  Future<GroupControlResult> _broadcastDevices(
    Map<GroupControlDevice, (GroupControlAction, bool?)> devices,
  ) async {
    final targets = _members.where((id) => id != selfId).toList();
    final results = await Future.wait(
      devices.entries.map((entry) {
        final (action, allowed) = entry.value;
        return _broadcast(
          GroupControlMessageKind.command,
          targets: targets,
          device: entry.key,
          action: action,
          allowed: allowed,
        );
      }),
    );
    final outcomes = <String, GroupControlOutcome>{};
    // 一位成员的另一设备成功时，不能覆盖本设备已有的失败。
    for (final result in results) {
      for (final entry in result.outcomes.entries) {
        outcomes.update(
          entry.key,
          (prior) => prior.success ? entry.value : prior,
          ifAbsent: () => entry.value,
        );
      }
    }
    // 成员可能错过逐设备指令；同步当前策略也会在其再次入会或重连时重发。
    if (!_disposed && value.canManage) {
      for (final id in targets.where(_sessions.containsKey)) {
        unawaited(
          _send(
            _message(GroupControlMessageKind.sync, id, commandId: _newId()),
          ).catchError((Object _) {}),
        );
      }
    }
    return GroupControlResult(outcomes);
  }

  /// 全员策略和主持交接只发给已登记的成员，缺失的目标保留未确认结果。
  Future<GroupControlResult> _broadcast(
    GroupControlMessageKind kind, {
    required List<String> targets,
    GroupControlDevice? device,
    GroupControlAction? action,
    bool? allowed,
    String? nextHost,
  }) async {
    final outcomes = <String, GroupControlOutcome>{};
    _publish();
    // 各目标单独发送并等待回执，IM 的发送成功不标记设备成功。
    await Future.wait(
      targets.map((id) async {
        if (!_members.contains(id) || _sessions[id] == null) {
          outcomes[id] = const GroupControlOutcome(
            GroupControlStatus.unavailable,
            error: '成员的通话状态尚未同步',
          );
          return;
        }
        final message = _message(
          kind,
          id,
          commandId: _newId(),
          device: device,
          action: action,
          allowed: allowed,
          nextHost: nextHost,
        );
        final pending = _beginPending(id, device);
        final outcome = await _sendAndWait(message);
        outcomes[id] = outcome;
        _finishPending(pending, outcome);
      }),
    );
    return GroupControlResult(outcomes);
  }

  /// 先登记等待项再发送，避免同进程或极速 IM 回执早于登记；超时不补写成功。
  Future<GroupControlOutcome> _sendAndWait(GroupControlMessage message) async {
    final pending = _PendingControl(message);
    _pending[message.commandId] = pending;
    try {
      if (message.isDirect) {
        // IM 提交回调可能晚于设备结果，发送和等待共用一次操作时限。
        unawaited(
          _send(message).catchError((Object _) {
            if (!pending.result.isCompleted) {
              pending.result.complete(
                const GroupControlOutcome(
                  GroupControlStatus.failed,
                  error: '控制消息发送失败',
                ),
              );
            }
          }),
        );
      } else {
        await _send(message).timeout(ackTimeout);
      }
      return await pending.result.future.timeout(
        message.isDirect ? _directTimeout(message) : _remaining(message),
        onTimeout: () => const GroupControlOutcome(
          GroupControlStatus.timeout,
          error: '未收到设备确认',
        ),
      );
    } catch (_) {
      return const GroupControlOutcome(
        GroupControlStatus.failed,
        error: '控制消息发送失败',
      );
    } finally {
      _pending.remove(message.commandId);
    }
  }

  /// 先核对场次与实际在场账号，再按消息类型验证双方入会身份或主持权限。
  void _received(GroupControlInbound inbound) {
    if (_disposed) return;
    final message = GroupControlMessage.decode(inbound.payload);
    if (message == null ||
        message.callId != callId ||
        message.groupId != groupId ||
        message.targetUserId != selfId ||
        !_members.contains(inbound.senderId)) {
      return;
    }
    if (message.kind == GroupControlMessageKind.ack ||
        message.kind == GroupControlMessageKind.transferAck) {
      _receiveAck(inbound.senderId, message);
      return;
    }
    // 本机不再主动请求握手，迟到的旧版许可也不能进入主持同步分支。
    if (message.kind == GroupControlMessageKind.peerReady) return;
    // 两版逐人消息互相隔离，均不能参与主持策略登记。
    if (message.isDirect ||
        message.kind == GroupControlMessageKind.peerHello ||
        message.kind == GroupControlMessageKind.peerCommand) {
      _peers.receive(inbound.senderId, message);
      return;
    }
    _receiving = _receiving
        .then((_) => _receive(inbound.senderId, message))
        .catchError((Object _, StackTrace _) {});
  }

  /// 两版回执都必须来自请求的真实目标，不允许旧版回执完成新版请求。
  void _receiveAck(String sender, GroupControlMessage ack) {
    final pending = _pending[ack.commandId];
    if (pending == null ||
        pending.userId != sender ||
        ack.isDirect != pending.message.isDirect ||
        ack.device != pending.message.device ||
        _remaining(pending.message) == Duration.zero ||
        pending.result.isCompleted) {
      return;
    }
    if (ack.isDirect) {
      if (ack.action != pending.message.action) return;
    } else if (pending.sessionId != ack.senderSessionId ||
        ack.targetSessionId != sessionId ||
        ack.hostEpoch != pending.message.hostEpoch ||
        ack.version != pending.message.version) {
      return;
    }
    // 线上的 applied 还需要对应动作的 SDK 状态佐证，恢复授权允许设备继续关闭。
    final status = switch (ack.status!) {
      GroupControlAckStatus.applied => _ackMatchesTarget(pending.message, ack)
          ? GroupControlStatus.success
          : (ack.isDirect ? GroupControlStatus.failed : GroupControlStatus.unconfirmed),
      GroupControlAckStatus.rejected => GroupControlStatus.denied,
      GroupControlAckStatus.failed => GroupControlStatus.failed,
      GroupControlAckStatus.expired => GroupControlStatus.expired,
    };
    final enabled = switch (ack.deviceState) {
      GroupControlDeviceState.on => true,
      GroupControlDeviceState.off => false,
      _ => null,
    };
    pending.result.complete(
      GroupControlOutcome(
        status,
        microphoneOn:
            ack.device == GroupControlDevice.microphone ? enabled : null,
        cameraOn: ack.device == GroupControlDevice.camera ? enabled : null,
      ),
    );
  }

  /// 成功回执按原指令检查设备；交接和恢复权限没有必须开启的设备。
  bool _ackMatchesTarget(
    GroupControlMessage command,
    GroupControlMessage ack,
  ) =>
      switch (command.action) {
        GroupControlAction.close =>
          ack.deviceState == GroupControlDeviceState.off,
        GroupControlAction.requestOpen =>
          ack.deviceState == GroupControlDeviceState.on,
        GroupControlAction.setAllowed =>
          command.allowed! || ack.deviceState == GroupControlDeviceState.off,
        null => command.kind == GroupControlMessageKind.transfer,
      };

  /// 主持通过策略请求登记在席成员，只有可信主持可以发送全员命令、同步与交接。
  Future<void> _receive(String sender, GroupControlMessage message) async {
    if (_disposed || !_members.contains(sender)) return;
    final expired = _remaining(message) == Duration.zero;
    if (message.kind == GroupControlMessageKind.hello) {
      if (!value.canManage ||
          expired ||
          _retiredSessions.contains('$sender/${message.senderSessionId}')) {
        return;
      }
      final registered = _sessions[sender];
      if (registered != null && registered != message.senderSessionId) return;
      _sessions[sender] = message.senderSessionId;
      if (registered == null) unawaited(_preloadAdministrators());
      await _send(
        _message(GroupControlMessageKind.sync, sender, commandId: _newId()),
      );
      return;
    }
    if (sender != _hostId ||
        message.targetSessionId != sessionId ||
        _retiredSessions.contains('$sender/${message.senderSessionId}')) {
      return;
    }
    final knownHostSession = _sessions[sender];
    if (knownHostSession != null &&
        knownHostSession != message.senderSessionId) {
      return;
    }
    if (message.kind == GroupControlMessageKind.command) {
      // 设备指令不能建立主持会话，须先完成可信策略同步。
      if (_known &&
          knownHostSession == message.senderSessionId &&
          message.hostEpoch == _hostEpoch) {
        _receiveCommand(sender, message);
      }
      return;
    }
    // 同步和交接延续原通话锚点，较旧同步不能覆盖较新的可信策略。
    final transfer = message.kind == GroupControlMessageKind.transfer;
    if (expired ||
        (transfer
            ? message.hostEpoch != _hostEpoch + 1 ||
                !_members.contains(message.hostId) ||
                message.version <= _version
            : message.hostEpoch != _hostEpoch ||
                message.hostId != _hostId ||
                message.version < _policyVersion) ||
        (_connectedAtMs != null &&
            (_connectedAtMs != message.connectedAtMs ||
                _deadlineMs != message.deadlineMs))) {
      return;
    }
    final wasKnown = _known;
    _sessions[sender] = message.senderSessionId;
    if (message.version > _version) _version = message.version;
    _policyVersion = message.version;
    _connectedAtMs = message.connectedAtMs;
    _deadlineMs = message.deadlineMs;
    _allowUnmute = message.allowSelfUnmute!;
    _muteBlocksUnmute = message.muteBlocksUnmute!;
    _allowVideo = message.allowVideo!;
    _muteAll = message.muteAll!;
    _cameraAllClosed = message.cameraAllClosed!;
    _known = true;
    _finishSyncRequest();
    if (transfer) {
      _hostId = message.hostId!;
      _hostEpoch = message.hostEpoch;
      _deviceVersions.clear();
      _memberPermissions.clear();
      _sessions.addAll(
        Map.fromEntries(
          message.sessions!.entries.where(
            (e) =>
                _members.contains(e.key) &&
                e.value.isNotEmpty &&
                !_retiredSessions.contains('${e.key}/${e.value}'),
          ),
        ),
      );
      _publish();
      // 新任主持复用已验证的成员会话，旧主持查询的角色不跨代沿用。
      if (_hostId == selfId) unawaited(_preloadAdministrators());
      await _send(
        _replyMessage(sender, message, _actual(GroupControlStatus.success)),
      );
    } else {
      // 同步只替代不晚于该快照的逐设备权限，不能撤销已经收到的后续操作。
      _memberPermissions.removeWhere(
        (device, _) => (_deviceVersions[device] ?? -1) <= message.version,
      );
      _publish();
      if (wasKnown) {
        await _applyRestrictions();
      } else {
        // 首次同步执行明确关停；允许策略保留本人已选的设备状态。
        await Future.wait([
          if (_muteAll || !_canOpen(GroupControlDevice.microphone))
            _executeDevice(GroupControlDevice.microphone, false),
          if (!_selfCameraSelected || _cameraAllClosed || !value.canOpenCamera)
            _applyJoinCamera(),
        ]);
      }
    }
  }

  /// 等待本人确认前登记版本，后续关停或禁止无需等待弹窗结束。
  void _receiveCommand(String sender, GroupControlMessage message) {
    final key = '$sender/${message.senderSessionId}/${message.commandId}';
    final cached = _ackCache[key];
    if (cached != null) {
      unawaited(_send(cached).catchError((Object _) {}));
      return;
    }
    if (_runningCommands.contains(key)) return;
    // 不能执行的指令直接回执，避免抢占正在操作同一设备的任务。
    void replyWithoutExecution(GroupControlStatus status) {
      unawaited(
        _cacheAndSendAck(
          sender,
          message,
          key,
          _actual(status),
        ).catchError((Object _) {}),
      );
    }

    if (_remaining(message) == Duration.zero) {
      replyWithoutExecution(GroupControlStatus.expired);
      return;
    }
    final device = message.device!;
    // 完成去重和有效期检查后再推进序号。逐人操作与主持策略各自排序。
    if (message.kind == GroupControlMessageKind.peerCommand) {
      // 被禁止的开启请求不能抢占正在执行的全员关停，也不能弹出确认框。
      if (message.action == GroupControlAction.requestOpen &&
          !_canOpen(device)) {
        replyWithoutExecution(GroupControlStatus.denied);
        return;
      }
      if (!_peers.acceptCommand(sender, message)) return;
    } else {
      if (message.version <= (_deviceVersions[device] ?? -1) ||
          (message.action == GroupControlAction.setAllowed &&
              message.version < _policyVersion)) {
        return;
      }
      _deviceVersions[device] = message.version;
      if (message.version > _version) _version = message.version;
    }
    _runningCommands.add(key);
    final pending = _beginPending(selfId, device);
    unawaited(
      _completeCommand(
        sender,
        message,
        key,
        pending,
      ).catchError((Object _, StackTrace _) {}),
    );
  }

  /// 完成设备动作后记下回执，同一指令重传只返回该执行结果。
  Future<void> _completeCommand(
    String sender,
    GroupControlMessage message,
    String key,
    ((String, GroupControlDevice?), Object) pending,
  ) async {
    GroupControlOutcome outcome;
    try {
      outcome = await _apply(message, pending);
    } catch (_) {
      outcome = _actual(GroupControlStatus.failed, '设备执行失败');
    } finally {
      _runningCommands.remove(key);
      if (message.kind == GroupControlMessageKind.peerCommand) {
        _peers.finish(message);
      }
    }
    if (_disposed) return;
    _finishPending(pending, outcome);
    await _cacheAndSendAck(sender, message, key, outcome);
  }

  /// 先缓存再发送，IM 发送失败也能在指令重发时返回同一执行结果。
  Future<void> _cacheAndSendAck(
    String sender,
    GroupControlMessage message,
    String key,
    GroupControlOutcome outcome,
  ) async {
    final ack = _replyMessage(sender, message, outcome);
    if (_ackCache.length >= 256) _ackCache.remove(_ackCache.keys.first);
    _ackCache[key] = ack;
    await _send(ack);
  }

  /// 远端开启需要本次指令的本人许可，授权恢复本身不启动采集。
  Future<GroupControlOutcome> _apply(
    GroupControlMessage message,
    ((String, GroupControlDevice?), Object) pending,
  ) async {
    final device = message.device!;
    final direct =
        message.isDirect || message.kind == GroupControlMessageKind.peerCommand;
    // 对端时钟略快时，本机受理后的总执行时间仍不能超过动作上限。
    final localDeadline = message.isDirect
        ? _now().add(_directTimeout(message))
        : null;
    // 开启确认期间离场、重入或收到同一设备的新操作，旧同意均不得再生效。
    bool current() {
      if (_disposed ||
          (localDeadline != null && !_now().isBefore(localDeadline)) ||
          !identical(_pendingOwners[pending.$1], pending.$2) ||
          _remaining(message) == Duration.zero) {
        return false;
      }
      if (direct) return _peers.isCurrent(message);
      return _known &&
          _hostEpoch == message.hostEpoch &&
          _sessions[_hostId] == message.senderSessionId &&
          _deviceVersions[device] == message.version;
    }

    if (!current()) return _actual(GroupControlStatus.expired);
    // 更新授权后立即生效，即使本机暂时未确认停止采集也禁止用户重新开启。
    if (message.action == GroupControlAction.setAllowed) {
      _memberPermissions[device] = message.allowed!;
      _publish();
      if (message.allowed!) return _actual(GroupControlStatus.success);
    }
    final opening = message.action == GroupControlAction.requestOpen;
    if (opening) {
      if (!_canOpen(device)) return _actual(GroupControlStatus.denied);
      // 已开启时不重复申请权限。若设备仍在执行关停，必须等真实结果后再判断。
      if (message.isDirect && _deviceOn(device)) {
        await _mediaQueues[device];
        if (!current()) return _actual(GroupControlStatus.expired);
        if (!_canOpen(device)) return _actual(GroupControlStatus.denied);
        if (_deviceOn(device)) return _actual(GroupControlStatus.success);
      }
      final remaining = _remaining(message);
      final localRemaining = localDeadline?.difference(_now());
      final confirmed = await _askToOpen(
        device,
        localRemaining != null && localRemaining < remaining
            ? localRemaining
            : remaining,
      );
      // 离场或更新的关闭优先于迟到的同意，无法展示确认不等同于本人拒绝。
      if (!current()) return _actual(GroupControlStatus.expired);
      if (!_canOpen(device)) return _actual(GroupControlStatus.denied);
      if (confirmed == null && message.isDirect) {
        return _actual(GroupControlStatus.failed);
      }
      if (confirmed != true) {
        return _actual(GroupControlStatus.denied);
      }
    }
    // 迟到的入会默认策略不能反转成员刚刚确认的镜头选择。
    if (direct && device == GroupControlDevice.camera) {
      _selfCameraSelected = true;
    }
    return _executeDevice(
      device,
      opening,
      skipIfOff: message.isDirect && !opening,
      isCommandCurrent: current,
    );
  }

  /// 撤销只作用于指定设备，迟到的原弹窗回调不能结束后续操作。
  void _cancelConfirmation(GroupControlDevice device) {
    _confirmations.remove(device)?.complete();
  }

  /// 通话页与控制器共用同一撤销信号，超时、换场或关停都立即释放等待。
  Future<bool?> _askToOpen(
    GroupControlDevice device,
    Duration remaining,
  ) async {
    final confirm = _confirmDeviceOpen;
    if (confirm == null) return null;
    final end = Completer<void>();
    _confirmations[device] = end;
    try {
      return await Future.any<bool?>([
        confirm(device, end.future),
        end.future.then<bool?>((_) => null),
      ]).timeout(remaining, onTimeout: () => null);
    } finally {
      if (identical(_confirmations[device], end)) _cancelConfirmation(device);
    }
  }

  /// 禁止策略关闭相关设备；允许策略保留成员自己的当前设备选择。
  Future<void> _applyRestrictions() async {
    // 同步可能同时限制两种设备，一种设备失败仍须关闭另一种设备。
    await Future.wait([
      for (final device in GroupControlDevice.values)
        if (!_canOpen(device) &&
            (_deviceOn(device) || _pendingOwners.containsKey((selfId, device))))
          _executeDevice(
            device,
            false,
            isCommandCurrent: () => !_canOpen(device),
          ),
    ]);
  }

  /// 首次入会按邀请和等待页选择准备摄像头，开启仍须可信策略允许。
  Future<GroupControlOutcome> _applyJoinCamera() async {
    final enabled =
        (video || _resumeRingingCamera) &&
        _known &&
        !_cameraAllClosed &&
        value.canOpenCamera;
    if (enabled && _media.cameraOn) return _actual(GroupControlStatus.success);
    final until = _ringingCameraHandoffUntil;
    if (enabled && until != null && _canRestoreRingingCamera(until)) {
      return _restoreRingingCamera(until);
    }
    return _executeDevice(GroupControlDevice.camera, enabled);
  }

  /// 首帧可能仍显示开启，只有后续实际关闭才用掉本次交接恢复机会。
  void _onMediaChanged() {
    _publish();
    final until = _ringingCameraHandoffUntil;
    if (!_media.cameraOn && until != null && _canRestoreRingingCamera(until)) {
      unawaited(_restoreRingingCamera(until));
    }
  }

  /// 只在原主叫仍是可信主持且未产生新的本机选择时恢复。
  bool _canRestoreRingingCamera(DateTime until) =>
      !_disposed &&
      _now().isBefore(until) &&
      value.canManage &&
      !_cameraAllClosed &&
      !_selfCameraSelected;

  /// 恢复也走设备队列，权限返回后必须仍是同一主持代次、策略和交接窗口。
  Future<GroupControlOutcome> _restoreRingingCamera(DateTime until) {
    final epoch = _hostEpoch;
    final version = _version;
    return _executeDevice(GroupControlDevice.camera, true,
        isCommandCurrent: () =>
            epoch == _hostEpoch &&
            version == _version &&
            _canRestoreRingingCamera(until));
  }

  /// 默认准备、本人操作和远端命令按设备串行，旧版本不能覆盖后发策略。
  Future<GroupControlOutcome> _executeDevice(
    GroupControlDevice device,
    bool enabled, {
    bool Function()? isCommandCurrent,
    bool skipIfOff = false,
  }) {
    if (!enabled && !_canOpen(device)) _cancelConfirmation(device);
    if (device == GroupControlDevice.camera) _ringingCameraHandoffUntil = null;
    final expected = _version;
    final previous = _mediaQueues[device];
    final result = (previous ?? Future<void>.value())
        .then<GroupControlOutcome>((_) async {
      bool current() =>
          !_disposed &&
          (isCommandCurrent?.call() ?? (expected == _version)) &&
          (!enabled ||
              (_canOpen(device) &&
                  (_deadlineMs == null ||
                      _now().millisecondsSinceEpoch < _deadlineMs!)));
      if (!current()) return _actual(GroupControlStatus.expired);
      // 前一条开启可能已提交原生层但尚无回调，有在途任务时必须补做关停。
      if (skipIfOff && previous == null && !_deviceOn(device)) {
        return _actual(GroupControlStatus.success);
      }
      try {
        return await _media.setDevice(device, enabled, isCurrent: current);
      } catch (_) {
        return _actual(GroupControlStatus.failed, '设备执行失败');
      }
    });
    // 仅最后一个任务能清空队列，后续空闲时可直接复用已关闭的设备状态。
    final tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _mediaQueues[device] = tail;
    unawaited(tail.then((_) {
      if (identical(_mediaQueues[device], tail)) _mediaQueues.remove(device);
    }));
    return result;
  }

  GroupControlOutcome _actual(GroupControlStatus status, [String? error]) =>
      GroupControlOutcome(
        status,
        error: error,
        microphoneOn: _media.microphoneOn,
        cameraOn: _media.cameraOn,
      );

  /// 本人和远端开启共用当前策略，关闭操作始终可执行。
  bool _canOpen(GroupControlDevice device) =>
      device == GroupControlDevice.microphone
          ? value.canOpenMicrophone
          : value.canOpenCamera;

  /// 依据 SDK 状态判断有无采集，避免策略同步重复关闭已停止的设备。
  bool _deviceOn(GroupControlDevice device) =>
      device == GroupControlDevice.microphone
          ? _media.microphoneOn
          : _media.cameraOn;

  /// 直发关闭与邀请开启使用不同的结果等待时间，包含本人的授权操作。
  Duration _directTimeout(GroupControlMessage message) =>
      message.action == GroupControlAction.requestOpen
      ? _openRequestTimeout
      : ackTimeout;

  /// 逐人请求从发送时刻起计时，时钟略有偏差时也不能延长确认窗口。
  Duration _remaining(GroupControlMessage message) {
    final now = _now().millisecondsSinceEpoch;
    if (message.kind == GroupControlMessageKind.peerRequest) {
      final limit = _directTimeout(message);
      final elapsed = max(0, now - message.sentAtMs!);
      return Duration(milliseconds: max(0, limit.inMilliseconds - elapsed));
    }
    return Duration(milliseconds: max(0, message.expiresAtMs! - now));
  }

  /// 每条定向消息固定当前入会，策略快照只附在同步及交接消息上。
  GroupControlMessage _message(
    GroupControlMessageKind kind,
    String target, {
    required String commandId,
    String? targetSession,
    GroupControlDevice? device,
    GroupControlAction? action,
    bool? allowed,
    String? nextHost,
    int? peerRevision,
  }) {
    final carriesPolicy = kind == GroupControlMessageKind.sync ||
        kind == GroupControlMessageKind.transfer;
    // 握手单独计时，不挤占本人确认或设备实际执行的等待时间。
    final ttl = switch (kind) {
      GroupControlMessageKind.peerHello ||
      GroupControlMessageKind.peerReady => _peerHandshakeTimeout,
      _ => action == GroupControlAction.requestOpen
          ? _openRequestTimeout
          : ackTimeout,
    };
    final expires = _now().add(ttl).millisecondsSinceEpoch;
    return GroupControlMessage(
      kind: kind,
      callId: callId,
      groupId: groupId,
      commandId: commandId,
      senderSessionId: sessionId,
      targetUserId: target,
      targetSessionId: targetSession ?? _sessions[target] ?? '',
      version: peerRevision ?? _version,
      expiresAtMs: expires,
      hostId: carriesPolicy ? nextHost ?? _hostId : null,
      hostEpoch: peerRevision == null ? _hostEpoch + (nextHost == null ? 0 : 1) : 0,
      allowSelfUnmute: carriesPolicy ? _allowUnmute : null,
      muteBlocksUnmute: carriesPolicy ? _muteBlocksUnmute : null,
      allowVideo: carriesPolicy ? _allowVideo : null,
      muteAll: carriesPolicy ? _muteAll : null,
      cameraAllClosed: carriesPolicy ? _cameraAllClosed : null,
      connectedAtMs: carriesPolicy ? _connectedAtMs : null,
      deadlineMs: carriesPolicy ? _deadlineMs : null,
      sessions: nextHost != null ? Map.unmodifiable(_sessions) : null,
      device: device,
      action: action,
      allowed: allowed,
    );
  }

  /// 按原协议版本返回实际设备状态，旧版还需调换双方入会标识。
  GroupControlMessage _replyMessage(
    String sender,
    GroupControlMessage original,
    GroupControlOutcome result,
  ) {
    final device = original.device;
    // 每次只回报原指令所控设备，系统执行结果映射到线上状态枚举。
    final enabled = switch (device) {
      GroupControlDevice.microphone => result.microphoneOn,
      GroupControlDevice.camera => result.cameraOn,
      null => null,
    };
    final status = switch (result.status) {
      GroupControlStatus.success => GroupControlAckStatus.applied,
      GroupControlStatus.denied => GroupControlAckStatus.rejected,
      GroupControlStatus.expired => GroupControlAckStatus.expired,
      _ => GroupControlAckStatus.failed,
    };
    final state = switch (enabled) {
      true => GroupControlDeviceState.on,
      false => GroupControlDeviceState.off,
      null =>
        result.status == GroupControlStatus.unavailable
            ? GroupControlDeviceState.unavailable
            : GroupControlDeviceState.unknown,
    };
    if (original.isDirect) {
      // 结果沿用原设备和动作，只有 SDK 确认目标状态才报告成功。
      final directStatus = switch (result) {
        GroupControlPermissionDenied() => GroupControlAckStatus.rejected,
        _
            when result.success &&
                enabled !=
                    (original.action == GroupControlAction.requestOpen) =>
          GroupControlAckStatus.failed,
        _ => status,
      };
      return GroupControlMessage.peer(
        kind: GroupControlMessageKind.peerResult,
        callId: callId,
        groupId: groupId,
        commandId: original.commandId,
        targetUserId: sender,
        device: device!,
        action: original.action!,
        status: directStatus,
        deviceState: state,
      );
    }
    return GroupControlMessage(
      kind: device == null
          ? GroupControlMessageKind.transferAck
          : GroupControlMessageKind.ack,
      callId: callId,
      groupId: groupId,
      commandId: original.commandId,
      senderSessionId: sessionId,
      targetUserId: sender,
      targetSessionId: original.senderSessionId,
      version: original.version,
      hostEpoch: original.hostEpoch,
      device: device,
      status: status,
      deviceState: device == null ? null : state,
    );
  }

  /// 序列化后直接走本场在线 C2C 通道。
  Future<void> _send(GroupControlMessage message) =>
      _transport.send(message.targetUserId, jsonEncode(message.toJson()));

  /// 自行操作和远端控制共用等待出口，操作身份用于拒绝迟到结果覆盖后续操作。
  ((String, GroupControlDevice?), Object) _beginPending(
    String id,
    GroupControlDevice? device,
  ) {
    // 同设备的本人操作、主持命令或新请求接管等待，旧开启弹窗不可再确认。
    if (id == selfId && device != null) _cancelConfirmation(device);
    final key = (id, device);
    final owner = Object();
    _pendingOwners[key] = owner;
    if (device != null) _deviceResults.remove((id, device));
    _publish();
    return (key, owner);
  }

  /// 旧操作完成只返回给原调用者，不清除或覆盖同一设备的新操作。
  void _finishPending(
    ((String, GroupControlDevice?), Object) pending,
    GroupControlOutcome? outcome,
  ) {
    final (key, owner) = pending;
    if (!identical(_pendingOwners[key], owner)) return;
    _pendingOwners.remove(key);
    if (outcome != null) {
      final (id, device) = key;
      _results[id] = outcome;
      if (device != null) _deviceResults[(id, device)] = outcome;
    }
    _publish();
  }

  /// 只读状态复制集合，UI 无法修改控制器正在等待或已经验证的结果。
  void _publish() {
    if (_disposed) return;
    final pendingByUserId = <String, Set<GroupControlDevice?>>{};
    for (final (id, device) in _pendingOwners.keys) {
      pendingByUserId.putIfAbsent(id, () => {}).add(device);
    }
    value = GroupControlState(
      callId: callId,
      sessionId: sessionId,
      selfId: selfId,
      hostId: _hostId,
      policyKnown: _known,
      version: _version,
      allowSelfUnmute: _canMemberUnmute,
      allowVideo: _canMemberOpenCamera,
      muteAll: _muteAll,
      cameraAllClosed: _cameraAllClosed,
      microphoneOn: _media.microphoneOn,
      cameraOn: _media.cameraOn,
      connectedAtMs: _connectedAtMs,
      deadlineMs: _deadlineMs,
      pendingByUserId: pendingByUserId,
      resultsByUserId: _results,
      resultsByDevice: _deviceResults,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _peers.cancel();
    for (final device in GroupControlDevice.values) {
      _cancelConfirmation(device);
    }
    _finishSyncRequest();
    _subscription.cancel();
    _media.changes.removeListener(_onMediaChanged);
    for (final pending in _pending.values) {
      if (!pending.result.isCompleted) {
        pending.result.complete(
          const GroupControlOutcome(GroupControlStatus.expired),
        );
      }
    }
    _pending.clear();
    _pendingOwners.clear();
    _sessions.clear();
    _administratorByMember.clear();
    _ackCache.clear();
    _runningCommands.clear();
    super.dispose();
  }
}

/// 等待项绑定原指令及目标，离场时结束本轮等待。
class _PendingControl {
  _PendingControl(this.message);

  /// 原始指令用来复核 ACK 版本、目标 session 与实际设备状态。
  final GroupControlMessage message;
  /// 仅接收原目标账号返回的结果。
  String get userId => message.targetUserId;

  /// 旧版回执必须匹配目标当次入会，直发消息不使用该字段。
  String get sessionId => message.targetSessionId;

  /// 仅真实匹配回执、成员离开、超时或控制器销毁能够完成。
  final Completer<GroupControlOutcome> result = Completer();
}
