import 'dart:convert';

import 'package:json_annotation/json_annotation.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show GroupCallControlMessage;
import 'package:uuid/uuid.dart';

import '../state/group_control_state.dart';

part 'group_control_message.g.dart';

/// 按版本隔离逐人直发、旧端握手和主持控制。
enum GroupControlMessageKind {
  hello,
  sync,
  command,

  /// 直接发送单个设备的操作请求。
  peerRequest,

  /// 设备所属端返回最终执行结果。
  peerResult,

  /// 旧端逐人操作前向设备所属成员询问本次入会标识。
  peerHello,

  /// 目标成员返回本次入会标识和该次操作的一次性序号。
  peerReady,

  /// 已核对两端入会的单设备关闭或开启请求。
  peerCommand,

  ack,
  transfer,
  transferAck,
}

/// 恢复权限、关闭设备和请求本人开启是独立操作。
enum GroupControlAction { close, requestOpen, setAllowed }

/// 设备回执的实际状态，缺少 SDK 确认为 unknown。
enum GroupControlDeviceState { on, off, unavailable, unknown }

/// 会控线上回执状态，超时由等待方本地判定。
enum GroupControlAckStatus { applied, rejected, failed, expired }

/// 会控载荷，外层标记只用于路由，身份和入会权限由控制器验证。
@JsonSerializable(
  checked: true,
  disallowUnrecognizedKeys: true,
  includeIfNull: false,
)
class GroupControlMessage {
  /// 主持同步和交接共用一小时预算，单位为毫秒。
  static const _callWindowMs = 3600000;

  const GroupControlMessage({
    required this.kind,
    required this.callId,
    required this.groupId,
    required this.commandId,
    required this.senderSessionId,
    required this.targetUserId,
    required this.targetSessionId,
    required this.version,
    required this.hostEpoch,
    this.expiresAtMs,
    this.sentAtMs,
    this.device,
    this.action,
    this.allowed,
    this.status,
    this.deviceState,
    this.hostId,
    this.allowSelfUnmute,
    this.muteBlocksUnmute,
    this.allowVideo,
    this.muteAll,
    this.cameraAllClosed,
    this.connectedAtMs,
    this.deadlineMs,
    this.sessions,
  });

  /// 消息阶段，决定哪些附加字段可用。
  final GroupControlMessageKind kind;

  /// 腾讯 SDK 的真实通话场次 ID，同场重入沿用。
  final String callId;

  /// 该场通话所属的原始 IM 群 ID，临时多人通话为空。
  final String groupId;

  /// 单条逻辑指令的唯一标识，回执和重发沿用该值。
  final String commandId;

  /// IM 发送者本次入会的标识。
  final String senderSessionId;

  /// 目标 IM 用户 ID，与 C2C receiver 一致。
  final String targetUserId;

  /// 目标设备本次入会标识。只有向主持请求策略和逐人握手请求时为空。
  final String targetSessionId;

  /// 主持操作按主持代次递增。逐人握手请求固定为零，指令和回执沿用目标设备签发的正序号。
  @JsonKey(name: 'revision')
  final int version;

  /// 主持权交接后递增，逐人直连消息和对应回执固定为零。
  final int hostEpoch;

  /// 指令或同步消息的有效期，使用 UTC Unix 毫秒时间戳。
  final int? expiresAtMs;

  /// 发出时的 UTC Unix 毫秒时间戳，仅用于逐人直发请求。
  final int? sentAtMs;

  /// 一个指令只控制一个设备类型，回执沿用原指令的设备。
  final GroupControlDevice? device;

  /// 目标设备的操作，开启必须由本人确认。
  final GroupControlAction? action;

  /// setAllowed 必填，true 只恢复权限，false 还会关闭正在采集的设备。
  final bool? allowed;

  /// 回执结果，发送成功不能作为 applied。
  final GroupControlAckStatus? status;

  /// 回执时 SDK 确认的设备状态。
  final GroupControlDeviceState? deviceState;

  /// 策略发布者或交接后的可信主持。
  final String? hostId;

  /// 同步的原始开麦权限，全员静音额外限制由 muteBlocksUnmute 表示。
  final bool? allowSelfUnmute, muteBlocksUnmute;

  /// 允许成员开启视频的策略，与实际采集无关。
  final bool? allowVideo;

  /// 新入会的默认关麦、关摄像头策略。
  final bool? muteAll, cameraAllClosed;

  /// 初始主持确认的同场接通时间及截止时间，单位为 UTC 毫秒。
  final int? connectedAtMs, deadlineMs;

  /// 交接时交给继任主持的已验证在席标识。
  final Map<String, String>? sessions;

  /// 逐人直发独立于主持版本和旧端入会标识，默认值只在内存中使用。
  const GroupControlMessage.peer({
    required GroupControlMessageKind kind,
    required String callId,
    required String groupId,
    required String commandId,
    required String targetUserId,
    required GroupControlDevice device,
    required GroupControlAction action,
    int? sentAtMs,
    GroupControlAckStatus? status,
    GroupControlDeviceState? deviceState,
  }) : this(
         kind: kind,
         callId: callId,
         groupId: groupId,
         commandId: commandId,
         targetUserId: targetUserId,
         device: device,
         action: action,
         sentAtMs: sentAtMs,
         status: status,
         deviceState: deviceState,
         senderSessionId: '',
         targetSessionId: '',
         version: 0,
         hostEpoch: 0,
       );

  /// 仅这两种消息使用 v2 外层，旧端握手和主持契约继续使用 v1。
  bool get isDirect =>
      kind == GroupControlMessageKind.peerRequest ||
      kind == GroupControlMessageKind.peerResult;

  /// 两种逐人消息的公共字段，动作必须在结果中原样返回。
  static const _common = {
    'kind',
    'callId',
    'groupId',
    'commandId',
    'targetUserId',
    'device',
    'action',
  };

  /// 请求和结果字段互斥，即使额外字段值为空也不能混入旧协议或策略。
  static const _request = {..._common, 'sentAtMs'};

  /// 结果只携带设备执行结论，不重复发送请求时间。
  static const _result = {..._common, 'status', 'deviceState'};

  /// 生成 OA 自定义消息外层，按版本输出对应字段，避免把本地占位值发给对端。
  Map<String, dynamic> toJson() {
    final payload = _$GroupControlMessageToJson(this);
    if (isDirect) {
      final keys = kind == GroupControlMessageKind.peerRequest
          ? _request
          : _result;
      payload.removeWhere((key, _) => !keys.contains(key));
    }
    return {
      'businessID': GroupCallControlMessage.businessID,
      'version': isDirect ? 2 : 1,
      'payload': payload,
    };
  }

  /// 多态外层决定字段集合，先校验原始整数和键，再交给生成器转换枚举。
  static GroupControlMessage? _decodePeer(Map<String, dynamic> payload) {
    final request = payload['kind'] == 'peerRequest';
    if (!request && payload['kind'] != 'peerResult') return null;
    final keys = request ? _request : _result;
    if (payload.length != keys.length ||
        !keys.every((key) => payload[key] != null)) {
      return null;
    }
    final time = payload['sentAtMs'];
    if (request && (time is! int || time <= 0 || time > 9007199254740991)) {
      return null;
    }
    // 旧字段仅为共用生成器补齐，绝不接受外部传入的身份或策略版本。
    final message = _$GroupControlMessageFromJson({
      ...payload,
      'senderSessionId': '',
      'targetSessionId': '',
      'hostEpoch': 0,
      'revision': 0,
    });
    if (!Uuid.isValidUUID(fromString: message.commandId) ||
        message.action == GroupControlAction.setAllowed ||
        message.groupId != message.groupId.trim() ||
        [
          message.callId,
          message.commandId,
          message.targetUserId,
        ].any((id) => id.isEmpty || id.trim() != id)) {
      return null;
    }
    return message;
  }

  /// 校验外层、整数精度和每种消息的必填字段，失败后直接丢弃。
  static GroupControlMessage? decode(String raw) {
    if (raw.length > 32768) return null;
    try {
      // 聊天侧按业务标识拦截，执行侧只接受完整的当前版本外层。
      final envelope = jsonDecode(raw);
      if (envelope is! Map<String, dynamic> ||
          envelope.length != 3 ||
          envelope['businessID'] != GroupCallControlMessage.businessID ||
          envelope['version'] is! int ||
          envelope['payload'] is! Map<String, dynamic>) {
        return null;
      }
      final payload = envelope['payload'] as Map<String, dynamic>;
      if (envelope['version'] == 2) return _decodePeer(payload);
      if (envelope['version'] != 1 || payload.containsKey('sentAtMs')) {
        return null;
      }
      // 生成器会把 JSON 浮点数转成整数，先限制精度和取值。
      for (final key in [
        'revision',
        'hostEpoch',
        'expiresAtMs',
        'connectedAtMs',
        'deadlineMs',
      ]) {
        final number = payload[key];
        if (payload.containsKey(key) &&
            (number is! int || number < 0 || number > 9007199254740991)) {
          return null;
        }
      }
      _normalizeLegacyHarmonyTiming(payload);
      final message = _$GroupControlMessageFromJson(payload);
      // 只有两种初始请求尚未获知对端入会标识，其余阶段均须绑定到具体入会。
      if ([
            message.callId,
            message.commandId,
            message.senderSessionId,
            message.targetUserId,
            if (message.kind != GroupControlMessageKind.hello &&
                message.kind != GroupControlMessageKind.peerHello)
              message.targetSessionId,
          ].any((id) => id.isEmpty || id != id.trim()) ||
          message.groupId != message.groupId.trim()) {
        return null;
      }
      // 同步元数据只在同步、交接中出现，设备指令仅使用对应设备的字段。
      final hasPolicy = const {
        'hostId',
        'allowSelfUnmute',
        'muteBlocksUnmute',
        'allowVideo',
        'muteAll',
        'cameraAllClosed',
        'connectedAtMs',
        'deadlineMs',
        'sessions',
      }.any(payload.containsKey);
      final hasAction = const {'action', 'allowed'}.any(payload.containsKey);
      final hasStatus =
          const {'status', 'deviceState'}.any(payload.containsKey);
      // 这里只校验截止时间的格式，控制器以同一时钟判断过期并决定是否回复过期回执。
      final hasExpiry = (message.expiresAtMs ?? 0) > 0;
      // 握手和指令绑定同一设备，逐人消息不能夹带策略、权限或回执字段。
      final peer = !hasPolicy &&
          !hasStatus &&
          hasExpiry &&
          message.hostEpoch == 0 &&
          message.device != null;
      final valid = switch (message.kind) {
        GroupControlMessageKind.peerRequest ||
        GroupControlMessageKind.peerResult => false,
        GroupControlMessageKind.peerHello => peer &&
            !hasAction &&
            message.version == 0 &&
            message.targetSessionId.isEmpty,
        GroupControlMessageKind.peerReady =>
          peer && !hasAction && message.version > 0,
        GroupControlMessageKind.peerCommand => peer &&
            message.version > 0 &&
            !payload.containsKey('allowed') &&
            (message.action == GroupControlAction.close ||
                message.action == GroupControlAction.requestOpen),
        GroupControlMessageKind.command => !hasPolicy &&
            !hasStatus &&
            hasExpiry &&
            message.device != null &&
            message.action != null &&
            (message.action == GroupControlAction.setAllowed
                ? message.allowed != null
                : !payload.containsKey('allowed')),
        GroupControlMessageKind.ack => !hasPolicy &&
            !hasAction &&
            message.expiresAtMs == null &&
            message.device != null &&
            message.status != null &&
            message.deviceState != null,
        GroupControlMessageKind.transferAck => !hasPolicy &&
            !hasAction &&
            message.expiresAtMs == null &&
            !payload.containsKey('device') &&
            message.status != null &&
            !payload.containsKey('deviceState'),
        GroupControlMessageKind.hello => !hasPolicy &&
            !hasAction &&
            !hasStatus &&
            hasExpiry &&
            message.targetSessionId.isEmpty &&
            !payload.containsKey('device'),
        GroupControlMessageKind.sync ||
        GroupControlMessageKind.transfer =>
          !hasAction &&
              !hasStatus &&
              hasExpiry &&
              !payload.containsKey('device') &&
              message.hostId?.isNotEmpty == true &&
              message.allowSelfUnmute != null &&
              message.muteBlocksUnmute != null &&
              message.allowVideo != null &&
              message.muteAll != null &&
              message.cameraAllClosed != null &&
              (message.connectedAtMs ?? 0) > 0 &&
              message.deadlineMs == message.connectedAtMs! + _callWindowMs &&
              (message.kind == GroupControlMessageKind.transfer
                  ? message.sessions != null
                  : !payload.containsKey('sessions')),
      };
      return valid ? message : null;
    } catch (_) {
      return null;
    }
  }

  /// 旧鸿蒙以秒广播接通时间，却直接加上一小时的毫秒数形成截止值。
  static void _normalizeLegacyHarmonyTiming(Map<String, dynamic> payload) {
    final start = payload['connectedAtMs'] as int?;
    // 只迁移已知的旧格式。截止仍从原始接通时刻起算，晚加入不会延长通话。
    if (start == null ||
        start < 1000000000 ||
        start >= 10000000000 ||
        payload['deadlineMs'] != start + _callWindowMs) {
      return;
    }
    final startMs = start * 1000;
    payload['connectedAtMs'] = startMs;
    payload['deadlineMs'] = startMs + _callWindowMs;
  }
}
