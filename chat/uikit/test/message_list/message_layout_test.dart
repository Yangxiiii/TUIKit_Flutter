import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:atomic_x_core/impl/message/message_action_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_list_store_impl.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart'
    show TUICallEngine, TUICallObserver;
import 'package:tencent_chat_uikit/src/image_viewer/image_viewer.dart';
import 'package:tencent_chat_uikit/src/image_viewer/image_viewer_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/join_in_group_call_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_bubble.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_viewport_anchor.dart'
    show MessageViewportAnchor;
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart'
    show RichTextBlock;
import 'package:app_core/app_core.dart';
import 'package:flutter/foundation.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_action_sheet.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_actions_scope.dart';
import 'package:tencent_chat_uikit/src/message_input/mention/mention_text_editing_controller.dart';
import 'package:tencent_chat_uikit/src/message_input/pending_rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/message_edit_composer.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/quote_preview_bar.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/rich_content_editor_sheet.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimAdvancedMsgListener.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimConversationListener.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimGroupListener.dart';
import 'package:tencent_cloud_chat_sdk/enum/group_change_info_type.dart';
import 'package:tencent_cloud_chat_sdk/enum/group_tips_elem_type.dart';
import 'package:tencent_cloud_chat_sdk/enum/history_msg_get_type_enum.dart';
import 'package:tencent_cloud_chat_sdk/enum/image_types.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_message_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_conversation_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_friendship_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_group_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_conversation.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_conversation_result.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_group_info_result.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_group_at_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_group_change_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_group_member_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_group_tips_elem.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_group_member_full_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_msg_create_info_result.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message_receipt.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_image.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_custom_elem.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_image_elem.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message_online_url.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_text_elem.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_merger_elem.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/merged_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/merged_message_detail_page.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message_reaction_result.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message_reaction.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_overlay_avoider.dart';
import 'package:tencent_chat_uikit/src/third_party/visibility_detector/visibility_detector.dart';
import 'package:tencent_chat_uikit/src/third_party/scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/text_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/file_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/video_message_widget.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/extended_text.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/rendering/paragraph.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart'
    show ExtendedEditableText, ExtendedTextField;

void main() {
  for (final (caller, video) in [
    (true, false),
    (true, true),
    (false, false),
    (false, true),
  ]) {
    testWidgets('振铃气泡沿用同侧消息列并按发起时刻排列（主叫=$caller，视频=$video）', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/history');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      final device = ValueNotifier(const CallMessageDeviceState());
      addTearDown(device.dispose);
      final history = sdk.messages.historyGate =
          Completer<V2TimValueCallback<List<V2TimMessage>>>();
      final windowMessages = <MessageInfo>[];
      MultiSelectState? selection;
      final redials = <(String, bool)>[];
      await tester.pumpWidget(MaterialApp(
        home: AppUserAvatarScope(
          accountId: 'me',
          requestUsers: null,
          child: Scaffold(
            body: Column(children: [
              MessageList(
                conversationID: 'c2c_history_visual',
                startAtLatest: true,
                config: ChatMessageListConfig(
                  callMessageDeviceState: device,
                  isShowRightAvatar: true,
                ),
                onMessagesChanged: windowMessages.addAll,
                onMultiSelectStateChanged: (value) => selection = value,
                onCallMessageClick: (peer, video) => redials.add((peer, video)),
              ),
            ]),
          ),
        ),
      ));
      final bubble = find.bySemanticsIdentifier('tim.message.call.ringing');
      expect(bubble, findsNothing);
      device.value = CallMessageDeviceState(directRinging: (
        accountId: 'me',
        peerId: 'history_visual',
        callId: caller ? '' : 'sdk-call',
        isCaller: caller,
        isVideo: video,
        startedAtSeconds: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ));
      // IM 历史尚未返回，无任何发起信令也应按本机 SDK 状态显示。
      await tester.pump();
      expect(bubble, findsOneWidget);
      expect(find.text('发起通话'), findsOneWidget);
      expect(find.byIcon(video ? AppIcons.cameraOn : AppIcons.phone3),
          findsOneWidget);
      final midpoint = tester.getCenter(find.byType(MessageList)).dx;
      expect(tester.getCenter(bubble).dx,
          caller ? greaterThan(midpoint) : lessThan(midpoint));
      final startedAt = device.value.directRinging!.startedAtSeconds;
      history.complete(V2TimValueCallback<List<V2TimMessage>>(
        code: 0,
        desc: '',
        data: [
          _Message('history-31',
              timestampOverride: startedAt - 1, isSelfOverride: caller),
        ],
      ));
      await tester.pumpAndSettle();
      expect(bubble, findsOneWidget);
      sdk.messages.listener!.onRecvNewMessage(
          _Message('history-32', timestampOverride: startedAt + 1));
      await tester.pumpAndSettle();

      // 比较气泡同侧边缘，能检出遗漏头像列但仍处于正确半屏的情况。
      Finder messageBubble(String id) => find.byWidgetPredicate((widget) =>
          widget is TextMessageWidget && widget.message.msgID == id);
      Rect row(String id) => tester.getRect(messageBubble(id));
      final older = row('history-31');
      final newer = row('history-32');
      final ringing = tester.getRect(bubble);
      expect(
        (
          caller ? ringing.right - older.right : ringing.left - older.left,
          older.bottom < ringing.top,
          ringing.bottom < newer.top,
        ),
        (0.0, true, true),
      );
      expect(windowMessages.map((message) => message.msgID).toSet(),
          {'history-31', 'history-32'});
      Finder item(String id) => find.byWidgetPredicate(
          (widget) => widget is MessageItem && widget.message.msgID == id);
      void expectAligned(Finder callBubble, String adjacentId) {
        final call = tester.getRect(callBubble);
        final adjacent = row(adjacentId);
        expect(caller ? call.right : call.left,
            caller ? adjacent.right : adjacent.left);
      }

      tester.widget<MessageItem>(item('history-31')).onEnterMultiSelectMode!();
      await tester.pumpAndSettle();
      expect(bubble, findsOneWidget);
      expectAligned(bubble, 'history-31');
      expect(find.byType(MessageCheckbox).hitTestable(), findsNWidgets(2));
      await tester.tap(bubble);
      expect(selection!.selectedCount, 0);
      expect(redials, isEmpty);
      selection!.onCancel();
      await tester.pumpAndSettle();
      await tester.tap(bubble);
      expect(redials, [('history_visual', video)]);
      redials.clear();

      // 本机双方尚未收到正式记录时，接听只改文案，不改变位置或写入消息窗口。
      final waiting = device.value;
      final connected = CallMessageDeviceState(
        connectedCallId: 'sdk-call',
        directConnected: (
          accountId: 'me',
          peerId: 'history_visual',
          callId: 'sdk-call',
          isCaller: caller,
          isVideo: video,
          startedAtSeconds: startedAt,
        ),
      );
      device.value = connected;
      await tester.pumpAndSettle();
      final local = find.bySemanticsIdentifier('tim.message.call.accepted');
      expect(local, findsOneWidget);
      expect(bubble, findsNothing);
      expect(find.text('已接听'), findsOneWidget);
      expect(tester.getRect(local).top, ringing.top);
      expectAligned(local, 'history-31');
      expect(windowMessages.map((message) => message.msgID).toSet(),
          {'history-31', 'history-32'});
      await tester.tap(local);
      expect(redials, [('history_visual', video)]);
      redials.clear();
      if (caller) {
        // 正式发起与接听记录陆续到达，均只能看到同一条接听状态。
        for (final action in [1, 3]) {
          sdk.messages.listener!.onRecvNewMessage(_Message(
            'history-${action == 1 ? 33 : 34}',
            timestampOverride: startedAt + action,
            custom: V2TimCustomElem(
                data: jsonEncode({
              'actionType': action,
              'inviteID': 'sdk-call',
              'inviter': 'me',
              'data': {'businessID': 'rtc_call', 'call_type': video ? 2 : 1},
            })),
          ));
          await tester.pumpAndSettle();
          expect(local, findsNothing);
          expect(find.text('已接听'), findsOneWidget);
          expect(find.text('发起通话'), findsNothing);
          expect(tester.getRect(find.text('已接听')).bottom,
              lessThan(row('history-32').top));
        }
        // 模拟结束回调先到和正式时长先到，两个方向都不能丢失原位置。
        if (video) {
          device.value = const CallMessageDeviceState();
          await tester.pumpAndSettle();
        }
        sdk.messages.listener!.onRecvNewMessage(_Message(
          'history-35',
          timestampOverride: startedAt + 8,
          custom: V2TimCustomElem(
              data: jsonEncode({
            'actionType': 1,
            'inviteID': 'sdk-call',
            'inviter': 'me',
            'data': {
              'businessID': 'rtc_call',
              'call_type': video ? 2 : 1,
              'call_end': 8,
              'data': {'cmd': 'hangup'},
            },
          })),
        ));
        await tester.pumpAndSettle();
        expect(local, findsNothing);
        expect(find.text('已接听'), findsNothing);
        expect(find.text('通话时长 00:08'), findsOneWidget);
      } else if (video) {
        // 通话仍在另一设备继续，本机只有接听回调，没有接通或挂断消息。
        device.value = CallMessageDeviceState(
          directAccepted: waiting.directRinging,
          directResults: const {
            'sdk-call': (
              accountId: 'me',
              peerId: 'history_visual',
              handoff: DirectCallHandoff.accepted,
            ),
          },
        );
        await tester.pumpAndSettle();
        final accepted = find
            .bySemanticsIdentifier('tim.message.call.other_device_accepted');
        expect(accepted, findsOneWidget);
        expect(find.text('已在其它设备接听'), findsOneWidget);
        expect(bubble, findsNothing);
        expect(tester.getRect(accepted).top, ringing.top);
        expect(windowMessages.map((message) => message.msgID).toSet(),
            {'history-31', 'history-32'});
        tester
            .widget<MessageItem>(item('history-31'))
            .onEnterMultiSelectMode!();
        await tester.pumpAndSettle();
        expect(accepted, findsOneWidget);
        expectAligned(accepted, 'history-31');
        await tester.tap(accepted);
        expect(redials, isEmpty);
        selection!.onCancel();
        await tester.pumpAndSettle();
        await tester.tap(accepted);
        expect(redials, [('history_visual', true)]);

        sdk.messages.listener!.onRecvNewMessage(_Message(
          'history-35',
          timestampOverride: startedAt + 8,
          custom: V2TimCustomElem(
              data: jsonEncode({
            'actionType': 1,
            'inviteID': 'sdk-call',
            'inviter': 'history_visual',
            'data': {
              'businessID': 'rtc_call',
              'call_type': 2,
              'call_end': 8,
              'data': {'cmd': 'hangup'},
            },
          })),
        ));
        await tester.pumpAndSettle();
        expect(accepted, findsNothing);
        expect(find.text('已在其它设备接听'), findsNothing);
        expect(find.text('通话时长 00:08'), findsOneWidget);
      } else if (!caller) {
        // 旧 SDK 随后送来可见的发起信令时，保留真实气泡并撤下临时气泡。
        device.value = waiting;
        await tester.pumpAndSettle();
        sdk.messages.listener!.onRecvNewMessage(_Message(
          'history-35',
          timestampOverride: startedAt,
          custom: V2TimCustomElem(
            data: jsonEncode({
              'actionType': 1,
              'inviter': 'history_visual',
              'data': {
                'businessID': 'av_call',
                'call_type': video ? 2 : 1,
                'data': {'cmd': video ? 'videoCall' : 'audioCall'},
              },
            }),
          ),
        ));
        await tester.pumpAndSettle();
        expect(bubble, findsNothing);
        expect(find.text('发起通话'), findsOneWidget);
        device.value = connected;
        await tester.pumpAndSettle();
        expect(local, findsNothing);
        expect(find.text('发起通话'), findsNothing);
        expect(find.text('已接听'), findsOneWidget);
        expect(row('history-35').left, ringing.left);
        expect(windowMessages.map((message) => message.msgID),
            contains('history-35'));
        final call = messageBubble('history-35');
        await tester.tap(call);
        expect(redials, [('history_visual', false)]);
        tester
            .widget<MessageItem>(item('history-31'))
            .onEnterMultiSelectMode!();
        await tester.pumpAndSettle();
        expectAligned(call, 'history-31');
        expect(
          find.descendant(
              of: item('history-35'), matching: find.byType(MessageCheckbox)),
          findsOneWidget,
        );
        await tester.tap(call);
        await tester.pumpAndSettle();
        expect(selection!.selectedCount, 1);
        expect(redials, [('history_visual', false)]);
        selection!.onCancel();
        await tester.pumpAndSettle();
      }
      device.value = const CallMessageDeviceState();
      await tester.pumpAndSettle();
      expect(bubble, findsNothing);
      if (caller || video) {
        // 正式时长接管原预览后仍夹在两条文字之间，不能移到聊天的最新端。
        final duration = find.text('通话时长 00:08');
        expect(duration, findsOneWidget);
        final bounds = tester.getRect(duration);
        expect(row('history-31').bottom, lessThan(bounds.top));
        expect(bounds.bottom, lessThan(row('history-32').top));
        expect(item('history-35'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final group in [false, true]) {
    testWidgets('${group ? '群聊' : '单聊'}转发多选时隐藏消息头像并释放头像列', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final groupId = group ? 'visual' : null;
      final sdk = _Sdk('/single');
      sdk.messages.chronologicalHistory = [
        _Message('incoming', groupId: groupId, timestampOverride: 100),
        _Message('outgoing',
            groupId: groupId, timestampOverride: 120, isSelfOverride: true),
      ];
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: ChatPage(
            conversation: ConversationInfo(
              conversationID: group ? 'group_visual' : 'c2c_visual',
              type: group ? ConversationType.group : ConversationType.c2c,
            ),
            messageListConfig: ChatMessageListConfig(
              isShowRightAvatar: true,
              forwardHandler: (_, __) async => false,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      Finder bubble(String id) => find.byWidgetPredicate((widget) =>
          widget is TextMessageWidget && widget.message.msgID == id);
      final incoming = bubble('incoming');
      final outgoing = bubble('outgoing');
      final avatars = find.descendant(
          of: find.byType(MessageList), matching: find.byType(Avatar));
      expect(avatars, findsNWidgets(2));
      final incomingLeft = tester.getTopLeft(incoming).dx;
      final outgoingRight = tester.getTopRight(outgoing).dx;
      await tester.longPress(incoming);
      await tester.pumpAndSettle();
      await tester
          .tap(find.bySemanticsIdentifier('tim.message.action.multiSelect'));
      await tester.pumpAndSettle();
      expect(avatars, findsNothing);
      expect(tester.getTopLeft(incoming).dx, lessThan(incomingLeft));
      expect(tester.getTopRight(outgoing).dx, greaterThan(outgoingRight));
      final select = find.bySemanticsIdentifier('tim.message.select.incoming');
      expect(select, findsOneWidget);
      final content = find.bySemanticsIdentifier('tim.chat.message.incoming');
      expect(tester.getSemantics(content).getSemanticsData().identifier,
          'tim.chat.message.incoming');
      expect(
          tester
              .getSemantics(select)
              .getSemanticsData()
              .hasAction(ui.SemanticsAction.tap),
          isTrue);
      await tester.tap(incoming);
      await tester.pumpAndSettle();
      expect(
          tester
              .widgetList<MessageCheckbox>(find.byType(MessageCheckbox))
              .where((checkbox) => checkbox.isSelected),
          hasLength(1));
      await tester.tap(find.bySemanticsIdentifier('tim.chat.back'));
      await tester.pumpAndSettle();
      expect(avatars, findsNWidgets(2));
      expect(tester.getTopLeft(incoming).dx, incomingLeft);
      expect(tester.getTopRight(outgoing).dx, outgoingRight);
    });
  }

  for (final scenario in [
    (label: '群聊富文本单图', conversationId: 'group_visual', rich: true),
    (label: '单聊富文本单图', conversationId: 'c2c_visual', rich: true),
    (label: '单聊普通图片', conversationId: 'c2c_visual', rich: false),
  ]) {
    testWidgets('${scenario.label}可跨文字页左右浏览普通图片、富文本和归档图片', (tester) async {
      const archiveUrl = 'https://example.com/archive.png';
      const oldUrl = 'https://example.com/old.png';
      const currentUrl = 'https://example.com/current.png';
      const newUrl = 'https://example.com/new.png';
      final sdk = _Sdk('/conversation-media');
      final original = TencentImSDKPlugin.v2TIMManager;
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      V2TimImageElem photo(String url) => V2TimImageElem(imageList: [
            V2TimImage(
                type: V2TIM_IMAGE_TYPE.V2TIM_IMAGE_TYPE_ORIGIN, url: url),
          ]);
      final groupId =
          scenario.conversationId.startsWith('group_') ? 'visual' : null;
      final current = _Message(
        'current',
        groupId: groupId,
        image: scenario.rich ? null : photo(currentUrl),
        custom: scenario.rich
            ? V2TimCustomElem(
                data: const RichContentMessage([
                RichImageBlock(currentUrl, 160, 90),
              ]).toCustomData())
            : null,
      );
      sdk.messages.limitHistoryPages = true;
      sdk.messages.chronologicalHistory = [
        _Message('old',
            groupId: groupId, timestampOverride: 100, image: photo(oldUrl)),
        for (var i = 0; i < 41; i++) _Message('older-$i'),
        current,
        for (var i = 0; i < 21; i++) _Message('newer-$i'),
        _Message('new',
            groupId: groupId,
            custom: V2TimCustomElem(
                data: const RichContentMessage([
              RichImageBlock(newUrl, 160, 90),
            ]).toCustomData())),
      ];
      final cache = PaintingBinding.instance.imageCache;
      addTearDown(cache.clear);
      final decoded = (await tester.runAsync(() => createTestImage()))!;
      addTearDown(decoded.dispose);
      for (final provider in const [
        CachedNetworkImageProvider(archiveUrl),
        CachedNetworkImageProvider(oldUrl),
        CachedNetworkImageProvider(currentUrl),
        CachedNetworkImageProvider(newUrl),
        NetworkImage(currentUrl),
      ]) {
        cache.putIfAbsent(provider, () {
          return OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: decoded.clone())));
        });
      }
      final scale = tester.view.devicePixelRatio * 1.5;
      final thumbnail = ResizeImage(
        const CachedNetworkImageProvider(currentUrl),
        width: (200 * scale).ceil(),
        height: (112.5 * scale).ceil(),
        policy: ResizeImagePolicy.fit,
      );
      cache.putIfAbsent(
        await thumbnail.obtainKey(ImageConfiguration.empty),
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: decoded.clone()))),
      );
      final archiveRequests = <(int?, String?)>[];
      final toolbarSelections = <(String, int?)>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageBubble(
            message: ChatUtil.convertToUIMessage(current),
            conversationID: scenario.conversationId,
            isSelf: false,
            maxWidth: 320,
            config: ChatMessageListConfig(
              imagePreviewToolbar: (context, image, message, richIndex, _) =>
                  TextButton(
                onPressed: () =>
                    toolbarSelections.add((message.msgID, richIndex)),
                child: const Text('图片操作'),
              ),
            ),
            messageListStore: _UnusedMenuListStore(),
            loadOlderMedia: (
                {required beforeTimestamp, required cursor}) async {
              archiveRequests.add((beforeTimestamp, cursor));
              if (cursor == null) {
                return (
                  messages: [
                    MessageInfo(msgID: 'archived-text', timestamp: 90),
                  ],
                  nextCursor: '90',
                );
              }
              return (
                messages: [
                  MessageInfo(
                    msgID: 'archived-image',
                    timestamp: 80,
                    messageType: MessageType.image,
                    messagePayload:
                        ImageMessagePayload(originalImageURL: archiveUrl),
                  ),
                ],
                nextCursor: null,
              );
            },
          ),
        ),
      ));
      await tester.tap(scenario.rich
          ? find.bySemanticsIdentifier(
              'tim.rich.current.image.${currentUrl.hashCode}')
          : find.byType(ImageMessageWidget));
      await tester.pumpAndSettle();

      final viewer = find.byType(ImageViewerWidget);
      final pages =
          find.descendant(of: viewer, matching: find.byType(PageView));
      Finder picture(String url) => find
          .descendant(
            of: viewer,
            matching: find.byWidgetPredicate((widget) =>
                widget is Image &&
                widget.image == CachedNetworkImageProvider(url)),
          )
          .hitTestable();
      Future<void> swipe(double dx) async {
        await tester.drag(pages, Offset(dx, 0));
        await tester.pumpAndSettle();
      }

      expect(picture(currentUrl), findsOneWidget);
      final action = find.text('图片操作');
      expect(tester.getCenter(action).dy, greaterThan(400));
      await tester.tap(action);
      expect(sdk.messages.historyCursors, ['current', 'current']);
      expect(sdk.messages.historyTypes.take(2), [
        HistoryMsgGetTypeEnum.V2TIM_GET_CLOUD_OLDER_MSG,
        HistoryMsgGetTypeEnum.V2TIM_GET_CLOUD_NEWER_MSG,
      ]);
      await swipe(600);
      expect(sdk.messages.historyCursors, containsAll(['older-21', 'older-1']));
      expect(picture(currentUrl), findsOneWidget);
      await swipe(600);
      expect(picture(oldUrl), findsOneWidget);
      await tester.tap(action);

      await swipe(-600);
      expect(picture(currentUrl), findsOneWidget);
      await swipe(-600);
      expect(sdk.messages.historyCursors, contains('newer-19'));
      await swipe(-600);
      expect(picture(newUrl), findsOneWidget);
      await tester.tap(action);

      await swipe(600);
      expect(picture(currentUrl), findsOneWidget);
      await swipe(600);
      expect(picture(oldUrl), findsOneWidget);
      if (archiveRequests.isEmpty) await swipe(600);
      expect(archiveRequests, [(100, null), (90, '90')]);
      await swipe(600);
      expect(picture(archiveUrl), findsOneWidget);
      await tester.tap(action);
      expect(toolbarSelections, [
        ('current', scenario.rich ? 0 : null),
        ('old', null),
        ('new', 0),
        ('archived-image', null),
      ]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('单聊本机首屏缺少原始 SDK 消息时可滑到邻近图片', (tester) async {
    const oldUrl = 'https://example.com/local-old.png';
    const newUrl = 'https://example.com/local-new.png';
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/cached-media');
    final history = Completer<V2TimValueCallback<List<V2TimMessage>>>();
    sdk.messages.historyGate = history;
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    final cache = PaintingBinding.instance.imageCache;
    final decoded = (await tester.runAsync(createTestImage))!;
    addTearDown(decoded.dispose);
    addTearDown(cache.clear);
    for (final provider in const [
      NetworkImage(oldUrl),
      NetworkImage(newUrl),
      CachedNetworkImageProvider(oldUrl),
      CachedNetworkImageProvider(newUrl),
    ]) {
      cache.putIfAbsent(
          provider,
          () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: decoded.clone()))));
    }

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          MessageList(
            conversationID: 'c2c_visual',
            config: ChatMessageListConfig(
              imagePreviewToolbar: (context, image, message, _, locate) =>
                  TextButton(
                onPressed: locate == null
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        locate();
                      },
                child: Text('定位 ${message.msgID}'),
              ),
            ),
            localMessagesLoader: () async => [
              MessageInfo(
                msgID: 'cached-old',
                timestamp: 1700000000,
                messageType: MessageType.image,
                messagePayload: ImageMessagePayload(originalImageURL: oldUrl),
              ),
              MessageInfo(
                msgID: 'cached-new',
                timestamp: 1700000001,
                messageType: MessageType.image,
                messagePayload: ImageMessagePayload(originalImageURL: newUrl),
              ),
            ],
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.chat.message.cached-new'));
    await tester.pumpAndSettle();
    final viewer = find.byType(ImageViewerWidget);
    await tester.drag(
      find.descendant(of: viewer, matching: find.byType(PageView)),
      const Offset(600, 0),
    );
    await tester.pumpAndSettle();

    // 首屏 SDK 查询仍未结束，预览使用列表里的两张本机消息。
    expect(sdk.messages.historyCalls, 1);
    expect(
      find
          .descendant(
            of: viewer,
            matching: find.byWidgetPredicate((widget) =>
                widget is Image &&
                widget.image == const CachedNetworkImageProvider(oldUrl)),
          )
          .hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text('定位 cached-old'));
    await tester.pumpAndSettle();
    expect(viewer, findsNothing);
    expect(
      find.byWidgetPredicate((widget) =>
          widget is MessageItem &&
          widget.message.msgID == 'cached-old' &&
          widget.isHighlighted),
      findsOneWidget,
    );
    history.complete(V2TimValueCallback(code: 0, desc: '', data: []));
    await tester.pumpAndSettle();
  });

  for (final (type, thumbnail, payload) in [
    (MessageType.image, ImageMessageWidget, ImageMessagePayload()),
    (MessageType.video, VideoMessageWidget, VideoMessagePayload()),
  ]) {
    testWidgets('引用媒体的回应对齐正文，长按和预览仍指向当前消息（$type）', (tester) async {
      // 缺少视频封面时会触发 SDK 下载，复用测试管理器隔离原生调用。
      final original = TencentImSDKPlugin.v2TIMManager;
      TencentImSDKPlugin.v2TIMManager = _Sdk('/quoted-media');
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      final message = MessageInfo(
        msgID: 'media',
        status: MessageStatus.sendSuccess,
        conversationType: ConversationType.c2c,
        messageType: type,
        messagePayload: payload,
      );
      final actions = <String>[];
      const reaction = ValueKey('reaction');
      // 提供单条媒体快照，预览只验证入口和目标，不依赖真实会话历史。
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageActionsScope(
            config: null,
            onMessagesChanged: (_) {},
            showActions: (target, anchor, context, items, onReaction) {
              actions.add(target.msgID);
            },
            child: MessageBubble(
              message: message,
              conversationID: 'c2c_peer',
              isSelf: false,
              maxWidth: 280,
              config: const ChatMessageListConfig(),
              messageListStore: _UnusedMenuListStore(),
              mergedMediaMessages: [message],
              replyQuote: MessageQuoteInfo(msgID: 'source'),
              reactionBar: const SizedBox(key: reaction, width: 40, height: 20),
            ),
          ),
        ),
      ));
      final body = find.byType(thumbnail);
      final bar = tester.getRect(find.byKey(reaction));
      expect(bar.left, tester.getTopLeft(body).dx);
      expect(bar.top - tester.getBottomLeft(body).dy, 8);
      await tester.longPress(body);
      expect(actions, ['media']);
      await tester.tap(body);
      await tester.pumpAndSettle();
      final viewer = find.byType(ImageViewerWidget);
      expect(
          tester.widget<ImageViewerWidget>(viewer).imageElements.single.mediaId,
          message.msgID);
      Navigator.of(tester.element(viewer)).pop();
      await tester.pumpAndSettle();
      expect(viewer, findsNothing);
    });
  }

  testWidgets('群聊收到图片时先打开缩略图，原图和历史查询随后返回', (tester) async {
    const thumb = 'https://example.com/received-thumb.png';
    const full = 'https://example.com/received-full.png';
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/image-preview');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    final onlineUrl = Completer<V2TimValueCallback<V2TimMessageOnlineUrl>>();
    final history = Completer<V2TimValueCallback<List<V2TimMessage>>>();
    sdk.messages.imageUrlLoader = () => onlineUrl.future;
    sdk.messages.historyGate = history;

    // 预置气泡与全屏所需的解码结果，异步行为只由 SDK 替身控制。
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(cache.clear);
    final decoded = (await tester.runAsync(() => createTestImage()))!;
    addTearDown(decoded.dispose);
    for (final provider in const [
      NetworkImage(thumb),
      CachedNetworkImageProvider(thumb),
      CachedNetworkImageProvider(full),
    ]) {
      cache.putIfAbsent(
        provider,
        () => OneFrameImageStreamCompleter(
          Future.value(ImageInfo(image: decoded.clone())),
        ),
      );
    }
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ImageMessageWidget(
          conversationID: 'group_preview',
          message: MessageInfo(
            msgID: 'received-image',
            messageType: MessageType.image,
            rawMessage: _Message('received-image'),
            messagePayload: ImageMessagePayload(thumbImageURL: thumb),
          ),
          isSelf: false,
          maxWidth: 200,
          config: const ChatMessageListConfig(),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byType(ImageMessageWidget));
    await tester.pumpAndSettle();
    final viewer = find.byType(ImageViewerWidget);
    Finder picture(String url) => find.descendant(
          of: viewer,
          matching: find.byWidgetPredicate((widget) =>
              widget is Image &&
              widget.image == CachedNetworkImageProvider(url)),
        );
    expect(viewer, findsOneWidget);
    expect(picture(thumb), findsOneWidget);
    expect(sdk.messages.historyCalls, 0);
    onlineUrl.complete(V2TimValueCallback(
      code: 0,
      desc: '',
      data: V2TimMessageOnlineUrl(
        imageElem: V2TimImageElem(imageList: [
          V2TimImage(type: V2TIM_IMAGE_TYPE.V2TIM_IMAGE_TYPE_ORIGIN, url: full),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    expect(picture(full), findsOneWidget);
    expect(sdk.messages.historyCalls, 1);

    Navigator.of(tester.element(viewer)).pop();
    await tester.pumpAndSettle();
    history.complete(V2TimValueCallback(code: 10001, desc: '模拟查询失败'));
    await tester.pumpAndSettle();
    expect(viewer, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原生表情回应以三个英文句点打开更多明细', (tester) async {
    var opened = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageReactionBar(
          messageId: 'reactions',
          reactionList: List.generate(
            6,
            (index) => MessageReaction(
              reactionID: 'test-$index',
              partialUserList: [],
              totalUserCount: 1,
            ),
          ),
          isSelf: false,
          onClick: () => opened = true,
        ),
      ),
    ));
    await tester.tap(find.text('...'));
    expect(opened, isTrue);
  });

  testWidgets('退出再进后，双向历史窗口超过20条仍能恢复表情回复', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final history = List<V2TimMessage>.generate(
      41,
      (index) =>
          _Message('reaction-$index', timestampOverride: 1700000000 + index),
    );
    sdk.messages.chronologicalHistory = history.skip(21).toList();
    final batchSizes = <int>[];
    sdk.messages.reactionLoader = (batch) async {
      batchSizes.add(batch.length);
      if (batch.length > 20) {
        return V2TimValueCallback(code: 1, desc: '超出批量读取上限');
      }
      return V2TimValueCallback(
        code: 0,
        desc: '',
        data: [
          for (final raw in batch)
            V2TimMessageReactionResult(
              resultCode: 0,
              messageID: raw.msgID!,
              reactionList: [
                V2TimMessageReaction(
                  reactionID: '[ZDEmoji_Like]',
                  totalUserCount: 1,
                  partialUserList: [],
                  reactedByMyself: false,
                ),
              ],
            ),
        ],
      );
    };

    Future<void> open() async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Column(children: [MessageList(conversationID: 'c2c_visual')]),
        ),
      ));
      await tester.pumpAndSettle();
    }

    await open();
    expect(batchSizes, [20]);
    expect(find.byType(MessageReactionBar), findsWidgets);
    expect(
      find.ancestor(
        of: find.byType(MessageReactionBar).first,
        matching: find.byType(MessageBubble),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    sdk.messages.chronologicalHistory = history;
    batchSizes.clear();
    await open();
    expect(batchSizes, [41, 20, 20, 1]);
    expect(find.byType(MessageReactionBar), findsWidgets);
  });

  testWidgets('建群勾选可加载无本地文件的在线图片，点击图片切换选择', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    const thumbnail = 'https://example.invalid/chat-thumbnail.png';
    MultiSelectState? selection;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          MessageList(
            conversationID: 'c2c_visual',
            initialSelection: const [],
            onMultiSelectStateChanged: (state) => selection = state,
            localMessagesLoader: () async => [
              MessageInfo(
                msgID: 'remoteImage',
                timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                status: MessageStatus.sendSuccess,
                messageType: MessageType.image,
                messagePayload: ImageMessagePayload(thumbImageURL: thumbnail),
              ),
            ],
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    final image = find.byWidgetPredicate((widget) =>
        widget is Image && widget.image == const NetworkImage(thumbnail));
    expect(image, findsOneWidget);
    await tester.tapAt(tester.getCenter(image));
    await tester.pumpAndSettle();
    expect(selection?.selectedMessages?.call().single.msgID, 'remoteImage');
  });

  for (final selecting in [false, true]) {
    testWidgets('${selecting ? '建群选择' : '普通聊天'}滚动取齐 SDK 历史后自动续查归档，失败可按游标重试',
        (tester) async {
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/single');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final olderSdkPage = sdk.messages.olderHistoryGate =
          Completer<V2TimValueCallback<List<V2TimMessage>>>();
      const boundary = 1700000000;
      sdk.messages.chronologicalHistory = List.generate(
        20,
        (index) => _Message('SDK 消息 ${index + 1}',
            timestampOverride: boundary + index + 1),
      );
      final calls = <(int?, String?)>[];
      final response = Completer<ChatOlderMessagesPage>();
      MessageInfo archived(String id, int timestamp) => MessageInfo(
            msgID: id,
            timestamp: timestamp,
            messageType: MessageType.text,
            messagePayload: TextMessagePayload(text: id),
            status: MessageStatus.sendSuccess,
          );
      final oldest = archived('归档第一条', boundary - 1);
      MultiSelectState? selection;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            MessageList(
              conversationID: 'c2c_visual',
              initialSelection: selecting ? const [] : null,
              onMultiSelectStateChanged: (state) => selection = state,
              historyConfig: ChatMessageHistoryConfig(
                load: ({required beforeTimestamp, required cursor}) async {
                  calls.add((beforeTimestamp, cursor));
                  if (calls.length == 1) return response.future;
                  if (cursor == null) {
                    return (messages: [oldest], nextCursor: 'next');
                  }
                  return (
                    messages: [oldest, archived('归档第二条', boundary - 2)],
                    nextCursor: null,
                  );
                },
                buildEntry: (context, {required status, required onLoad}) =>
                    TextButton(
                  onPressed: status.isLoading ? null : onLoad,
                  child: Text(status.isLoading
                      ? '加载归档中'
                      : status.hasError
                          ? '重试归档'
                          : '没有更多消息了'),
                ),
              ),
            ),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      final entry = find.text('没有更多消息了');
      expect(sdk.messages.historyCalls, 1);
      expect(calls, isEmpty);
      expect(entry, findsNothing);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 2400));
      await tester.pumpAndSettle();
      expect(sdk.messages.historyCalls, 2);
      expect(calls, isEmpty);

      olderSdkPage.complete(V2TimValueCallback(code: 0, desc: '', data: [
        _Message('SDK 最早消息', timestampOverride: boundary),
      ]));
      await tester.pumpAndSettle();
      expect(calls, [(boundary, null)]);
      expect(entry, findsNothing);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(find.text('加载归档中'), findsOneWidget);
      if (selecting) {
        final row = find.byWidgetPredicate((widget) =>
            widget is MessageItem && widget.message.msgID == 'SDK 最早消息');
        tester.widget<MessageItem>(row).onToggleSelection!.call();
        await tester.pumpAndSettle();
        expect(selection?.selectedCount, 1);
      }
      response.completeError(StateError('模拟请求失败'));
      await tester.pumpAndSettle();
      expect(calls, [(boundary, null)]);
      expect(find.text('SDK 最早消息'), findsOneWidget);
      await tester.tap(find.text('重试归档'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(find.text('归档第一条'), findsOneWidget);
      expect(calls, [(boundary, null), (boundary, null), (null, 'next')]);
      expect(tester.getTopLeft(find.text('归档第二条')).dy,
          lessThan(tester.getTopLeft(find.text('归档第一条')).dy));
      expect(entry, findsOneWidget);
      expect(tester.getTopLeft(entry).dy,
          lessThan(tester.getTopLeft(find.text('归档第二条')).dy));
      if (selecting) {
        expect(selection?.selectedMessages?.call().single.msgID, 'SDK 最早消息');
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final sdkSucceeded in [true, false]) {
    testWidgets('SDK 首屏${sdkSucceeded ? '为空时续查归档' : '失败时等待 SDK 恢复'}',
        (tester) async {
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/single');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      sdk.messages.historyGate = Completer()
        ..complete(V2TimValueCallback<List<V2TimMessage>>(
          code: sdkSucceeded ? 0 : -1,
          desc: '',
          data: [],
        ));
      final calls = <(int?, String?)>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            MessageList(
              conversationID: 'c2c_visual',
              historyConfig: ChatMessageHistoryConfig(
                load: ({required beforeTimestamp, required cursor}) async {
                  calls.add((beforeTimestamp, cursor));
                  return (
                    messages: <MessageInfo>[],
                    nextCursor: cursor == null ? 'next' : null
                  );
                },
                buildEntry: (context, {required status, required onLoad}) =>
                    const SizedBox.shrink(),
              ),
            ),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      expect(calls, sdkSucceeded ? [(null, null), (null, 'next')] : isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final sameId in [true, false]) {
    testWidgets('HTTP搜索${sameId ? '相同ID' : '不同ID'}定位后持续高亮，操作一秒后清除',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/single');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final gate = sdk.messages.historyGate =
          Completer<V2TimValueCallback<List<V2TimMessage>>>();
      final stamp = DateTime(2026, 11, 3, 12).millisecondsSinceEpoch ~/ 1000;
      // HTTP命中没有rawMessage，只保留后端提供的原消息ID、时间和序列号。
      final target = MessageInfo(
        msgID: sameId ? 'search-9' : 'server-key',
        timestamp: stamp + 9,
        sequence: 9,
        from: MessageSenderInfo(userID: 'history_visual'),
        conversationType: ConversationType.c2c,
      );
      final screen = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: screen,
        child: MaterialApp(
          home: Scaffold(
            body: Column(children: [
              MessageList(conversationID: 'c2c_visual', locateMessage: target),
            ]),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 200));
      gate.complete(V2TimValueCallback(code: 0, desc: '', data: [
        for (var i = 18; i >= 0; i--)
          _Message('search-$i', timestampOverride: stamp + i),
      ]));
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final row = find.byWidgetPredicate((widget) =>
          widget is MessageItem && widget.message.msgID == 'search-9');
      expect(row, findsOneWidget);
      expect(tester.widget<MessageItem>(row).isHighlighted, isTrue);
      final list = tester.widget<ScrollablePositionedList>(
          find.byType(ScrollablePositionedList));
      expect(
          list.itemPositionsNotifier!.itemPositions.value.any((position) =>
              position.index == 9 &&
              position.itemLeadingEdge >= 0 &&
              position.itemLeadingEdge < 1),
          isTrue);
      final background = find.descendant(
        of: row,
        matching: find.byWidgetPredicate((widget) =>
            widget is ColoredBox && widget.color == const Color(0xFFFFF5D5)),
      );
      final rowRect = tester.getRect(row);
      expect(tester.getRect(background),
          Rect.fromLTRB(0, rowRect.top - 4, 390, rowRect.bottom + 4));
      if (sameId) {
        final boundary =
            tester.renderObject<RenderRepaintBoundary>(find.byKey(screen));
        final marginPixels = await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            final rgba =
                (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
            return [
              rgba.getUint32((image.width * (rowRect.top - 2).floor()) * 4),
              rgba.getUint32(
                  (image.width * (rowRect.bottom + 1).floor() + 389) * 4),
            ];
          } finally {
            image.dispose();
          }
        });
        expect(marginPixels, [0xFFF5D5FF, 0xFFF5D5FF]);
      }
      await tester.pump(const Duration(seconds: 5));
      expect(tester.widget<MessageItem>(row).isHighlighted, isTrue);
      final margin = Offset(4, tester.getCenter(row).dy);
      if (sameId) {
        await tester.tapAt(margin);
      } else {
        await tester.dragFrom(margin, const Offset(0, -30));
      }
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tapAt(Offset(4, tester.getCenter(row).dy));
      await tester.pump(const Duration(milliseconds: 499));
      expect(tester.widget<MessageItem>(row).isHighlighted, isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(tester.widget<MessageItem>(row).isHighlighted, isFalse);
      expect(background, findsNothing);
      sdk.messages.listener!.onRecvMessageModified(
        _Message('search-9', timestampOverride: stamp + 9),
      );
      await tester.pump();
      expect(tester.widget<MessageItem>(row).isHighlighted, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('从搜索返回已打开的聊天时使用唯一归档定位键高亮', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final target = ValueNotifier<MessageInfo?>(null);
    addTearDown(target.dispose);
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: target,
          builder: (_, message, __) => ChatPage(
            conversation: ConversationInfo(
                conversationID: 'c2c_visual', type: ConversationType.c2c),
            displayName: '联系人',
            message: message,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final stamp = DateTime(2026, 11, 3, 12).millisecondsSinceEpoch ~/ 1000;
    final gate = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    target.value = MessageInfo(
      msgID: 'archive-key',
      timestamp: stamp + 9,
      sequence: 9,
      from: MessageSenderInfo(userID: 'history_visual'),
      conversationType: ConversationType.c2c,
    );
    await tester.pump();
    gate.complete(V2TimValueCallback(code: 0, desc: '', data: [
      for (var index = 12; index >= 0; index--)
        _Message('search-$index', timestampOverride: stamp + index),
    ]));
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final row = find.byWidgetPredicate((widget) =>
        widget is MessageItem && widget.message.msgID == 'search-9');
    expect(row, findsOneWidget);
    expect(tester.widget<MessageItem>(row).isHighlighted, isTrue);
    await tester.tap(find.text('联系人'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
    await tester.pumpAndSettle();
    expect(tester.widget<MessageItem>(row).isHighlighted, isTrue);

    // 新目标替换旧目标后，旧倒计时不能清除这次高亮。
    target.value = ChatUtil.convertToUIMessage(
        _Message('search-8', timestampOverride: stamp + 8));
    await tester.pumpAndSettle();
    final nextRow = find.byWidgetPredicate((widget) =>
        widget is MessageItem && widget.message.msgID == 'search-8');
    expect(tester.widget<MessageItem>(row).isHighlighted, isFalse);
    expect(tester.widget<MessageItem>(nextRow).isHighlighted, isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(tester.widget<MessageItem>(nextRow).isHighlighted, isTrue);

    expect(find.byKey(const Key('message_input_text_field')), findsOneWidget);
    tester.testTextInput.enterText('测试输入');
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<MessageItem>(nextRow).isHighlighted, isFalse);

    target.value = ChatUtil.convertToUIMessage(
        _Message('search-8', timestampOverride: stamp + 8));
    await tester.pumpAndSettle();
    expect(tester.widget<MessageItem>(nextRow).isHighlighted, isTrue);
    await tester.tap(find.text('联系人'));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<MessageItem>(nextRow).isHighlighted, isFalse);
  });

  for (final reason in ['重复候选', '缺少序列号', '发送者不匹配']) {
    testWidgets('HTTP搜索$reason时不误高亮其他消息', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/single');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final stamp = DateTime(2026, 11, 3, 12).millisecondsSinceEpoch ~/ 1000;
      sdk.messages.historyGate =
          Completer<V2TimValueCallback<List<V2TimMessage>>>()
            ..complete(V2TimValueCallback(code: 0, desc: '', data: [
              for (var i = 17; i >= 0; i--)
                _Message('search-$i', timestampOverride: stamp + i),
              if (reason == '重复候选')
                _Message('duplicate-9', timestampOverride: stamp + 9),
            ]));
      final target = MessageInfo(
        msgID: 'server-key',
        timestamp: stamp + 9,
        sequence: reason == '缺少序列号' ? 0 : 9,
        from: MessageSenderInfo(
            userID: reason == '发送者不匹配' ? 'other' : 'history_visual'),
        conversationType: ConversationType.c2c,
      );
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Column(children: [
        MessageList(conversationID: 'c2c_visual', locateMessage: target),
      ]))));
      await tester.pumpAndSettle();
      expect(
          find.byWidgetPredicate(
              (widget) => widget is MessageItem && widget.isHighlighted),
          findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('群聊顶部省略长群名和描述，保留完整人数和输入栏群名', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final groupName = '群聊天窗口标题（群别名）' * 8;
    final displayName = '群聊天窗口标题(群别名)' * 8;
    final description = '群描述单行展示' * 12;
    final conversation = ConversationInfo(
      conversationID: 'group_visual',
      type: ConversationType.group,
    );

    Future<void> show({
      int? count,
      String? subtitle,
      bool? muted,
      AppThemeMode mode = AppThemeMode.light,
    }) =>
        tester.pumpWidget(
          ProviderScope(
            key: ValueKey(mode),
            overrides: [
              initialAppearanceSelectionProvider.overrideWithValue(
                  AppAppearanceSelection(themeMode: mode)),
            ],
            child: MaterialApp(
              home: ChatPage(
                conversation: conversation,
                displayName: groupName,
                groupMemberCount: count,
                isNotificationMuted: muted,
                subtitle: subtitle,
                offlineMessages: const [],
              ),
            ),
          ),
        );

    await show();
    await tester.pumpAndSettle();
    final header = find.byType(AppBar);
    Finder titleText(String text) =>
        find.descendant(of: header, matching: find.text(text));
    expect(titleText(displayName), findsOneWidget);
    expect(titleText('(0)'), findsNothing);

    final muteIcon = find.descendant(
        of: header, matching: find.byIcon(AppIcons.allowNotifications));
    expect(muteIcon, findsNothing);
    await show(count: 1234, subtitle: ' $description ', muted: true);
    await tester.pumpAndSettle();

    for (final text in [displayName, description]) {
      final widget = tester.widget<Text>(titleText(text));
      expect(widget.maxLines, 1);
      expect(widget.overflow, TextOverflow.ellipsis);
      final richText = find.descendant(
          of: titleText(text), matching: find.byType(ExtendedRichText));
      expect(tester.renderObject<ExtendedRenderParagraph>(richText).ellipsis,
          '...');
    }
    final count = titleText('(1234)');
    expect(count, findsOneWidget);
    expect(muteIcon, findsOneWidget);
    expect(tester.widget<Icon>(muteIcon).color, const Color(0xFF8E8E99));
    expect(tester.getTopLeft(count).dy,
        tester.getTopLeft(titleText(displayName)).dy);
    expect(tester.getRect(header).contains(tester.getRect(count).bottomRight),
        isTrue);
    expect(tester.widget<Text>(titleText(description)).textAlign,
        TextAlign.center);
    expect(tester.widget<Text>(titleText(description)).style?.color,
        const Color(0xFF8E8E99));
    expect(find.descendant(of: header, matching: find.byIcon(AppIcons.expand)),
        findsNothing);
    expect(find.text('发送给 $groupName'), findsOneWidget);
    await show(subtitle: description, mode: AppThemeMode.dark);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(titleText(description)).style?.color,
        const Color(0xFF8E8E99));
    expect(tester.takeException(), isNull);
  });

  testWidgets('单聊星标紧跟姓名，窄屏大字保留星标、免打扰和组织副标题', (tester) async {
    // 单独运行本用例时，聊天默认配置也会读取本机回执偏好。
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final unread = ValueNotifier(120);
    addTearDown(unread.dispose);
    const colors = AppNormalColorScheme();
    final header = find.byType(AppBaseNavigationBar);
    final star =
        find.descendant(of: header, matching: find.byIcon(AppIcons.starFull));
    final mute = find.descendant(
        of: header, matching: find.byIcon(AppIcons.allowNotifications));

    // 对照普通宽度、窄分屏和展开后的宽屏，姓名与所有图标作为一组居中。
    for (final width in [390.0, 320.0, 720.0]) {
      tester.view.physicalSize = Size(width, 844);
      final narrow = width == 320;
      final name = narrow ? '需要省略的超长姓名(联系人昵称)' : '杨洋阳 (一只羊)';
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: AppThemeFactory.create(colors, Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(narrow ? 1.5 : 1)),
            child: child!,
          ),
          home: ChatPage(
            conversation: ConversationInfo(
                conversationID: 'c2c_header', type: ConversationType.c2c),
            displayName: name,
            isStarredContact: true,
            isNotificationMuted: narrow,
            totalUnreadCount: unread,
            subtitle: '行政人事部',
            offlineMessages: const [],
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final title = find.descendant(of: header, matching: find.text(name));
      expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
      expect(tester.widget<Icon>(star).color, colors.contactStarBadge);
      expect(tester.getSize(star), const Size.square(18));
      expect(tester.getRect(star).left - tester.getRect(title).right, 4);
      expect(mute, narrow ? findsOneWidget : findsNothing);
      if (narrow) {
        expect(tester.getRect(mute).left - tester.getRect(star).right, 4);
      }
      final bounds = tester
          .getRect(title)
          .expandToInclude(tester.getRect(narrow ? mute : star));
      expect(bounds.center.dx, closeTo(tester.getCenter(header).dx, .01));
      expect(tester.getRect(find.text('行政人事部')).top,
          greaterThanOrEqualTo(tester.getRect(star).bottom));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('聊天标题过长时仍按整个顶栏居中', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final unread = ValueNotifier(120);
    addTearDown(unread.dispose);
    const name = '这是一个需要省略才能展示的超长联系人姓名和聊天会话标题';

    for (final type in [ConversationType.c2c, ConversationType.group]) {
      final isGroup = type == ConversationType.group;
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: ChatPage(
            key: ValueKey(type),
            conversation: ConversationInfo(
              conversationID: isGroup ? 'group_header' : 'c2c_header',
              type: type,
            ),
            displayName: name,
            groupMemberCount: isGroup ? 123 : null,
            isNotificationMuted: false,
            totalUnreadCount: unread,
            offlineMessages: const [],
            onOpenSettings: isGroup ? () async => null : null,
          ),
        ),
      ));
      final nameFinder = find.text(name);
      final title = isGroup
          ? find.ancestor(of: nameFinder, matching: find.byType(Row)).first
          : nameFinder;
      expect(tester.getCenter(title).dx,
          closeTo(tester.getCenter(find.byType(AppBaseNavigationBar)).dx, .01));
      expect(tester.widget<Text>(nameFinder).overflow, TextOverflow.ellipsis);
    }
  });

  testWidgets('单聊机构浮层居中显示尖角和机构列表，点击外部或返回时收起', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44);
    addTearDown(tester.view.reset);
    const organizations = ['众德家族-主职 | 主播', '众德家族-兼职一 | 主播', '众德家族-兼职二 | 主播'];
    Future<void> show(List<String> items) => tester.pumpWidget(ProviderScope(
          child: MaterialApp(
            home: ChatPage(
              conversation: ConversationInfo(
                  conversationID: 'c2c_organizations',
                  type: ConversationType.c2c),
              displayName: '联系人',
              subtitle: organizations.first,
              organizationOptions: items,
              offlineMessages: const [],
            ),
          ),
        ));

    final trigger = find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        widget.properties.identifier == 'tim.chat.organizations');
    final panel = find.byKey(const ValueKey('tim.chat.organizations.panel'));
    final subtitle = find.text(organizations.first);
    await show(organizations.take(1).toList());
    expect(trigger, findsNothing);
    expect(tester.widget<Text>(subtitle).style?.color, const Color(0xFF8E8E99));

    await show(organizations);
    expect(tester.widget<Text>(subtitle).style?.color, const Color(0xFF8E8E99));
    expect(tester.widget<Semantics>(trigger).properties.expanded, isFalse);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final bounds = tester.getRect(panel);
    expect(tester.widget<Semantics>(trigger).properties.expanded, isTrue);
    final arrow =
        find.descendant(of: trigger, matching: find.byType(RotatedBox));
    expect(tester.widget<RotatedBox>(arrow).quarterTurns, 2);
    expect(bounds.size, const Size(263, 94));
    expect(bounds.center.dx, 195);
    expect(bounds.top, tester.getBottomLeft(trigger).dy + 6);
    final bubble = find.byKey(const ValueKey('tim.chat.organizations.bubble'));
    expect(tester.getSize(bubble), const Size(263, 100));
    final pointer = Offset(bounds.width / 2, 2);
    const body = Offset(16, 16);
    // 尖角和正文必须用同一路径绘制，白色尖角不会被卡片阴影覆盖。
    expect(
      tester.renderObject(bubble),
      paints
        ..path(
          includes: [pointer + const Offset(0, 4), body],
          color: AppColors.scrim.withValues(alpha: .1),
        )
        ..path(
          includes: [pointer, body],
          color: AppColors.scrim.withValues(alpha: .05),
        )
        ..path(
          includes: [pointer, body],
          excludes: [pointer + const Offset(5, 0)],
          color: AppColors.grayWhiteBackgroundText,
        ),
    );

    // 菜单保持资料顺序，每行左边距与设计稿一致。
    final rows = [
      for (final name in organizations)
        find.descendant(of: panel, matching: find.text(name)),
    ];
    expect(tester.widget<Text>(rows.first).style?.color, AppColors.ink600);
    final positions = rows.map(tester.getTopLeft).toList();
    expect(positions.map((point) => point.dx), everyElement(bounds.left + 16));
    expect(positions[1].dy - positions[0].dy, 30);
    expect(positions[2].dy - positions[1].dy, 30);

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(16, 230));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(find.byType(ChatPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色聊天区分消息列表、气泡、导航和底部编辑区', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/dark-colors');
    sdk.messages.chronologicalHistory = [
      _Message('对方消息'),
      _Message('我的消息', isSelfOverride: true),
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final unreadCount = ValueNotifier(100);
    addTearDown(unreadCount.dispose);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        initialAppearanceSelectionProvider.overrideWithValue(
            const AppAppearanceSelection(themeMode: AppThemeMode.dark)),
      ],
      child: MaterialApp(
        home: ChatPage(
          conversation: ConversationInfo(
              conversationID: 'c2c_visual', type: ConversationType.c2c),
          displayName: '联系人',
          subtitle: '行政人事部',
          totalUnreadCount: unreadCount,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final header = tester.widget<AppBar>(find.byType(AppBar));
    expect(header.backgroundColor, const Color(0xFF111111));
    expect(header.titleTextStyle?.color, const Color(0xFFD1D1D1));
    expect(tester.widget<Text>(find.text('行政人事部')).style?.color,
        const Color(0xFF8E8E99));
    final line = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('app.page.appBarDivider')));
    final divider = (line.decoration as BoxDecoration).border as Border;
    expect(divider.bottom.color, const Color(0xFF303030));

    Color? fill(Container container) =>
        container.color ??
        switch (container.decoration) {
          BoxDecoration(:final color) => color,
          _ => null,
        };
    Iterable<Color?> fills(Finder search) => tester
        .widgetList<Container>(
            find.descendant(of: search, matching: find.byType(Container)))
        .map(fill);
    final badge =
        find.ancestor(of: find.text('99+'), matching: find.byType(Container));
    expect(tester.widgetList<Container>(badge).map(fill),
        contains(const Color(0xFF242424)));
    expect(fills(find.byType(MessageList)), contains(const Color(0xFF111111)));
    expect(fills(find.byType(TextMessageWidget)),
        containsAll(const [Color(0xFF2C2C2C), Color(0xFF212C44)]));
    expect(fills(find.byType(MessageInput)),
        containsAll(const [Color(0xFF1C1C1C), Color(0xFF2C2C2C)]));

    final placeholder = find.text('发送给 联系人');
    expect(
        tester.widget<Text>(placeholder).style?.color, const Color(0xFF5E5E5E));
    final idleInput = find.bySemanticsIdentifier('tim.input.text');
    expect(idleInput, findsOneWidget);
    await tester.tap(idleInput);
    await tester.pumpAndSettle();
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(field.decoration?.hintStyle?.color, const Color(0xFF5E5E5E));
  });

  for (final group in [false, true]) {
    testWidgets('${group ? '群聊' : '单聊'}已发合并记录侧滑只关闭顶层，聊天不跟随手势移动',
        (tester) async {
      // 直接向 Flutter 回放手势会绕过安卓回调注册，另行核对发给宿主的每次变更。
      final backStates = <bool>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
          backStates.add(call.arguments as bool);
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));

      // 使用能真正返回会话列表的第二层路由，首页无法复现底层被侧滑带走。
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/single');
      sdk.messages.chronologicalHistory = [
        _Message('merged',
            isMerged: true,
            isSelfOverride: true,
            groupId: group ? 'visual' : null),
      ];
      sdk.messages.mergedContents = [
        _Message('nested', isMerged: true),
        _Message('record-1'),
      ];
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: AppThemeFactory.create(
              const AppNormalColorScheme(), Brightness.light),
          navigatorKey: navigator,
          navigatorObservers: [AppDialog.observer],
          builder: AppDialog.init(),
          home: const Scaffold(body: Text('来源会话列表')),
        ),
      ));
      // 只有引擎已绑定窗口时，WidgetsApp 才向安卓同步返回状态。
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      final chat = MaterialPageRoute<void>(
        builder: (_) => ChatPage(
          conversation: ConversationInfo(
            conversationID: group ? 'group_visual' : 'c2c_visual',
            type: group ? ConversationType.group : ConversationType.c2c,
          ),
        ),
      );
      unawaited(navigator.currentState!.push(chat));
      await tester.pumpAndSettle();
      final card = find.descendant(
          of: find.byType(ChatPage),
          matching: find.byType(MergedMessageWidget));
      final position = tester.getTopLeft(card);
      final detail = find.byType(MergedMessageDetailPage);
      expect(chat.popGestureEnabled, isTrue);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);

      // 第一层手势取消时，聊天路由从拖动中途到松手都应保持原位。
      final platform = Theme.of(tester.element(detail)).platform;
      if (platform != TargetPlatform.ohos) {
        await _backFromRecord(tester, platform, chat, cancel: true);
        expect(detail, findsOneWidget);
        expect(tester.getTopLeft(card), position);
      }
      // 包内继续打开合并记录，退出内层后仍须保护外层。
      await tester.tap(find.descendant(
          of: detail, matching: find.byType(MergedMessageWidget)));
      await tester.pumpAndSettle();
      expect(detail, findsNWidgets(2));
      await _backFromRecord(tester, platform, chat);
      expect(detail, findsOneWidget);
      expect(chat.popGestureEnabled, isFalse);
      await _backFromRecord(tester, platform, chat);
      expect(detail, findsNothing);
      expect(chat.isCurrent, isTrue);
      expect(tester.getTopLeft(card), position);
      expect(chat.popGestureEnabled, isTrue);

      // 通过真实的媒体导航栈打开图片或视频，验证选人页返回后仍能退出预览。
      await tester.tap(card);
      await tester.pumpAndSettle();
      if (platform == TargetPlatform.android) expect(backStates.last, isTrue);
      backStates.clear();
      await _verifyRecordMediaBack(tester, chat, platform, video: group);
      expect(backStates, isNot(contains(false)));
      expect(detail, findsOneWidget);
      await navigator.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(chat.isCurrent, isTrue);

      // 从关闭按钮或顶部遮罩离开后，下一次返回应能退出聊天。
      for (final useMask in [false, true]) {
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(detail, findsOneWidget);
        if (useMask) {
          // SmartDialog 5.1.1 按真实时钟对所有遮罩共用 500 毫秒间隔。
          // iOS 前缘由面板直接处理，其余平台需隔开相邻用例的遮罩点击。
          if (platform != TargetPlatform.iOS) {
            await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 510)));
          }
          await tester.tapAt(const Offset(4, 4));
        } else {
          await tester
              .tap(find.bySemanticsIdentifier('tim.forward.merged.close'));
        }
        await tester.pumpAndSettle();
        expect(detail, findsNothing);
        expect(chat.popGestureEnabled, isTrue);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('来源会话列表'), findsOneWidget);
      if (platform == TargetPlatform.android) expect(backStates.last, isFalse);
    },
        variant: const TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.ohos,
        }));
  }

  testWidgets('聊天点击合并记录后通过全局Sheet显示正文、滚动并关闭', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    sdk.messages.chronologicalHistory = [_Message('merged', isMerged: true)];
    sdk.messages.mergedContents = [
      _Message('record-0'),
      _Message('record-1'),
      _Message('record-2', isSelfOverride: true),
      _Message('nested', isMerged: true),
      for (var i = 4; i < 20; i++) _Message('record-$i'),
    ];
    var forwarded = 0;
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
      navigatorObservers: [AppDialog.observer],
      builder: AppDialog.init(),
      home: ChatPage(
          messageListConfig: ChatMessageListConfig(
              isShowRightAvatar: true,
              textBubbleCornerRadius: 8,
              forwardHandler: (_, request) async {
                forwarded++;
                return false;
              }),
          conversation: ConversationInfo(
              conversationID: 'c2c_visual', type: ConversationType.c2c)),
    )));
    await tester.pumpAndSettle();
    Color currentMask() => tester
        .widgetList<Container>(find.byType(Container))
        .map((widget) => widget.color)
        .whereType<Color>()
        .singleWhere((color) =>
            color.a > 0 &&
            color.a < 1 &&
            color.r == 0 &&
            color.g == 0 &&
            color.b == 0);
    // 先读取普通弹窗实际渲染的遮罩，再对照生产合并详情入口，避免两者独立取色。
    final alert = AppDialog.showAlert(content: '遮罩对照');
    await tester.pumpAndSettle();
    final normalMask = currentMask();
    final dismissAlert = AppDialog.dismiss();
    await tester.pumpAndSettle();
    await dismissAlert;
    await alert;
    await tester.tap(find.byType(MergedMessageWidget));
    await tester.pumpAndSettle();
    expect(currentMask(), normalMask);
    expect(tester.takeException(), isNull);
    final detail = find.byType(MergedMessageDetailPage);
    expect(detail, findsOneWidget);
    // 设计保留顶部安全区及12像素留白，整张Sheet与正文都使用白色承载面。
    final sheet =
        find.ancestor(of: detail, matching: find.byType(Material)).first;
    final sheetBounds = tester.getRect(sheet);
    expect(sheetBounds.height, closeTo(844 - 44 - 12, .01));
    expect(sheetBounds.top, closeTo(44 + 12, .01));
    expect(tester.getSize(detail).height, closeTo(844 - 44 - 24 - 12, .01));
    const colors = AppNormalColorScheme();
    final detailScaffold =
        find.descendant(of: detail, matching: find.byType(Scaffold));
    final header = find.descendant(of: detail, matching: find.byType(AppBar));
    expect(tester.widget<Material>(sheet).color, colors.surface);
    expect(tester.widget<Scaffold>(detailScaffold).backgroundColor,
        colors.surface);
    expect(tester.widget<AppBar>(header).backgroundColor, colors.surface);
    expect(tester.widget<AppBar>(header).scrolledUnderElevation, 0);
    expect(tester.getSize(header).height, 48);
    expect(tester.widget<Scaffold>(detailScaffold).primary, isFalse);
    final closeButton = find.bySemanticsIdentifier('tim.forward.merged.close');
    final closeTop = tester.getTopLeft(closeButton).dy;
    final items = tester
        .widgetList<MessageItem>(
            find.descendant(of: detail, matching: find.byType(MessageItem)))
        .toList();
    final first = items.singleWhere((item) => item.message.msgID == 'record-0');
    final second =
        items.singleWhere((item) => item.message.msgID == 'record-1');
    final outgoing =
        items.singleWhere((item) => item.message.msgID == 'record-2');
    expect(first.maxWidth, 390 - 32);
    expect(second.isContinuation, isTrue);
    expect(outgoing.message.isSentBySelf, isTrue);
    expect(outgoing.isContinuation, isFalse);
    expect(
        tester.getTopLeft(find.byWidget(second)).dy -
            tester.getBottomLeft(find.byWidget(first)).dy,
        closeTo(8, .01));
    for (final item in items) {
      expect(item.isInMergedDetailView, isTrue);
      expect(item.config.forwardHandler, isNull);
      expect(item.config.isSupportForward, isFalse);
      expect(item.config.isSupportMultiSelect, isFalse);
      expect(item.config.isSupportDelete, isFalse);
      expect(item.config.enableReadReceipt, isFalse);
      expect(item.config.textBubbleCornerRadius, 8);
    }
    // 来源已配置转发，详情仍不能长按打开菜单或执行转发。
    final body = find.descendant(
        of: find.byWidget(first), matching: find.byType(TextMessageWidget));
    await tester.longPress(body);
    await tester.pumpAndSettle();
    expect(find.byType(MessageActionSheet), findsNothing);
    expect(forwarded, 0);
    final semantics = find.descendant(
        of: detail,
        matching: find.byWidgetPredicate((widget) =>
            widget is Semantics &&
            widget.properties.identifier?.startsWith('tim.record.message.') ==
                true));
    expect(semantics, findsWidgets);
    expect(
        tester
            .widgetList<Semantics>(semantics)
            .every((widget) => widget.properties.onLongPress == null),
        isTrue);
    // 点击包内合并卡片仍打开只读预览，关闭后回到原详情。
    await tester.tap(find.descendant(
        of: detail, matching: find.byType(MergedMessageWidget)));
    await tester.pumpAndSettle();
    expect(find.byType(MergedMessageDetailPage), findsNWidgets(2));
    await tester
        .tap(find.bySemanticsIdentifier('tim.forward.merged.close').last);
    await tester.pumpAndSettle();
    expect(detail, findsOneWidget);
    expect(
        find.descendant(of: detail, matching: find.byType(TextMessageWidget)),
        findsWidgets);
    final list = find.descendant(
        of: detail, matching: find.byType(ScrollablePositionedList));
    // 详情位于全局浮层而非页面路由下，滚动更新也不能强制依赖PageStorage。
    expect(PageStorage.maybeOf(tester.element(list)), isNull);
    await tester.drag(list, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet), sheetBounds);
    expect(tester.getTopLeft(closeButton).dy, closeTop);
    expect(tester.takeException(), isNull);
    await tester.tap(closeButton);
    await tester.pumpAndSettle();
    expect(detail, findsNothing);
    expect(find.byType(ChatPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宿主本地删除收到成功标识后才清理首屏候选，空回执保留原消息', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox.shrink();
    })));
    final message = MessageInfo(
        msgID: 'local',
        status: MessageStatus.sendSuccess,
        messageType: MessageType.text,
        messagePayload: TextMessagePayload(text: '本地正文'),
        from: MessageSenderInfo(userID: 'peer'));
    for (final succeeds in [false, true]) {
      var removed = 0;
      final callbacks = DefaultMessageMenuCallbacks(
        context: context,
        messageListStore: _UnusedMenuListStore(),
        messageActionStore: _UnusedMenuActionStore(),
        conversationID: 'c2c_peer',
        config: ChatMessageListConfig(
            localDeleteHandler: (_) async => succeeds ? [message.msgID] : []),
        onDeleted: () => removed++,
      );
      callbacks.onDeleteMessage(message);
      await tester.pumpAndSettle();
      expect(removed, succeeds ? 1 : 0);
    }
  });

  testWidgets('基类导航展示全局实时未读与统一姓名，0隐藏且超过99封顶', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    // 编辑交互必须使用仍在五分钟有效期内的消息，不能依赖测试执行时的时钟。
    sdk.messages.chronologicalHistory = [
      _Message('editable',
          timestampOverride: DateTime.now().millisecondsSinceEpoch ~/ 1000)
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    final unread = ValueNotifier<int>(0);
    addTearDown(unread.dispose);
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
      home: ChatPage(
          conversation: ConversationInfo(
              conversationID: 'c2c_visual',
              type: ConversationType.c2c,
              title: '旧标题'),
          displayName: '姓名 (昵称)',
          totalUnreadCount: unread),
    )));
    await tester.pumpAndSettle();
    expect(find.text('姓名 (昵称)'), findsOneWidget);
    expect(find.text('旧标题'), findsNothing);
    expect(
        find.byWidgetPredicate((w) =>
            w is Semantics && w.properties.identifier == 'tim.chat.unread'),
        findsNothing);
    for (final count in [1, 9, 10, 99, 100]) {
      unread.value = count;
      await tester.pump();
      final label = find.text(count > 99 ? '99+' : '$count');
      expect(label, findsOneWidget);
      final badge = find.descendant(
        of: find.byWidgetPredicate((w) =>
            w is Semantics && w.properties.identifier == 'tim.chat.unread'),
        matching: find.byType(Container),
      );
      final badgeSize = tester.getSize(badge);
      final textSize = tester.getSize(label);
      expect(tester.widget<Text>(label).style!.color,
          tester.element(label).appColors.textPrimary);
      expect(badgeSize.height, textSize.height);
      expect(
          badgeSize.width,
          closeTo(
              textSize.width <= textSize.height
                  ? textSize.height
                  : textSize.width + 8,
              .01));
      expect(
          (tester.widget<Container>(badge).decoration as BoxDecoration)
              .borderRadius,
          BorderRadius.circular(badgeSize.height / 2));
    }
    expect(tester.getCenter(find.text('姓名 (昵称)')).dx,
        closeTo(tester.getCenter(find.byType(AppBaseNavigationBar)).dx, .01));
    unread.value = 0;
    await tester.pump();
    expect(find.text('99+'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    unread.value = 3;
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('抖一抖搜索定位首条，保留原始消息，实时增长只缩放次数', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final history = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    V2TimMessage shake(int second, {int status = 2}) {
      final custom = V2TimCustomElem(
          data: jsonEncode({
        'businessID': 'oa_window_shake',
        'version': 1,
        'payload': {'senderName': '张三', 'targetName': '李四'},
      }));
      return V2TimMessage.fromJson({
        'message_msg_id': 'shake-$second',
        'message_status': status,
        'message_conv_type': 1,
        'message_conv_id': 'visual',
        'message_sender': 'visual',
        'message_is_from_self': false,
        'message_server_time': 1800000000 + second,
        'message_risk_type_identified': 0,
        'message_elem_array': [custom.toJson()],
      })
        ..customElem = custom;
    }

    // 通过 SDK 历史回包进入聊天，失败和发送中记录不占行也不打断分组。
    var ids = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      MessageList(
        conversationID: 'c2c_visual',
        locateMessage: ChatUtil.convertToUIMessage(shake(5)),
        onMessagesChanged: (messages) =>
            ids = messages.map((m) => m.msgID).toList(),
      ),
    ]))));
    await tester.pump(const Duration(milliseconds: 200));
    history.complete(V2TimValueCallback(code: 0, desc: '', data: [
      shake(5),
      shake(4, status: 3),
      shake(3, status: 1),
      shake(0),
    ]));
    await tester.pumpAndSettle();
    expect(ids, ['shake-5', 'shake-0']);
    final row = tester.widget<MessageItem>(find.byType(MessageItem));
    expect(row.message.msgID, 'shake-0');
    expect(row.isHighlighted, isTrue);
    expect(find.text(' x2'), findsOneWidget);

    // 实时消息重新播放次数动画，重复回流不叠加，恰好十秒另起一行。
    sdk.messages.listener!.onRecvNewMessage(shake(9));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final scale =
        find.ancestor(of: find.text(' x3'), matching: find.byType(Transform));
    expect(tester.widget<Transform>(scale.first).transform.getMaxScaleOnAxis(),
        greaterThan(1));
    await tester.pumpAndSettle();
    sdk.messages.listener!.onRecvNewMessage(shake(0));
    sdk.messages.listener!.onRecvNewMessage(shake(10));
    await tester.pumpAndSettle();
    expect(find.text(' x3'), findsOneWidget);
    expect(find.byType(MessageItem), findsNWidgets(2));
    expect(ids, ['shake-10', 'shake-9', 'shake-5', 'shake-0']);

    // 手机发送成功由本地通知加入同一窗口，反向发送必须单独计数。
    for (final second in [11, 12]) {
      final sent = ChatUtil.convertToUIMessage(shake(second))
        ..from = MessageSenderInfo(userID: 'me')
        ..isSentBySelf = true;
      publishSentChatMessage('c2c_visual', sent);
      await tester.pumpAndSettle();
    }
    expect(find.byType(MessageItem), findsNWidgets(3));
    expect(find.text(' x2'), findsOneWidget);
    expect(find.text(' x3'), findsOneWidget);
    expect(ids.take(2), ['shake-12', 'shake-11']);
  });

  testWidgets('桌面拒接的缓存、实时回执和云端历史只生成一个单聊气泡', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final history = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    V2TimMessage reject(String id, String invite) {
      final custom = V2TimCustomElem(
          data: jsonEncode({
        'businessID': 1,
        'inviteID': invite,
        'actionType': 4,
        'inviter': 'visual',
        'inviteeList': ['callee'],
        'data': {'businessID': 'rtc_call', 'call_type': 2},
      }));
      return V2TimMessage.fromJson({
        'message_msg_id': id,
        'message_status': 2,
        'message_conv_type': 1,
        'message_conv_id': 'visual',
        'message_sender': 'callee',
        'message_is_from_self': true,
        'message_server_time': 123,
        'message_risk_type_identified': 0,
        'message_elem_array': [custom.toJson()],
      })
        ..customElem = custom;
    }

    final cached = reject('cached', 'one');
    final synced = reject('synced', 'one');
    await tester.pumpWidget(AppUserAvatarScope(
      accountId: 'callee',
      requestUsers: null,
      child: MaterialApp(
        home: Column(children: [
          MessageList(
            conversationID: 'c2c_visual',
            localMessagesLoader: () async =>
                [ChatUtil.convertToUIMessage(cached)],
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('已拒绝'), findsOneWidget);
    sdk.messages.listener!.onRecvNewMessage(synced);
    await tester.pumpAndSettle();
    expect(find.text('已拒绝'), findsOneWidget);
    history.complete(
        V2TimValueCallback(code: 0, desc: '', data: [cached, synced]));
    await tester.pumpAndSettle();
    expect(find.text('已拒绝'), findsOneWidget);
    sdk.messages.listener!.onRecvNewMessage(reject('redial', 'two'));
    await tester.pumpAndSettle();
    expect(find.text('已拒绝'), findsNWidgets(2));
  });

  testWidgets('本机窗口在云端完成前显示，实时消息和云端合并后无重复且不清空本地', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    final cloud = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    var readCalls = 0;
    final windows = <Set<String>>[];
    await tester.pumpWidget(MaterialApp(
        home: Column(children: [
      MessageList(
        conversationID: 'c2c_visual',
        localMessagesLoader: () async =>
            [ChatUtil.convertToUIMessage(_Message('second'))],
        onInitialMessagesLoaded: () => readCalls++,
        onMessagesChanged: (messages) =>
            windows.add(messages.map((message) => message.msgID).toSet()),
      )
    ])));
    await tester.pumpAndSettle();
    expect(find.byType(TextMessageWidget), findsOneWidget);
    expect(readCalls, 0);
    expect(sdk.messages.historyCalls, 1);
    windows.clear();
    // 同一帧两次 SDK 通知只向宿主交付最终消息窗口。
    for (final listener in [...sdk.messages.listeners]) {
      listener.onRecvNewMessage(_Message('third'));
      listener.onRecvNewMessage(_Message('fourth'));
    }
    await tester.pumpAndSettle();
    expect(windows, [
      unorderedEquals(['second', 'third', 'fourth'])
    ]);
    cloud.complete(
        V2TimValueCallback(code: 0, desc: '', data: [_Message('second')]));
    await tester.pumpAndSettle();
    final ids = tester
        .widgetList<MessageItem>(find.byType(MessageItem))
        .map((w) => w.message.msgID)
        .toList();
    expect(ids.toSet(), {'second', 'third', 'fourth'});
    expect(ids.length, 3);
    expect(readCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('快速重进时本机读取挂起仍能显示云端消息', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    final navigator = GlobalKey<NavigatorState>();
    final firstRead = Completer<List<MessageInfo>>();
    final secondRead = Completer<List<MessageInfo>>();
    final cloud = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    var unreadClears = 0;
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: const SizedBox.shrink(),
    ));

    void open(Completer<List<MessageInfo>> local) {
      unawaited(navigator.currentState!.push(PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, __, ___) => Scaffold(
          body: Column(children: [
            MessageList(
              conversationID: 'c2c_visual',
              startAtLatest: true,
              localMessagesLoader: () => local.future,
              onInitialMessagesLoaded: () => unreadClears++,
            ),
          ]),
        ),
      )));
    }

    open(firstRead);
    await tester.pump();
    navigator.currentState!.pop();
    open(secondRead);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 350));
    // 两次本机读取都未完成时，只有重进后的页面应发起云端请求。
    expect(sdk.messages.historyCalls, 1);
    expect(unreadClears, 0);

    cloud.complete(
        V2TimValueCallback(code: 0, desc: '', data: [_Message('second')]));
    await tester.pumpAndSettle();
    expect(find.byType(TextMessageWidget), findsOneWidget);
    expect(unreadClears, 1);

    // 旧路由和已超时的本地回包都不能覆盖当前首屏。
    firstRead.complete([ChatUtil.convertToUIMessage(_Message('first'))]);
    secondRead.complete([ChatUtil.convertToUIMessage(_Message('third'))]);
    await tester.pumpAndSettle();
    expect(tester.widget<MessageItem>(find.byType(MessageItem)).message.msgID,
        'second');
    expect(sdk.messages.historyCalls, 1);
    expect(tester.takeException(), isNull);
  });

  for (final groupId in ['visual', null]) {
    testWidgets('${groupId == null ? '单聊' : '群聊'}本机窗口覆盖两页时，在线接管后仍能自动补出更早的气泡',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/single');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final history = List.generate(
        41,
        (i) => _Message('entry-$i',
            groupId: groupId, timestampOverride: 1700000000 + i),
      );
      sdk.messages
        ..limitHistoryPages = true
        ..chronologicalHistory = history;
      // 前两页大部分记录不可见，第二页接管本机气泡时列表索引不变。
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            MessageList(
              conversationID: groupId == null ? 'c2c_visual' : 'group_visual',
              startAtLatest: true,
              config: ChatMessageListConfig(hiddenMessageIDs: {
                for (var i = 1; i < 40; i++)
                  if (i != 20) 'entry-$i',
              }),
              localMessagesLoader: () async => history
                  .skip(1)
                  .toList()
                  .reversed
                  .map(ChatUtil.convertToUIMessage)
                  .toList(),
              historyConfig: ChatMessageHistoryConfig(
                load: ({required beforeTimestamp, required cursor}) async =>
                    (messages: <MessageInfo>[], nextCursor: null),
                buildEntry: (context, {required status, required onLoad}) =>
                    const SizedBox.shrink(),
              ),
            ),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      expect(sdk.messages.historyCursors, [null, 'entry-21', 'entry-1']);
      expect(
          tester
              .widgetList<MessageItem>(find.byType(MessageItem))
              .map((w) => w.message.msgID),
          unorderedEquals(['entry-40', 'entry-20', 'entry-0']));
    });
  }

  testWidgets('普通群聊转场先布局可见消息，结束后恢复屏外缓冲', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    final navigator = GlobalKey<NavigatorState>();
    final message = _Message('second', groupId: 'visual');
    sdk.messages.chronologicalHistory = [message];
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: const SizedBox.shrink(),
    ));
    final route = PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (_, __, ___) => Scaffold(
        body: Column(children: [
          MessageList(
            conversationID: 'group_visual',
            startAtLatest: true,
            localMessagesLoader: () async =>
                [ChatUtil.convertToUIMessage(message)],
          ),
        ]),
      ),
      transitionsBuilder: (_, animation, __, child) =>
          FadeTransition(opacity: animation, child: child),
    );
    unawaited(navigator.currentState!.push(route));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    final list = find.byType(ScrollablePositionedList);
    expect(route.animation!.status, AnimationStatus.forward);
    expect(tester.widget<ScrollablePositionedList>(list).cacheExtent, 0);
    expect(find.byType(TextMessageWidget), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.widget<ScrollablePositionedList>(list).cacheExtent,
        RenderAbstractViewport.defaultCacheExtent);
    expect(find.byType(TextMessageWidget), findsOneWidget);
  });

  testWidgets('本地窗口已滚到历史时，云端补到己方历史也保持当前消息锚点', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    final cloud = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    final stamp = DateTime(2026, 10, 30, 12).millisecondsSinceEpoch ~/ 1000;
    final raw = List.generate(
        20, (i) => _Message('local-${i + 1}', timestampOverride: stamp + i));
    await tester.pumpWidget(MaterialApp(
        home: Column(children: [
      MessageList(
          conversationID: 'c2c_visual',
          localMessagesLoader: () async =>
              raw.reversed.map(ChatUtil.convertToUIMessage).toList())
    ])));
    await tester.pumpAndSettle();
    final list = tester.widget<ScrollablePositionedList>(
        find.byType(ScrollablePositionedList));
    list.itemScrollController!.jumpTo(index: 10, alignment: .1);
    await tester.pumpAndSettle();
    final target = find.byWidgetPredicate(
        (w) => w is MessageItem && w.message.msgID == 'local-10');
    final top = tester.getTopLeft(target).dy;
    cloud.complete(V2TimValueCallback(code: 0, desc: '', data: [
      _Message('synced-self',
          timestampOverride: stamp + 30, isSelfOverride: true),
      ...raw.reversed.take(18)
    ]));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(target).dy, closeTo(top, .01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地消息在云端失败后保留，显式定位不调用最新本地加载器', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    var localCalls = 0;
    for (final locate in [false, true]) {
      final sdk = _Sdk('/single');
      TencentImSDKPlugin.v2TIMManager = sdk;
      MessageList.clearViewportSnapshots();
      final cloud = sdk.messages.historyGate =
          Completer<V2TimValueCallback<List<V2TimMessage>>>();
      await tester.pumpWidget(MaterialApp(
          home: Column(children: [
        MessageList(
            conversationID: 'c2c_visual',
            locateMessage:
                locate ? ChatUtil.convertToUIMessage(_Message('first')) : null,
            localMessagesLoader: () async {
              localCalls++;
              return [ChatUtil.convertToUIMessage(_Message('second'))];
            })
      ])));
      await tester.pumpAndSettle();
      expect(localCalls, 1);
      cloud.complete(V2TimValueCallback(code: 1, desc: '离线'));
      await tester.pumpAndSettle();
      if (!locate) expect(find.byType(TextMessageWidget), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('富文本上传跨窗口刷新保留同一气泡，失败后重进只显示本会话重试入口', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _BannerSdk();
    sdk.messages.chronologicalHistory = [];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() async {
      await LoginStore.shared.logout();
      TencentImSDKPlugin.v2TIMManager = original;
    });
    await LoginStore.shared
        .login(sdkAppID: 1, userID: 'guest', userSig: '测试签名');
    const conversation = 'c2c_visual';
    final result = Completer<CompletionHandler>();
    final task = PendingRichContentMessage(
      draft: const RichContentDraft(
          blocks: [RichContentDraftTextBlock(1, '待发送正文')]),
      conversationID: conversation,
      option: SendMessageOption(),
      guard: ActionGuard(),
      store: MessageInputStore.create(conversationID: conversation),
      mediaSender: (_) => result.future,
    );
    final row = find.byWidgetPredicate((widget) =>
        widget is MessageItem && widget.message.msgID == task.message.msgID);
    final retry =
        find.bySemanticsIdentifier('tim.message.retry.${task.message.msgID}');
    final snapshots = <List<MessageInfo>>[];
    Future<void> show(String id) async {
      // 每次都从空 SDK 历史重新进入，不能依赖上一个列表的视口快照。
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Column(children: [
        MessageList(
          key: UniqueKey(),
          conversationID: id,
          startAtLatest: true,
          onMessagesChanged: snapshots.add,
        ),
      ]))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    await show(conversation);
    final sent = task.send();
    // 先投递 SDK 异步通知，再布局同一轮发布的任务。
    await tester.pump();
    await tester.pump();
    expect(row, findsOneWidget);
    await show('c2c_other');
    expect(row, findsNothing);
    await show(conversation);
    expect(row, findsOneWidget);
    expect(retry, findsNothing);
    result.complete(CompletionHandler()..errorCode = -1);
    await tester.pump();
    expect((await sent).isSuccess, isFalse);
    await tester.pump();
    expect(retry, findsOneWidget);
    await show(conversation);
    expect(row, findsOneWidget);
    expect(retry, findsOneWidget);
    expect(snapshots, isNotEmpty);
    expect(snapshots.expand((window) => window), isEmpty);
    expect(sdk.messages.deleteCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('较早的文件上传完成后仍显示在后来发送的文件上方', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Sdk('/single');
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    const conversationId = 'c2c_visual';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          MessageList(
            conversationID: conversationId,
            localMessagesLoader: () async => [],
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();

    MessageInfo uploading(String id, int timestamp) => MessageInfo(
          msgID: id,
          isSentBySelf: true,
          status: MessageStatus.sending,
          timestamp: timestamp,
          messageType: MessageType.file,
          messagePayload: FileMessagePayload(fileName: '$id.pdf', fileSize: 1),
        );
    void begin(MessageInfo message) => notificationCenter.post(
          MessageSendNotifyKey.messageSendBegin,
          MessageSendEventData(
              conversationID: conversationId, message: message),
        );
    Finder row(String id) => find.byWidgetPredicate(
          (widget) => widget is MessageItem && widget.message.msgID == id,
        );
    final first = uploading('oa_upload_first', 100);
    final second = uploading('oa_upload_second', 101);
    begin(first);
    begin(second);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.getTopLeft(row(first.msgID)).dy,
        lessThan(tester.getTopLeft(row(second.msgID)).dy));

    // SDK 先追加正式消息，宿主稍后删除本地占位。
    begin(MessageInfo(
      msgID: 'sdk-first',
      isSentBySelf: true,
      status: MessageStatus.sending,
      timestamp: 102,
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        extensionInfo: first.msgID,
        customData: const BigFileMessage(
                url: 'https://files.test/first.pdf', name: 'first.pdf', size: 1)
            .toCustomData(),
      ),
    ));
    await tester.pump();
    expect(row(first.msgID), findsNothing);
    notificationCenter.post(MessageActionNotifyKey.messageDelete,
        MessageDeleteEventData(messageIDList: [first.msgID]));
    await tester.pump();
    expect(tester.getTopLeft(row('sdk-first')).dy,
        lessThan(tester.getTopLeft(row(second.msgID)).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('单聊文件和视频从上传切换为已发送时卡片尺寸不变', (tester) async {
    const file = BigFileMessage(
        url: 'https://files.test/a.mp4', name: '压缩视频.mp4', size: 104857601);
    final uploading = MessageInfo(
      msgID: 'album_upload',
      isSentBySelf: true,
      status: MessageStatus.sending,
      messageType: MessageType.file,
      messagePayload: FileMessagePayload(
          fileName: file.name, fileSize: file.size, filePath: '/cache/a.mp4'),
    );
    final sent = MessageInfo(
      msgID: 'sent',
      isSentBySelf: true,
      status: MessageStatus.sendSuccess,
      messageType: MessageType.custom,
      needReadReceipt: true,
      conversationType: ConversationType.c2c,
      messagePayload: CustomMessagePayload(customData: file.toCustomData()),
    );
    Future<Rect> card(MessageInfo message, bool receipt,
        [Type type = FileMessageWidget]) async {
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox(
            width: 358,
            child: MessageItem(
              message: message,
              conversationID: 'c2c_visual',
              maxWidth: 358,
              config: ChatMessageListConfig(
                isShowRightAvatar: true,
                enableReadReceipt: receipt,
                fileTransfers: const {
                  'album_upload': ChatFileTransferView(progress: .5)
                },
              ),
              messageListStore: _UnusedMenuListStore(),
              isHighlighted: false,
            ),
          ),
        ),
      ));
      return tester.getRect(find.byType(type));
    }

    final initial = await card(uploading, true);
    for (final receipt in [false, true]) {
      final completed = await card(sent, receipt);
      expect(completed.size, initial.size);
      expect(completed.right, initial.right);
    }
    final video = MessageInfo(
      msgID: 'video',
      isSentBySelf: true,
      status: MessageStatus.sending,
      messageType: MessageType.video,
      needReadReceipt: true,
      conversationType: ConversationType.c2c,
      messagePayload: VideoMessagePayload(
          videoSnapshotPath: 'https://files.test/cover.jpg',
          videoSnapshotWidth: 1920,
          videoSnapshotHeight: 1080),
    );
    final videoUploading = await card(video, true, VideoMessageWidget);
    video.status = MessageStatus.sendSuccess;
    final videoSent = await card(video, true, VideoMessageWidget);
    expect(videoSent.size, videoUploading.size);
    expect(videoSent.right, videoUploading.right);
    expect(tester.takeException(), isNull);
  });

  testWidgets('双向头像聚合保留列宽和8像素间距，每条气泡保持独立', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    final stamp = DateTime(2026, 10, 30, 12).millisecondsSinceEpoch ~/ 1000;
    sdk.messages.chronologicalHistory = [
      _Message('incomingA', timestampOverride: stamp),
      _Message('incomingB', timestampOverride: stamp + 30),
      _Message('outgoingA',
          timestampOverride: stamp + 40, isSelfOverride: true),
      _Message('outgoingB',
          timestampOverride: stamp + 60, isSelfOverride: true),
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    await tester.pumpWidget(MaterialApp(
        home: Column(children: [
      MessageList(
          conversationID: 'c2c_visual',
          aggregateMessages: true,
          config: const ChatMessageListConfig(isShowRightAvatar: true))
    ])));
    await tester.pumpAndSettle();
    Finder item(String id) => find
        .byWidgetPredicate((w) => w is MessageItem && w.message.msgID == id);
    Finder bubble(String id) =>
        find.descendant(of: item(id), matching: find.byType(TextMessageWidget));
    for (final prefix in ['incoming', 'outgoing']) {
      expect(tester.widget<MessageItem>(item('${prefix}A')).isContinuation,
          isFalse);
      expect(tester.widget<MessageItem>(item('${prefix}B')).isContinuation,
          isTrue);
      final hidden = find.descendant(
          of: item('${prefix}B'), matching: find.byType(Visibility));
      expect(
          tester
              .widgetList<Visibility>(hidden)
              .any((w) => !w.visible && w.maintainSize),
          isTrue);
      final first = tester.getRect(bubble('${prefix}A'));
      final next = tester.getRect(bubble('${prefix}B'));
      expect(prefix == 'incoming' ? next.left : next.right,
          closeTo(prefix == 'incoming' ? first.left : first.right, .01));
      expect(next.top - first.bottom, closeTo(8, .01));
    }
    expect(find.byType(TextMessageWidget), findsNWidgets(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('同秒实时插入对端消息后，己方下一条重新开始头像组', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    final stamp = DateTime(2026, 10, 30, 12).millisecondsSinceEpoch ~/ 1000;
    // 足够长的同秒窗口会触发旧排序的换位，打乱对端消息插入的位置。
    sdk.messages.chronologicalHistory = List.generate(
        40, (index) => _Message('history-$index', timestampOverride: stamp));
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    await tester.pumpWidget(MaterialApp(
      home: Column(children: [
        MessageList(
          conversationID: 'c2c_visual',
          aggregateMessages: true,
          localMessagesLoader: () async => [],
          config: const ChatMessageListConfig(isShowRightAvatar: true),
        ),
      ]),
    ));
    await tester.pumpAndSettle();

    Future<void> append(String id, {required bool isSelf}) async {
      final message =
          _Message(id, timestampOverride: stamp, isSelfOverride: isSelf);
      sdk.messages.listener!.onRecvNewMessage(message);
      await tester.pumpAndSettle();
    }

    Finder item(String id) => find.byWidgetPredicate(
        (widget) => widget is MessageItem && widget.message.msgID == id);
    bool continues(String id) =>
        tester.widget<MessageItem>(item(id)).isContinuation;
    await append('selfFirst', isSelf: true);
    await append('selfSecond', isSelf: true);
    expect(continues('selfSecond'), isTrue);
    await append('peer', isSelf: false);
    await append('selfRestart', isSelf: true);
    expect(continues('peer'), isFalse);
    expect(continues('selfRestart'), isFalse);
    await append('selfNext', isSelf: true);
    expect(continues('selfNext'), isTrue);
    final ids = ['selfFirst', 'selfSecond', 'peer', 'selfRestart', 'selfNext'];
    final positions = ids.map((id) => tester.getTopLeft(item(id)).dy).toList();
    expect(positions, orderedEquals(positions.toList()..sort()));
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续通话记录按展示方聚合，切换气泡侧时显示首条头像', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final cloud = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    final stamp = DateTime(2026, 10, 30, 12).millisecondsSinceEpoch ~/ 1000;
    MessageInfo incomingCall(String id, int timestamp, bool sentBySelf) =>
        MessageInfo(
          msgID: id,
          timestamp: timestamp,
          isSentBySelf: sentBySelf,
          from: MessageSenderInfo(userID: sentBySelf ? 'self' : 'visual'),
          to: 'visual',
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(
            customData: '{"actionType":1,"data":{"businessID":"av_call",'
                '"call_type":2,"call_end":4,"data":{"cmd":"hangup",'
                '"inviter":"visual"}}}',
          ),
        );
    await tester.pumpWidget(MaterialApp(
      home: Column(children: [
        MessageList(
          conversationID: 'c2c_visual',
          aggregateMessages: true,
          config: const ChatMessageListConfig(isShowRightAvatar: true),
          localMessagesLoader: () async => [
            MessageInfo(
              msgID: 'outgoingText',
              timestamp: stamp,
              from: MessageSenderInfo(userID: 'self'),
              isSentBySelf: true,
              messageType: MessageType.text,
              messagePayload: TextMessagePayload(text: '1'),
            ),
            // 两次来电由不同一方挂断，信令方向不同，气泡都在对端一侧。
            incomingCall('firstCall', stamp + 10, true),
            incomingCall('secondCall', stamp + 20, false),
          ],
        ),
      ]),
    ));
    await tester.pumpAndSettle();
    Finder item(String id) => find.byWidgetPredicate(
        (widget) => widget is MessageItem && widget.message.msgID == id);
    Finder bubble(String id) =>
        find.descendant(of: item(id), matching: find.byType(TextMessageWidget));
    expect(
        tester.widget<MessageItem>(item('firstCall')).isContinuation, isFalse);
    expect(
        tester.widget<MessageItem>(item('secondCall')).isContinuation, isTrue);
    final outgoing = tester.getRect(bubble('outgoingText'));
    final firstCall = tester.getRect(bubble('firstCall'));
    final secondCall = tester.getRect(bubble('secondCall'));
    expect(firstCall.left, lessThan(outgoing.left));
    expect(secondCall.left, closeTo(firstCall.left, .01));
    expect(secondCall.top - firstCall.bottom, closeTo(8, .01));
    cloud.complete(V2TimValueCallback(code: 1, desc: '离线'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  final deleteConversation = ValueVariant({
    ConversationType.c2c,
    ConversationType.group,
  });
  testWidgets('仅成功消息可删除，二次确认取消零调用且删除成功通知宿主', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    final type = deleteConversation.currentValue!;
    final isGroup = type == ConversationType.group;
    final deleted = <String>[];
    Finder control(String id) => find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.identifier == id);
    for (final status in [1, 3, 2]) {
      Future<void> settle() async {
        if (status == 1) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump();
        } else {
          await tester.pumpAndSettle();
        }
      }

      final sdk = _Sdk('/single');
      sdk.messages.chronologicalHistory = [
        _Message('target',
            statusOverride: status,
            isSelfOverride: true,
            groupId: isGroup ? 'visual' : null)
      ];
      TencentImSDKPlugin.v2TIMManager = sdk;
      MessageList.clearViewportSnapshots();
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
        navigatorObservers: [AppDialog.observer],
        builder: AppDialog.init(),
        home: ChatPage(
            conversation: ConversationInfo(
                conversationID: isGroup ? 'group_visual' : 'c2c_visual',
                type: type),
            enableSuccessfulDelete: true,
            messageListConfig:
                const ChatMessageListConfig(isSupportDelete: false),
            messageInputConfig:
                ChatMessageInputConfig(actionGuard: ActionGuard()),
            messageStickyConfig: ChatMessageStickyConfig(
                pin: (_) async => null,
                bannerBuilder: (_, locate) => const SizedBox.shrink(),
                onMessagesChanged: (_) {},
                onMessagesDeleted: deleted.addAll,
                onInitialLoadFinished: () {})),
      )));
      await settle();
      await tester.longPress(find.byType(TextMessageWidget));
      await settle();
      final entry = control('tim.message.action.delete');
      expect(entry, status == 2 ? findsOneWidget : findsNothing);
      if (status == 2) {
        expect(tester.widget<Semantics>(entry).properties.enabled, isTrue);
        await tester.tap(entry);
        await settle();
        expect(sdk.messages.deleteCalls, 0);
        expect(deleted, isEmpty);
        await tester.tap(control('tim.message.delete.confirm.cancel'));
        await settle();
        expect(sdk.messages.deleteCalls, 0);
        expect(find.byType(TextMessageWidget), findsOneWidget);
        await tester.longPress(find.byType(TextMessageWidget));
        await settle();
        await tester.tap(control('tim.message.action.delete'));
        await settle();
        await tester.tap(control('tim.message.delete.confirm.confirm'));
        await settle();
        expect(sdk.messages.deleteCalls, 1);
        expect(deleted, ['target']);
        expect(find.byType(TextMessageWidget), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await settle();
    }
    expect(tester.takeException(), isNull);
  }, variant: deleteConversation);

  testWidgets('失败图标打开精确重发确认，取消不重试，确认恢复原上传任务', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    sdk.messages.chronologicalHistory = [
      _Message('failed', statusOverride: 3, isSelfOverride: true)
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    var retries = 0;
    Finder control(String id) => find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.identifier == id);
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
      navigatorObservers: [AppDialog.observer],
      builder: AppDialog.init(),
      home: ChatPage(
          conversation: ConversationInfo(
              conversationID: 'c2c_visual', type: ConversationType.c2c),
          enableSuccessfulDelete: true,
          messageInputConfig:
              ChatMessageInputConfig(actionGuard: ActionGuard()),
          messageListConfig:
              ChatMessageListConfig(isSupportDelete: false, fileTransfers: {
            'failed': ChatFileTransferView(
                failed: true,
                retry: () async {
                  retries++;
                  return CompletionHandler();
                })
          })),
    )));
    await tester.pumpAndSettle();
    final retry = control('tim.message.retry.failed');
    final indicator =
        find.descendant(of: retry, matching: find.byIcon(AppIcons.noticeLine));
    expect(indicator, findsOneWidget);
    expect(tester.getSize(retry), const Size.square(18));
    expect(find.descendant(of: retry, matching: find.byIcon(AppIcons.error)),
        findsNothing);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('发送失败，重发该消息？', findRichText: true), findsOneWidget);
    await tester.tap(control('tim.message.retry.confirm.cancel'));
    await tester.pumpAndSettle();
    expect(retries, 0);
    expect(sdk.messages.deleteCalls, 0);
    await tester.tap(control('tim.message.retry.failed'));
    await tester.pumpAndSettle();
    await tester.tap(control('tim.message.retry.confirm.confirm'));
    await tester.pumpAndSettle();
    expect(retries, 1);
    expect(sdk.messages.deleteCalls, 0);
    expect(tester.takeException(), isNull);
  });

  for (final (coldStart, isGroup) in [
    (false, false),
    (true, false),
    (true, true)
  ]) {
    testWidgets('离线提交保留失败气泡，重连仅允许手动重发（冷启动=$coldStart，群聊=$isGroup）',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _BannerSdk();
      sdk.messages.chronologicalHistory = [];
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() async {
        await LoginStore.shared.logout();
        TencentImSDKPlugin.v2TIMManager = original;
      });
      Future<void> login() async {
        final result = await LoginStore.shared
            .login(sdkAppID: 1, userID: 'guest', userSig: '测试签名');
        expect(result.isSuccess, isTrue);
      }

      if (!coldStart) await login();
      final conversation = ConversationInfo(
          conversationID: isGroup ? 'group_visual' : 'c2c_visual',
          type: isGroup ? ConversationType.group : ConversationType.c2c);
      final guard = ActionGuard();

      Future<void> show(
          {required bool disconnected, bool cached = false}) async {
        await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
            navigatorObservers: [AppDialog.observer],
            builder: AppDialog.init(),
            home: ChatPage(
              conversation: conversation,
              displayName: '测试会话',
              offlineComposerAccountId: 'guest',
              offlineMessages: cached ? const [] : null,
              connectionUnavailable: disconnected,
              messageInputConfig: ChatMessageInputConfig(actionGuard: guard),
            ),
          ),
        ));
        await tester.pumpAndSettle();
      }

      await show(disconnected: true, cached: coldStart);
      final input = find.byType(ExtendedEditableText);
      await tester
          .tap(input.evaluate().isEmpty ? find.text('发送给 测试会话') : input);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      tester.testTextInput.enterText('这条消息由用户手动重发');
      await tester.pumpAndSettle();
      await tester
          .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.send'));
      await tester.pumpAndSettle();
      final failed = find.byWidgetPredicate((widget) =>
          widget is Semantics &&
          (widget.properties.identifier
                  ?.startsWith('tim.message.retry.oa_offline_') ??
              false));
      final confirm =
          find.bySemanticsIdentifier('tim.message.retry.confirm.confirm');
      expect(failed, findsOneWidget);
      expect(sdk.messages.submittedTexts, isEmpty);

      // 离线再次确认不会发出，也不会增加另一条失败气泡。
      await tester.tap(failed);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pump(AppToast.defaultDuration);
      await tester.pumpAndSettle();
      expect(failed, findsOneWidget);
      expect(sdk.messages.submittedTexts, isEmpty);

      if (coldStart) await login();
      await show(disconnected: false);
      expect(failed, findsOneWidget);
      expect(sdk.messages.submittedTexts, isEmpty);

      await tester.tap(failed);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(sdk.messages.submittedTexts, ['这条消息由用户手动重发']);
      expect(sdk.messages.submittedTargets,
          [isGroup ? ('', 'visual') : ('visual', '')]);
      expect(find.text('这条消息由用户手动重发'), findsOneWidget);
      expect(sdk.messages.deleteCalls, 0);
      expect(failed, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('发送超时提示和原有重发入口可用，已送达不重复发送', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    final failed = ChatSendTimeout.markUnconfirmed(
      _Message('timedout', statusOverride: 3, isSelfOverride: true),
    );
    sdk.messages.chronologicalHistory = [failed];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        navigatorObservers: [AppDialog.observer],
        builder: AppDialog.init(),
        home: ChatPage(
          conversation: ConversationInfo(
            conversationID: 'c2c_visual',
            type: ConversationType.c2c,
          ),
          messageInputConfig:
              ChatMessageInputConfig(actionGuard: ActionGuard()),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    notificationCenter.post(
      MessageSendNotifyKey.messageSendFailed,
      MessageSendEventData(
        conversationID: 'c2c_visual',
        message: ChatUtil.convertToUIMessage(failed),
        code: ChatSendTimeout.message,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('消息发送超时，请重试'), findsOneWidget);
    await tester.pump(AppToast.defaultDuration);
    await tester.pumpAndSettle();

    final retry = find.bySemanticsIdentifier('tim.message.retry.timedout');
    await tester.tap(retry);
    await tester.pumpAndSettle();
    sdk.messages.confirmedSend = _Message('timedout', isSelfOverride: true);
    await tester.tap(
      find.bySemanticsIdentifier('tim.message.retry.confirm.confirm'),
    );
    await tester.pumpAndSettle();
    expect(sdk.messages.deleteCalls, 0);
    expect(retry, findsNothing);
    expect(find.text('timedout'), findsOneWidget);
  });

  testWidgets('本机首屏先过滤已删除消息，SDK迟到时保留仍有效的本地多选', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    final cloud = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: ChatPage(
      conversation:
          ConversationInfo(conversationID: 'c2c_visual', title: '本机窗口'),
      isShowAppBarActions: false,
      localMessagesLoader: () async => [
        ChatUtil.convertToUIMessage(_Message('first')),
        ChatUtil.convertToUIMessage(_Message('second')),
      ],
      messageListConfig: ChatMessageListConfig(
        hiddenMessageIDs: const {'first'},
        forwardHandler: (context, request) async => false,
      ),
    ))));
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .map((item) => item.message.msgID),
        ['second']);
    await tester.longPress(find.byType(TextMessageWidget).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        widget.properties.identifier == 'tim.message.action.multiSelect'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(MessageCheckbox).first);
    await tester.pumpAndSettle();
    // SDK尚未返回second时，实时third不能让本地已选项被错误剔除。
    for (final listener in [...sdk.messages.listeners]) {
      listener.onRecvNewMessage(_Message('third'));
    }
    await tester.pumpAndSettle();
    MessageItem selected() => tester
        .widgetList<MessageItem>(find.byType(MessageItem))
        .singleWhere((item) => item.message.msgID == 'second');
    expect(selected().isSelected, isTrue);
    cloud.complete(V2TimValueCallback(
        code: 0, desc: '', data: [_Message('first'), _Message('third')]));
    await tester.pumpAndSettle();
    expect(selected().isSelected, isTrue);
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .any((item) => item.message.msgID == 'first'),
        isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('聊天复用基类导航且列表紧贴导航和输入，编辑期间返回只退出编辑', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    sdk.messages.chronologicalHistory = [
      _Message('third',
          timestampOverride: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 1)
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    final navigator = GlobalKey<NavigatorState>();
    var settingsCalls = 0;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('会话列表')),
      ),
    ));
    unawaited(navigator.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => ChatPage(
        conversation: ConversationInfo(
          conversationID: 'c2c_visual',
          type: ConversationType.c2c,
          title: '测试会话',
        ),
        onOpenSettings: () async {
          settingsCalls++;
          return null;
        },
        messageEditConfig: ChatMessageEditConfig(
          canEdit: (_) => true,
          prepare: (_) async =>
              (text: 'original', richData: null, cloudCustomData: null, error: null),
          save: (_, __, ___) async => null,
          onMessageWindowChanged: (_) {},
        ),
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.byType(AppBaseNavigationBar), findsOneWidget);
    expect(
      tester
          .widget<AppBaseNavigationBar>(find.byType(AppBaseNavigationBar))
          .showBottomDivider,
      isTrue,
    );
    expect(find.text('测试会话'), findsOneWidget);
    expect(find.byIcon(AppIcons.back), findsOneWidget);
    expect(
      tester.getCenter(find.text('测试会话')).dx,
      closeTo(tester.getCenter(find.byType(AppBaseNavigationBar)).dx, .01),
    );
    final list = tester.getRect(find.byType(MessageOverlayAvoider));
    expect(
        list.top,
        closeTo(
            tester.getBottomLeft(find.byType(AppBaseNavigationBar)).dy, .01));
    expect(list.bottom,
        closeTo(tester.getTopLeft(find.byType(MessageInput)).dy, .01));
    final viewport = find.byType(ScrollablePositionedList);
    final outerPadding = tester.widget<Padding>(
        find.ancestor(of: viewport, matching: find.byType(Padding)).first);
    expect(outerPadding.padding.vertical, 0);
    // 设置入口仍由原聊天状态处理，不因导航栏迁移丢失回调。
    Finder control(String id) => find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.identifier == id);
    await tester.tap(control('tim.chat.settings'));
    await tester.pumpAndSettle();
    expect(settingsCalls, 1);
    await tester.longPress(find.byType(TextMessageWidget).first);
    await tester.pumpAndSettle();
    await tester.tap(control('tim.message.action.edit'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageEditComposer), findsOneWidget);
    await tester.tap(control('tim.chat.back'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageEditComposer), findsNothing);
    expect(find.byType(ChatPage), findsOneWidget);
    await tester.tap(control('tim.chat.back'));
    await tester.pumpAndSettle();
    expect(find.text('会话列表'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('仅接入宿主转发时也使用操作面板，多选可从真实聊天入口进入', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Sdk('/single');
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: ChatPage(
      conversation: ConversationInfo(
          conversationID: 'c2c_visual', type: ConversationType.c2c),
      messageListConfig: ChatMessageListConfig(
          isShowTimeMessage: false,
          forwardHandler: (context, request) async => false),
    ))));
    await tester.pumpAndSettle();
    final messageWindowTop = tester.getTopLeft(find.byType(MessageList)).dy;
    await tester.longPress(find.byType(TextMessageWidget).first);
    await tester.pumpAndSettle();
    expect(find.byType(MessageActionSheet), findsOneWidget);
    final id = tester
        .widget<MessageItem>(find.byType(MessageItem).first)
        .message
        .msgID;
    expect(find.bySemanticsIdentifier('tim.chat.message.$id'), findsOneWidget);
    await tester.tap(find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        widget.properties.identifier == 'tim.message.action.multiSelect'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .every((item) => item.isMultiSelectMode),
        isTrue);
    expect(find.byType(MultiSelectBottomBar), findsOneWidget);
    // 快选入口必须覆盖原消息窗口，不能再挤出顶部60像素的独立空白区。
    final messageWindow = tester.getRect(find.byType(MessageList));
    final selectBelow = tester.getRect(find.text('选择以下消息'));
    expect(messageWindow.top, messageWindowTop);
    expect(selectBelow.top, greaterThanOrEqualTo(messageWindow.top));
    expect(selectBelow.bottom, lessThan(messageWindow.top + 60));
    final boundary = tester.getCenter(find.text('选择以下消息')).dy;
    final before =
        tester.widgetList<MessageItem>(find.byType(MessageItem)).toList();
    final expected = {
      for (final item in before)
        if (tester.getTopLeft(find.byWidget(item)).dy >= boundary)
          item.message.msgID,
    };
    expect(expected, isNotEmpty);
    expect(expected.length, lessThan(before.length));
    await tester.tap(find.text('选择以下消息'));
    await tester.pumpAndSettle();
    expect({
      for (final item
          in tester.widgetList<MessageItem>(find.byType(MessageItem)))
        if (item.isSelected) item.message.msgID,
    }, expected);
    expect(tester.takeException(), isNull);
  });

  testWidgets('滚动后按横线实测位置补选，跨线消息排除且保留原选择', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Sdk('/history');
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    MultiSelectState? selection;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      MessageList(
        conversationID: 'c2c_history_visual',
        config: const ChatMessageListConfig(isShowTimeMessage: false),
        onMultiSelectStateChanged: (value) => selection = value,
      ),
    ]))));
    await tester.pumpAndSettle();
    tester
        .widgetList<MessageItem>(find.byType(MessageItem))
        .first
        .onEnterMultiSelectMode!();
    await tester.pumpAndSettle();
    await tester.drag(
        find.byType(ScrollablePositionedList), const Offset(0, 400));
    await tester.pumpAndSettle();
    final visible = tester
        .widgetList<MessageItem>(find.byType(MessageItem))
        .where((item) {
      final rect = tester.getRect(find.byWidget(item));
      return rect.top >= 0 && rect.bottom < 600;
    }).toList()
      ..sort((a, b) => tester
          .getTopLeft(find.byWidget(a))
          .dy
          .compareTo(tester.getTopLeft(find.byWidget(b)).dy));
    expect(visible.length, greaterThanOrEqualTo(3));
    // 将横线置于一条消息内部，验证跨线排除；线上的原选择仍保留。
    final crossing = visible[1];
    final boundary = tester.getCenter(find.byWidget(crossing)).dy;
    visible.first.onToggleSelection!();
    await tester.pumpAndSettle();
    selection!.onSelectBelow!(boundary);
    await tester.pumpAndSettle();
    final crossingNumber = int.parse(crossing.message.msgID.split('-').last);
    final expected = {
      visible.first.message.msgID,
      for (var i = crossingNumber + 1; i <= 20; i++) 'history-$i',
    };
    expect(selection!.selectedCount, expected.length);
    for (final item
        in tester.widgetList<MessageItem>(find.byType(MessageItem))) {
      expect(item.isSelected, expected.contains(item.message.msgID),
          reason: item.message.msgID);
    }
    // 没有线下候选或边界无效时保留当前集合，不能降级成全选。
    selection!.onSelectBelow!(1000000);
    selection!.onSelectBelow!(double.nan);
    await tester.pumpAndSettle();
    expect(selection!.selectedCount, expected.length);
    expect(tester.takeException(), isNull);
  });

  testWidgets('断网保持原聊天列表和输入栏，重连从可见消息补拉', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    sdk.messages.chronologicalHistory = [_Message('first'), _Message('second')];
    final conversation = ConversationInfo(
        conversationID: 'c2c_visual', type: ConversationType.c2c);
    Future<void> show(bool connectionUnavailable) async {
      await tester.pumpWidget(MaterialApp(
        home: ProviderScope(
          child: ChatPage(
            conversation: conversation,
            connectionUnavailable: connectionUnavailable,
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    await show(false);
    final input = find.byType(MessageInput);
    final list = find.byType(MessageList);
    final editable = find.byType(ExtendedEditableText);
    expect(tester.widget<ExtendedEditableText>(editable).controller.text,
        '你好，很高兴认识你');
    final inputState = tester.state(input);
    final listState = tester.state(list);
    final inputBounds = tester.getRect(input);
    final anchorBounds = tester.getRect(find.text('second'));
    sdk.messages.historyCursors.clear();

    await show(true);
    expect(tester.state(input), same(inputState));
    expect(tester.state(list), same(listState));
    expect(tester.widget<ExtendedEditableText>(editable).controller.text,
        '你好，很高兴认识你');
    expect(tester.getRect(input), inputBounds);
    expect(tester.getRect(find.text('second')), anchorBounds);
    expect(sdk.messages.historyCursors, isEmpty);

    sdk.messages.chronologicalHistory!.add(_Message('third'));
    await show(false);
    expect(tester.state(input), same(inputState));
    expect(tester.state(list), same(listState));
    expect(sdk.messages.historyCursors, hasLength(2));
    expect(sdk.messages.historyCursors.first, isNotNull);
    expect(sdk.messages.historyCursors.last, sdk.messages.historyCursors.first);
    expect(find.text('third'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('重连时以离线可见消息为游标，向云端补拉两侧消息', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final anchorMessage = ChatUtil.convertToUIMessage(_Message('second'));
    sdk.messages.chronologicalHistory = [
      _Message('first'),
      _Message('second'),
      _Message('third'),
    ];
    final offlineViewport = createMessageViewportSnapshot(
      messages: [anchorMessage],
      anchor: MessageViewportAnchor(message: anchorMessage, alignment: 0.2),
      messagesPerSide: 20,
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          MessageList(
            conversationID: 'c2c_visual',
            startAtLatest: true,
            offlineViewport: offlineViewport,
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();

    expect(sdk.messages.historyCursors, ['second', 'second']);
    expect(find.text('second').hitTestable(), findsOneWidget);
    expect(find.text('third').hitTestable(), findsOneWidget);
    expect(find.text('first').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('群聊首屏看见提及后自动清除提醒', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    sdk.messages.chronologicalHistory = [
      _Message('mention-1', groupId: 'visual')
    ];

    await tester.pumpWidget(MaterialApp(
      home: ProviderScope(
        child: ChatPage(
          conversation: ConversationInfo(
            conversationID: 'group_visual',
            type: ConversationType.group,
            unreadCount: 1,
            groupAtInfoList: [GroupAtInfo(msgSeq: 1, atType: GroupAtType.atMe)],
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    VisibilityDetectorController.instance.notifyNow();
    await tester.pumpAndSettle();

    expect(find.text('mention-1').hitTestable(), findsOneWidget);
    expect(find.bySemanticsIdentifier('tim.groupMention.jump'), findsNothing);
    expect(
      find.byWidgetPredicate((widget) =>
          widget is MessageTongueWidget &&
          widget.tongueState.type == TongueType.unreadMessages),
      findsNothing,
    );
  });

  testWidgets('群聊打开期间按同步已读序号移除屏外提及', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    sdk.messages.chronologicalHistory = List.generate(
      50,
      (index) => _Message(
        'group-message-${index + 1}',
        groupId: 'visual',
        timestampOverride: 1700000000 + index,
      ),
    );
    final conversations = ConversationListStore.create();
    V2TimConversation group(String id, int? readSequence) => V2TimConversation(
          conversationID: id,
          type: 2,
          groupReadSequence: readSequence,
          groupAtInfoList: [
            V2TimGroupAtInfo(seq: '4', atType: 1),
            V2TimGroupAtInfo(seq: '8', atType: 2),
          ],
        );
    void notifyRead(List<V2TimConversation> rows) {
      for (final listener in sdk.conversations.listeners.toList()) {
        listener.onConversationChanged(rows);
      }
    }

    var clearCalls = 0;
    await tester.pumpWidget(MaterialApp(
      home: ProviderScope(
        child: ChatPage(
          conversation: ConversationInfo(
            conversationID: 'group_visual',
            type: ConversationType.group,
            groupAtInfoList: [
              GroupAtInfo(msgSeq: 4, atType: GroupAtType.atMe),
              GroupAtInfo(msgSeq: 8, atType: GroupAtType.atAll),
            ],
          ),
          groupMentionConversations: conversations.state.conversationList,
          onInitialMessagesLoaded: () => clearCalls++,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('有2条@你'), findsOneWidget);
    expect(clearCalls, 0);

    // 其他群的已读和旧 SDK 缺少已读序号时都保留提醒。
    notifyRead([group('group_other', 100), group('group_visual', null)]);
    await tester.pumpAndSettle();
    expect(find.text('有2条@你'), findsOneWidget);
    // 同步回调还可能带旧名单，按当前群已读序号只扣除覆盖到的提及。
    notifyRead([group('group_visual', 4)]);
    await tester.pumpAndSettle();
    expect(find.text('有1条@你'), findsOneWidget);
    expect(clearCalls, 0);
    expect(find.text('group-message-50').hitTestable(), findsOneWidget);

    notifyRead([group('group_visual', 2)]);
    await tester.pumpAndSettle();
    expect(find.text('有1条@你'), findsOneWidget);

    notifyRead([group('group_visual', 8)]);
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('tim.groupMention.jump'), findsNothing);
    expect(clearCalls, 1);
    notifyRead([group('group_visual', 8)]);
    await tester.pumpAndSettle();
    expect(clearCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('群聊大量未读时同时显示普通未读和提及，点击可跳到首屏外的原消息', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    V2TimMessage message(int number) => _Message('group-message-$number',
        groupId: 'visual', timestampOverride: 1700000000 + number);
    sdk.messages
      ..limitHistoryPages = true
      ..chronologicalHistory = List.generate(50, (i) => message(i + 1));
    final conversations = ValueNotifier<List<ConversationInfo>>([]);
    addTearDown(conversations.dispose);
    var clearCalls = 0;

    Widget page({List<GroupAtInfo>? mentions, int unreadCount = 0}) =>
        MaterialApp(
          home: ProviderScope(
            child: ChatPage(
              conversation: ConversationInfo(
                conversationID: 'group_visual',
                type: ConversationType.group,
                groupAtInfoList: mentions,
                unreadCount: unreadCount,
              ),
              groupMentionConversations: conversations,
              onInitialMessagesLoaded: () => clearCalls++,
            ),
          ),
        );

    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(find.text('group-message-50').hitTestable(), findsOneWidget);
    await tester.drag(
        find.byType(ScrollablePositionedList), const Offset(0, 700));
    await tester.pumpAndSettle();
    expect(find.text('group-message-50').hitTestable(), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    // 退出后有新消息及历史提及，重新进入优先读取最新一页。
    sdk.messages.historyCursors.clear();
    sdk.messages.chronologicalHistory!.add(message(51));
    await tester.pumpWidget(page(
      unreadCount: 48,
      mentions: [
        GroupAtInfo(msgSeq: 4, atType: GroupAtType.atMe),
        GroupAtInfo(msgSeq: 8, atType: GroupAtType.atAll),
        GroupAtInfo(msgSeq: 38, atType: GroupAtType.atMe),
        GroupAtInfo(msgSeq: 51, atType: GroupAtType.atMe),
      ],
    ));
    await tester.pumpAndSettle();
    VisibilityDetectorController.instance.notifyNow();
    await tester.pumpAndSettle();
    expect(sdk.messages.historyCursors.first, isNull);
    expect(find.text('group-message-51').hitTestable(), findsOneWidget);
    expect(find.text('group-message-4').hitTestable(), findsNothing);
    final unread = find.byWidgetPredicate((widget) =>
        widget is MessageTongueWidget &&
        widget.tongueState.type == TongueType.unreadMessages);
    final mention = find.bySemanticsIdentifier('tim.groupMention.jump');
    expect(unread, findsOneWidget);
    expect(find.text('有3条@你'), findsOneWidget);
    expect(clearCalls, 1);
    expect(tester.getBottomRight(mention),
        tester.getBottomRight(find.byType(MessageList)) - const Offset(16, 16));

    // 滚动列表看到一条提及后，只减少该条，仍可点击跳转到更早的两条。
    expect(find.text('group-message-38').hitTestable(), findsNothing);
    tester
        .widget<ScrollablePositionedList>(find.byType(ScrollablePositionedList))
        .itemScrollController!
        .jumpTo(index: 13, alignment: 0.3);
    await tester.pumpAndSettle();
    VisibilityDetectorController.instance.notifyNow();
    await tester.pumpAndSettle();
    expect(find.text('group-message-38').hitTestable(), findsOneWidget);
    expect(find.text('有2条@你'), findsOneWidget);

    await tester.tap(mention);
    await tester.pumpAndSettle();
    expect(find.text('group-message-4').hitTestable(), findsOneWidget);
    expect(find.text('有1条@你'), findsOneWidget);
    await tester.tap(mention);
    await tester.pumpAndSettle();
    expect(find.text('group-message-8').hitTestable(), findsOneWidget);
    expect(mention, findsNothing);
    expect(clearCalls, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('离线首帧只交给宿主一次，冷启动缓存就绪后仍可清角标', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var clears = 0;
    Widget page(bool ready) => MaterialApp(
          home: ProviderScope(
            child: ChatPage(
              conversation: ConversationInfo(
                conversationID: 'c2c_peer',
                type: ConversationType.c2c,
                unreadCount: 5,
              ),
              connectionUnavailable: true,
              offlineMessages: const [],
              messageListConfig: ChatMessageListConfig(
                onClearOrdinaryUnread: ready
                    ? (_) async {
                        clears++;
                        return true;
                      }
                    : null,
              ),
            ),
          ),
        );
    await tester.pumpWidget(page(false));
    await tester.pumpAndSettle();
    expect(clears, 0);
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    expect(clears, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('普通未读清零只保留当次进场的右上提示，重进不恢复旧批次', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    addTearDown(MessageList.clearViewportSnapshots);
    sdk.messages
      ..limitHistoryPages = true
      ..chronologicalHistory = List.generate(
        66,
        (i) => _Message('group-message-${i + 1}',
            groupId: 'visual', timestampOverride: 1700000000 + i + 1),
      );
    var ordinary = 66;
    final report = <int>{};
    final mention = GroupAtInfo(msgSeq: 4, atType: GroupAtType.atMe);
    Widget page() => MaterialApp(
          home: ProviderScope(
            child: ChatPage(
              conversation: ConversationInfo(
                conversationID: 'group_visual',
                type: ConversationType.group,
                unreadCount: ordinary,
              ),
              messageListConfig: ChatMessageListConfig(
                retainedGroupMentions: [mention],
                onClearOrdinaryUnread: (_) async {
                  ordinary = 0;
                  return true;
                },
                onGroupMentionsRead: report.addAll,
              ),
            ),
          ),
        );
    final unread = find.byWidgetPredicate((widget) =>
        widget is MessageTongueWidget &&
        widget.tongueState.type == TongueType.unreadMessages);
    final at = find.bySemanticsIdentifier('tim.groupMention.jump');
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(ordinary, 0);
    expect(unread, findsOneWidget);
    expect(at, findsOneWidget);
    expect(report, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(unread, findsNothing);
    expect(at, findsOneWidget);
    await tester.tap(at);
    await tester.pumpAndSettle();
    expect(report, {4});
    // 宿主尚未确认时仍显示提醒，跳转动作本身不能提前扣减。
    expect(at, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    VisibilityDetectorController.instance.notifyNow();
    await tester.pumpAndSettle();
  });

  for (final (
        unreadCount,
        needsPage,
        hiddenTarget,
        longTarget,
        sequenceGap,
        hasReadSequence,
        narrow
      ) in [
    (19, false, false, false, false, true, false),
    (48, true, false, false, false, true, false),
    (48, true, true, false, false, true, false),
    (19, false, false, true, false, true, false),
    (48, true, false, false, true, true, false),
    (48, true, false, false, true, false, false),
    (19, false, false, false, false, true, true),
    (19, false, false, true, false, true, true),
  ]) {
    testWidgets(
        '右上未读跳转在首条可见未读前显示分割线（跨页=$needsPage，隐藏=$hiddenTarget，长消息=$longTarget，跳号=$sequenceGap，已读点=$hasReadSequence，窄屏大字=$narrow）',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/layout');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(narrow ? 280 : 390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const groupId = 'unread-divider';
      final firstUnread = 51 - unreadCount;
      final firstVisibleUnread = firstUnread + (hiddenTarget ? 1 : 0);
      int sequence(int number) => sequenceGap ? number * 2 : number;
      final targetId = 'divider-${sequence(firstVisibleUnread)}';
      final hiddenId = 'divider-${sequence(firstUnread)}';
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      sdk.messages
        ..limitHistoryPages = true
        ..chronologicalHistory = List.generate(50, (i) {
          final number = i + 1;
          return _Message('divider-${sequence(number)}',
              groupId: groupId,
              timestampOverride: now - (50 - number) * (longTarget ? 1 : 90),
              text: longTarget && number == firstUnread
                  ? List.filled(60, '此处是首条新消息的正文。').join('\n')
                  : 'divider-$number');
        });

      Future<void> open(String id, int count) => tester.pumpWidget(MaterialApp(
            theme: AppThemeFactory.create(
                const AppNormalColorScheme(), Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(narrow ? 2 : 1),
              ),
              child: child!,
            ),
            home: ProviderScope(
              child: ChatPage(
                // 窄屏叠加多行提示时，超长首条未读的分割线也须露在横幅下方。
                topStatusBanner: narrow && longTarget
                    ? const SizedBox(key: Key('unread-banner'), height: 168)
                    : null,
                conversation: ConversationInfo(
                  conversationID: 'group_$id',
                  type: ConversationType.group,
                  unreadCount: count,
                  rawConversation: hasReadSequence
                      ? V2TimConversation(
                          conversationID: 'group_$id',
                          groupReadSequence: sequence(firstUnread - 1),
                        )
                      : null,
                ),
                aggregateMessages: true,
                messageListConfig: ChatMessageListConfig(
                    hiddenMessageIDs:
                        hiddenTarget ? {hiddenId} : const <String>{}),
              ),
            ),
          ));

      await open(groupId, unreadCount);
      await tester.pumpAndSettle();
      final divider = find.text('以下为新消息');
      final unread = find.bySemanticsIdentifier('tim.chat.jumpToUnread');
      expect(unread, findsOneWidget);
      expect(divider.hitTestable(), findsNothing);
      final callsBeforeJump = sdk.messages.historyTypes.length;

      await tester.tap(unread);
      await tester.pumpAndSettle();
      final requestedNewerPage = sdk.messages.historyTypes
          .skip(callsBeforeJump)
          .contains(HistoryMsgGetTypeEnum.V2TIM_GET_CLOUD_NEWER_MSG);
      expect(requestedNewerPage, needsPage && hasReadSequence);
      if (needsPage) {
        expect(sdk.messages.historyCalls, greaterThan(callsBeforeJump));
      }
      expect(unread, findsNothing);

      expect(divider.hitTestable(), findsOneWidget);
      final label = tester.getRect(divider);
      if (narrow && longTarget) {
        expect(
            label.top,
            greaterThanOrEqualTo(tester
                .getBottomLeft(find.byKey(const Key('unread-banner')))
                .dy));
      }
      final older = tester.getRect(find.text('divider-${firstUnread - 1}'));
      final target = tester.getRect(find.byWidgetPredicate((widget) =>
          widget is TextMessageWidget && widget.message.msgID == targetId));
      expect(label.top, greaterThan(older.bottom));
      expect(label.bottom, lessThan(target.top));
      final dividerRow = find.ancestor(of: divider, matching: find.byType(Row));
      final row = tester.getRect(dividerRow);
      expect(row.width, narrow ? 248 : 320);
      expect(row.center.dx, closeTo(tester.view.physicalSize.width / 2, 0.01));
      expect(label.center.dx, closeTo(row.center.dx, 0.01));
      final lineBoxes = tester.widgetList<DecoratedBox>(find.descendant(
        of: dividerRow,
        matching: find.byWidgetPredicate((widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).gradient is LinearGradient),
      ));
      final lines =
          lineBoxes.map((line) => tester.getRect(find.byWidget(line)));
      expect(lines.length, 2);
      expect(lines.first.left, closeTo(row.left, 0.01));
      expect(label.left - lines.first.right, closeTo(10, 0.01));
      expect(lines.last.left - label.right, closeTo(10, 0.01));
      expect(lines.last.right, closeTo(row.right, 0.01));
      expect(lines.first.width, closeTo(lines.last.width, 0.01));
      expect(tester.widget<Text>(divider).style?.fontSize, 12);
      expect(tester.widget<Text>(divider).style?.color,
          const AppNormalColorScheme().primary);

      await open('other-group', 0);
      await tester.pumpAndSettle();
      expect(divider, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }

  for (final group in [true, false]) {
    testWidgets('入场未读排除隐藏和系统消息，不借用已读旧气泡（群聊=$group）', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/layout');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final id = group ? 'group_visual' : 'c2c_history_visual';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 420);
      addTearDown(tester.view.reset);
      // 旧消息足够填满首屏，末尾六条中仅有一条普通来信，不能用旧行补足原计数。
      sdk.messages.chronologicalHistory = [
        for (var i = 1; i <= 18; i++)
          _Message('entry-$i',
              groupId: group ? 'visual' : null,
              timestampOverride: 1700000000 + i,
              read: i <= 12,
              isSelfOverride: i == 13,
              excluded: i == 14,
              custom: i == 16 ? V2TimCustomElem(data: '''
{"businessID":"oa_system_notice","version":1,"eventId":"welcome",
"type":"group.welcome","occurredAt":"2026-12-02T10:00:00Z",
"data":{"member":{"userId":"member"},"group":{"groupId":"visual","nameSnapshot":"项目群"}}}
''') : null),
      ];
      await tester.pumpWidget(MaterialApp(
        home: ProviderScope(
          child: ChatPage(
            conversation: ConversationInfo(
              conversationID: id,
              type: group ? ConversationType.group : ConversationType.c2c,
              unreadCount: 6,
              rawConversation: group
                  ? V2TimConversation(conversationID: id, groupReadSequence: 12)
                  : null,
            ),
            messageListConfig: ChatMessageListConfig(
              hiddenMessageIDs: {'entry-15', 'entry-17'},
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('entry-18').hitTestable(), findsOneWidget);
      expect(find.bySemanticsIdentifier('tim.chat.jumpToUnread'), findsNothing);
      expect(find.text('以下为新消息'), findsNothing);
    });
  }

  testWidgets('入场未读按合并后的来电气泡计数，分割线跳过隐藏行和已读旧消息', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final reject = V2TimCustomElem(
        data: jsonEncode({
      'businessID': 1,
      'inviteID': 'same-call',
      'actionType': 4,
      'inviter': 'history_visual',
      'inviteeList': ['callee'],
      'data': {'businessID': 'rtc_call', 'call_type': 2},
    }));
    // 第 3 条本机隐藏，第 5、6 条来自同一次拒接，原始 16 条只显示 14 条。
    sdk.messages.chronologicalHistory = [
      for (var i = 1; i <= 18; i++)
        _Message('merged-$i',
            timestampOverride: 1700000000 + i,
            read: i <= 2,
            custom: i == 5 || i == 6 ? reject : null),
    ];
    await tester.pumpWidget(AppUserAvatarScope(
      accountId: 'callee',
      requestUsers: null,
      child: MaterialApp(
        home: ProviderScope(
          child: ChatPage(
            conversation: ConversationInfo(
              conversationID: 'c2c_history_visual',
              type: ConversationType.c2c,
              unreadCount: 16,
            ),
            messageListConfig: ChatMessageListConfig(
              hiddenMessageIDs: {'merged-3'},
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final list = tester.widget<ScrollablePositionedList>(
        find.byType(ScrollablePositionedList));
    final visible = list.itemPositionsNotifier!.itemPositions.value
        .where((p) => p.itemLeadingEdge < 1 && p.itemTrailingEdge > 0);
    final unread = find.byWidgetPredicate((widget) =>
        widget is MessageTongueWidget &&
        widget.tongueState.type == TongueType.unreadMessages);
    expect(tester.widget<MessageTongueWidget>(unread).tongueState.unreadCount,
        14 - visible.length);
    await tester.tap(unread);
    await tester.pumpAndSettle();
    final divider = find.text('以下为新消息');
    expect(divider.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(divider).dy,
        greaterThan(tester.getBottomLeft(find.text('merged-2')).dy));
    expect(tester.getBottomLeft(divider).dy,
        lessThan(tester.getTopLeft(find.text('merged-4')).dy));
  });

  testWidgets('入场未读全部为隐藏行时不保留空提醒', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    sdk.messages.chronologicalHistory = [
      _Message('hidden-1', groupId: 'hidden'),
    ];
    await tester.pumpWidget(MaterialApp(
      home: ProviderScope(
        child: ChatPage(
          conversation: ConversationInfo(
            conversationID: 'group_hidden',
            type: ConversationType.group,
            unreadCount: 1,
          ),
          messageListConfig:
              ChatMessageListConfig(hiddenMessageIDs: {'hidden-1'}),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('tim.chat.jumpToUnread'), findsNothing);
  });

  for (final mode in ['跨页点击和重试', '补页后校准原始未读', '手动上翻', '未读都在首屏', '搜索定位优先']) {
    testWidgets('单聊右上未读和分割线（$mode）', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/layout');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);

      // 单聊历史可能没有可用序号，手动上翻按消息 ID 替代序号确定入场边界。
      final scrollManually = mode == '手动上翻';
      final rawCount = mode == '补页后校准原始未读';
      String id(int number) =>
          'direct-entry-$number${scrollManually ? 'x' : ''}';
      // 第 10 条是首条新消息，夹入本人发送和本机隐藏消息，不能计入 29 条普通未读。
      sdk.messages
        ..limitHistoryPages = true
        ..chronologicalHistory = List.generate(40, (index) {
          final number = index + 1;
          return _Message(
            id(number),
            isSelfOverride: number == 18,
            read: rawCount && number < 10,
            timestampOverride: 1796890000 + number,
          );
        });
      final fitsOnScreen = mode == '未读都在首屏';
      final fromSearch = mode == '搜索定位优先';
      final history = sdk.messages.chronologicalHistory!;
      await tester.pumpWidget(MaterialApp(
        home: ProviderScope(
          child: ChatPage(
            conversation: ConversationInfo(
              conversationID: 'c2c_history_visual',
              type: ConversationType.c2c,
              // 未校准快照含一条隐藏消息，补页确认已读点后才能收窄到 29 条。
              unreadCount: fitsOnScreen ? 2 : (rawCount ? 30 : 29),
            ),
            message:
                fromSearch ? ChatUtil.convertToUIMessage(history[5]) : null,
            messageListConfig: ChatMessageListConfig(
              hiddenMessageIDs: {id(12)},
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final unread = find.bySemanticsIdentifier('tim.chat.jumpToUnread');
      final divider = find.text('以下为新消息');
      expect(divider.hitTestable(), findsNothing);
      if (fitsOnScreen || fromSearch) {
        expect(unread, findsNothing);
        if (fromSearch) {
          expect(find.text(id(6)).hitTestable(), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        return;
      }
      expect(unread, findsOneWidget);
      if (scrollManually) {
        for (var step = 0; step < 10 && unread.evaluate().isNotEmpty; step++) {
          await tester.drag(
              find.byType(ScrollablePositionedList), const Offset(0, 325));
          await tester.pumpAndSettle();
        }
      } else {
        // 补页失败不消费提醒，重试仍沿单聊历史定位同一个分界。
        sdk.messages.olderHistoryGate = Completer()
          ..complete(
              V2TimValueCallback<List<V2TimMessage>>(code: 1, desc: 'retry'));
        await tester.tap(unread);
        await tester.pumpAndSettle();
        expect(unread, findsOneWidget);
        expect(divider.hitTestable(), findsNothing);
        sdk.messages.olderHistoryGate = null;
        await tester.tap(unread);
        await tester.pumpAndSettle();
      }
      expect(unread, findsNothing);
      expect(divider.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(divider).dy,
          greaterThan(tester.getBottomLeft(find.text(id(9))).dy));
      expect(tester.getBottomLeft(divider).dy,
          lessThan(tester.getTopLeft(find.text(id(10))).dy));
      expect(sdk.messages.historyCursors.whereType<String>(), isNotEmpty);
      // 切到另一单聊不能沿用本会话的未读数、分界或跳转状态。
      sdk.messages.chronologicalHistory = [
        _Message('first'),
        _Message('second')
      ];
      await tester.pumpWidget(MaterialApp(
        home: ProviderScope(
          child: ChatPage(
            conversation: ConversationInfo(
              conversationID: 'c2c_visual',
              type: ConversationType.c2c,
              unreadCount: 0,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(unread, findsNothing);
      expect(divider, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }

  for (final (hasSequence, sequenceGap) in [
    (true, false),
    (false, false),
    (true, true),
  ]) {
    testWidgets('群聊上翻扣减未读且重进保留进度（序号=$hasSequence，跳号=$sequenceGap）',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/layout');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final prefix = hasSequence ? 'unread-' : 'unread';
      int sequence(int index) => sequenceGap ? index * 2 : index;
      sdk.messages.limitHistoryPages = true;
      sdk.messages.chronologicalHistory = List.generate(
        40,
        (index) => _Message(
          '$prefix${sequence(index)}',
          groupId: 'unread-progress',
          timestampOverride: 1700000000 + index,
          text: '$prefix$index',
        ),
      );
      Widget page() => MaterialApp(
            home: ProviderScope(
              child: ChatPage(
                conversation: ConversationInfo(
                  conversationID: 'group_unread-progress',
                  type: ConversationType.group,
                  unreadCount: 35,
                  rawConversation: sequenceGap
                      ? V2TimConversation(
                          conversationID: 'group_unread-progress',
                          groupReadSequence: sequence(4),
                        )
                      : null,
                ),
              ),
            ),
          );
      final unread = find.byWidgetPredicate((widget) =>
          widget is MessageTongueWidget &&
          widget.tongueState.type == TongueType.unreadMessages);
      final divider = find.text('以下为新消息');
      int count() =>
          tester.widget<MessageTongueWidget>(unread).tongueState.unreadCount;

      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      final initial = count();

      // 普通滚动越过首屏后扣减，重新经过相同消息时沿用已经结算的条数。
      await tester.drag(
          find.byType(ScrollablePositionedList), const Offset(0, 465));
      await tester.pumpAndSettle();
      final afterScroll = count();
      expect(afterScroll, lessThan(initial));
      await tester.drag(
          find.byType(ScrollablePositionedList), const Offset(0, -465));
      await tester.pumpAndSettle();
      expect(count(), afterScroll);

      // 模拟 SDK 会话摘要仍返回同一批未读。重进回到最新位置并保留扣减结果。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(find.text('${prefix}39').hitTestable(), findsOneWidget);
      expect(count(), afterScroll);

      // 翻过 SDK 分页边界看完后，重进同一批未读也应保持隐藏。
      for (var attempt = 0;
          attempt < 6 && unread.evaluate().isNotEmpty;
          attempt++) {
        await tester.drag(
            find.byType(ScrollablePositionedList), const Offset(0, 375));
        await tester.pumpAndSettle();
      }
      expect(unread, findsNothing);
      expect(divider.hitTestable(), findsOneWidget);
      final firstUnread = tester.getRect(find.text('${prefix}5'));
      final lastRead = tester.getRect(find.text('${prefix}4'));
      expect(tester.getTopLeft(divider).dy, greaterThan(lastRead.bottom));
      expect(tester.getBottomLeft(divider).dy, lessThan(firstUnread.top));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(unread, findsNothing);
      expect(divider, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      // 新消息形成另一批相同数量的未读，旧批次的浏览进度不能抵扣。
      sdk.messages.chronologicalHistory!.add(
        _Message('$prefix${sequence(40)}',
            groupId: 'unread-progress',
            timestampOverride: 1700000040,
            text: '${prefix}40'),
      );
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(count(), greaterThan(afterScroll));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('退出短会话后收到新消息，再进入时消息仍连续排列', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    sdk.messages.chronologicalHistory = [_Message('first'), _Message('second')];
    Widget page() => MaterialApp(
          theme: AppThemeFactory.create(
              const AppNormalColorScheme(), Brightness.light),
          home: const Scaffold(
            body: Column(children: [MessageList(conversationID: 'c2c_visual')]),
          ),
        );
    Rect bubble(String id) => tester.getRect(find.byWidgetPredicate(
        (widget) => widget is TextMessageWidget && widget.message.msgID == id));

    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    final previousTop = bubble('second').top;
    // 销毁页面保存阅读快照，再在 SDK 历史中补入新消息，走实际重新入场流程。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    sdk.messages.chronologicalHistory!.add(_Message('third'));
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(bubble('third').top - bubble('second').bottom, closeTo(16, .01));
    expect(bubble('second').top, closeTo(previousTop, .01));

    // 相同消息首次进入与恢复快照的间距必须一致。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    MessageList.clearViewportSnapshots();
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(bubble('third').top - bubble('second').bottom, closeTo(16, .01));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  const bannerPlatforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.ohos,
  });
  testWidgets('单聊顶部横幅独立显隐和变高时，短会话首条消息跟随实际底边', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Sdk('/single');
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final height = ValueNotifier(0.0);
    addTearDown(height.dispose);
    const network = Key('network');
    final row = find.byType(MessageItem);

    // 离线首屏先隐藏提示，子组件自行展开、换行和收起，聊天页不主动重建。
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: ChatPage(
          conversation: ConversationInfo(
              conversationID: 'c2c_visual', type: ConversationType.c2c),
          offlineMessages: [ChatUtil.convertToUIMessage(_Message('first'))],
          topStatusBanner: ValueListenableBuilder(
            valueListenable: height,
            builder: (_, value, __) => SizedBox(key: network, height: value),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final initial = tester.getTopLeft(row);
    for (final value in [68.0, 112.0]) {
      height.value = value;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(row).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(find.byKey(network)).dy));
    }
    height.value = 0;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(row), initial);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: bannerPlatforms);

  testWidgets('单聊顶部横幅随置顶展开增加历史端滚动范围，点击摘要露出被遮住的原文', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Sdk('/history');
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final pinned = ValueNotifier(false);
    addTearDown(pinned.dispose);
    final pin = find.widgetWithText(TextButton, '置顶摘要');
    final list = find.byType(ScrollablePositionedList);
    final oldest = find.byWidgetPredicate((widget) =>
        widget is MessageItem && widget.message.msgID == 'history-1');

    // 模拟转场结束后置顶才展开，不应改变最新端的位置。
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: ChatPage(
          conversation: ConversationInfo(
              conversationID: 'c2c_history_visual', type: ConversationType.c2c),
          messageStickyConfig: ChatMessageStickyConfig(
            pin: (_) async => null,
            onMessagesChanged: (_) {},
            onMessagesDeleted: (_) {},
            bannerBuilder: (_, locate) => ValueListenableBuilder(
              valueListenable: pinned,
              builder: (_, visible, __) => !visible
                  ? const SizedBox.shrink()
                  : SizedBox(
                      height: 68,
                      child: TextButton(
                        onPressed: () =>
                            locate(tester.widget<MessageItem>(oldest).message),
                        child: const Text('置顶摘要'),
                      ),
                    ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final latest = tester.getTopLeft(find.text('history-20'));
    pinned.value = true;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('history-20')), latest);
    await tester.drag(list, const Offset(0, 2400));
    await tester.pumpAndSettle();
    final boundary = tester.getBottomLeft(pin).dy;
    expect(tester.getTopLeft(oldest).dy, greaterThanOrEqualTo(boundary));

    // 让原文仍在列表视口内，但上半部位于横幅后面，点击摘要时必须补滚。
    final position = Scrollable.of(tester.element(oldest)).position;
    final overlap = tester.getTopLeft(oldest).dy - boundary + 24;
    position.jumpTo(position.pixels - overlap);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(oldest).dy, lessThan(boundary));
    await tester.tap(pin);
    await tester.pumpAndSettle();
    expect(tester.widget<MessageItem>(oldest).isHighlighted, isTrue);
    expect(tester.getTopLeft(oldest).dy, greaterThanOrEqualTo(boundary));
    // 原文已经露出时重复定位不能再推动相邻消息。
    final visible = tester.getTopLeft(oldest);
    await tester.tap(pin);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(oldest), visible);
    pinned.value = false;
    await tester.pumpAndSettle();
    expect(tester.widget<ScrollablePositionedList>(list).padding!.top, 16);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: bannerPlatforms);

  final stickyPlatforms = TargetPlatformVariant({
    TargetPlatform.iOS,
    ...TargetPlatform.values.where((platform) => platform.name == 'ohos'),
  });
  testWidgets('单聊长按合并记录可置顶，点击摘要定位后可取消', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/sticky-menu');
    sdk.messages.chronologicalHistory = [_Message('merged', isMerged: true)];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    MessageInfo? pinned;
    Widget page({bool showNetworkBanner = false}) => ProviderScope(
          child: MaterialApp(
            home: ChatPage(
              conversation: ConversationInfo(
                  conversationID: 'c2c_visual', type: ConversationType.c2c),
              topStatusBanner: showNetworkBanner
                  ? const AppNetworkStatusBanner(
                      mode: AppNetworkBannerMode.offline,
                      semanticsIdentifier: 'tim.chat.networkStatus',
                    )
                  : null,
              messageStickyConfig: ChatMessageStickyConfig(
                pin: (message) async {
                  pinned = message;
                  return null;
                },
                pinnedMessageIds: {if (pinned != null) pinned!.msgID},
                unpinMessage: (message) async {
                  expect(message.msgID, pinned!.msgID);
                  pinned = null;
                  return null;
                },
                bannerBuilder: (_, locate) {
                  final target = pinned;
                  if (target == null) return const SizedBox.shrink();
                  return TextButton(
                    onPressed: () => locate(target),
                    child: Text(ChatStickyPreview.fromMessage(target).text),
                  );
                },
                onMessagesChanged: (_) {},
                onMessagesDeleted: (_) {},
              ),
            ),
          ),
        );
    Future<void> selectAction(String action) async {
      await tester.longPress(find.byType(MergedMessageWidget));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await selectAction('置顶消息');
    expect(pinned?.msgID, 'merged');
    await tester.pumpWidget(page(showNetworkBanner: true));
    await tester.pumpAndSettle();
    final network = find.bySemanticsIdentifier('tim.chat.networkStatus');
    final pin = find.widgetWithText(TextButton, '测试合并记录');
    expect(find.text('当前网络不可用，请检查你的网络设置'), findsOneWidget);
    expect(tester.getBottomLeft(network).dy,
        lessThanOrEqualTo(tester.getTopLeft(pin).dy));
    expect(tester.getTopLeft(find.byType(MessageItem)).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(pin).dy));
    await tester.tap(pin);
    await tester.pumpAndSettle();
    final row = tester.widget<MessageItem>(find.byType(MessageItem));
    expect(row.message.msgID, 'merged');
    expect(row.isHighlighted, isTrue);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(network, findsNothing);
    await selectAction('取消置顶消息');
    expect(pinned, isNull);
  }, variant: stickyPlatforms);

  testWidgets('群聊仅有权限时可置顶和取消合并记录', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/sticky-menu');
    sdk.messages.chronologicalHistory = [
      _Message('older', isMerged: true, groupId: 'visual'),
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final pinned = <String>{'older', 'latest'};
    final unpinned = <String>[];
    Widget host(bool canModify) => ProviderScope(
          child: MaterialApp(
            home: ChatPage(
              conversation: ConversationInfo(
                  conversationID: 'group_visual', type: ConversationType.group),
              messageStickyConfig: ChatMessageStickyConfig(
                canModify: canModify,
                pin: (message) async {
                  expect(pinned.add(message.msgID), isTrue);
                  return null;
                },
                pinnedMessageIds: Set.unmodifiable(pinned),
                unpinMessage: (message) async {
                  unpinned.add(message.msgID);
                  pinned.remove(message.msgID);
                  return null;
                },
                bannerBuilder: (_, __) => const SizedBox.shrink(),
                onMessagesChanged: (_) {},
                onMessagesDeleted: (_) {},
              ),
            ),
          ),
        );
    await tester.pumpWidget(host(false));
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(MergedMessageWidget));
    await tester.pumpAndSettle();
    expect(find.text('置顶消息'), findsNothing);
    expect(find.text('取消置顶消息'), findsNothing);
    expect(find.bySemanticsIdentifier('tim.message.action.top'), findsNothing);
    expect(unpinned, isEmpty);

    // 菜单已经打开，授权和收回权限时都应同步更新这一行。
    await tester.pumpWidget(host(true));
    await tester.pumpAndSettle();
    expect(find.text('取消置顶消息'), findsOneWidget);
    await tester.pumpWidget(host(false));
    await tester.pumpAndSettle();
    expect(find.text('取消置顶消息'), findsNothing);
    await tester.pumpWidget(host(true));
    await tester.pumpAndSettle();
    expect(find.text('置顶消息'), findsNothing);
    await tester.tap(find.text('取消置顶消息'));
    await tester.pumpAndSettle();
    expect(unpinned, ['older']);
    await tester.pumpWidget(host(true));
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(MergedMessageWidget));
    await tester.pumpAndSettle();
    await tester.tap(find.text('置顶消息'));
    await tester.pumpAndSettle();
    expect(pinned, {'older', 'latest'});
    expect(tester.takeException(), isNull);
  }, variant: stickyPlatforms);

  testWidgets('首屏消息先加载，置顶辅助请求挂起或失败不影响消息显示', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    final history = sdk.messages.historyGate =
        Completer<V2TimValueCallback<List<V2TimMessage>>>();
    final sticky = Completer<void>();
    var stickyCalls = 0, stickyErrors = 0, loadedCalls = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: ProviderScope(
          child: ChatPage(
        conversation: ConversationInfo(
            conversationID: 'c2c_visual', type: ConversationType.c2c),
        onInitialMessagesLoaded: () => loadedCalls++,
        messageStickyConfig: ChatMessageStickyConfig(
          pin: (_) async => null,
          bannerBuilder: (_, __) => const SizedBox.shrink(),
          onMessagesChanged: (_) {},
          onMessagesDeleted: (_) {},
          onInitialLoadFinished: () {
            stickyCalls++;
            unawaited(sticky.future.catchError((Object _) {
              stickyErrors++;
            }));
          },
        ),
      )),
    ));
    await tester.pump();
    expect(sdk.messages.historyCalls, 1);
    expect(stickyCalls, 0);
    history.complete(V2TimValueCallback<List<V2TimMessage>>(
      code: 0,
      desc: '',
      data: [_Message('first')],
    ));
    await tester.pumpAndSettle();
    expect(stickyCalls, 1);
    expect(loadedCalls, 1);
    expect(find.byType(TextMessageWidget), findsOneWidget);
    sticky.completeError(StateError('StickyMessage/Get 超时'));
    await tester.pumpAndSettle();
    expect(stickyErrors, 1);
    expect(find.byType(TextMessageWidget), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首屏空结果和失败也结束辅助等待，但不能清未读', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    for (final code in [0, 1]) {
      final sdk = _Sdk('/single');
      TencentImSDKPlugin.v2TIMManager = sdk;
      MessageList.clearViewportSnapshots();
      final history = sdk.messages.historyGate =
          Completer<V2TimValueCallback<List<V2TimMessage>>>();
      var finished = 0, loaded = 0;
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Column(children: [
          MessageList(
            conversationID: 'c2c_visual',
            onInitialLoadFinished: () => finished++,
            onInitialMessagesLoaded: () => loaded++,
          )
        ]),
      ));
      history.complete(V2TimValueCallback<List<V2TimMessage>>(
          code: code, desc: '', data: []));
      await tester.pumpAndSettle();
      expect(finished, 1);
      expect(loaded, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final isGroup in [true, false]) {
    for (final (hasLocal, popDuringEntry, description) in [
      (true, false, '有本机消息时，入场后才刷新和确认首屏已读'),
      (true, true, '转场中返回时取消等待中的消息刷新'),
      (false, false, '本机窗口为空时，转场期间立即请求消息'),
    ]) {
      testWidgets('${isGroup ? '群聊' : '单聊'}：$description', (tester) async {
        final sdk = _Sdk('/layout');
        final original = TencentImSDKPlugin.v2TIMManager;
        TencentImSDKPlugin.v2TIMManager = sdk;
        addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
        final groupId = isGroup ? 'entry-transition' : null;
        final local = _Message('本机消息', groupId: groupId);
        sdk.messages.chronologicalHistory = [
          _Message('云端消息', groupId: groupId),
        ];
        final navigator = GlobalKey<NavigatorState>();
        var loaded = 0;
        var viewportReady = false;
        await tester.pumpWidget(MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(),
        ));
        final route = MaterialPageRoute<void>(
          builder: (_) =>
              NotificationListener<ChatInitialViewportReadyNotification>(
            onNotification: (_) {
              viewportReady = true;
              return true;
            },
            child: Scaffold(
              body: Column(children: [
                MessageList(
                  conversationID: isGroup ? 'group_$groupId' : 'c2c_visual',
                  prepareEntryViewport: !isGroup,
                  startAtLatest: true,
                  localMessagesLoader: () async =>
                      hasLocal ? [ChatUtil.convertToUIMessage(local)] : [],
                  onInitialMessagesLoaded: () => loaded++,
                ),
              ]),
            ),
          ),
        );
        unawaited(navigator.currentState!.push(route));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(route.animation!.isCompleted, isFalse);
        if (hasLocal) {
          expect(find.text('本机消息'), findsOneWidget);
          expect(viewportReady, isTrue);
          expect(sdk.messages.historyCalls, 0);
          expect(loaded, 0);
        } else {
          expect(sdk.messages.historyCalls, 1);
        }

        if (popDuringEntry) navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(sdk.messages.historyCalls, popDuringEntry ? 0 : 1);
        expect(loaded, popDuringEntry ? 0 : 1);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('PC 接听后离场恢复加入，后台停止轮询，跨端历史保留', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _BannerSdk();
    TUICallEngine.instance = _BannerEngine();
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    await LoginStore.shared
        .login(sdkAppID: 1, userID: 'guest', userSig: 'test');
    addTearDown(LoginStore.shared.logout);
    final device = ValueNotifier(const CallMessageDeviceState(
      invitedAccounts: {'active': 'guest'},
      groupAcceptedElsewhere: {'active': 'guest'},
      remoteAcceptance: (account: 'guest', callId: 'active', revision: 1),
    ));
    addTearDown(device.dispose);
    void roster(bool present) {
      sdk.groups.attributes = {
        'inner_attr_kit_info': jsonEncode({
          'business_type': 'callkit',
          'group_id': 'project',
          'call_id': 'active',
          'call_media_type': 'audio',
          'user_list': [
            for (final id in ['host', 'peer', if (present) 'guest'])
              {'userid': id},
          ],
        }),
      };
    }

    void notify() {
      for (final listener in sdk.groupListeners.toList()) {
        listener.onGroupAttributeChanged('project', const {});
      }
    }

    // 接听回调早于名单，第一次缺席不能马上放行。
    roster(false);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      MessageList(
          conversationID: 'group_project',
          config: ChatMessageListConfig(callMessageDeviceState: device)),
    ]))));
    await tester.pumpAndSettle();
    expect(find.text('已加入'), findsOneWidget);
    roster(true);
    notify();
    await tester.pumpAndSettle();
    expect(find.text('已加入'), findsOneWidget);

    // 已确认在场后模拟 PC 挂断且丢失推送，由可见页轮询发现离场。
    roster(false);
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(find.text('立即加入'), findsOneWidget);
    expect(device.value.groupAcceptedElsewhere['active'], 'guest');

    // 同场再邀后不能复用旧离场证据。两次紧邻推送也不能跳过延迟复查。
    device.value = const CallMessageDeviceState(
      invitedAccounts: {'active': 'guest'},
      groupAcceptedElsewhere: {'active': 'guest'},
      remoteAcceptance: (account: 'guest', callId: 'active', revision: 2),
    );
    await tester.pump();
    notify();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('已加入'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('立即加入'), findsOneWidget);
    expect(
        tester
            .widget<JoinInGroupCallWidget>(find.byType(JoinInGroupCallWidget))
            .confirmedDeparture,
        (account: 'guest', revision: 2));

    // 恢复前台重查，SDK 查询异常不能解锁；随后收到有效离场名单立即恢复。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final count = sdk.groups.attributeQueries.length;
    roster(true);
    await tester.pump(const Duration(seconds: 31));
    expect(sdk.groups.attributeQueries.length, count);
    sdk.groups.nextAttributes = Future.value(
      V2TimValueCallback(code: 1, desc: '首次恢复失败'),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(sdk.groups.attributeQueries.length, count + 1);
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(find.text('已加入'), findsOneWidget);
    sdk.groups.nextAttributes = Future.value(
      V2TimValueCallback(code: 0, desc: ''),
    );
    notify();
    await tester.pumpAndSettle();
    expect(find.text('已加入'), findsOneWidget);
    sdk.groups.attributes = const {'inner_attr_kit_info': '{'};
    notify();
    await tester.pumpAndSettle();
    expect(find.text('已加入'), findsOneWidget);
    roster(false);
    notify();
    await tester.pumpAndSettle();
    expect(find.text('立即加入'), findsOneWidget);

    // 有效清空表示整场结束，不允许轮询继续恢复旧横幅。
    sdk.groups.attributes = const {};
    notify();
    await tester.pumpAndSettle();
    final ended = sdk.groups.attributeQueries.length;
    await tester.pump(const Duration(seconds: 31));
    expect(sdk.groups.attributeQueries.length, ended);
    expect(find.byType(JoinInGroupCallWidget), findsNothing);
    // 首查失败且没有已知活跃场次时，只补查一次，避免空闲群持续请求。
    sdk.groups.attributes = const {'inner_attr_kit_info': '{'};
    notify();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 31));
    expect(sdk.groups.attributeQueries.length, ended + 2);
    expect(find.byType(JoinInGroupCallWidget), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.ohos,
      }));

  testWidgets('进入群聊读取已有通话，结束推送后不会被迟到的查询恢复', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _BannerSdk();
    TUICallEngine.instance = _BannerEngine();
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    const attrs = {
      'inner_attr_kit_info': '{"business_type":"callkit","call_id":"active-call",'
          '"call_media_type":"audio","user_list":[{"userid":"host"},{"userid":"peer"}]}',
    };
    sdk.groups.attributes = attrs;
    await LoginStore.shared
        .login(sdkAppID: 1, userID: 'guest', userSig: 'test');
    addTearDown(LoginStore.shared.logout);
    final device = ValueNotifier(const CallMessageDeviceState());
    addTearDown(device.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          MessageList(
              conversationID: 'group_project',
              config: ChatMessageListConfig(callMessageDeviceState: device))
        ]),
      ),
    ));
    await tester.pumpAndSettle();

    // 群资料未返回条目时，属性查询仍能把真实场次交给现有横幅。
    expect(sdk.groups.attributeQueries, ['project']);
    expect(sdk.groups.attributeKeys, [
      const ['inner_attr_kit_info']
    ]);
    final banner = find.byType(JoinInGroupCallWidget);
    double topPadding() => tester
        .widget<ScrollablePositionedList>(find.byType(ScrollablePositionedList))
        .padding!
        .top;
    expect(banner, findsNothing);
    expect(topPadding(), 16);
    device.value =
        const CallMessageDeviceState(invitedAccounts: {'other-call': 'guest'});
    await tester.pump();
    expect(topPadding(), 16);
    device.value =
        const CallMessageDeviceState(invitedAccounts: {'active-call': 'guest'});
    await tester.pumpAndSettle();
    expect(find.text('立即加入'), findsOneWidget);
    expect(topPadding(), 70);
    final current = tester.widget<JoinInGroupCallWidget>(banner);
    expect(current.callId, 'active-call');
    expect(current.userIDs, ['host', 'peer']);
    device.value = const CallMessageDeviceState();
    await tester.pump();
    expect(banner, findsNothing);
    expect(topPadding(), 16);

    void notify(String groupId) {
      for (final listener in sdk.groupListeners.toList()) {
        listener.onGroupAttributeChanged(groupId, const {});
      }
    }

    // 原主叫离开后 SDK 群属性仍保留同场两名成员，离场参会者继续有重入入口。
    device.value = const CallMessageDeviceState(
      joinedGroupCalls: {
        'active-call': (accountId: 'guest', groupId: 'project')
      },
    );
    sdk.groups.attributes = const {
      'inner_attr_kit_info': '{"business_type":"callkit","call_id":"active-call",'
          '"call_media_type":"audio","user_list":[{"userid":"peer"},{"userid":"other"}]}',
    };
    notify('project');
    await tester.pumpAndSettle();
    expect(find.text('立即加入'), findsOneWidget);
    expect(tester.widget<JoinInGroupCallWidget>(banner).userIDs,
        ['peer', 'other']);
    expect(topPadding(), 70);
    notify('another-group');
    await tester.pump();
    expect(sdk.groups.attributeQueries, ['project', 'project']);

    // 较早的属性回包仍含旧通话，但结束触发的最新回包已经清空场次。
    final earlier = Completer<V2TimValueCallback<Map<String, String>>>();
    sdk.groups.nextAttributes = earlier.future;
    notify('project');
    await tester.pump();
    sdk.groups.attributes = const {};
    notify('project');
    await tester.pumpAndSettle();
    expect(banner, findsNothing);
    expect(topPadding(), 16);
    earlier.complete(V2TimValueCallback(code: 0, desc: '', data: attrs));
    await tester.pumpAndSettle();
    expect(banner, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
    expect(sdk.groupListeners, isEmpty);
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.ohos, TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('群聊双横幅按通话和置顶上下排列，独立响应点击并随状态收起', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    // 通过本机受邀状态控制通话显隐，群属性和原生观察者均由测试替身接管。
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _BannerSdk();
    sdk.messages.chronologicalHistory = [_Message('pinned', groupId: 'project')];
    // 读取默认实例会初始化原生通话库，组件测试必须先装入与同组用例相同的替身。
    TUICallEngine.instance = _BannerEngine();
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    await LoginStore.shared
        .login(sdkAppID: 1, userID: 'guest', userSig: 'test');
    addTearDown(LoginStore.shared.logout);
    const incoming = CallMessageDeviceState(localGroupBanner: (
      groupId: 'project',
      callId: 'incoming',
      accountId: 'guest',
      callerId: 'other',
      mediaType: CallMediaType.video,
      joined: false,
    ));
    final device = ValueNotifier(const CallMessageDeviceState());
    addTearDown(device.dispose);
    final row = find.byType(MessageItem);
    final call = find.byType(JoinInGroupCallWidget);
    final join = find.text('立即加入');
    final pin = find.widgetWithText(TextButton, '置顶摘要');

    // 沿用宿主的置顶高度和无置顶时的零尺寸占位，点击摘要使用页面的真实定位入口。
    Widget page({
      bool pinned = true,
      bool network = false,
      bool readOnly = false,
      int unread = 0,
    }) =>
        ProviderScope(
          child: MaterialApp(
            home: ChatPage(
              conversation: ConversationInfo(
                  conversationID: 'group_project',
                  type: ConversationType.group,
                  unreadCount: unread),
              messageListConfig: ChatMessageListConfig(
                callMessageDeviceState: device,
                previewOnly: readOnly,
                forwardHandler: (context, request) async => false,
              ),
              topStatusBanner: network
                  ? const AppNetworkStatusBanner(
                      mode: AppNetworkBannerMode.degraded,
                      semanticsIdentifier: 'tim.chat.networkStatus',
                      margin: EdgeInsets.fromLTRB(8, 0, 8, 8),
                    )
                  : null,
              messageStickyConfig: ChatMessageStickyConfig(
                pin: (_) async => null,
                pinnedMessageIds: {if (pinned) 'pinned'},
                onMessagesChanged: (_) {},
                onMessagesDeleted: (_) {},
                bannerBuilder: (_, locate) => pinned
                    ? SizedBox(
                        height: 68,
                        child: TextButton(
                          onPressed: () =>
                              locate(tester.widget<MessageItem>(row).message),
                          child: const Text('置顶摘要'),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        );

    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    final originalTop = tester.getTopLeft(pin).dy;
    final list = tester.state(find.byType(MessageList));
    expect(tester.getTopLeft(row).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(pin).dy));
    device.value = incoming;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(call).dy, originalTop);
    expect(tester.getTopLeft(pin).dy, tester.getBottomLeft(call).dy + 8);
    // 只有一条消息时无法向下滚动，原文也要能在双横幅下方看到。
    expect(tester.getTopLeft(row).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(pin).dy));
    // 检查加入按钮的实际命中区域，不向原生层发送入会请求。
    expect(join.hitTestable(), findsOneWidget);
    await tester.tap(pin);
    await tester.pumpAndSettle();
    expect(tester.widget<MessageItem>(row).isHighlighted, isTrue);

    // 网络提示出现时整组下移，去掉提示和任一横幅都不应重建消息列表或留下空行。
    await tester.pumpWidget(page(network: true));
    await tester.pumpAndSettle();
    final network = find.bySemanticsIdentifier('tim.chat.networkStatus');
    expect(tester.getBottomLeft(network).dy,
        lessThanOrEqualTo(tester.getTopLeft(call).dy));
    expect(tester.getTopLeft(pin).dy, tester.getBottomLeft(call).dy + 8);
    expect(tester.getTopLeft(row).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(pin).dy));
    // 只读群仍显示两条横幅，加入和定位都不能响应点击。
    await tester.pumpWidget(page(readOnly: true));
    await tester.pumpAndSettle();
    expect(join, findsOneWidget);
    expect(pin, findsOneWidget);
    expect(join.hitTestable(), findsNothing);
    expect(pin.hitTestable(), findsNothing);
    await tester.pumpWidget(page(pinned: false));
    await tester.pumpAndSettle();
    expect(pin, findsNothing);
    expect(tester.getTopLeft(call).dy, originalTop);
    expect(join.hitTestable(), findsOneWidget);
    // 通话加尾距与置顶恰好同高，替换时仍需恢复各自的滚动留白。
    device.value = const CallMessageDeviceState();
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(call, findsNothing);
    expect(tester.getTopLeft(pin).dy, originalTop);
    final pinnedTop = tester.getTopLeft(row);
    device.value = incoming;
    await tester.pumpAndSettle();
    device.value = const CallMessageDeviceState();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(row), pinnedTop);
    expect(tester.getTopLeft(row).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(pin).dy));
    expect(tester.state(find.byType(MessageList)), same(list));
    await tester.pumpWidget(page(pinned: false));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ScrollablePositionedList>(
                find.byType(ScrollablePositionedList))
            .padding!
            .top,
        16);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    // 未读消息超过一屏时，未读入口避开置顶；取消置顶后回到通话下方原位。
    MessageList.clearViewportSnapshots();
    sdk.messages
      ..limitHistoryPages = true
      ..chronologicalHistory = List.generate(
        66,
        (i) => _Message('group-message-${i + 1}',
            groupId: 'project', timestampOverride: 1700000000 + i + 1),
      );
    device.value = incoming;
    final unread = find.byWidgetPredicate((widget) =>
        widget is MessageTongueWidget &&
        widget.tongueState.type == TongueType.unreadMessages);
    await tester.pumpWidget(page(unread: 66));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(unread).dy,
        greaterThan(tester.getBottomLeft(pin).dy));
    await tester.pumpWidget(page(unread: 66, pinned: false));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(unread).dy, tester.getBottomLeft(call).dy + 10);

    // 多选沿用当前消息窗口，快选线仍需在两条可点击横幅下方。
    await tester.pumpWidget(page(unread: 66));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('group-message-66'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.bySemanticsIdentifier('tim.message.action.multiSelect'));
    await tester.pumpAndSettle();
    final selectBelow = find.text('选择以下消息');
    expect(tester.getTopLeft(selectBelow).dy,
        greaterThan(tester.getBottomLeft(pin).dy));
    expect(selectBelow.hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
  }, variant: bannerPlatforms);

  testWidgets('群属性缺失时用本机场次显示主叫和被叫横幅', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _BannerSdk();
    TUICallEngine.instance = _BannerEngine();
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    await LoginStore.shared
        .login(sdkAppID: 1, userID: 'guest', userSig: 'test');
    addTearDown(LoginStore.shared.logout);
    final device = ValueNotifier(const CallMessageDeviceState());
    addTearDown(device.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Column(children: [
        MessageList(
          conversationID: 'group_project',
          config: ChatMessageListConfig(callMessageDeviceState: device),
        ),
      ])),
    ));
    await tester.pumpAndSettle();

    // 主叫尚无场次标识时可看已加入；被叫只有取得 SDK 场次才能点击。
    device.value = const CallMessageDeviceState(localGroupBanner: (
      groupId: 'project',
      callId: '',
      accountId: 'guest',
      callerId: 'guest',
      mediaType: CallMediaType.audio,
      joined: false,
    ));
    await tester.pumpAndSettle();
    expect(find.text('已加入'), findsOneWidget);
    expect(find.text('立即加入'), findsNothing);
    device.value = const CallMessageDeviceState(localGroupBanner: (
      groupId: 'project',
      callId: 'incoming',
      accountId: 'guest',
      callerId: 'other',
      mediaType: CallMediaType.video,
      joined: false,
    ));
    await tester.pumpAndSettle();
    expect(find.text('立即加入'), findsOneWidget);
    device.value = const CallMessageDeviceState();
    await tester.pumpAndSettle();
    expect(find.byType(JoinInGroupCallWidget), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.ohos, TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('群消息列表上下滚动只为新入屏的未确认消息发送回执', (tester) async {
    tester.view.physicalSize = const Size(390, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    const groupId = 'read-scroll';
    sdk.messages.chronologicalHistory = List.generate(
      20,
      (index) => _Message('history-${index + 1}',
          groupId: groupId,
          timestampOverride: 1700000000 + index,
          needsReceipt: index == 0 || index == 19),
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          MessageList(conversationID: 'group_$groupId', startAtLatest: true),
        ]),
      ),
    ));
    final list = find.byType(ScrollablePositionedList);

    Future<void> flushVisibleReceipts() async {
      await tester.pumpAndSettle();
      VisibilityDetectorController.instance.notifyNow();
      await tester.pump(const Duration(milliseconds: 800));
    }

    await flushVisibleReceipts();
    expect(sdk.messages.receiptMessageIds, ['history-20']);
    await tester.drag(list, const Offset(0, 1500));
    await flushVisibleReceipts();
    expect(sdk.messages.receiptMessageIds, ['history-20', 'history-1']);
    await tester.drag(list, const Offset(0, -1500));
    await flushVisibleReceipts();
    expect(sdk.messages.receiptMessageIds, ['history-20', 'history-1']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final isGroup in [false, true]) {
    testWidgets('${isGroup ? '群聊' : '单聊'}超长文本达到视口一半才上报回执', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/layout');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      const targetId = 'history-1';
      final groupId = isGroup ? 'visual' : null;
      sdk.messages.chronologicalHistory = [
        _Message(targetId,
            groupId: groupId,
            timestampOverride: 1700000000,
            needsReceipt: true,
            text: List.filled(80, '超长文本的一行').join('\n')),
        _Message('history-2', groupId: groupId, timestampOverride: 1700000001),
      ];
      final visibleMessages = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 400,
            child: Column(children: [
              MessageList(
                conversationID: isGroup ? 'group_visual' : 'c2c_history_visual',
                startAtLatest: true,
                onMessageVisible: (message) =>
                    visibleMessages.add(message.msgID),
                config: ChatMessageListConfig(
                  isShowTimeMessage: false,
                  messageContentWrapper: (_, message, child) =>
                      message.msgID == 'history-2'
                          ? SizedBox(height: 300, child: child)
                          : child,
                ),
              ),
            ]),
          ),
        ),
      ));

      Future<void> flushReceipts() async {
        await tester.pumpAndSettle();
        VisibilityDetectorController.instance.notifyNow();
        await tester.pump(const Duration(milliseconds: 800));
      }

      await flushReceipts();
      final target = find.byKey(const Key('visibility_$targetId'));
      final list = find.byType(ScrollablePositionedList);
      final viewport = tester.getRect(list);
      final position = Scrollable.of(tester.element(target)).position;
      double visibleHeight() =>
          viewport.intersect(tester.getRect(target)).height;
      final half = viewport.height / 2;
      expect(tester.getSize(target).height, greaterThan(viewport.height * 2));
      expect(sdk.messages.receiptMessageIds, isEmpty);

      position.jumpTo(position.pixels + half - 1 - visibleHeight());
      await flushReceipts();
      expect(visibleHeight(), closeTo(half - 1, .01));
      expect(sdk.messages.receiptMessageIds, isEmpty);

      position.jumpTo(position.pixels + 1);
      await flushReceipts();
      expect(visibleHeight(), closeTo(half, .01));
      expect(sdk.messages.receiptMessageIds, [targetId]);
      expect(visibleMessages, isNot(contains(targetId)));

      position.jumpTo(position.pixels + 25);
      await flushReceipts();
      expect(sdk.messages.receiptMessageIds, [targetId]);
      await tester.pumpWidget(const SizedBox.shrink());
      VisibilityDetectorController.instance.notifyNow();
    },
        variant: const TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.ohos,
        }));
  }

  testWidgets('首屏发出已读回执后第一次长按仍能避让遮挡', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    sdk.messages.chronologicalHistory = List.generate(
      20,
      (index) => _Message('history-${index + 1}',
          timestampOverride: 1700000000 + index, needsReceipt: index == 19),
    );
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: Builder(builder: (context) {
          // 宿主在菜单路由覆盖时重建聊天页，与实际入口的路由依赖一致。
          ModalRoute.isCurrentOf(context);
          return ChatPage(
            conversation: ConversationInfo(
                conversationID: 'c2c_history_visual',
                type: ConversationType.c2c),
            messageListConfig: ChatMessageListConfig(
              isShowTimeMessage: false,
              forwardHandler: (_, __) async => false,
            ),
          );
        }),
      ),
    ));
    await tester.pumpAndSettle();
    VisibilityDetectorController.instance.notifyNow();
    await tester.pump(const Duration(milliseconds: 800));
    expect(sdk.messages.receiptCalls, 1);

    final bubble = find.bySemanticsIdentifier('tim.chat.message.history-20');
    final target =
        find.ancestor(of: bubble, matching: find.byType(MessageBubble));
    final originalState = tester.state(target);
    final originalBottom = tester.getRect(bubble).bottom;
    await tester.longPress(bubble);
    await tester.pumpAndSettle();

    final sheet = find.byType(MessageActionSheet);
    final sheetTop = tester.getRect(sheet).top;
    expect(originalBottom, greaterThan(sheetTop));
    expect(sheetTop - tester.getRect(bubble).bottom, closeTo(16, .01));
    expect(tester.state(target), same(originalState));
    expect(sdk.messages.receiptCalls, 1);
  });

  testWidgets('长按被列表底部截断的消息时完整绘制气泡', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    sdk.messages.chronologicalHistory = List.generate(
      20,
      (index) => _Message('history-${index + 1}',
          timestampOverride: 1700000000 + index, isSelfOverride: true),
    );
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    final screen = GlobalKey();
    await tester.pumpWidget(ProviderScope(
      child: RepaintBoundary(
        key: screen,
        child: MaterialApp(
          home: ChatPage(
            conversation: ConversationInfo(
                conversationID: 'c2c_visual', type: ConversationType.c2c),
            messageListConfig: ChatMessageListConfig(
              isShowTimeMessage: false,
              forwardHandler: (_, __) async => false,
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final bubble = find.bySemanticsIdentifier('tim.chat.message.history-20');
    final list = find.byType(ScrollablePositionedList);
    final viewportBottom = tester.getRect(list).bottom;
    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(screen));
    Future<int?> bubbleBottomPixel() {
      final rect = tester.getRect(bubble);
      return tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final pixels =
              (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          final index = (image.width * (rect.bottom - 6).floor() +
              rect.center.dx.floor());
          return pixels.getUint32(index * 4);
        } finally {
          image.dispose();
        }
      });
    }

    final fullBubblePixel = await bubbleBottomPixel();
    final scroll = tester.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)).first);
    final bottomGap = viewportBottom - tester.getRect(bubble).bottom;
    scroll.position.jumpTo(scroll.position.pixels + bottomGap + 20);
    await tester.pumpAndSettle();
    final clipped = tester.getRect(bubble);
    expect(clipped.bottom, greaterThan(viewportBottom + 6));
    expect(clipped.top, lessThan(viewportBottom));
    expect(await bubbleBottomPixel(), isNot(fullBubblePixel));
    // 从仍露出的上半部打开菜单，再检查原本超出视口的底部是否实际绘制。
    await tester.longPressAt(Offset(clipped.center.dx, clipped.top + 4));
    await tester.pumpAndSettle();
    final sheet = find.byType(MessageActionSheet);
    expect(tester.getRect(sheet).top - tester.getRect(bubble).bottom,
        closeTo(16, .01));
    expect(await bubbleBottomPixel(), fullBubblePixel);

    Navigator.of(tester.element(sheet)).pop();
    await tester.pumpAndSettle();
    expect(tester.getRect(bubble), clipped);
    expect(await bubbleBottomPixel(), isNot(fullBubblePixel));
  });

  for (final (scenario, group, self, member) in [
    ('群内他人自动提及', true, false, true),
    ('已退群成员仅引用', true, false, false),
    ('本人群消息仅引用', true, true, true),
    ('单聊仅引用', false, false, true),
  ]) {
    testWidgets('长按回复后聚焦输入框，$scenario', (tester) async {
      // 只有群聊中仍在群内的其他成员允许触发提醒。
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/layout');
      sdk.messages.chronologicalHistory = [
        _Message('third',
            groupId: group ? 'visual' : null,
            sender: 'member',
            isSelfOverride: self),
      ];
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: ChatPage(
            conversation: ConversationInfo(
                conversationID: group ? 'group_visual' : 'c2c_visual',
                type: group ? ConversationType.group : ConversationType.c2c),
            messageListConfig: ChatMessageListConfig(
              groupSenderNameBuilder: (_, __) => '小张',
              canMentionGroupAvatar: (_, id) => member && id == 'member',
            ),
            messageReplyConfig: ChatMessageReplyConfig(
              project: (_, __) => (quotes: {}, replies: {}),
              openDetails: (_, __, ___, ____) {},
              sendError: (_) => (message: '', reset: false),
              canStart: (_, __, ___) => true,
              contentTooLongMessage: '',
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // 通过气泡菜单进入回复，覆盖消息列表到输入框之间的身份传递。
      await tester
          .longPress(find.bySemanticsIdentifier('tim.chat.message.third'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsIdentifier('tim.message.action.reply'));
      await tester.pumpAndSettle();

      final quote =
          tester.widget<QuotePreviewBar>(find.byType(QuotePreviewBar));
      expect(quote.quotedMessage.msgID, 'third');
      final field = tester.widget<ExtendedTextField>(
          find.byKey(const Key('message_input_text_field')));
      expect(field.focusNode!.hasFocus, isTrue);
      final input = field.controller! as MentionTextEditingController;
      final shouldMention = group && !self && member;
      expect(input.text, shouldMention ? '@小张 ' : '');
      expect(input.mentionList.map((mention) => mention.userID),
          [if (shouldMention) 'member']);
    });
  }

  testWidgets('长按菜单按气泡边缘避让，气泡下方的回复计数不额外抬高列表', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    sdk.messages.chronologicalHistory = [_Message('third')];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: ChatPage(
          conversation: ConversationInfo(
              conversationID: 'c2c_visual', type: ConversationType.c2c),
          messageListConfig: ChatMessageListConfig(
            isShowTimeMessage: false,
            forwardHandler: (_, __) async => false,
          ),
          messageReplyConfig: ChatMessageReplyConfig(
            project: (_, __) => (
              quotes: {},
              replies: {
                'third': ['reply-id']
              },
            ),
            openDetails: (_, __, ___, ____) {},
            sendError: (_) => (message: '', reset: false),
            canStart: (_, __, ___) => true,
            contentTooLongMessage: '',
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final bubble = find.bySemanticsIdentifier('tim.chat.message.third');
    final replyCount = find.bySemanticsIdentifier('tim.reply.count.third');
    final sheet = find.byType(MessageActionSheet);
    final originalBottom = tester.getRect(bubble).bottom;

    Future<void> openMenu() async {
      await tester.longPress(bubble);
      await tester.pumpAndSettle();
    }

    Future<void> closeMenu() async {
      Navigator.of(tester.element(sheet)).pop();
      await tester.pumpAndSettle();
    }

    await openMenu();
    final replyAction = find.bySemanticsIdentifier('tim.message.action.reply');
    expect(replyAction, findsOneWidget);
    expect(
      tester
          .getSemantics(replyAction)
          .getSemanticsData()
          .hasAction(ui.SemanticsAction.tap),
      isTrue,
    );
    final replyIcon = find.descendant(
      of: replyAction,
      matching: find.byIcon(AppIcons.message),
    );
    expect(replyIcon, findsOneWidget);
    expect(tester.widget<Icon>(replyIcon).size, 24);
    final sheetHeight = tester.getSize(sheet).height;
    await closeMenu();

    // 使用实际面板高度，让菜单只挡住回复计数而不挡正文气泡。
    final unobscuredHeight = sheetHeight + originalBottom + 1;
    tester.view.physicalSize = Size(390, unobscuredHeight);
    await tester.pumpAndSettle();
    final replyBottom = tester.getRect(replyCount).bottom;
    await openMenu();
    final sheetTop = tester.getRect(sheet).top;
    expect(sheetTop, greaterThan(originalBottom));
    expect(sheetTop, lessThan(replyBottom));
    expect(tester.getRect(bubble).bottom, closeTo(originalBottom, .01));
    await closeMenu();

    // 面板真正挡住气泡时只补足设计间距，关闭后恢复原位置。
    tester.view.physicalSize = Size(390, unobscuredHeight - 10);
    await tester.pumpAndSettle();
    await openMenu();
    expect(tester.getRect(sheet).top - tester.getRect(bubble).bottom,
        closeTo(16, .01));
    await closeMenu();
    expect(tester.getRect(bubble).bottom, closeTo(originalBottom, .01));
  });

  testWidgets('消息菜单随列表滑动收起，同一次手势继续滚动', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    sdk.messages.chronologicalHistory = List.generate(
      25,
      (index) =>
          _Message('swipe-${index + 1}', timestampOverride: 1700000000 + index),
    );
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    var settingsOpened = 0;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: ChatPage(
          conversation: ConversationInfo(
              conversationID: 'c2c_menu_swipe', type: ConversationType.c2c),
          messageListConfig: ChatMessageListConfig(
            isShowTimeMessage: false,
            isSupportCopy: true,
            forwardHandler: (_, __) async => false,
          ),
          onOpenSettings: () async {
            settingsOpened++;
            return null;
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final bubble = find.bySemanticsIdentifier('tim.chat.message.swipe-25');
    final paragraph =
        find.descendant(of: bubble, matching: find.byType(ExtendedRichText));
    final settings =
        tester.getCenter(find.bySemanticsIdentifier('tim.chat.settings'));
    final list = find.byType(ScrollablePositionedList);
    final scroll = tester.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)).first);
    final sheet = find.byType(MessageActionSheet);

    await tester.longPress(paragraph);
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(find.bySemanticsIdentifier('tim.message.action.dismiss'),
        findsOneWidget);
    await tester.tapAt(settings);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(settingsOpened, 1);

    await tester.longPress(paragraph);
    await tester.pumpAndSettle();
    final before = scroll.position.pixels;
    // 从气泡对侧的遮罩开始，避免将手柄拖动误当成列表滚动。
    final gesture = await tester
        .startGesture(tester.getRect(sheet).topRight - const Offset(20, 40));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pumpAndSettle();
    // 手指仍按住时收起面板，列表继续接收同一次手势。
    expect(sheet, findsNothing);
    await gesture.moveBy(const Offset(0, 120));
    await tester.pump();
    expect(scroll.position.pixels, greaterThan(before + 80));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.byType(ChatPage), findsOneWidget);
  });

  for (final rich in [false, true]) {
    testWidgets('${rich ? '图文' : '普通'}正文滚动期间隐藏手柄，点击设置清除选区', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/layout');
      const text = '选中的正文';
      sdk.messages.chronologicalHistory = List.generate(24, (index) {
        final selected = index == 15;
        return _Message(selected ? text : '相邻消息 ${index + 1}',
            timestampOverride: 1700000000 + index,
            custom: selected && rich
                ? V2TimCustomElem(
                    data: const RichContentMessage([RichTextBlock(text)])
                        .toCustomData())
                : null);
      });
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      var settingsOpened = 0;
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: ChatPage(
            conversation: ConversationInfo(
                conversationID: 'c2c_menu_swipe', type: ConversationType.c2c),
            messageListConfig: ChatMessageListConfig(
              isShowTimeMessage: false,
              isSupportCopy: true,
              forwardHandler: (_, __) async => false,
            ),
            onOpenSettings: () async {
              settingsOpened++;
              final page = tester.element(find.byType(ChatPage));
              await Navigator.of(page).push<void>(MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('测试设置页')),
              ));
              return null;
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // 从真实气泡文字长按，确认进入带选区手柄的浮层。
      final textWidget = rich
          ? find.byWidgetPredicate((widget) =>
              widget is RichText && widget.text.toPlainText() == text)
          : find.byType(ExtendedRichText);
      final bubble = find.bySemanticsIdentifier(
          'tim.chat.message.${Uri.encodeComponent(text)}');
      final paragraph = find.descendant(of: bubble, matching: textWidget);
      await tester.longPress(paragraph);
      await tester.pumpAndSettle();
      final handles = find.byWidgetPredicate((widget) =>
          widget.runtimeType.toString() == '_SelectionHandleOverlay');
      bool hasHighlight() => rich
          ? tester
              .renderObject<RenderParagraph>(paragraph)
              .selections
              .isNotEmpty
          : find
              .descendant(
                  of: bubble,
                  matching: find.byWidgetPredicate((widget) =>
                      widget is CustomPaint &&
                      widget.foregroundPainter?.runtimeType.toString() ==
                          '_MessageSelectionHighlight'))
              .evaluate()
              .isNotEmpty;
      expect(handles, findsNWidgets(2));
      expect(hasHighlight(), isTrue);
      final toolbarCopy =
          find.bySemanticsIdentifier('tim.message.selectionToolbar.copy');
      expect(toolbarCopy.hitTestable(), findsOneWidget);
      final sheet = find.byType(MessageActionSheet);
      final list = find.byType(ScrollablePositionedList);
      final blank = tester.getRect(list).topRight + const Offset(-22, 100);
      final swipe = await tester.startGesture(blank);
      await swipe.moveBy(const Offset(0, 28));
      await swipe.moveBy(const Offset(0, 28));
      await tester.pump();
      expect(sheet, findsNothing);
      expect(handles, findsNothing);
      expect(hasHighlight(), isTrue);
      expect(toolbarCopy, findsNothing);

      // 最后一段快速移动交给惯性滚动，惯性结束前同样不能出现浮层手柄。
      await tester.pump(const Duration(milliseconds: 20));
      await swipe.moveBy(const Offset(0, 12),
          timeStamp: const Duration(milliseconds: 30));
      await swipe.up(timeStamp: const Duration(milliseconds: 36));
      await tester.pump();
      final scroll = tester.state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first);
      if (scroll.position.isScrollingNotifier.value) {
        expect(handles, findsNothing);
      }
      await tester.pumpAndSettle();

      // 排除惯性将选中气泡移出屏幕的影响，恢复原滚动区后再核对两端手柄。
      if (handles.evaluate().isEmpty) {
        scroll.position.jumpTo(56);
        await tester.pumpAndSettle();
      }
      expect(handles, findsNWidgets(2));
      expect(hasHighlight(), isTrue);

      // 侧滑导航进行中隐藏手柄，取消侧滑后仍可继续操作原来的选区。
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.didStartUserGesture();
      await tester.pump();
      expect(handles, findsNothing);
      expect(hasHighlight(), isTrue);
      navigator.didStopUserGesture();
      await tester.pumpAndSettle();
      expect(handles, findsNWidgets(2));

      await tester.tap(find.bySemanticsIdentifier('tim.chat.settings'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 95));
      expect(settingsOpened, 1);
      expect(handles, findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('测试设置页'), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(hasHighlight(), isFalse);

      // 拖动面板本身不属于消息列表滚动，进入表情网格则继续原动作。
      await tester.longPress(paragraph);
      await tester.pumpAndSettle();
      final panelHandle = tester.getRect(sheet).topCenter + const Offset(0, 10);
      final down = await tester.startGesture(panelHandle);
      await down.moveBy(const Offset(0, 30));
      await down.moveBy(Offset(0, tester.getSize(sheet).height + 20));
      await down.up();
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(handles, findsNothing);
      expect(hasHighlight(), isFalse);
      await tester.longPress(paragraph);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsIdentifier('tim.message.reactionsMore'));
      await tester.pumpAndSettle();
      expect(find.byType(ReactionEmojiPickerSheet), findsOneWidget);
      expect(handles, findsNothing);
      expect(hasHighlight(), isFalse);
      await tester.tapAt(blank);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(handles, findsNothing);
    },
        variant: TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.ohos,
        }));
  }

  testWidgets('长按图文在底部修改，保存原消息后恢复普通草稿', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    final data = const RichContentMessage([
      RichTextBlock('图文正文'),
      RichFileBlock('https://example.com/f', '文件.pdf', 42, 'application/pdf'),
    ]).toCustomData();
    sdk.messages.chronologicalHistory = [
      _Message('rich',
          isSelfOverride: true,
          custom: V2TimCustomElem(data: data),
          timestampOverride: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 1),
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    final saved = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: ProviderScope(
          child: ChatPage(
        conversation: ConversationInfo(
            conversationID: 'c2c_visual', type: ConversationType.c2c),
        messageEditConfig: ChatMessageEditConfig(
          canEdit: (message) => message.messageType == MessageType.custom,
          prepare: (_) async =>
              (text: null, richData: data, cloudCustomData: null, error: null),
          save: (_, __, ___) async => fail('不能按普通文本保存图文'),
          saveRich: (id, next, mentions, before) async {
            expect(id, 'rich');
            expect(before, data);
            saved.add(next);
            return null;
          },
          onMessageWindowChanged: (_) {},
        ),
      )),
    ));
    await tester.pumpAndSettle();
    final input = find.byKey(const Key('message_input_text_field'));
    String body() => tester.widget<ExtendedTextField>(input).controller!.text;
    final previous = body();
    expect(previous, isNotEmpty);
    await tester.longPress(find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText() == '图文正文'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.message.action.edit'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageEditComposer), findsOneWidget);
    // 普通输入为保留草稿仍挂载，按编辑区定位并验证只有一个可操作的正文。
    final active =
        find.descendant(of: find.byType(MessageEditComposer), matching: input);
    final contentBefore =
        tester.widget<ExtendedTextField>(active).controller!.text;
    expect(contentBefore, startsWith('图文正文'));
    expect(find.bySemanticsIdentifier('tim.message.editInput'), findsOneWidget);
    expect(
        find.bySemanticsIdentifier('tim.message.editExpand'), findsOneWidget);
    expect(find.bySemanticsIdentifier('tim.input.text').hitTestable(),
        findsNothing);
    tester.testTextInput.enterText(contentBefore.replaceFirst('图文正文', '已修改'));
    await tester.pump();
    await tester.tap(find.bySemanticsIdentifier('tim.message.editSave'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageEditComposer), findsNothing);
    expect(body(), previous);
    final content = RichContentMessage.tryParse(saved.single)!;
    expect(content.plainTextPreview, '已修改');
    expect((content.blocks.last as RichFileBlock).name, '文件.pdf');
  });

  testWidgets('识别长按即打开操作面板，点击多选才进入多选', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/single');
    sdk.messages.chronologicalHistory = [
      _Message('third',
          timestampOverride: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 1)
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: ProviderScope(
          child: ChatPage(
        conversation: ConversationInfo(
            conversationID: 'c2c_visual', type: ConversationType.c2c),
        messageEditConfig: ChatMessageEditConfig(
          canEdit: (_) => true,
          prepare: (_) async =>
              (text: 'original', richData: null, cloudCustomData: null, error: null),
          save: (id, text, mentions) async => null,
          onMessageWindowChanged: (_) {},
        ),
      )),
    ));
    await tester.pumpAndSettle();
    final bubble = find.byType(TextMessageWidget).first;
    final bubbleState = tester.state(find.byType(MessageBubble).first);
    // 手指尚未离开时面板已显示，且不会直接进入多选。
    final gesture = await tester.startGesture(tester.getCenter(bubble));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(MessageActionSheet), findsOneWidget);
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .any((w) => w.isMultiSelectMode),
        isFalse);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(MessageActionSheet), findsOneWidget);
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .any((w) => w.isMultiSelectMode),
        isFalse);
    final multiSelect = find.byWidgetPredicate((w) =>
        w is Semantics &&
        w.properties.identifier == 'tim.message.action.multiSelect');
    // 明确点击面板动作后才允许进入多选，气泡实例和锚点应保持不变。
    await tester.tap(multiSelect);
    await tester.pumpAndSettle();
    expect(find.byType(MessageActionSheet), findsNothing);
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .every((w) => w.isMultiSelectMode),
        isTrue);
    expect(find.byType(MessageEditComposer), findsNothing);
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .where((w) => w.isSelected),
        isEmpty);
    // 初始零条，只有手动点击复选框才增减选择，不能沿用长按目标。
    await tester.tap(find.byType(MessageCheckbox).first);
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .where((w) => w.isSelected),
        hasLength(1));
    await tester.tap(find.byType(MessageCheckbox).first);
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .where((w) => w.isSelected),
        isEmpty);
    expect(tester.state(find.byType(MessageBubble).first), same(bubbleState));
    // 已有多选状态不能跟随下一次长按进入操作面板，编辑和多选互斥。
    await tester.longPress(find.byType(TextMessageWidget).first);
    await tester.pumpAndSettle();
    expect(find.byType(MessageActionSheet), findsOneWidget);
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .any((w) => w.isMultiSelectMode),
        isFalse);
    await tester.tap(find.byWidgetPredicate((w) =>
        w is Semantics &&
        w.properties.identifier == 'tim.message.action.edit'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageEditComposer), findsOneWidget);
    expect(tester.state(find.byType(MessageBubble).first), same(bubbleState));
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .any((w) => w.isMultiSelectMode),
        isFalse);
    await tester.tap(find.byWidgetPredicate((w) =>
        w is Semantics && w.properties.identifier == 'tim.message.editCancel'));
    // 编辑取消后再用菜单，验证保留的气泡没有继续使用上一模式的旧回调。
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(TextMessageWidget).first);
    await tester.pumpAndSettle();
    await tester.tap(multiSelect);
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .every((w) => w.isMultiSelectMode),
        isTrue);
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .where((w) => w.isSelected),
        isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('回到最新位置显示圆形双箭头，加载期间保留尺寸和读屏名称', (tester) async {
    const colors = AppNormalColorScheme();
    var taps = 0;
    Future<void> mount({required bool isLoading}) => tester.pumpWidget(
          MaterialApp(
            theme: AppThemeFactory.create(colors, Brightness.light),
            home: Scaffold(
              body: Center(
                child: MessageTongueWidget(
                  tongueState: TongueState(
                    type: TongueType.backToLatest,
                    isLoading: isLoading,
                  ),
                  onTap: () => taps++,
                  backToLatestText: '回到最新位置',
                ),
              ),
            ),
          ),
        );

    // 按钮省去可见文案后，读屏仍应识别名称和点击动作。
    await mount(isLoading: false);
    final button = find.bySemanticsIdentifier('tim.chat.backToLatest');
    expect(button, findsOneWidget);
    expect(tester.getSemantics(button).label, '回到最新位置');
    expect(find.text('回到最新位置'), findsNothing);
    expect(tester.getSize(button), const Size.square(44));
    final container = tester.widget<Container>(
      find.descendant(of: button, matching: find.byType(Container)),
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.shape, BoxShape.circle);
    expect(decoration.color, colors.surface);
    final icon = find.byIcon(AppIcons.directionIcon);
    expect(tester.widget<Icon>(icon).size, 20);
    expect(tester.widget<Icon>(icon).color, colors.textPrimary);
    expect(tester.getCenter(icon), tester.getCenter(button));
    expect(
        tester.getSemantics(button).getSemanticsData().hasAction(
              ui.SemanticsAction.tap,
            ),
        isTrue);
    await tester.tap(button);
    expect(taps, 1);

    // 补拉期间保留同样的触控区域，阻止用户再次派发跳转。
    await mount(isLoading: true);
    expect(tester.getSize(button), const Size.square(44));
    expect(tester.getSemantics(button).label, '回到最新位置');
    expect(
        tester.getSemantics(button).getSemanticsData().hasAction(
              ui.SemanticsAction.tap,
            ),
        isFalse);
    expect(find.byType(CupertinoActivityIndicator), findsOneWidget);
    expect(icon, findsNothing);
    await tester.tap(button);
    expect(taps, 1);
  });

  for (final groupId in [null, 'history_visual']) {
    testWidgets('回到最新位置从历史滚回列表底部（群聊=${groupId != null}）', (tester) async {
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/history');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      sdk.messages.chronologicalHistory = List.generate(
        40,
        (index) => _Message('history-${index + 1}', groupId: groupId),
      );
      final conversationId =
          groupId == null ? 'c2c_history_visual' : 'group_$groupId';
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            MessageList(conversationID: conversationId, startAtLatest: true),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      final list = find.byType(ScrollablePositionedList);
      final latestMessage = find.text('history-40').hitTestable();
      final button = find.bySemanticsIdentifier('tim.chat.backToLatest');
      expect(button, findsNothing);
      expect(latestMessage, findsOneWidget);

      // 翻过既有的显示阈值，验证真实列表切换到返回按钮。
      await tester.drag(list, const Offset(0, 1450));
      await tester.pumpAndSettle();
      expect(latestMessage, findsNothing);
      expect(button, findsOneWidget);
      expect(
          tester.getBottomRight(button),
          tester.getBottomRight(find.byType(MessageList)) -
              const Offset(16, 16));

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(latestMessage, findsOneWidget);
      expect(button, findsNothing);
    });
  }

  for (final type in [TongueType.newMessages, TongueType.unreadMessages]) {
    testWidgets('新消息提示保持44高与同源箭头：${type.name}', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
            body: Align(
          alignment: Alignment.topLeft,
          child: MessageTongueWidget(
            tongueState:
                TongueState(type: type, newMessageCount: 100, unreadCount: 100),
            onTap: () {},
            backToLatestText: '返回最新',
            newMessageCountText: (count) => '$count',
          ),
        )),
      ));
      final size = tester.getSize(find.byType(MessageTongueWidget));
      expect(size.height, 44);
      expect(size.width, greaterThanOrEqualTo(132));
      expect(
          find.byIcon(type == TongueType.unreadMessages
              ? AppIcons.directionIcon2
              : AppIcons.directionIcon),
          findsOneWidget);
      expect(find.text('100'), findsOneWidget);
    });
  }

  for (final withMention in [false, true]) {
    testWidgets('星标悬浮入口共享右下锚点，与普通提醒间隔 12（@=$withMention）', (tester) async {
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/history');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      MessageList.clearViewportSnapshots();
      addTearDown(MessageList.clearViewportSnapshots);
      final history = sdk.messages.historyGate =
          Completer<V2TimValueCallback<List<V2TimMessage>>>();
      var located = 0;
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
          body: Column(children: [
            MessageList(
              conversationID:
                  withMention ? 'group_history_visual' : 'c2c_history_visual',
              // 两个提醒并存时，群聊从最新位置进入，最早的提及留在视口外。
              startAtLatest: withMention,
              groupAtInfoList: withMention
                  ? [
                      GroupAtInfo(msgSeq: 1, atType: GroupAtType.atMe),
                      GroupAtInfo(msgSeq: 2, atType: GroupAtType.atMe),
                    ]
                  : null,
              floatingMessageAction: MessageTongueWidget.highlighted(
                text: '2 条星标消息',
                icon: AppIcons.starFull,
                onTap: () => located++,
                semanticsIdentifier: 'tim.star.locate',
                semanticsLabel: '2 条星标消息，定位最早未读',
              ),
            ),
          ]),
        ),
      ));
      final star = find.bySemanticsIdentifier('tim.star.locate');
      // 首屏查询尚未返回时，提醒不能挂载在空视口上并提前开始计时。
      await tester.pump(const Duration(seconds: 1));
      expect(star, findsNothing);
      history.complete(V2TimValueCallback(
        code: 0,
        desc: '',
        data: withMention
            ? List.generate(
                20,
                (index) => _Message('history-${20 - index}',
                    groupId: 'history_visual'),
              )
            : sdk.messages._history(),
      ));
      sdk.messages.historyGate = null;
      await tester.pumpAndSettle();
      expect(star, findsOneWidget);
      final list = find.byType(MessageList);
      final bottomRight = tester.getBottomRight(list) - const Offset(16, 16);
      if (!withMention) {
        expect(tester.getBottomRight(star), bottomRight);
        await tester.drag(
            find.byType(ScrollablePositionedList), const Offset(0, 400));
        await tester.pumpAndSettle();
        sdk.messages.listener!.onRecvNewMessage(_Message('new-21'));
        await tester.pumpAndSettle();
      }
      final navigation = find.byWidgetPredicate(
        (widget) =>
            widget is MessageTongueWidget &&
            widget.tongueState.type ==
                (withMention ? TongueType.atMention : TongueType.newMessages),
      );
      expect(navigation, findsOneWidget);
      expect(tester.getBottomRight(navigation), bottomRight);
      expect(tester.getTopRight(navigation) - tester.getBottomRight(star),
          const Offset(0, 12));

      await tester.tap(star);
      await tester.pump();
      expect(located, 1);
      expect(navigation, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      VisibilityDetectorController.instance.notifyNow();
    });
  }

  for (final scrollAway in [false, true]) {
    testWidgets('星标定位底部消息时${scrollAway ? '回到自然底部' : '原地高亮'}', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 600);
      addTearDown(tester.view.reset);
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/history');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      final target = ValueNotifier<MessageInfo?>(null);
      addTearDown(target.dispose);
      final targetId = scrollAway ? 'history-20' : 'history-19';
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            ValueListenableBuilder(
              valueListenable: target,
              builder: (_, selected, __) => MessageList(
                conversationID: 'c2c_history_visual',
                startAtLatest: true,
                locateMessage: selected,
                floatingMessageAction: MessageTongueWidget.highlighted(
                  text: '1 条星标消息',
                  icon: AppIcons.starFull,
                  onTap: () => target.value =
                      ChatUtil.convertToUIMessage(_Message(targetId)),
                  semanticsIdentifier: 'tim.star.locate',
                  semanticsLabel: '定位最新星标消息',
                ),
              ),
            ),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      final targetRow = find.byWidgetPredicate((widget) =>
          widget is MessageItem && widget.message.msgID == targetId);
      final adjacent = find.byWidgetPredicate((widget) =>
          widget is MessageItem && widget.message.msgID == 'history-18');
      final targetPosition = tester.getTopLeft(targetRow);
      final adjacentPosition = tester.getTopLeft(adjacent);
      if (scrollAway) {
        await tester.drag(
            find.byType(ScrollablePositionedList), const Offset(0, 630));
        await tester.pumpAndSettle();
        expect(targetRow.hitTestable(), findsNothing);
      }

      await tester.tap(find.bySemanticsIdentifier('tim.star.locate'));
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (!scrollAway) {
          expect(tester.getTopLeft(targetRow), targetPosition);
          expect(tester.getTopLeft(adjacent), adjacentPosition);
        }
      }
      expect(tester.getTopLeft(targetRow), targetPosition);
      expect(tester.getTopLeft(adjacent), adjacentPosition);
      expect(tester.widget<MessageItem>(targetRow).isHighlighted, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('群聊点击星标定位后连续上滑，过半的来信在下一次采样前逐条上报', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 520);
    addTearDown(tester.view.reset);
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final history = sdk.messages.chronologicalHistory = List.generate(
      20,
      (index) => _Message('history-${index + 1}',
          groupId: 'visual',
          timestampOverride: 1700000000 + index,
          sender: index == 7 ? 'another-contact' : null,
          isSelfOverride: index == 8),
    );
    final target = ValueNotifier<MessageInfo?>(null);
    addTearDown(target.dispose);
    final visible = <String>{};
    // 使用实际定位入口和固定行高，避免字体差异影响消息过半的判定。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          ValueListenableBuilder(
            valueListenable: target,
            builder: (_, selected, __) => MessageList(
              conversationID: 'group_visual',
              startAtLatest: true,
              locateMessage: selected,
              onMessageVisible: (message) => visible.add(message.msgID),
              config: ChatMessageListConfig(
                isShowTimeMessage: false,
                messageContentWrapper: (_, message, child) =>
                    SizedBox(height: 120, child: child),
              ),
              floatingMessageAction: MessageTongueWidget.highlighted(
                text: '3 条星标消息',
                icon: AppIcons.starFull,
                onTap: () =>
                    target.value = ChatUtil.convertToUIMessage(history[2]),
                semanticsIdentifier: 'tim.star.locate',
                semanticsLabel: '定位最早未读星标消息',
              ),
            ),
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.star.locate'));
    await tester.pumpAndSettle();
    VisibilityDetectorController.instance.notifyNow();
    expect(visible, contains('history-3'));
    visible.clear();

    // 每次只推进一帧，确保中间消息完全滑出时尚未触发下一轮定时采样。
    final list = find.byType(ScrollablePositionedList);
    final viewport = tester.getRect(list);
    final seventh = find.byKey(const Key('visibility_history-7'));
    var reachedHalf = false;
    final gesture = await tester.startGesture(tester.getCenter(list));
    for (var i = 0; i < 12; i++) {
      await gesture.moveBy(const Offset(0, -90));
      await tester.pump(const Duration(milliseconds: 16));
      // 对照真实行高，屏外缓存不能提前上报，滑出后仍保留已看事实。
      if (seventh.evaluate().isNotEmpty) {
        final row = tester.getRect(seventh);
        reachedHalf |= viewport.intersect(row).height > row.height / 2;
        expect(visible.contains('history-7'), reachedHalf);
      }
    }
    await gesture.up();
    expect(visible, containsAll(['history-7', 'history-8', 'history-10']));
    expect(visible, isNot(contains('history-9')));
    expect(visible, isNot(contains('history-20')));
    await tester.pumpWidget(const SizedBox.shrink());
    VisibilityDetectorController.instance.notifyNow();
  });

  testWidgets('同一发送人连续消息定位到指定气泡，并避开右下角星标入口', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    final target = ValueNotifier<MessageInfo?>(null);
    addTearDown(target.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          ValueListenableBuilder(
            valueListenable: target,
            builder: (_, selected, __) => MessageList(
              conversationID: 'c2c_history_visual',
              aggregateMessages: true,
              locateMessage: selected,
              floatingMessageAction: MessageTongueWidget.highlighted(
                text: '3 条星标消息',
                icon: AppIcons.starFull,
                onTap: () => target.value =
                    ChatUtil.convertToUIMessage(_Message('history-14')),
                semanticsIdentifier: 'tim.star.locate',
                semanticsLabel: '定位最早未读星标消息',
              ),
            ),
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();

    final star = find.bySemanticsIdentifier('tim.star.locate');
    await tester.tap(star);
    await tester.pumpAndSettle();
    // 等定位稳定后再模拟其他设备连续发送，静置时仍停留在目标。
    await tester.pump(const Duration(seconds: 3));
    final matched = find.byWidgetPredicate((widget) =>
        widget is MessageItem && widget.message.msgID == 'history-14');
    final targetBottomBeforeArrival = tester.getBottomLeft(matched).dy;
    for (final sequence in [21, 22, 23]) {
      sdk.messages.listener!
          .onRecvNewMessage(_Message('new-$sequence', isSelfOverride: true));
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(matched.hitTestable(), findsOneWidget);
    expect(tester.widget<MessageItem>(matched).isHighlighted, isTrue);
    final targetBottom = tester.getBottomLeft(matched).dy;
    expect(targetBottom, closeTo(targetBottomBeforeArrival, 1));
    expect(targetBottom, lessThan(tester.getTopLeft(star).dy));
    expect(
      tester
          .widgetList<MessageItem>(find.byType(MessageItem))
          .where((row) => row.isHighlighted)
          .map((row) => row.message.msgID),
      ['history-14'],
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('文字气泡没有内部时间时不留空槽，有时间时保留分隔', (tester) async {
    final message = MessageInfo(
      msgID: 'text-layout',
      messageType: MessageType.text,
      messagePayload: TextMessagePayload(text: '单行消息'),
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      status: MessageStatus.sendSuccess,
    );
    Future<void> mount(bool showTime) => tester.pumpWidget(MaterialApp(
          theme: AppThemeFactory.create(
              const AppNormalColorScheme(), Brightness.light),
          home: Scaffold(
              body: Align(
            alignment: Alignment.topLeft,
            child: TextMessageWidget(
                message: message,
                isSelf: false,
                maxWidth: 390,
                config: ChatMessageListConfig(isShowTimeInBubble: showTime)),
          )),
        ));
    await mount(false);
    final text = tester.getRect(find.byType(ExtendedText));
    final bubble = tester.getRect(find.byType(TextMessageWidget));
    expect(bubble.width - text.width, closeTo(28, .01));
    expect(bubble.height, closeTo(40, .01));
    await mount(true);
    final visibleText = tester.getRect(find.byType(ExtendedText));
    final time = tester.getRect(find.byType(Text).last);
    expect(time.left - visibleText.right, closeTo(8, .01));

    message.conversationType = ConversationType.group;
    await mount(false);
    final groupText = tester.getRect(find.byType(ExtendedText));
    final groupBubble = tester.getRect(find.byType(TextMessageWidget));
    expect(groupText.height, closeTo(20, .01));
    expect(groupText.top - groupBubble.top, closeTo(10, .01));
    expect(groupBubble.bottom - groupText.bottom, closeTo(10, .01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('时间组24间隔、组内16间隔，宿主覆盖只改变组内间距', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Sdk('/layout');
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    Future<void> mount(double spacing) => tester.pumpWidget(MaterialApp(
          theme: AppThemeFactory.create(
              const AppNormalColorScheme(), Brightness.light),
          home: Scaffold(
              body: Column(children: [
            MessageList(
              conversationID: 'c2c_visual',
              config: ChatMessageListConfig(
                  cellSpacing: spacing, isShowRightAvatar: true),
            )
          ])),
        ));
    Rect bubble(String id) => tester.getRect(find.byWidgetPredicate(
          (widget) => widget is TextMessageWidget && widget.message.msgID == id,
        ));
    await mount(const ChatMessageListConfig().cellSpacing);
    await tester.pumpAndSettle();
    expect(find.text('昨天 18:00'), findsOneWidget);
    expect(find.text('18:00'), findsOneWidget);
    final first = bubble('first');
    final second = bubble('second');
    final third = bubble('third');
    expect(first.top, closeTo(16 + 21 + 16, .01));
    expect(second.top - first.bottom, closeTo(24 + 21 + 16, .01));
    expect(third.top - second.bottom, closeTo(16, .01));
    await mount(32);
    await tester.pumpAndSettle();
    expect(bubble('second').top - bubble('first').bottom, closeTo(61, .01));
    expect(bubble('third').top - bubble('second').bottom, closeTo(32, .01));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
  testWidgets('最新消息仍部分可见时也保持阅读位置，贴底后恢复跟随', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Column(
            children: [MessageList(conversationID: 'c2c_history_visual')]),
      ),
    ));
    await tester.pumpAndSettle();
    final listFinder = find.byType(ScrollablePositionedList);
    final list = tester.widget<ScrollablePositionedList>(listFinder);
    await tester.drag(listFinder, const Offset(0, 35));
    await tester.pumpAndSettle();
    expect(list.itemScrollController!.isAtLeadingEdge, isFalse);
    expect(
        list.itemPositionsNotifier!.itemPositions.value
            .any((position) => position.index == 0),
        isTrue);
    final anchor = find.text('history-19');
    final anchorTop = tester.getTopLeft(anchor).dy;

    sdk.messages.listener!.onRecvNewMessage(_Message('new-21'));
    await tester.pump();
    expect(tester.getTopLeft(anchor).dy, closeTo(anchorTop, .01));
    await tester.pumpAndSettle();
    expect(find.text('1 条新消息'), findsOneWidget);

    await tester.tap(find.text('1 条新消息'));
    await tester.pumpAndSettle();
    expect(list.itemScrollController!.isAtLeadingEdge, isTrue);
    sdk.messages.listener!.onRecvNewMessage(_Message('new-22'));
    await tester.pumpAndSettle();
    expect(find.text('new-22').hitTestable(), findsOneWidget);
    expect(find.text('1 条新消息'), findsNothing);
  });

  testWidgets('上翻时挂断在发起行更新，不跳回底部也不计入新消息提示', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    final device = ValueNotifier(const CallMessageDeviceState());
    addTearDown(device.dispose);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    _Message call(int seq, {bool ended = false}) => _Message('history-$seq',
        custom: V2TimCustomElem(data: jsonEncode({
          'actionType': 1,
          'inviteID': 'same-call',
          'inviter': 'history_visual',
          'data': {
            'businessID': 'rtc_call',
            'call_type': 1,
            if (ended) 'call_end': 5,
          },
        })));
    sdk.messages.chronologicalHistory = [
      for (var i = 1; i <= 18; i++) _Message('history-$i'),
      call(19),
      _Message('history-20'),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Column(children: [
        MessageList(
          conversationID: 'c2c_history_visual',
          config: ChatMessageListConfig(callMessageDeviceState: device),
        )
      ])),
    ));
    await tester.pumpAndSettle();
    final list = find.byType(ScrollablePositionedList);
    await tester.drag(list, const Offset(0, 80));
    await tester.pumpAndSettle();
    final controller =
        tester.widget<ScrollablePositionedList>(list).itemScrollController!;
    expect(controller.isAtLeadingEdge, isFalse);
    final anchor = find.text('history-17');
    final top = tester.getTopLeft(anchor).dy;

    // 真实收信事件在列表更新之后到达，只有下一条普通文字应该增加提示。
    sdk.messages.listener!.onRecvNewMessage(call(21, ended: true));
    await tester.pumpAndSettle();
    expect(find.text('通话时长 00:05'), findsOneWidget);
    expect(tester.getTopLeft(anchor).dy, closeTo(top, .01));
    expect(controller.isAtLeadingEdge, isFalse);
    expect(find.text('1 条新消息'), findsNothing);
    sdk.messages.listener!.onRecvNewMessage(call(22));
    await tester.pumpAndSettle();
    expect(find.text('1 条新消息'), findsNothing);
    expect(find.text('通话时长 00:05'), findsOneWidget);
    sdk.messages.listener!.onRecvNewMessage(_Message('history-23'));
    await tester.pumpAndSettle();
    expect(find.text('1 条新消息'), findsOneWidget);
  });

  testWidgets('长会话滚离最新位置后收到新消息保留数量提示', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        MessageList(
          conversationID: 'c2c_history_visual',
          config: ChatMessageListConfig(isShowRightAvatar: true),
        )
      ])),
    ));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    final list = find.byType(ScrollablePositionedList);
    await tester.drag(list, const Offset(0, 400));
    await tester.pumpAndSettle();
    final positions = tester
        .widget<ScrollablePositionedList>(list)
        .itemPositionsNotifier!
        .itemPositions
        .value;
    expect(positions.any((p) => p.index <= 1), isFalse);
    final visibleAnchor = positions.where((p) => p.itemLeadingEdge >= 0).reduce(
          (a, b) => a.itemLeadingEdge < b.itemLeadingEdge ? a : b,
        );
    final anchorID = 'history-${20 - visibleAnchor.index}';
    final anchorFinder = find.byWidgetPredicate((widget) =>
        widget is TextMessageWidget && widget.message.msgID == anchorID);
    final anchorTop = tester.getTopLeft(anchorFinder).dy;
    final anchorElement = tester.element(anchorFinder);

    sdk.messages.listener!.onRecvNewMessage(_Message('new-21'));
    // 首帧就要保留原位置和气泡状态，不能先错位再跳回。
    await tester.pump();
    expect(tester.getTopLeft(anchorFinder).dy, closeTo(anchorTop, .01));
    expect(tester.element(anchorFinder), same(anchorElement));
    await tester.pumpAndSettle();
    expect(find.byType(MessageTongueWidget), findsOneWidget);
    expect(find.text('1 条新消息'), findsOneWidget);
    for (var index = 22; index <= 120; index++) {
      sdk.messages.listener!.onRecvNewMessage(_Message('new-$index'));
    }
    await tester.pump();
    expect(tester.getTopLeft(anchorFinder).dy, closeTo(anchorTop, .01));
    expect(tester.element(anchorFinder), same(anchorElement));
    await tester.pumpAndSettle();
    expect(find.text('100 条新消息'), findsOneWidget);
    expect(tester.getTopLeft(anchorFinder).dy, closeTo(anchorTop, .01));
    // 新一批消息尚未完成布局就退出，旧回调也不能访问已销毁的列表。
    sdk.messages.listener!.onRecvNewMessage(_Message('new-121'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('群解禁不单独显示时间，实时和历史均按下一条可见消息分组', (tester) async {
    const groupId = 'visual';
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);

    // 解禁距上一条消息超过五分钟，下一条正文仅晚一分钟。
    final now = DateTime.now();
    final start =
        DateTime(now.year, now.month, now.day, 10).millisecondsSinceEpoch ~/
            1000;
    final previous =
        _Message('before-1', groupId: groupId, timestampOverride: start);
    final unban = _Message('unban-2',
        groupId: groupId,
        timestampOverride: start + 600,
        groupTipsElem: V2TimGroupTipsElem(
          groupID: groupId,
          type: GroupTipsElemType.V2TIM_GROUP_TIPS_TYPE_GROUP_INFO_CHANGE,
          opMember: V2TimGroupMemberInfo(userID: 'administrator'),
          groupChangeInfoList: [
            V2TimGroupChangeInfo(
              type: GroupChangeInfoType.V2TIM_GROUP_INFO_CHANGE_TYPE_CUSTOM,
              key: 'BannedStatus',
              value: 'Normal',
            ),
          ],
        ));
    final next =
        _Message('after-3', groupId: groupId, timestampOverride: start + 660);
    Future<void> openChat() async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Column(children: [MessageList(conversationID: 'group_visual')]),
        ),
      ));
      await tester.pumpAndSettle();
    }

    sdk.messages.chronologicalHistory = [previous];
    await openChat();
    expect(find.text('10:00'), findsOneWidget);
    sdk.messages.listener!.onRecvNewMessage(unban);
    await tester.pumpAndSettle();
    expect(find.text('10:10'), findsNothing);
    sdk.messages.listener!.onRecvNewMessage(next);
    await tester.pumpAndSettle();
    expect(find.text('10:11'), findsOneWidget);

    // 清除窗口快照，让重新打开的群聊从历史记录计算时间分隔。
    await tester.pumpWidget(const SizedBox.shrink());
    MessageList.clearViewportSnapshots();
    sdk.messages.chronologicalHistory = [previous, unban, next];
    await openChat();
    expect(find.text('10:00'), findsOneWidget);
    expect(find.text('10:10'), findsNothing);
    expect(find.text('10:11'), findsOneWidget);
  });

  testWidgets('群系统提示显示在聊天中，浏览历史时只提醒普通新消息条数', (tester) async {
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    sdk.messages.chronologicalHistory = [
      for (var index = 1; index <= 20; index++)
        _Message('old-$index', groupId: 'visual'),
    ];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Column(children: [MessageList(conversationID: 'group_visual')]),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.drag(
        find.byType(ScrollablePositionedList), const Offset(0, 400));
    await tester.pumpAndSettle();

    sdk.messages.listener!.onRecvNewMessage(
        _Message('new-21', groupId: 'visual', custom: V2TimCustomElem(data: '''
{"businessID":"oa_system_notice","version":1,"eventId":"welcome",
"type":"group.welcome","occurredAt":"2026-12-02T10:00:00Z",
"data":{"member":{"userId":"member"},
"group":{"groupId":"visual","nameSnapshot":"项目群"}}}
''')));
    await tester.pumpAndSettle();
    expect(find.text('1 条新消息'), findsNothing);

    sdk.messages.listener!
        .onRecvNewMessage(_Message('new-22', groupId: 'visual'));
    await tester.pumpAndSettle();
    expect(find.text('1 条新消息'), findsOneWidget);
    await tester.tap(find.text('1 条新消息'));
    await tester.pumpAndSettle();
    expect(find.text('欢迎加入 项目群 群组', findRichText: true), findsOneWidget);
  });

  testWidgets('群人数超限通知实时显示并可从历史恢复，沿用系统消息文字样式', (tester) async {
    const groupId = '@TGS#example';
    const text = '当前群人数已超 1000 人，消息将不再生成已读状态';
    const joinedText = '李四 加入了群组';
    final notice = V2TimCustomElem(data: '''
{"businessID":"oa_system_notice","version":1,"eventId":"notice-004",
"type":"group.read_receipt_limit_exceeded","occurredAt":"2026-12-09T10:00:00+08:00",
"data":{"groupId":"$groupId","text":"$text"}}
''');
    final joined =
        _Message('system-1', groupId: groupId, custom: V2TimCustomElem(data: '''
{"businessID":"oa_system_notice","version":1,"eventId":"joined-001",
"type":"group.members_joined","occurredAt":"2026-12-09T09:00:00+08:00",
"data":{"members":[{"userId":"u002","nameSnapshot":"李四"}]}}
'''));
    final exceeded = _Message('system-2', groupId: groupId, custom: notice);
    final repeated = _Message('system-3', groupId: groupId, custom: notice);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    sdk.messages.chronologicalHistory = [joined];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);

    Future<void> openChat() async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body:
              Column(children: [MessageList(conversationID: 'group_$groupId')]),
        ),
      ));
      await tester.pumpAndSettle();
    }

    await openChat();
    expect(find.text(joinedText), findsOneWidget);
    sdk.messages.listener!.onRecvNewMessage(exceeded);
    await tester.pumpAndSettle();
    final systemText = find.descendant(
      of: find.byType(SystemMessageWidget),
      matching: find.text(text),
    );
    expect(systemText, findsOneWidget);
    final paragraph = tester.widget<Text>(systemText);
    expect(paragraph.textAlign, TextAlign.center);
    expect(paragraph.style, tester.widget<Text>(find.text(joinedText)).style);
    expect(paragraph.style!.fontSize, 12);
    expect(paragraph.style!.color,
        tester.element(systemText).appColors.textSecondary);
    expect(
      MessageUtil.getMessageAbstract(
          ChatUtil.convertToUIMessage(exceeded), tester.element(systemText)),
      text,
    );
    sdk.messages.listener!.onRecvNewMessage(repeated);
    await tester.pumpAndSettle();
    expect(systemText, findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    MessageList.clearViewportSnapshots();
    sdk.messages.chronologicalHistory = [joined, exceeded, repeated];
    await openChat();
    expect(systemText, findsOneWidget);
  });

  testWidgets('群封禁沿用系统消息样式并关闭已打开的菜单，历史仍可浏览', (tester) async {
    const groupId = '@TGS#banned';
    const noticeText = '此群已封禁';
    final banned = _Message('ban-2',
        groupId: groupId,
        sender: 'administrator',
        custom: V2TimCustomElem(data: '''
{"businessID":"oa_system_notice","version":1,"eventId":"ban-001",
"type":"group.banned","occurredAt":"2026-12-09T21:46:20+08:00",
"data":{"operator":{"userId":"operator","nameSnapshot":"管理员"}}}
'''));
    final joined =
        _Message('join-1', groupId: groupId, custom: V2TimCustomElem(data: '''
{"businessID":"oa_system_notice","version":1,"eventId":"join-001",
"type":"group.members_joined","occurredAt":"2026-12-09T21:00:00+08:00",
"data":{"members":[{"userId":"member","nameSnapshot":"李四"}]}}
'''));
    final text = _Message('text-3', groupId: groupId, text: '保留的历史正文');
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/history');
    sdk.messages.chronologicalHistory = [joined, text];
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    addTearDown(MessageList.clearViewportSnapshots);
    final previewOnly = ValueNotifier(false);
    addTearDown(previewOnly.dispose);

    Future<void> open() async {
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: previewOnly,
            builder: (_, value, __) => ChatPage(
              conversation: ConversationInfo(
                  conversationID: 'group_$groupId',
                  type: ConversationType.group),
              showMessageInput: !value,
              messageListConfig: ChatMessageListConfig(
                previewOnly: value,
                forwardHandler: (_, __) async => false,
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    await open();
    final bubble = find.bySemanticsIdentifier('tim.chat.message.text-3');
    expect(find.byType(MessageInput), findsOneWidget);
    await tester.longPress(bubble);
    await tester.pumpAndSettle();
    expect(find.byType(MessageActionSheet), findsOneWidget);
    sdk.messages.listener!.onRecvNewMessage(banned);
    previewOnly.value = true;
    await tester.pumpAndSettle();

    // 只检查通知组件内部的底色，聊天页主题背景不属于通知样式。
    Finder noticeBackground(Finder text) => find.descendant(
          of: find.ancestor(
            of: text,
            matching: find.byType(SystemMessageWidget),
          ),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).color != null,
          ),
        );
    final notice = find.text(noticeText);
    final joinedNotice = find.text('李四 加入了群组');
    expect(notice, findsOneWidget);
    expect(noticeBackground(notice), findsNothing);
    expect(noticeBackground(joinedNotice), findsOneWidget);
    expect(tester.widget<Text>(notice).textAlign, TextAlign.center);
    expect(tester.widget<Text>(notice).style,
        tester.widget<Text>(joinedNotice).style);
    expect(
      MessageUtil.getMessageAbstract(
          ChatUtil.convertToUIMessage(banned), tester.element(notice)),
      noticeText,
    );
    final duplicate = _Message('ban-4',
        groupId: groupId, sender: 'administrator', custom: banned.custom);
    sdk.messages.listener!.onRecvNewMessage(duplicate);
    await tester.pumpAndSettle();
    expect(notice, findsOneWidget);
    expect(find.byType(MessageInput), findsNothing);
    expect(find.byType(MessageActionSheet), findsNothing);
    await tester.longPress(bubble, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(MessageActionSheet), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    MessageList.clearViewportSnapshots();
    sdk.messages.chronologicalHistory = [joined, text, banned, duplicate];
    await open();
    expect(notice, findsOneWidget);
    expect(noticeBackground(notice), findsNothing);
    expect(find.text('保留的历史正文'), findsOneWidget);
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.ohos,
      }));

  testWidgets('普通输入键盘打开时回到最新消息，后续尺寸变化允许继续浏览历史', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    final sdk = _Sdk('/layout');
    TencentImSDKPlugin.v2TIMManager = sdk;
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    sdk.messages.chronologicalHistory = List.generate(
      20,
      (index) => _Message('history-${index + 1}',
          timestampOverride: 1700000000 + index),
    );

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: ChatPage(
          conversation: ConversationInfo(
            conversationID: 'c2c_history_visual',
            type: ConversationType.c2c,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final latest = find.text('history-20').hitTestable();
    final list = find.byType(ScrollablePositionedList);
    expect(latest, findsOneWidget);
    await tester.drag(list, const Offset(0, 700));
    await tester.pumpAndSettle();
    expect(latest, findsNothing);

    await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 250);
    await tester.pumpAndSettle();
    expect(latest, findsOneWidget);

    // 键盘已显示时允许翻看旧消息，改变输入法高度不会触发第二次回底。
    await tester.drag(list, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(latest, findsNothing);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(latest, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final group in [false, true]) {
    testWidgets('${group ? '群聊' : '单聊'}普通输入框留白保留键盘，点消息区仍可收起', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      TencentImSDKPlugin.v2TIMManager = _Sdk('/layout');
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);

      // 用完整聊天页覆盖包围列表和输入栏的收起手势。
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: ChatPage(
            conversation: ConversationInfo(
              conversationID: group ? 'group_visual' : 'c2c_visual',
              type: group ? ConversationType.group : ConversationType.c2c,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('message_input_text_field'));
      final field = tester.widget<ExtendedTextField>(input);
      final keyboard = tester.testTextInput;
      expect(find.bySemanticsIdentifier('tim.input.text'), findsOneWidget);
      expect(keyboard.isVisible, isTrue);

      for (final text in ['', '前后', '第一行\n第二行\n第三行']) {
        if (text.isNotEmpty) {
          keyboard.updateEditingValue(TextEditingValue(
            text: text,
            selection: const TextSelection.collapsed(offset: 1),
          ));
          await tester.pumpAndSettle();
        }
        final value = field.controller!.value;
        final rect = tester.getRect(input);
        final expand =
            tester.getRect(find.bySemanticsIdentifier('tim.input.expand'));
        // 上下内边距各为 10，多行时展开按钮下方也属于框内留白。
        final top = rect.topCenter - const Offset(0, 5);
        final bottom = rect.bottomCenter + const Offset(0, 5);
        final belowExpand = expand.bottomCenter + const Offset(0, 5);
        keyboard.log.clear();
        for (final (point, kind) in [
          (top, ui.PointerDeviceKind.touch),
          (bottom, ui.PointerDeviceKind.touch),
          (top, ui.PointerDeviceKind.mouse),
          if (text.contains('\n')) (belowExpand, ui.PointerDeviceKind.touch),
        ]) {
          await tester.tapAt(point, kind: kind);
          await tester.pumpAndSettle();
          expect(field.focusNode!.hasFocus, isTrue, reason: '$kind 点击 $point');
          expect(keyboard.isVisible, isTrue);
          expect(field.controller!.value, value);
        }
        // 即使最终仍显示键盘，也不能先断开再重连，避免打断输入法组词。
        final calls = keyboard.log.map((call) => call.method);
        expect(calls, isNot(contains('TextInput.hide')));
        expect(calls, isNot(contains('TextInput.clearClient')));
      }

      await tester.tap(find.byType(MessageList));
      await tester.pumpAndSettle();
      expect(field.focusNode!.hasFocus, isFalse);
      expect(keyboard.isVisible, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
        variant: const TargetPlatformVariant(
            {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));
  }

  for (final expanded in [false, true]) {
    final editor = expanded ? '展开编辑器' : '普通输入框';
    testWidgets('$editor点击置灰发送按钮保留输入焦点和键盘', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      TencentImSDKPlugin.v2TIMManager = _Sdk('/layout');
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);

      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: ChatPage(
            conversation: ConversationInfo(
              conversationID: 'c2c_visual',
              type: ConversationType.c2c,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      if (expanded) {
        await tester.tap(find.bySemanticsIdentifier('tim.input.expand'));
        await tester.pumpAndSettle();
      }
      final input = find.byKey(Key(
        expanded ? 'rich_content_text_1' : 'message_input_text_field',
      ));
      await tester.tap(
        expanded ? input : find.bySemanticsIdentifier('tim.input.text'),
      );
      await tester.pumpAndSettle();
      final send = find.bySemanticsIdentifier(expanded
          ? 'tim.rich_content_overlay_toolbar.send'
          : 'tim.message_input_toolbar.send');
      final focus = tester.widget<ExtendedTextField>(input).focusNode!;
      expect(send, findsOneWidget);
      expect(
          tester
              .getSemantics(send)
              .getSemanticsData()
              .hasAction(ui.SemanticsAction.tap),
          isFalse);
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      for (final kind in [
        ui.PointerDeviceKind.touch,
        ui.PointerDeviceKind.mouse,
      ]) {
        await tester.tap(send, kind: kind);
        await tester.pumpAndSettle();
        expect(focus.hasFocus, isTrue, reason: kind.name);
        expect(tester.testTextInput.isVisible, isTrue, reason: kind.name);
      }

      if (!expanded) {
        // 点按消息区仍可收起键盘，确认点击保护只作用于发送按钮。
        await tester.tap(find.byType(MessageList));
        await tester.pumpAndSettle();
        expect(focus.hasFocus, isFalse);
        expect(tester.testTextInput.isVisible, isFalse);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final keyboardVisible in [false, true]) {
    final keyboardState = keyboardVisible ? '键盘已打开' : '键盘未打开';
    testWidgets('$keyboardState时展开富文本编辑器会回到最新消息', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final original = TencentImSDKPlugin.v2TIMManager;
      final sdk = _Sdk('/layout');
      TencentImSDKPlugin.v2TIMManager = sdk;
      addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
      sdk.messages.chronologicalHistory = List.generate(
        20,
        (index) => _Message('history-${index + 1}',
            timestampOverride: 1700000000 + index),
      );

      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: ChatPage(
            conversation: ConversationInfo(
              conversationID: 'c2c_history_visual',
              type: ConversationType.c2c,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      if (keyboardVisible) {
        await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 250);
        await tester.pumpAndSettle();
      }

      final list = find.byType(ScrollablePositionedList);
      final scroll =
          tester.widget<ScrollablePositionedList>(list).itemScrollController!;
      await tester.drag(list, const Offset(0, 700));
      await tester.pumpAndSettle();
      expect(scroll.isAtLeadingEdge, isFalse);

      await tester.tap(find.bySemanticsIdentifier('tim.input.expand'));
      await tester.pumpAndSettle();
      expect(find.byType(RichContentEditorSheet), findsOneWidget);
      // 编辑器覆盖消息区，直接检查反向列表是否贴住最新端。
      expect(scroll.isAtLeadingEdge, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  // 字体方案按首次使用的平台初始化，平台切换用例放在默认字号断言之后。
  testWidgets('iOS 聊天只在键盘收起时持续请求帧，归零、反向及超时后停止', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Sdk('/single');
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
    MessageList.clearViewportSnapshots();
    addTearDown(MessageList.clearViewportSnapshots);
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: ChatPage(
          conversation: ConversationInfo(
            conversationID: 'c2c_visual',
            type: ConversationType.c2c,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    Future<void> setInset(double bottom) async {
      tester.view.viewInsets = FakeViewPadding(bottom: bottom);
      await tester.pump();
    }

    // 模拟两次系统尺寸通知间没有新数据，收起阶段也应继续请求下一帧。
    await setInset(320);
    expect(tester.binding.transientCallbackCount, 0);
    await setInset(280);
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.transientCallbackCount, 1);
    await setInset(300);
    expect(tester.binding.transientCallbackCount, 0);

    // 未归零时也有时限，之后同一方向的通知不能重新开启。
    await setInset(260);
    await tester.pump(const Duration(milliseconds: 610));
    expect(tester.binding.transientCallbackCount, 0);
    await setInset(240);
    expect(tester.binding.transientCallbackCount, 0);
    await setInset(0);

    await setInset(320);
    await setInset(280);
    expect(tester.binding.transientCallbackCount, 1);
    await setInset(0);
    expect(tester.binding.transientCallbackCount, 0);
    await setInset(320);
    await setInset(280);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}

/// 预览内的页面先退出，再由系统返回关闭查看器。仅替换图片解码和视频下载。
Future<void> _verifyRecordMediaBack(
    WidgetTester tester, PageRoute<void> chat, TargetPlatform platform,
    {required bool video}) async {
  const cover = 'https://example.com/record-cover.png';
  final cache = PaintingBinding.instance.imageCache;
  const provider = CachedNetworkImageProvider(cover);
  final image = (await tester.runAsync(createTestImage))!;
  cache.putIfAbsent(
      provider,
      () =>
          OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image))));
  addTearDown(() => cache.evict(provider));

  // 从根弹窗的上下文打开，才能覆盖媒体查看器自建导航栈的分支。
  final origin = tester.element(find.byType(MergedMessageDetailPage));
  expect(Navigator.maybeOf(origin), isNull);
  final closed = ImageViewer.view(
    origin,
    imageElements: [
      ImageElement(type: video ? 1 : 0, imagePath: cover, mediaId: 'record'),
    ],
    initialIndex: 0,
    onEventTriggered: (_, complete) => complete(<String>[]),
  );
  await tester.pumpAndSettle();
  final viewer = find.byType(ImageViewerWidget);
  final inner = Navigator.of(tester.element(viewer));
  expect(inner, isNot(chat.navigator));
  unawaited(inner.push(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('预览内选人')))));
  await tester.pumpAndSettle();
  expect(find.text('预览内选人'), findsOneWidget);
  await chat.navigator!.maybePop();
  await tester.pumpAndSettle();
  expect(find.text('预览内选人'), findsNothing);
  expect(viewer, findsOneWidget);

  // 安卓侧滑取消时仍停留在原媒体，提交才关闭。其余平台核对普通返回。
  if (platform == TargetPlatform.android) {
    await _backFromRecord(tester, platform, chat, cancel: true);
    expect(viewer, findsOneWidget);
    await _backFromRecord(tester, platform, chat);
  } else {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }
  expect(viewer, findsNothing);
  await closed;
}

/// 分别回放安卓预测性返回、iOS 边缘拖动和鸿蒙系统返回，检查聊天转场未启动。
Future<void> _backFromRecord(
    WidgetTester tester, TargetPlatform platform, PageRoute<void> chat,
    {bool cancel = false}) async {
  if (platform == TargetPlatform.android) {
    // 使用带进度的系统手势，单独触发普通返回无法发现底层提前开始的动画。
    final channel = SystemChannels.backGesture;
    Future<void> send(String method, [double? progress]) async {
      final reply = Completer<ByteData?>();
      final arguments = progress == null
          ? null
          : {
              'touchOffset': [4.0 + 400 * progress, 300.0],
              'swipeEdge': 0,
              'progress': progress,
            };
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, arguments)),
        reply.complete,
      );
      final data = await reply.future;
      if (data != null) channel.codec.decodeEnvelope(data);
    }

    await send('startBackGesture', 0);
    await tester.pump();
    await send('updateBackGestureProgress', .5);
    await tester.pump();
    expect(chat.animation!.value, 1);
    await send(cancel ? 'cancelBackGesture' : 'commitBackGesture');
  } else if (platform == TargetPlatform.iOS) {
    // 慢拖使用屏宽决定是否提交，避免依赖测试环境的瞬时速度。
    final swipe = await tester.startGesture(const Offset(4, 300));
    await swipe.moveTo(const Offset(64, 300));
    await swipe.moveTo(Offset(cancel ? 96 : 540, 300),
        timeStamp: const Duration(milliseconds: 500));
    await tester.pump();
    expect(chat.animation!.value, 1);
    await swipe.up(timeStamp: const Duration(milliseconds: 900));
  } else {
    await tester.binding.handlePopRoute();
  }
  await tester.pumpAndSettle();
}

final class _Sdk implements V2TIMManager {
  _Sdk(String scene)
      : conversations = _Conversations(scene),
        messages = _Messages(scene);
  final _Conversations conversations;
  final _Messages messages;
  final friends = _Friends();
  final groups = _Groups();
  final groupListeners = <V2TimGroupListener>{};

  @override
  Future<void> addGroupListener({required V2TimGroupListener listener}) async {
    groupListeners.add(listener);
  }

  @override
  Future<void> removeGroupListener({V2TimGroupListener? listener}) async {
    groupListeners.remove(listener);
  }

  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #getConversationManager => conversations,
        #getMessageManager => messages,
        #getFriendshipManager => friends,
        #getGroupManager => groups,
        #callExperimentalAPI => Future.value(
            V2TimValueCallback<String>(code: 0, desc: '', data: ''),
          ),
        _ => throw StateError('夹具未覆盖SDK入口: ${call.memberName}'),
      };
}

/// 仅群横幅夹具提供本机登录身份，其余布局测试沿用原来的 SDK 边界。
final class _BannerSdk extends _Sdk {
  _BannerSdk() : super('/layout');
  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #initSDK =>
          Future.value(V2TimValueCallback<bool>(code: 0, desc: '', data: true)),
        #login || #logout => Future.value(V2TimCallback(code: 0, desc: '')),
        #getUsersInfo => Future.value(
            V2TimValueCallback<List<V2TimUserFullInfo>>(
                code: 0, desc: '', data: [V2TimUserFullInfo(userID: 'guest')])),
        _ => super.noSuchMethod(call),
      };
}

/// 在桌面测试中接收原生通话观察者，邀请和登录仍来自真实 Flutter Store。
final class _BannerEngine extends Fake implements TUICallEngine {
  @override
  Future<void> addObserver(TUICallObserver observer) async {}
}

final class _Groups implements V2TIMGroupManager {
  Map<String, String> attributes = const {};
  final attributeQueries = <String>[];
  final attributeKeys = <List<String>?>[];

  /// 暂缓下一次属性响应，模拟后发查询先返回。
  Future<V2TimValueCallback<Map<String, String>>>? nextAttributes;

  @override
  Future<V2TimValueCallback<Map<String, String>>> getGroupAttributes({
    required String groupID,
    List<String>? keys,
  }) {
    attributeQueries.add(groupID);
    attributeKeys.add(keys);
    final response = nextAttributes;
    nextAttributes = null;
    return response ??
        Future.value(V2TimValueCallback(code: 0, desc: '', data: attributes));
  }

  @override
  Future<V2TimValueCallback<List<V2TimGroupMemberFullInfo>>>
      getGroupMembersInfo({
    required String groupID,
    required List<String> memberList,
  }) async =>
          V2TimValueCallback(code: 0, desc: '', data: []);

  @override
  Future<V2TimValueCallback<List<V2TimGroupInfoResult>>> getGroupsInfo({
    required List<String> groupIDList,
  }) async =>
      V2TimValueCallback(code: 0, desc: '', data: []);

  @override
  dynamic noSuchMethod(Invocation call) => super.noSuchMethod(call);
}

/// 测试从 SDK 会话回调注入群已读状态，并经真实会话仓库交给聊天页。
final class _Conversations implements V2TIMConversationManager {
  _Conversations(this.scene);
  final String scene;

  /// 保留仓库注册的监听，以便注入同账号其他设备的会话变更。
  final listeners = <V2TimConversationListener>{};

  @override
  Future<void> addConversationListener({
    required V2TimConversationListener listener,
  }) async {
    listeners.add(listener);
  }

  @override
  Future<void> removeConversationListener({
    V2TimConversationListener? listener,
  }) async {
    listeners.remove(listener);
  }

  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #getConversation => Future.value(
            V2TimValueCallback<V2TimConversation>(
              code: 0,
              desc: '',
              data: V2TimConversation(
                conversationID: 'c2c_visual',
                userID: 'visual',
                type: 1,
                showName: '杨洋阳 (一只羊)',
                draftText: scene == '/single'
                    ? '你好，很高兴认识你'
                    : scene == '/multi'
                        ? '你好，很高兴认识你。你好，很高兴认识你。你好，很高兴认识你。你好，很高兴认识你。你好，很高兴认识你。你好，很高兴认识你。'
                        : '',
              ),
            ),
          ),
        #getTotalUnreadMessageCount => Future.value(
            V2TimValueCallback<int>(code: 0, desc: '', data: 0),
          ),
        #getConversationListByFilter => Future.value(
            V2TimValueCallback<V2TimConversationResult>(
              code: 0,
              desc: '',
              data: V2TimConversationResult(
                  isFinished: true, conversationList: []),
            ),
          ),
        #cleanConversationUnreadMessageCount ||
        #setConversationDraft ||
        #markC2CMessageAsRead ||
        #markGroupMessageAsRead =>
          Future.value(V2TimCallback(code: 0, desc: '')),
        _ => throw StateError('夹具未覆盖会话入口: ${call.memberName}'),
      };
}

final class _Messages implements V2TIMMessageManager {
  _Messages(this.scene);
  final String scene;
  Completer<V2TimValueCallback<List<V2TimMessage>>>? historyGate;

  /// 让群聊图片的在线地址可晚于预览页返回。
  Future<V2TimValueCallback<V2TimMessageOnlineUrl>> Function()? imageUrlLoader;

  /// 单独控制 SDK 旧页的返回时机，验证归档等待 SDK 取齐。
  Completer<V2TimValueCallback<List<V2TimMessage>>>? olderHistoryGate;
  int historyCalls = 0;

  /// 保留 SDK 请求游标，用于确认恢复时查询的是当前锚点两侧。
  final historyCursors = <String?>[];

  /// 记录原始 SDK 历史请求方向，供预览测试区分本机与云端查询。
  final historyTypes = <HistoryMsgGetTypeEnum?>[];
  List<V2TimMessage>? mergedContents;
  int deleteCalls = 0;

  /// 记录真正提交到 SDK 的文字和单聊账号、群号。
  final submittedTexts = <String>[];
  final submittedTargets = <(String, String)>[];

  /// 模拟超时后按真实消息 ID 找到已经成功的旧消息。
  V2TimMessage? confirmedSend;

  /// 记录首屏可见消息已实际发出的回执批次。
  int receiptCalls = 0;

  /// 记录真正送到 SDK 的逐条回执，用于验证上下滚动不会重发。
  final receiptMessageIds = <String?>[];

  /// 按时间正序排列的可变历史，用于模拟页面关闭期间收到新消息。
  List<V2TimMessage>? chronologicalHistory;

  /// 媒体分页回归按 SDK 请求上限截取，其他夹具仍返回完整窗口。
  bool limitHistoryPages = false;

  /// 测试可注入批量表情回包，默认继续返回空的表情列表。
  Future<V2TimValueCallback<List<V2TimMessageReactionResult>>> Function(
      List<V2TimMessage>)? reactionLoader;

  /// 可变历史按 SDK 游标分页，其他场景继续使用原有挂起或固定响应。
  Future<V2TimValueCallback<List<V2TimMessage>>> _loadHistory(Invocation call) {
    historyCalls++;
    final cursor = (call.namedArguments[#lastMsg] as V2TimMessage?)?.msgID;
    historyCursors.add(cursor);
    historyTypes.add(call.namedArguments[#getType] as HistoryMsgGetTypeEnum?);
    final olderGate = olderHistoryGate;
    if (cursor != null && olderGate != null) return olderGate.future;
    final history = chronologicalHistory;
    if (history != null) {
      // SDK 按群序列号查询时包含起点，按原消息作为游标时排除起点。
      final sequence = call.namedArguments[#lastMsgSeq] as int? ?? -1;
      final includeAnchor = cursor == null && sequence > 0;
      final newer = call.namedArguments[#getType] ==
          HistoryMsgGetTypeEnum.V2TIM_GET_CLOUD_NEWER_MSG;
      // 序号可能被跳过，云端返回游标指定方向的下一条实际消息。
      final index = includeAnchor
          ? (newer ? history.indexWhere : history.lastIndexWhere)((message) {
              final messageSequence = int.tryParse(message.seq ?? '') ?? 0;
              return newer
                  ? messageSequence >= sequence
                  : messageSequence <= sequence;
            })
          : history.indexWhere((message) => message.msgID == cursor);
      assert(cursor == null || index >= 0);
      final messages = cursor == null && !includeAnchor
          ? history.reversed.toList()
          : index < 0
              ? <V2TimMessage>[]
              : newer
                  ? history.skip(includeAnchor ? index : index + 1).toList()
                  : history
                      .take(includeAnchor ? index + 1 : index)
                      .toList()
                      .reversed
                      .toList();
      return Future.value(V2TimValueCallback(
          code: 0,
          desc: '',
          data: limitHistoryPages
              ? messages.take(call.namedArguments[#count] as int).toList()
              : messages));
    }
    return historyGate?.future ??
        Future.value(
          V2TimValueCallback<List<V2TimMessage>>(
              code: 0, desc: '', data: _history()),
        );
  }

  final listeners = <V2TimAdvancedMsgListener>[];
  V2TimAdvancedMsgListener? get listener =>
      listeners.isEmpty ? null : listeners.first;
  bool _historyLoaded = false;
  List<V2TimMessage> _history() {
    if (scene != '/history') {
      return [_Message('third'), _Message('second'), _Message('first')];
    }
    if (_historyLoaded) return [];
    _historyLoaded = true;
    return List.generate(20, (index) => _Message('history-${20 - index}'));
  }

  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #deleteMessages => Future<V2TimCallback>.sync(() {
            deleteCalls++;
            return V2TimCallback(code: 0, desc: '');
          }),
        #getHistoryMessageList => _loadHistory(call),
        #createTextMessage =>
          Future.value(V2TimValueCallback<V2TimMsgCreateInfoResult>(
              code: 0,
              desc: '',
              data: V2TimMsgCreateInfoResult(
                  messageInfo: _Message(
                'offline_retry_${submittedTexts.length}',
                isSelfOverride: true,
                text: call.namedArguments[#text] as String,
                sender: 'guest',
              )))),
        #sendMessage => Future<V2TimValueCallback<V2TimMessage>>.sync(() {
            final message = call.namedArguments[#message] as V2TimMessage;
            submittedTexts.add(message.textElem!.text!);
            submittedTargets.add((
              call.namedArguments[#receiver] as String,
              call.namedArguments[#groupID] as String
            ));
            (call.namedArguments[#onSyncMsgID] as void Function(String)?)
                ?.call(message.msgID!);
            return V2TimValueCallback(code: 0, desc: '', data: message);
          }),
        #findMessages => Future.value(
            V2TimValueCallback<List<V2TimMessage>>(code: 0, desc: '', data: [
              if (confirmedSend case final message?
                  when (call.namedArguments[#messageIDList] as List<String>)
                      .contains(message.msgID))
                message,
            ]),
          ),
        #getMessageReadReceipts => Future.value(
            V2TimValueCallback<List<V2TimMessageReceipt>>(
                code: 0, desc: '', data: [])),
        #sendMessageReadReceipts => Future<V2TimCallback>.sync(() {
            receiptCalls++;
            final messages =
                call.namedArguments[#messageList] as List<V2TimMessage>;
            receiptMessageIds.addAll(messages.map((message) => message.msgID));
            return V2TimCallback(code: 0, desc: '');
          }),
        #getMessageOnlineUrl => imageUrlLoader!(),
        #downloadMergerMessage => Future.value(
            V2TimValueCallback<List<V2TimMessage>>(
                code: 0,
                desc: '',
                data: mergedContents ??
                    List.generate(20, (index) => _Message('record-$index')))),
        #addAdvancedMsgListener => Future<void>.sync(() {
            listeners.add(
                call.namedArguments[#listener] as V2TimAdvancedMsgListener);
          }),
        #removeAdvancedMsgListener => Future<void>.sync(() {
            listeners.remove(call.namedArguments[#listener]);
          }),
        #getMessageReactions => reactionLoader?.call(
              call.namedArguments[#messageList] as List<V2TimMessage>,
            ) ??
            Future.value(
              V2TimValueCallback<List<V2TimMessageReactionResult>>(
                code: 0,
                desc: '',
                data: [],
              ),
            ),
        #markC2CMessageAsRead ||
        #markGroupMessageAsRead =>
          Future.value(V2TimCallback(code: 0, desc: '')),
        _ => throw StateError('夹具未覆盖消息入口: ${call.memberName}'),
      };
}

final class _Friends implements V2TIMFriendshipManager {
  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #addFriendListener || #removeFriendListener => Future<void>.value(),
        _ => throw StateError('夹具未覆盖好友入口: ${call.memberName}'),
      };
}

/// SDK消息替身使用稳定时间与正文，避免原生构造器访问服务时间。
final class _Message implements V2TimMessage {
  _Message(this.msgID,
      {this.timestampOverride,
      this.statusOverride = 2,
      this.isSelfOverride = false,
      this.read = false,
      this.excluded = false,
      String? sender,
      this.needsReceipt = false,
      this.isMerged = false,
      this.groupId,
      this.groupTipsElem,
      this.custom,
      this.image,
      this.text})
      : _sender = sender;
  final int? timestampOverride;
  final int statusOverride;
  final bool isSelfOverride;

  /// 模拟会话清零前单条消息的已读状态。
  final bool read;

  /// 模拟仍在聊天窗口显示但不参与未读计数的来信。
  final bool excluded;

  /// 可模拟系统发件人，普通测试仍按原会话生成账号。
  final String? _sender;

  @override
  String get sender =>
      _sender ?? (msgID.contains('-') ? 'history_visual' : 'visual');

  /// 标记对端消息在满足消息列表的可见条件后发送已读回执。
  final bool needsReceipt;
  final bool isMerged;
  final String? groupId;

  /// 让原生群资料变更经过实际的消息转换逻辑。
  @override
  final V2TimGroupTipsElem? groupTipsElem;

  final V2TimCustomElem? custom;
  final V2TimImageElem? image;

  /// 允许测试构造超长正文，未指定时沿用消息 ID 作为稳定正文。
  final String? text;
  @override
  final String msgID;
  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #seq => msgID.contains('-') ? msgID.split('-').last : null,
        #status => statusOverride,
        #timestamp => timestampOverride ??
            DateTime.now()
                    .copyWith(
                      day: DateTime.now().day - (msgID == 'first' ? 1 : 0),
                      hour: 18,
                      minute: msgID == 'third' ? 1 : 0,
                      second: 0,
                    )
                    .millisecondsSinceEpoch ~/
                1000,
        #elemType when groupTipsElem != null => groupTipsElem!.elemType,
        #elemType => isMerged
            ? 10
            : custom != null
                ? 2
                : image != null
                    ? 3
                    : 1,
        #groupID => groupId,
        #customElem => custom,
        #imageElem => image,
        #mergerElem => isMerged
            ? V2TimMergerElem(title: '测试合并记录', abstractList: ['测试摘要'])
            : null,
        #userID => msgID.contains('-') ? 'history_visual' : 'visual',
        #isSelf => isSelfOverride,
        #needReadReceipt => needsReceipt,
        #isRead => read,
        #isExcludedFromUnreadCount => excluded,
        #isPeerRead || #isSupportMessageExtension => false,
        #textElem => V2TimTextElem(text: text ?? msgID),
        #toJson => <String, dynamic>{'msgID': msgID},
        _ => null,
      };
}

/// 本地删除回归只允许走宿主回调，误入原SDK方法即失败。
final class _UnusedMenuListStore implements MessageListStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不应访问SDK列表');
}

/// 空实现阻止本地删除测试意外退回云端删除。
final class _UnusedMenuActionStore implements MessageActionStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不应调用云端删除');
}
