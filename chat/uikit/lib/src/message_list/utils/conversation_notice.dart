import 'dart:convert';

import 'package:app_api/app_api_models.dart' show readNullableStringValue;
import 'package:atomic_x_core/atomicxcore.dart';

/// 统一系统通知，为聊天正文和会话摘要保留事件身份与姓名。
final class ConversationNotice {
  const ConversationNotice._(
      this.eventId, this.type, this.occurredAt, this._data);

  /// 按会话去重的标识，只有原始载荷或 SDK 消息 ID 可用时才设置。
  final String eventId;

  /// 已验证的事件类型，用于选择后端通知文案。
  final String type;

  /// 群描述的修改和清空共用同一个事件类型。
  static const _descriptionChanged = 'group.description_changed';

  /// 识别仍可能出现在历史消息和旧缓存中的后端群描述提示。
  bool get isGroupDescriptionChange => type == _descriptionChanged;

  /// 由建群事件生成行内姓名与文案，发起人和受邀人均保留姓名快照。
  List<({String text, String? userId})> groupCreationParts() {
    if (type != 'group.created') return const [];
    ({String text, String? userId}) person(Map user) {
      final id = user['userId'] as String;
      return (
        text: user['nameSnapshot'] as String,
        userId: id,
      );
    }

    final operator = person(_data['operator'] as Map);
    // 同一人只展示一次，建群发起人不计入邀请名单。
    final seen = {operator.userId};
    final invited = (_data['initialMembers'] as List)
        .cast<Map>()
        .where((member) => seen.add(member['userId'] as String))
        .map(person)
        .toList();
    if (invited.isEmpty) {
      return [operator, (text: ' 创建了群聊', userId: null)];
    }
    return [
      operator,
      (text: ' 发起群聊，并邀请 ', userId: null),
      for (final (index, member) in invited.indexed) ...[
        if (index > 0) (text: '、', userId: null),
        member,
      ],
      (text: ' 加入此群', userId: null),
    ];
  }

  /// 退群和移出事件共用成员通知的渲染与摘要。
  bool get isGroupDeparture =>
      type == 'group.member_left' || type == 'group.members_removed';

  /// 邀请通知沿用成员变动样式，受众仍由该消息的投递范围决定。
  bool get isGroupInvitation => type == 'group.members_invited';

  /// 手机号查看通知使用独立载荷，名片目标来自载荷中的用户 ID。
  bool get isPhoneView => type == _viewPhoneBusinessId;

  /// PC 抖一抖提示自带两人的姓名，不需要额外添加摘要发送人。
  bool get isWindowShake => type == _windowShakeBusinessId;

  /// 从后端置顶通知读取已校验的操作人身份和姓名快照。
  ({String userId, String name, String actionText})? get stickyNotice {
    final actionText = switch (type) {
      'message.pinned' => '置顶了内容',
      'message.unpinned' => '移除了置顶内容',
      _ => null,
    };
    if (actionText == null) return null;
    final operator = _data['operator'] as Map;
    return (
      userId: operator['userId'] as String,
      name: operator['nameSnapshot'] as String,
      actionText: actionText,
    );
  }

  /// 返回姓名和正文片段，历史通知缺少人员 ID 时仍展示原有姓名。
  List<({String text, String? userId})> phoneViewParts() {
    if (!isPhoneView) return const [];
    return [
      (
        text: _data['operatorName'] as String,
        userId: _data['operatorUserId'] as String?,
      ),
      (text: ' 查看了 ', userId: null),
      (
        text: _data['targetName'] as String,
        userId: _data['targetUserId'] as String?,
      ),
      (text: ' 的手机号', userId: null),
    ];
  }

  /// 记录欢迎事件的加入者，供会话摘要区分本人和其他成员。
  String? get groupWelcomeMemberId => type == _groupWelcome
      ? (_data['member'] as Map)['userId'] as String
      : null;

  /// 聊天正文使用事件中的群名快照，并在欢迎行内强调群名。
  ({String prefix, String groupName, String suffix})? get groupWelcomeParts {
    if (type != _groupWelcome) return null;
    return (
      prefix: '欢迎加入 ',
      groupName: (_data['group'] as Map)['nameSnapshot'] as String,
      suffix: ' 群组',
    );
  }

  /// 新成员入群后的欢迎通知类型。
  static const _groupWelcome = 'group.welcome';

  /// 区分管理员任免事件，当前展示范围取决于 IM 实际投递。
  bool get isGroupAdminChange => type == _adminAdded || type == _adminRemoved;

  /// 设置群管理员的自定义通知类型。
  static const _adminAdded = 'group.add_manager';

  /// 撤销群管理员的自定义通知类型。
  static const _adminRemoved = 'group.remove_manager';

  /// 返回成员变动的姓名快照和名片身份，正文与摘要共用同一称呼。
  List<({String text, String? userId})> groupMemberParts() {
    ({String text, String? userId}) person(Map user) => (
          text: user['nameSnapshot'] as String,
          userId: user['userId'] as String
        );
    if (type == 'group.member_left') {
      return [
        person(_data['member'] as Map),
        (text: ' 退出了群组', userId: null),
      ];
    }
    final ending = switch (type) {
      'group.members_invited' => ' 加入了群组',
      'group.members_removed' => ' 移出了群组',
      _adminAdded => ' 添加为群管理员',
      _adminRemoved => ' 从群管理员中移除',
      _ => null,
    };
    if (ending == null) return const [];
    // 操作人已在句首展示，避免同一用户在行内出现重复名片入口。
    final seen = <Object?>{(_data['operator'] as Map)['userId']};
    final people = (_data['members'] as List)
        .cast<Map>()
        .where((member) => seen.add(member['userId']))
        .toList();
    return [
      person(_data['operator'] as Map),
      (text: isGroupInvitation ? ' 邀请 ' : ' 将 ', userId: null),
      for (var index = 0; index < people.length; index++) ...[
        if (index > 0) (text: '、', userId: null),
        person(people[index]),
      ],
      (text: ending, userId: null),
    ];
  }

  /// 从后端描述变更提取操作人及姓名快照，供通知格式化使用。
  ({String id, String name})? descriptionOperator() {
    if (!isGroupDescriptionChange) return null;
    final operator = _data['operator'] as Map;
    return (
      id: operator['userId'] as String,
      name: operator['nameSnapshot'] as String,
    );
  }

  /// 后端事件时间或 SDK 消息时间；独立自定义协议缺少 SDK 消息时间时为空。
  final DateTime? occurredAt;

  /// 撤回由原消息状态展示，独立的协议记录不进入会话正文或摘要。
  bool get usesOriginalMessage => type == 'message.recalled';

  /// 已按事件类型校验的载荷，姓名使用发送时的快照。
  final Map<String, dynamic> _data;

  /// 自定义元素中标识 OA 系统提示的业务字段值。
  static const businessId = 'oa_system_notice';

  /// 按业务标识识别所有 OA 系统通知，包括当前版本尚未渲染的事件类型。
  static bool isOaSystemNotice(String? data) {
    if (data == null || !data.trimLeft().startsWith('{')) return false;
    return ChatUtil.jsonData2Dictionary(data)?['businessID'] == businessId;
  }

  /// 手机号查看使用独立业务标识，载荷提供两人的用户 ID 和展示名。
  static const _viewPhoneBusinessId = 'oa_view_phone';

  /// PC 自定义元素使用此业务标识投递抖一抖提示。
  static const _windowShakeBusinessId = 'oa_window_shake';

  /// 已由 OA 建群通知替代的旧格式，聊天正文和会话摘要均不再展示。
  static const legacyGroupCreationBusinessId = 'group_create';

  /// 聊天历史、实时反馈和会话摘要共用隐藏规则，旧提示不会占据末条消息。
  static bool hidesMessage(
    MessageInfo message, {
    bool inChatWindow = false,
  }) {
    final payload = message.messagePayload;
    if (payload is CustomMessagePayload &&
        payload.customData.trimLeft().startsWith('{')) {
      final data = ChatUtil.jsonData2Dictionary(payload.customData);
      final protocol = data?['businessID'];
      if (protocol != businessId) {
        return protocol == legacyGroupCreationBusinessId;
      }
      // 后端描述变更与 SDK 原生提示都不进入聊天正文和会话摘要。
      if (data?['type'] == _descriptionChanged) {
        return true;
      }
      // 未识别的群系统事件暂不展示；避免系统投递账号被绘制成普通群聊气泡。
      return message.conversationType == ConversationType.group &&
          tryParse(payload.customData) == null;
    }
    return hidesNativeMessage(message, inChatWindow: inChatWindow);
  }

  /// 这些原生提示已有后端通知，混合消息仍保留未迁移的部分。
  static bool isBackendOwnedTip(GroupTipsInfo tip) =>
      tip is InviteToGroup ||
      tip is JoinGroup ||
      tip is QuitGroup ||
      tip is KickedFromGroup ||
      tip is SetGroupAdmin ||
      tip is CancelGroupAdmin ||
      tip is PinGroupMessage ||
      tip is UnpinGroupMessage;

  /// 仅隐藏描述变更和已由后端接管的原生事件，混合提示保留其他变更。
  static bool isHiddenInConversationTip(GroupTipsInfo tip) =>
      tip is ChangeGroupIntroduction || isBackendOwnedTip(tip);

  /// 头像变更只在会话摘要中展示，聊天窗口同时应用摘要的过滤规则。
  static bool isHiddenInChatWindowTip(GroupTipsInfo tip) =>
      tip is ChangeGroupAvatar || isHiddenInConversationTip(tip);

  /// 混合提示中只要还有可见事件，就保留该消息供对应界面展示。
  static bool hidesNativeMessage(
    MessageInfo message, {
    bool inChatWindow = false,
  }) {
    if (message.status == MessageStatus.revoked) return false;
    final payload = message.messagePayload;
    if (payload is! TipsMessagePayload) return false;
    final tips = payload.groupTips;
    return tips != null &&
        tips.isNotEmpty &&
        tips.every(
          inChatWindow ? isHiddenInChatWindowTip : isHiddenInConversationTip,
        );
  }

  /// 过滤聊天窗口隐藏的提示，同一事件保留最早收到的可见通知，缺少标识时各自保留。
  static List<MessageInfo> visibleMessages(List<MessageInfo> messages) {
    final seen = <String>{};
    final visible = <MessageInfo>[];
    for (final message in messages.reversed) {
      if (hidesMessage(message, inChatWindow: true)) continue;
      final notice = fromMessage(message);
      if (notice == null ||
          (!notice.usesOriginalMessage &&
              (notice.eventId.isEmpty || seen.add(notice.eventId)))) {
        visible.add(message);
      }
    }
    return visible.reversed.toList();
  }

  /// 聊天历史和实时消息均从自定义元素正文解析，独立业务协议补充 SDK 元数据。
  static ConversationNotice? fromMessage(MessageInfo message) {
    if (message.status == MessageStatus.revoked ||
        message.status == MessageStatus.deleted) {
      return null;
    }
    final payload = message.messagePayload;
    return payload is CustomMessagePayload
        ? _tryParse(payload.customData, message)
        : null;
  }

  /// 只识别当前版本和字段完整的已知类型，其他数据交还通用消息渲染。
  static ConversationNotice? tryParse(String? raw) => _tryParse(raw, null);

  /// 各通知协议独立校验载荷，独立业务协议从 SDK 补充投递信息。
  static ConversationNotice? _tryParse(String? raw, MessageInfo? message) {
    if (raw == null || !raw.trimLeft().startsWith('{')) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] is! int ||
        decoded['version'] != 1) {
      return null;
    }
    final protocol = decoded['businessID'];
    if (protocol == _viewPhoneBusinessId) {
      return _parseViewPhone(decoded['payload'], message);
    }
    if (protocol == _windowShakeBusinessId) {
      final payload = decoded['payload'];
      if (payload is! Map<String, dynamic>) return null;
      final sender = payload['senderName'];
      final target = payload['targetName'];
      if (sender is! String || target is! String) return null;
      if (sender.trim().isEmpty || target.trim().isEmpty) return null;
      // PC 旧消息可能没有用户标识，仍保留两边的姓名快照。
      return _fromSdkMessage(_windowShakeBusinessId, message, {
        'senderName': sender.trim(),
        'targetName': target.trim(),
        'senderId': _readOptionalUserId(payload['senderId']),
        'targetId': _readOptionalUserId(payload['targetId']),
      });
    }
    if (protocol != businessId) return null;

    final id = decoded['eventId'];
    final type = decoded['type'];
    final time = decoded['occurredAt'];
    final data = decoded['data'];
    // 要求显式时区，避免同一事件在设备本地时区被解析为不同时间。
    if (!_nonEmpty(id) ||
        type is! String ||
        time is! String ||
        !RegExp(r'(?:Z|[+-]\d{2}:\d{2})$').hasMatch(time) ||
        data is! Map<String, dynamic>) {
      return null;
    }
    final occurredAt = DateTime.tryParse(time);
    if (occurredAt == null) return null;
    final member = data['member'];
    final valid = switch (type) {
      'message.recalled' ||
      'message.pinned' ||
      'message.unpinned' =>
        _person(data['operator']) && _nonEmpty(data['messageId']),
      'member.phone_viewed' =>
        _person(data['viewer']) && _person(data['target']),
      'group.created' => _person(data['operator']) &&
          _named(data['group'], 'groupId') &&
          _members(data['initialMembers'], allowEmpty: true),
      'group.members_invited' ||
      'group.members_removed' ||
      _adminAdded ||
      _adminRemoved =>
        _person(data['operator']) && _members(data['members']),
      'group.members_joined' => _members(data['members']),
      'group.member_left' => _person(member),
      // 欢迎语只显示群名，兼容服务端仅提供成员 ID 的载荷。
      _groupWelcome => _named(data['group'], 'groupId') &&
          member is Map &&
          _nonEmpty(member['userId']),
      _descriptionChanged =>
        _person(data['operator']) && data['newDescription'] is String,
      _ => false,
    };
    return valid
        ? ConversationNotice._(id as String, type, occurredAt, data)
        : null;
  }

  /// 仅从载荷读取名片身份，通知顺序和唯一性仍来自 SDK 消息。
  static ConversationNotice? _parseViewPhone(
      Object? payload, MessageInfo? message) {
    if (payload is! Map<String, dynamic>) return null;
    final operatorName = payload['operatorName'];
    final targetName = payload['targetName'];
    if (!_nonEmpty(operatorName) || !_nonEmpty(targetName)) return null;
    final operatorUserId = _readOptionalUserId(payload['operatorUserId']);
    final targetUserId = _readOptionalUserId(payload['targetUserId']);
    return _fromSdkMessage(_viewPhoneBusinessId, message, {
      'operatorName': operatorName,
      'targetName': targetName,
      // 旧通知没有人员 ID，无法定位的姓名仍保留为普通文本。
      if (_nonEmpty(operatorUserId)) 'operatorUserId': operatorUserId,
      if (_nonEmpty(targetUserId)) 'targetUserId': targetUserId,
    });
  }

  /// 使用已验证的独立业务载荷，消息去重和排序仍沿用 SDK 元数据。
  static ConversationNotice _fromSdkMessage(
      String type, MessageInfo? message, Map<String, dynamic> data) {
    final messageId = message?.msgID ?? '';
    final timestamp = message?.timestamp;
    return ConversationNotice._(
      messageId.isEmpty ? '' : '$type:$messageId',
      type,
      timestamp == null || timestamp <= 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(timestamp * 1000, isUtc: true),
      data,
    );
  }

  /// 兼容服务端的 JSON 整数和字符串 ID，超出这两种类型的值只展示姓名。
  static String? _readOptionalUserId(Object? value) =>
      value is int || value is String ? readNullableStringValue(value) : null;

  static bool _nonEmpty(Object? value) =>
      value is String && value.trim().isNotEmpty;

  static bool _named(Object? value, String idKey) =>
      value is Map &&
      _nonEmpty(value[idKey]) &&
      _nonEmpty(value['nameSnapshot']);

  static bool _person(Object? value) => _named(value, 'userId');

  static bool _members(Object? value, {bool allowEmpty = false}) =>
      value is List && (allowEmpty || value.isNotEmpty) && value.every(_person);

  /// 腾讯 IM 原生提示与后端通知共用描述更新和清空文案。
  static String groupDescriptionText(String operator, String description) =>
      description.isEmpty
          ? '$operator 清空了群描述'
          : '$operator 更新了群描述：$description';

  /// 按身份替换可识别的人名。旧消息缺少身份时沿用发送时的快照。
  String textFor(
    String? viewerId, {
    String Function(String userId, String snapshot)? displayName,
  }) {
    if (stickyNotice case final sticky?) {
      return '${sticky.name} ${sticky.actionText}';
    }
    final welcome = groupWelcomeParts;
    if (welcome != null) {
      return '${welcome.prefix}${welcome.groupName}${welcome.suffix}';
    }

    // 原有本人称呼优先于成员名称规则，后者只解析需要显示姓名的人物。
    final useViewerAlias =
        type == 'message.recalled' || type == 'member.phone_viewed';
    String resolve(String? userId, String snapshot) =>
        userId != null && userId.isNotEmpty
            ? displayName?.call(userId, snapshot) ?? snapshot
            : snapshot;
    String name(Map user) => useViewerAlias && user['userId'] == viewerId
        ? '你'
        : resolve(user['userId'] as String, user['nameSnapshot'] as String);
    String person(String key) => name(_data[key] as Map);
    String joinParts(List<({String text, String? userId})> parts) =>
        parts.map((part) => resolve(part.userId, part.text)).join();
    String people(String key) {
      final seen = <Object?>{};
      return (_data[key] as List)
          .cast<Map>()
          .where((user) => seen.add(user['userId']))
          .map(name)
          .join('、');
    }

    // 保留各协议的正文和标点，只对能定位用户的姓名片段应用规则。
    return switch (type) {
      'message.recalled' => '${person('operator')}撤回了一条消息',
      _viewPhoneBusinessId => joinParts(phoneViewParts()),
      _windowShakeBusinessId =>
        '${resolve(_data['senderId'] as String?, _data['senderName'] as String)} 抖了 '
        '${resolve(_data['targetId'] as String?, _data['targetName'] as String)} 一下',
      'member.phone_viewed' => '${person('viewer')}查看了${person('target')}的手机号',
      'group.created' => joinParts(groupCreationParts()),
      'group.members_invited' =>
        '${person('operator')} 邀请 ${people('members')} 加入了群组',
      'group.members_joined' => '${people('members')} 加入了群组',
      'group.member_left' => '${person('member')} 退出了群组',
      'group.members_removed' =>
        '${person('operator')} 将 ${people('members')} 移出了群组',
      _adminAdded ||
      _adminRemoved =>
        joinParts(groupMemberParts()),
      _descriptionChanged => groupDescriptionText(
          descriptionOperator()!.name,
          _data['newDescription'] as String,
        ),
      _ => '',
    };
  }
}
