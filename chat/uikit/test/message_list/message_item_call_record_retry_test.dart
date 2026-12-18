import 'dart:convert';

import 'package:app_api/app_api_models.dart'
    show GroupCallRecordData, GroupCallRecordOutcome;
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/call_message_widget.dart';
import 'package:tencent_chat_uikit/src/widgets/message_send_failure_icon.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

void main() {
  late V2TIMManager original;
  late _Sdk sdk;
  UserProfile? originalProfile;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    original = TencentImSDKPlugin.v2TIMManager;
    originalProfile = LoginStore.shared.loginState.loginUserInfo;
    sdk = _Sdk();
    TencentImSDKPlugin.v2TIMManager = sdk;
    // 使用公开资料入口给展示层提供当前账号，所有 SDK 调用由替身接管。
    await LoginStore.shared
        .setSelfInfo(userInfo: UserProfile(userID: 'callee'));
  });
  tearDown(() async {
    // 仅恢复测试前展示账号；logout 的版本日志会初始化真实 TRTC，不属于 Widget 回归。
    await LoginStore.shared
        .setSelfInfo(userInfo: originalProfile ?? UserProfile(userID: ''));
    TencentImSDKPlugin.v2TIMManager = original;
  });

  /// 可从离线窗口验证头像入口，不依赖 SDK 异步拉取会话资料。
  Future<void> mount(WidgetTester tester, MessageInfo message,
          {String alignment = 'two-sided',
          bool merged = false,
          bool offline = false,
          void Function(String, bool)? onCall,
          void Function(BuildContext, String)? onAvatarTap}) =>
      tester.pumpWidget(MaterialApp(
        builder: AppDialog.init(),
        navigatorObservers: [AppDialog.observer],
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
          body: MessageItem(
            message: message,
            conversationID: message.conversationType == ConversationType.group
                ? 'group_${message.to}'
                : 'c2c_caller',
            isGroup: message.conversationType == ConversationType.group,
            onCallMessageClick: onCall,
            messageListStore: offline ? null : _ListStore(),
            isHighlighted: false,
            isInMergedDetailView: merged,
            config: ChatMessageListConfig(
                alignment: alignment,
                enableReadReceipt: false,
                isShowRightAvatar: onAvatarTap != null,
                onDirectSenderAvatarTap: onAvatarTap),
          ),
        ),
      ));

  testWidgets('单聊拒绝信令头像和名片都跟随气泡代表的人', (tester) async {
    for (final caller in ['caller', 'callee']) {
      final sentBySelf = caller == 'caller';
      final opened = <String>[];
      final message = MessageInfo(
          msgID: 'reject-$caller',
          from: MessageSenderInfo(
              userID: sentBySelf ? 'callee' : 'caller', nickname: '信令发送者'),
          to: 'caller',
          conversationType: ConversationType.c2c,
          isSentBySelf: sentBySelf,
          status: MessageStatus.sendSuccess,
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(
              customData: jsonEncode({
            'groupID': '',
            'actionType': 4,
            'data': jsonEncode({
              'businessID': 'rtc_call',
              'call_type': 1,
              'data': {'cmd': 'audioCall', 'inviter': caller},
            }),
          })));
      await mount(tester, message,
          offline: true, onAvatarTap: (_, userId) => opened.add(userId));
      expect(tester.widget<MessageBubble>(find.byType(MessageBubble)).isSelf,
          !sentBySelf);
      final avatar =
          find.bySemanticsIdentifier('tim.message.avatar.${message.msgID}');
      await tester.tap(avatar);
      expect(opened, [caller]);
      expect(tester.widget<Avatar>(find.byType(Avatar)).userID, caller);
      expect(tester.widget<AppUserAvatar>(find.byType(AppUserAvatar)).name,
          caller);
      // 历史单聊拒接使用腾讯原始信令，实际发送方可能与气泡方向相反。
      message.status = MessageStatus.sendFail;
      await mount(tester, message, offline: true);
      expect(find.byType(CallMessageWidget), findsOneWidget);
      expect(find.byType(MessageSendFailureIcon), findsNothing);
    }
  });

  testWidgets('被叫上报失败时三个布局都保留来电头像和回拨，隐藏叹号和重发入口', (tester) async {
    final message = _report();
    final calls = <(String, bool)>[];
    for (final alignment in ['two-sided', 'left', 'right']) {
      await mount(tester, message,
          alignment: alignment,
          onCall: (peer, video) => calls.add((peer, video)));
      expect(tester.widget<MessageBubble>(find.byType(MessageBubble)).isSelf,
          isFalse);
      expect(tester.widget<Avatar>(find.byType(Avatar)).userID, 'caller');
      expect(find.byType(MessageSendFailureIcon), findsNothing);
      expect(
          find.bySemanticsIdentifier('tim.message.retry.record'), findsNothing);
      expect(message.status, MessageStatus.sendFail);
      expect(message.from.userID, 'callee');
      expect(message.isSentBySelf, isTrue);
    }
    await tester.tap(find.byType(CallMessageWidget));
    await tester.pumpAndSettle();
    expect(calls, [('caller', false)]);
    expect(sdk.unexpectedCalls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('群视频通话报告和离线历史保留气泡，不显示失败叹号', (tester) async {
    final report = _report(groupId: 'room', mediaType: 'video');
    for (final offline in [false, true]) {
      await mount(tester, report, offline: offline);
      expect(find.byType(CallMessageWidget), findsOneWidget);
      expect(find.byIcon(AppIcons.cameraOn), findsOneWidget);
      expect(find.byType(MessageSendFailureIcon), findsNothing);
      expect(
          find.bySemanticsIdentifier('tim.message.retry.record'), findsNothing);
    }
    // 被拦截的群通话记录仍由可见性规则过滤，不能因隐藏叹号而露出正文。
    await mount(
        tester, _report(groupId: 'room', status: MessageStatus.violation));
    expect(find.byType(CallMessageWidget), findsNothing);
  });

  testWidgets('普通消息重发确认期间失去发送所有权不能删除或重发', (tester) async {
    final message = MessageInfo(
        msgID: 'text',
        isSentBySelf: true,
        from: MessageSenderInfo(userID: 'callee'),
        to: 'caller',
        messageType: MessageType.text,
        status: MessageStatus.sendFail,
        messagePayload: TextMessagePayload(text: '普通消息'));
    await mount(tester, message);
    expect(find.byType(MessageSendFailureIcon), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('tim.message.retry.text'));
    await tester.pumpAndSettle();
    message.isSentBySelf = false;
    await tester
        .tap(find.bySemanticsIdentifier('tim.message.retry.confirm.confirm'));
    await tester.pumpAndSettle();
    expect(sdk.unexpectedCalls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('远端通话报告不因气泡方向变化获得重发入口', (tester) async {
    for (final alignment in ['two-sided', 'left', 'right']) {
      await mount(tester, _report(own: false), alignment: alignment);
      expect(
          find.bySemanticsIdentifier('tim.message.retry.record'), findsNothing);
    }
    // 主叫查看被叫报告时气泡在右侧，右侧不能被误认为拥有发送权限。
    await LoginStore.shared
        .setSelfInfo(userInfo: UserProfile(userID: 'caller'));
    final fromCallee = _report()..isSentBySelf = false;
    await mount(tester, fromCallee);
    expect(tester.widget<MessageBubble>(find.byType(MessageBubble)).isSelf,
        isTrue);
    expect(
        find.bySemanticsIdentifier('tim.message.retry.record'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('被叫本人发送中显示进度，合并只读记录和普通远端消息不显示发送操作', (tester) async {
    await mount(tester, _report(status: MessageStatus.sending));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await mount(tester, _report(), merged: true);
    expect(
        find.bySemanticsIdentifier('tim.message.retry.record'), findsNothing);
    for (final own in [true, false]) {
      final text = MessageInfo(
          msgID: 'text',
          isSentBySelf: own,
          from: MessageSenderInfo(userID: own ? 'callee' : 'caller'),
          to: own ? 'caller' : 'callee',
          messageType: MessageType.text,
          status: MessageStatus.sendFail,
          messagePayload: TextMessagePayload(text: '普通消息'));
      await mount(tester, text);
      expect(find.bySemanticsIdentifier('tim.message.retry.text'),
          own ? findsOneWidget : findsNothing);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('群通话结果标题沿用群名称策略，缺少群策略时保留原发起人名称', (tester) async {
    final report = _report(groupId: 'room', status: MessageStatus.sendSuccess);
    for (final (label, expected) in [('发起人昵称', '发起人昵称'), (null, '发起人')]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageItem(
            message: report,
            conversationID: 'group_room',
            isGroup: true,
            isHighlighted: false,
            messageListStore: null,
            config: ChatMessageListConfig(
              alignment: AppBuilder.MESSAGE_ALIGNMENT_TWO_SIDED,
              isShowLeftNickname: true,
              groupSenderNameBuilder: label == null ? null : (_, __) => label,
            ),
          ),
        ),
      ));
      expect(find.text(expected), findsOneWidget);
    }
  });
}

MessageInfo _report(
    {bool own = true,
    String groupId = '',
    String mediaType = 'audio',
    MessageStatus status = MessageStatus.sendFail}) {
  final record = GroupCallRecordData(
      callId: 'call',
      groupId: groupId,
      callerId: 'caller',
      callerName: '发起人',
      calleeId: groupId.isEmpty ? 'callee' : '',
      reporterId: own ? 'callee' : 'caller',
      participantIds: const ['caller', 'callee'],
      mediaType: mediaType,
      outcome: GroupCallRecordOutcome.completed,
      durationSeconds: 12,
      endedAtMs: 1000,
      revision: 1);
  return MessageInfo(
      msgID: 'record',
      status: status,
      from: MessageSenderInfo(userID: record.reporterId),
      to: groupId.isEmpty ? (own ? 'caller' : 'callee') : groupId,
      isSentBySelf: own,
      conversationType:
          groupId.isEmpty ? ConversationType.c2c : ConversationType.group,
      messageType: MessageType.custom,
      messagePayload:
          CustomMessagePayload(customData: jsonEncode(record.toJson())));
}

class _ListStore extends Fake implements MessageListStore {}

/// 仅提供显示账号；任何消息删除或发送调用都会被记录，不接触真实 IM。
class _Sdk extends Fake implements V2TIMManager {
  final List<Symbol> unexpectedCalls = [];
  @override
  Future<V2TimCallback> setSelfInfo(
          {required V2TimUserFullInfo userFullInfo}) async =>
      V2TimCallback(code: 0, desc: '');
  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpectedCalls.add(invocation.memberName);
    return super.noSuchMethod(invocation);
  }
}
