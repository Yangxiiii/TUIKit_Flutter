import 'dart:convert';
import 'dart:math';

import 'package:atomic_x_core/atomicxcore.dart' show CallMediaType;
import 'package:uuid/uuid.dart';

/// 请宿主结束指定群的原场次，只有服务端确认结束才返回 true。
typedef EndGroupCallIfLastConnected = Future<bool> Function(
  String groupId,
  String callId,
);

/// 通知宿主 SDK 已成功提交一次多人呼叫，振铃阶段用请求标识关联气泡。
typedef GroupCallStartedHandler = Future<void> Function(
  String groupId,
  String callerId,
  CallMediaType mediaType,
  List<String> inviteeIds,
  String attemptId,
);

/// 读取多人通话展示和邀请去重标识，身份、群关系和会控权限仍以 SDK 为准。
class GroupCallMetadata {
  const GroupCallMetadata._();

  /// 宿主发起临时多人时放入 CallParams.userData 的展示元数据。
  static const temporaryMultiUserData = '{"zdoaCallScene":"multi","version":1}';

  /// 生成本次呼叫的展示标识，重呼使用新值；服务器入会仍使用真实 callId。
  static String newAttemptId() {
    final random = Random.secure();
    return List.generate(16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// 呼叫时随 SDK 邀请透传，群主叫和初始受邀端用同一标识匹配气泡。
  static String withAttempt(String userData, String id) => jsonEncode({
        if (_decode(userData) case final data?) ...data,
        'oaCallAttemptId': id,
      });

  /// 仅接受当前格式的展示标识，其他端发起的通话可能没有此字段。
  static String? attemptId(String userData) {
    final id = _decode(userData)?['oaCallAttemptId'];
    return id is String && RegExp(r'^[0-9a-f]{32}$').hasMatch(id) ? id : null;
  }

  /// 每次提交生成一个批次标识，旧端缺少整场标识时仅发送本轮标识。
  static String newGroupInvite(String? attemptId) => jsonEncode({
        'oaCallAttemptId': ?attemptId,
        'oaGroupInviteAttempt': const Uuid().v4(),
      });

  /// 与桌面端按原值区分邀请轮次，缺失或非法时沿用旧端来电判断。
  static String? groupInviteAttempt(String userData) {
    final id = _decode(userData)?['oaGroupInviteAttempt'];
    return id is String && RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(id)
        ? id
        : null;
  }

  /// 识别当前场景格式及其他端仍在发送的旧布尔标记。
  static bool isTemporaryMulti(String userData) {
    final value = _decode(userData);
    // 单受邀来电需要场景标记建立多人会话；所有发起端迁移后可移除旧标记。
    return value?['oaMultiCall'] == true ||
        (value?['version'] == 1 && value?['zdoaCallScene'] == 'multi');
  }

  /// 其他调用方可以使用非 JSON 透传，展示解析忽略此类载荷。
  static Map<String, dynamic>? _decode(String userData) {
    if (userData.isEmpty) return null;
    try {
      final value = jsonDecode(userData);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }
}
