import 'dart:convert';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:tencent_chat_uikit/src/message_list/widgets/join_in_group_call_widget.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'calling_message_data_provider.dart' show CallMessageDeviceState;

/// 按原始群 ID 查询发起时的占用状态。查询失败返回空值，调用方需提示重试。
Future<bool?> queryHasActiveGroupCall(String groupId) async {
  try {
    // 横幅可能因账号未受邀而隐藏，发起前以腾讯群属性为准，最多等待五秒。
    final result = await TencentImSDKPlugin.v2TIMManager
        .getGroupManager()
        .getGroupAttributes(
          groupID: groupId,
          keys: const [CallUIExtension.groupCallAttributeKey],
        )
        .timeout(const Duration(seconds: 5));
    if (result.code != 0) return null;
    return CallUIExtension.hasActiveGroupCall(groupId, result.data);
  } on Object {
    return null;
  }
}

/// 腾讯群属性中的有效通话快照，供占用判断及加入横幅使用。
final class GroupCallBannerData {
  const GroupCallBannerData(
      {required this.callId,
      required this.mediaType,
      required this.userIds,
      this.confirmedDeparture});

  /// 同场名单确认的离场只对该账号本轮跨端接听有效，不写入聊天记录。
  final ({String account, int revision})? confirmedDeparture;

  /// 腾讯维护的场次标识，不允许用 roomId 或群 ID 代替。
  final String callId;

  /// 已验证为语音或视频的媒体类型。
  final CallMediaType mediaType;

  /// 群属性中的参与者顺序；去重后至少两人才展示仍可加入的场次。
  final List<String> userIds;

  /// 使用当前聊天的设备状态和同场历史参会事实创建横幅。
  JoinInGroupCallWidget banner(String groupId,
          ValueListenable<CallMessageDeviceState>? deviceState,
          {String? previousParticipantId}) =>
      JoinInGroupCallWidget(
          userIDs: userIds,
          mediaType: mediaType,
          groupId: groupId,
          callId: callId,
          confirmedDeparture: confirmedDeparture,
          deviceState: deviceState,
          previousParticipantId: previousParticipantId);
}

/// 解析腾讯维护的群通话属性，并为有效场次构建加入横幅。
abstract final class CallUIExtension {
  /// 腾讯用于保存当前群通话快照的群属性键。
  static const groupCallAttributeKey = 'inner_attr_kit_info';

  /// 属性缺失、过期为单人或结构非法时隐藏横幅，不留下可点击的无效入口。
  static Widget getJoinInGroupCallWidget(
      String groupId, Map<String, String>? groupAttributes,
      {ValueListenable<CallMessageDeviceState>? deviceState}) {
    final data = parseGroupCallData(groupAttributes);
    if (groupId.trim().isEmpty || data == null) return const SizedBox.shrink();
    return data.banner(groupId, deviceState);
  }

  /// 群属性确认在场名单；同场参会记录确认重入资格，本机快照补充早期来电。
  static JoinInGroupCallWidget? bannerForGroup(
    String groupId,
    GroupCallBannerData? attributes,
    ValueListenable<CallMessageDeviceState>? deviceState, {
    String? previousParticipantId,
  }) {
    final local = deviceState?.value.localGroupBanner;
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    // 群属性滞后在上场时，优先使用当前账号同群的本机场次。
    if (local != null &&
        local.accountId == account &&
        local.groupId == groupId &&
        local.callId != attributes?.callId) {
      return JoinInGroupCallWidget(
        userIDs: [local.callerId],
        mediaType: local.mediaType,
        groupId: groupId,
        callId: local.callId,
        deviceState: deviceState,
      );
    }
    return attributes?.banner(groupId, deviceState,
        previousParticipantId: previousParticipantId);
  }

  /// 判断本群是否已有有效场次，兼容只提供房间号的旧版群属性。
  static bool hasActiveGroupCall(
      String groupId, Map<String, String>? attributes) {
    final call = _readCallAttributes(attributes);
    if (call == null) return false;
    final reportedGroup = call.fields['group_id'];
    if (reportedGroup != null &&
        reportedGroup != '' &&
        reportedGroup != groupId) {
      return false;
    }
    // 占用只需确认场次和成员；缺少媒体类型的场次仍占用，但不能用来展示加入横幅。
    return _readId(call.fields['call_id']) != null ||
        switch (call.fields['room_id']) {
          int id => id > 0,
          String id => id != '0' && _readId(id) != null,
          _ => false,
        };
  }

  /// 旧入口不保留前次快照，不可解析时直接隐藏。
  static GroupCallBannerData? parseGroupCallData(
          Map<String, String>? attributes) =>
      readBanner(attributes).data;

  /// 区分明确结束与异常回包，跨群或畸形数据不能证明成员离场。
  static ({bool valid, GroupCallBannerData? data}) readBanner(
      Map<String, String>? attributes,
      {String? groupId}) {
    const ended = (valid: true, data: null);
    const invalid = (valid: false, data: null);
    if (attributes?[groupCallAttributeKey]?.isNotEmpty != true) return ended;
    final call = _readCallAttributes(attributes, allowSmallRoster: true);
    if (call == null) return invalid;
    final group = call.fields['group_id'];
    if (groupId != null && group != null && group != '' && group != groupId) {
      return invalid;
    }
    if (call.userIds.length < 2) return ended;
    final callId = _readId(call.fields['call_id']);
    final mediaType = switch (call.fields['call_media_type']) {
      'audio' => CallMediaType.audio,
      'video' => CallMediaType.video,
      _ => null,
    };
    if (callId == null || mediaType == null) return invalid;
    return (
      valid: true,
      data: GroupCallBannerData(
          callId: callId, mediaType: mediaType, userIds: call.userIds)
    );
  }

  /// 解析第三方动态群属性，校验业务类型及去重后的有效成员。
  ///
  /// 该载荷由腾讯维护且不属于项目 DTO，必须手工校验动态 JSON 边界。
  static ({Map<String, dynamic> fields, List<String> userIds})?
      _readCallAttributes(Map<String, String>? attributes,
          {bool allowSmallRoster = false}) {
    final raw = attributes?[groupCallAttributeKey];
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['business_type'] != 'callkit') {
        return null;
      }
      final users = decoded['user_list'];
      if (users is! List) return null;
      // 不把数字或对象转成用户 ID；重复条目不增加人数。
      final ids = <String>{};
      for (final entry in users) {
        if (entry is! Map<String, dynamic>) return null;
        final id = _readId(entry['userid']);
        if (id == null) return null;
        ids.add(id);
      }
      if (!allowSmallRoster && ids.length < 2) return null;
      return (fields: decoded, userIds: List.unmodifiable(ids));
    } on FormatException {
      return null;
    }
  }

  /// 第三方通话 ID 和用户 ID 都应是无首尾空格的非空字符串。
  static String? _readId(Object? value) =>
      value is String && value.isNotEmpty && value == value.trim() ? value : null;
}
