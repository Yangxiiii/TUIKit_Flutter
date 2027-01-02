import 'dart:async';
import 'dart:convert';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/message_edit_limit_dialog.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/message_edit_composer.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_action_sheet.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_actions_scope.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_overlay_avoider.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_tooltip.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/text_message_widget.dart';

Widget _host(Widget body) => MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(resizeToAvoidBottomInset: false, body: body),
    );

/// 只提供气泡读取的云端扩展，避免在组件测试中初始化原生 IM。
class _MentionMessage extends Fake implements V2TimMessage {
  _MentionMessage(this.cloudCustomData);

  /// 保留服务返回的原始提及位置。
  @override
  String? cloudCustomData;
}

void main() {
  const platforms = TargetPlatformVariant(
      {TargetPlatform.iOS, TargetPlatform.android, TargetPlatform.ohos});

  testWidgets('更多回应展示常用表情，网格上滑展开面板', (tester) async {
    SharedPreferences.setMockInitialValues({});
    EmojiManager.configure(emojis: [
      for (var index = 0; index < 45; index++)
        EmojiPickerModelItem(
            path: 'assets/images/zd_emoji/zd_emoji_like.png',
            name: '[ZDEmoji_Test$index]',
            label: '表情$index'),
    ], assetPackage: 'feature_tim');
    addTearDown(
        () => EmojiManager.configure(emojis: [], assetPackage: 'feature_tim'));
    await tester.pumpWidget(_host(Builder(
        builder: (context) => TextButton(
              onPressed: () => ReactionEmojiPickerSheet.show(context),
              child: const Text('打开回应表情'),
            ))));
    await tester.tap(find.text('打开回应表情'));
    await tester.pumpAndSettle();
    expect(find.text('最常使用'), findsOneWidget);
    final sheet = find.byType(ReactionEmojiPickerSheet);
    final before = tester.getSize(sheet).height;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(tester.getSize(sheet).height, greaterThan(before));
  });

  testWidgets('消息操作原地切换表情，拖拽高度和遮罩随手势变化', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    const emoji = EmojiPickerModelItem(
      path: 'assets/images/zd_emoji/zd_emoji_like.png',
      name: '[ZDEmoji_Test]',
      label: '测试回应',
    );
    EmojiManager.configure(emojis: [emoji], assetPackage: 'feature_tim');
    addTearDown(
        () => EmojiManager.configure(emojis: [], assetPackage: 'feature_tim'));
    final selected = <EmojiPickerModelItem>[];
    Rect? bounds;
    await tester.pumpWidget(_host(Builder(
      builder: (context) => TextButton(
        onPressed: () => MessageActionSheet.show(
          context,
          items: const [],
          onReaction: selected.add,
          onBounds: (value) => bounds = value,
        ),
        child: const Text('打开操作'),
      ),
    )));
    await tester.tap(find.text('打开操作'));
    await tester.pumpAndSettle();

    final sheet = find.byType(MessageActionSheet);
    final route = ModalRoute.of(tester.element(sheet));
    final compactHeight = tester.getSize(sheet).height;
    final compactTop = tester.getRect(sheet).top;
    final scrim = tester.element(sheet).appColors.scrim;
    double scrimAlpha() =>
        tester.widget<ModalBarrier>(find.byType(ModalBarrier).last).color?.a ??
        0;
    expect(scrimAlpha(), 0);

    // 手指仍按住时检查中间状态，防止遮罩只在松手后跳变。
    final drag = await tester
        .startGesture(tester.getRect(sheet).topCenter + const Offset(0, 10));
    await drag.moveBy(const Offset(0, -24));
    await drag.moveBy(const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(tester.getSize(sheet).height, greaterThan(compactHeight));
    expect(scrimAlpha(), allOf(greaterThan(0), lessThan(scrim.a)));
    expect(bounds!.top, closeTo(compactTop, .01));
    await drag.moveBy(const Offset(0, -600));
    await drag.up();
    await tester.pumpAndSettle();

    final expandedHeight = tester.getSize(sheet).height;
    expect(expandedHeight, closeTo(844 * 0.95, .01));
    expect(scrimAlpha(), closeTo(scrim.a, .001));
    await tester.tap(find.bySemanticsIdentifier('tim.message.reactionsMore'));
    await tester.pumpAndSettle();
    final picker = find.byType(ReactionEmojiPickerSheet);
    expect(picker, findsOneWidget);
    expect(
        find.bySemanticsIdentifier('tim.message.action.delete'), findsNothing);
    expect(ModalRoute.of(tester.element(picker)), same(route));
    expect(tester.getSize(picker).height, closeTo(expandedHeight, .01));
    final pickerContainer = tester.widget<Container>(
        find.descendant(of: picker, matching: find.byType(Container)).first);
    expect((pickerContainer.decoration as BoxDecoration).color,
        const Color(0xFFF3F4F6));

    // 下滑未到初始高度时，即使已进入回弹区间，也要等松手再关闭。
    final collapse = await tester
        .startGesture(tester.getRect(picker).topCenter + const Offset(0, 10));
    await collapse.moveBy(const Offset(0, 24));
    await tester.pump();
    await collapse
        .moveBy(Offset(0, tester.getSize(picker).height - compactHeight - 8));
    await tester.pumpAndSettle();
    expect(picker, findsOneWidget);
    expect(tester.getSize(picker).height, greaterThan(compactHeight));
    expect(bounds!.top, closeTo(compactTop, .01));
    await collapse.up();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);

    await tester.tap(find.text('打开操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.message.reactionsMore'));
    await tester.pumpAndSettle();
    expect(tester.getSize(picker).height, greaterThan(compactHeight));
    await tester
        .tap(find.bySemanticsIdentifier('tim.reaction.recent.${emoji.name}'));
    await tester.pumpAndSettle();
    expect(selected, [emoji]);
    expect(sheet, findsNothing);
  });

  test('只有实际遮挡才计算16像素留白，未遮挡但距离不足也不移动', () {
    expect(messageOverlayLift(messageBottom: 500, overlayTop: 400), 116);
    expect(messageOverlayLift(messageBottom: 400, overlayTop: 400), 0);
    expect(messageOverlayLift(messageBottom: 399, overlayTop: 400), 0);
    expect(messageOverlayLift(messageBottom: 200, overlayTop: 400), 0);
  });

  testWidgets('遮挡后气泡底部距浮层16，重测不累加，关闭恢复原位置', (tester) async {
    final controller = MessageOverlayController();
    final bubble = GlobalKey();
    await tester.pumpWidget(_host(MessageOverlayAvoider(
      controller: controller,
      child: SizedBox.expand(
          child: Stack(children: [
        Positioned(
            top: 350,
            left: 10,
            child: SizedBox(key: bubble, width: 100, height: 50)),
      ])),
    )));
    final original = tester.getBottomLeft(find.byKey(bubble)).dy;
    controller.avoid(bubble, 300);
    await tester.pump();
    await tester.pump();
    expect(tester.getBottomLeft(find.byKey(bubble)).dy, 284);
    await tester.pumpWidget(_host(MessageOverlayAvoider(
      controller: controller,
      child: SizedBox.expand(
          child: Stack(children: [
        Positioned(
            top: 350,
            left: 10,
            child: SizedBox(key: bubble, width: 100, height: 50)),
      ])),
    )));
    await tester.pump();
    expect(tester.getBottomLeft(find.byKey(bubble)).dy, 284);
    controller.clear();
    await tester.pump();
    await tester.pump();
    expect(tester.getBottomLeft(find.byKey(bubble)).dy, original);
    controller.avoid(bubble, original + 1);
    await tester.pump();
    await tester.pump();
    expect(tester.getBottomLeft(find.byKey(bubble)).dy, original);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  group('编辑工具栏', () {
    late String? saved;
    late List<Map<String, Object>> items;

    // 与实际编辑框使用相同语义节点，覆盖点击以及保存回调之间的整个过程。
    Future<void> tap(WidgetTester tester, String action) async {
      await tester.tap(find.bySemanticsIdentifier('tim.message.edit$action'));
      await tester.pumpAndSettle();
    }

    /// 从原文和云端扩展恢复编辑区，记录保存时的正文与提及。
    Future<TextEditingController> open(WidgetTester tester,
        {String text = '测试消息', String? cloud}) async {
      saved = null;
      items = [];
      final composer = MessageEditComposer(
        key: UniqueKey(),
        text: text,
        cloudCustomData: cloud,
        onCancel: () {},
        onBounds: (_) {},
        onSave: (value, mentions) async {
          saved = value;
          items = mentions;
          return null;
        },
      );
      // 聊天页已按系统键盘高度上移编辑框，列表空白只负责释放焦点。
      await tester.pumpWidget(_host(Builder(
        builder: (context) => Stack(children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => FocusScope.of(context).unfocus(),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: MediaQuery.viewInsetsOf(context).bottom,
            child: composer,
          ),
        ]),
      )));
      await tester.pumpAndSettle();
      return tester
          .widget<ExtendedTextField>(find.byType(ExtendedTextField))
          .controller!;
    }

    testWidgets('编辑时表情和键盘共用高度，断开输入连接后仍可连续插入并切回', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      const code = '[ZDEmoji_Like]';
      EmojiManager.configure(assetPackage: 'feature_tim', emojis: const [
        EmojiPickerModelItem(
            name: code,
            label: '点赞',
            path: 'assets/images/zd_emoji/zd_emoji_like.png'),
      ]);
      addTearDown(() =>
          EmojiManager.configure(emojis: [], assetPackage: 'feature_tim'));
      final input = await open(tester, text: '前中后');
      final focus = tester
          .widget<ExtendedTextField>(find.byType(ExtendedTextField))
          .focusNode!;
      const selection = TextSelection(baseOffset: 1, extentOffset: 2);
      input.selection = selection;
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      final button = find.bySemanticsIdentifier('tim.message.editEmoji');
      final top = tester.getTopLeft(button).dy;

      // 系统键盘逐帧收起，表情面板只补上腾出的高度。
      tester.testTextInput.log.clear();
      await tap(tester, 'Emoji');
      expect(focus.hasFocus, isTrue);
      expect(input.selection, selection);
      expect(find.byIcon(AppIcons.inputKeyboard), findsOneWidget);
      for (final inset in [320.0, 170.0, 0.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pump();
        expect(tester.getTopLeft(button).dy, closeTo(top, .01));
      }
      expect(tester.getSize(find.byType(EmojiPicker)).height, 320);

      // 部分输入法隐藏后会断开客户端，表情仍替换原选区，后续插入紧跟光标。
      tester
          .state<ExtendedEditableTextState>(find.byType(ExtendedEditableText))
          .connectionClosed();
      await tester.pump();
      final emoji = find.bySemanticsIdentifier('tim.emoji.insert.$code');
      for (var i = 0; i < 2; i++) {
        await tester.tap(emoji);
        await tester.pumpAndSettle();
      }
      expect(input.text, '前$code$code后');
      final caret = TextSelection.collapsed(offset: 1 + code.length * 2);
      expect(input.selection, caret);
      final calls = tester.testTextInput.log.map((call) => call.method);
      expect(calls, contains('TextInput.hide'));
      expect(calls, isNot(contains('TextInput.show')));
      expect(calls, isNot(contains('TextInput.clearClient')));

      // 键盘完全接管之前保持原面板占位，切回后焦点和光标不变。
      await tap(tester, 'Emoji');
      expect(find.byIcon(AppIcons.emoji), findsOneWidget);
      for (final inset in [100.0, 220.0, 320.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getTopLeft(button).dy, closeTo(top, .01));
      }
      expect(calls, contains('TextInput.show'));
      expect(find.byType(EmojiPicker), findsNothing);
      expect(focus.hasFocus, isTrue);
      expect(input.selection, caret);
      await tap(tester, 'Save');
      expect(saved, input.text);
    }, variant: platforms);

    testWidgets('编辑时点正文切回键盘，点列表空白收起表情并保留格式', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      final input = await open(tester);
      await tap(tester, 'Expand');
      await tap(tester, 'Format');
      input.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
      await tap(tester, 'Underline');
      await tap(tester, 'Emoji');
      await tester.tap(find.byType(ExtendedTextField));
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(find.byType(EmojiPicker), findsNothing);
      expect(find.byIcon(AppIcons.emoji), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);

      // 展开状态点击列表空白只收起面板，不退出编辑或清除下划线。
      await tap(tester, 'Emoji');
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(find.byType(EmojiPicker), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(EmojiPicker), findsNothing);
      expect(input.text, '~测试~消息');
      expect(saved, isNull);
    }, variant: platforms);

    testWidgets('编辑时快速切回表情保留完整面板高度，较矮的键盘接管后释放占位', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      await tap(tester, 'Emoji');
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pump();

      // 系统键盘还没升到目标高度就再次打开表情，不能把动画中间值记为面板高度。
      await tap(tester, 'Emoji');
      tester.view.viewInsets = const FakeViewPadding(bottom: 120);
      await tester.pump(const Duration(milliseconds: 16));
      await tap(tester, 'Emoji');
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(EmojiPicker)).height, 320);

      await tap(tester, 'Emoji');
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(EmojiPicker), findsNothing);
      await tap(tester, 'Emoji');
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(EmojiPicker)).height, 240);
    }, variant: platforms);

    for (final format in {
      'Bold': '**',
      'Italic': '*',
      'Underline': '~',
      'Strike': '~~',
    }.entries) {
      testWidgets('选区套用和撤销 ${format.key} 不丢字，保存保留格式', (tester) async {
        final input = await open(tester);
        input.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
        await tester.pump();
        await tap(tester, 'Format');
        await tap(tester, format.key);
        final expected = '${format.value}测试${format.value}消息';
        expect(input.text, expected);
        await tap(tester, 'Save');
        expect(saved, expected);
        expect(items, isEmpty);
        await tap(tester, format.key);
        expect(input.text, '测试消息');
      }, variant: platforms);
    }

    testWidgets('窄屏光标切换下划线，只改变后续输入', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final input = await open(tester);
      await tap(tester, 'Format');
      expect(find.byIcon(AppIcons.underline), findsOneWidget);
      await tap(tester, 'Underline');
      expect(input.text, '测试消息');
      tester.testTextInput.enterText('测试消息甲');
      await tester.pump();
      expect(input.text, '测试消息~甲~');
      await tap(tester, 'Underline');
      tester.testTextInput.enterText('测试消息~甲~乙');
      await tester.pump();
      await tap(tester, 'Save');
      expect(saved, '测试消息~甲~乙');
    }, variant: platforms);

    testWidgets('下划线与删除线叠加后重新编辑，反向选中可单独取消下划线', (tester) async {
      bool selected(String name) => tester
          .widget<Semantics>(
              find.bySemanticsIdentifier('tim.message.edit$name'))
          .properties
          .selected!;

      final input = await open(tester, text: '~~测试~~消息');
      input.selection = const TextSelection(baseOffset: 4, extentOffset: 2);
      await tap(tester, 'Format');
      expect(selected('Underline'), isFalse);
      await tap(tester, 'Underline');
      await tap(tester, 'Save');
      expect(saved, '~~~测试~~~消息');

      // 重新打开时从原文恢复两种格式，不能依赖上一次编辑的按钮状态。
      final reopened = await open(tester, text: saved!);
      reopened.selection = const TextSelection(baseOffset: 5, extentOffset: 3);
      await tap(tester, 'Format');
      expect(selected('Underline'), isTrue);
      expect(selected('Strike'), isTrue);
      await tap(tester, 'Underline');
      expect(selected('Underline'), isFalse);
      expect(selected('Strike'), isTrue);
      expect(reopened.selection,
          const TextSelection(baseOffset: 4, extentOffset: 2));
      await tap(tester, 'Save');
      expect(saved, '~~测试~~消息');
    }, variant: platforms);

    testWidgets('编辑框收起和展开时均无喇叭和提及按钮，输入框和工具栏不留空位', (tester) async {
      await open(tester);
      Finder button(String name) =>
          find.bySemanticsIdentifier('tim.message.edit$name');

      void checkLayout() {
        expect(button('Voice'), findsNothing);
        expect(button('Mention'), findsNothing);
        expect(find.byIcon(AppIcons.voice1), findsNothing);
        expect(find.byIcon(AppIcons.a), findsNothing);
        final composer = tester.getRect(find.byType(MessageEditComposer));
        final field = tester.getRect(find.byType(ExtendedTextField));
        expect(field.left, composer.left + 8);
        expect(field.right, composer.right - 8);
        expect(tester.getRect(button('Format')).left,
            tester.getRect(button('Emoji')).right);
        expect(button('Cancel'), findsOneWidget);
        expect(button('Save'), findsOneWidget);
      }

      checkLayout();
      await tap(tester, 'Expand');
      checkLayout();
      await tap(tester, 'Expand');
      checkLayout();
    }, variant: platforms);

    testWidgets('手动输入的 @ 和昵称按普通文本保存', (tester) async {
      await open(tester);
      tester.testTextInput.enterText('测试消息@小明 ');
      await tester.pump();
      await tap(tester, 'Save');
      expect(saved, '测试消息@小明 ');
      expect(items, isEmpty);
    }, variant: platforms);

    testWidgets('光标开启粗体后输入，关闭后不影响新文字', (tester) async {
      final input = await open(tester);
      await tap(tester, 'Format');
      await tap(tester, 'Bold');
      tester.testTextInput.enterText('测试消息甲');
      await tester.pump();
      expect(input.text, '测试消息**甲**');
      await tap(tester, 'Format');
      tester.testTextInput.enterText('测试消息**甲**乙');
      await tester.pump();
      await tap(tester, 'Save');
      expect(saved, '测试消息**甲**乙');
    }, variant: platforms);

    testWidgets('原消息已有提及在修改格式、保存和再次编辑后仍绑定同一人', (tester) async {
      final input = await open(tester,
          text: '测试消息@小明 ',
          cloud: jsonEncode({
            'messageMentions': {
              'version': 1,
              'items': [
                {
                  'kind': 'user',
                  'userID': '42',
                  'displayName': '小明',
                  'blockIndex': 0,
                  'start': 4,
                  'length': 3
                }
              ]
            }
          }));
      expect(input.text, '测试消息@小明 ');
      input.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
      await tester.pump();
      await tap(tester, 'Format');
      await tap(tester, 'Bold');
      await tap(tester, 'Save');
      expect(saved, '**测试**消息@小明 ');
      expect(items.single, {
        'kind': 'user',
        'userID': '42',
        'displayName': '小明',
        'blockIndex': 0,
        'start': 8,
        'length': 3
      });
      final cloud = jsonEncode({
        'messageMentions': {'version': 1, 'items': items}
      });
      final reopened = await open(tester, text: saved!, cloud: cloud);
      await tap(tester, 'Save');
      expect(items.single['userID'], '42');
      reopened.value = const TextEditingValue(
          text: '**测试**消息@小明', selection: TextSelection.collapsed(offset: 11));
      await tester.pump();
      await tap(tester, 'Save');
      expect(saved, '**测试**消息');
      expect(items, isEmpty);
    }, variant: platforms);
  });

  testWidgets('编辑失败保留输入，并发确认只提交一次，取消不保存', (tester) async {
    final gate = Completer<String?>();
    var calls = 0, cancelled = 0;
    await tester.pumpWidget(_host(Align(
      alignment: Alignment.bottomCenter,
      child: MessageEditComposer(
          text: '原文',
          onCancel: () => cancelled++,
          onBounds: (_) {},
          onSave: (text, _) {
            calls++;
            return gate.future;
          }),
    )));
    await tester.pump();
    tester.testTextInput.enterText('保留这段修改');
    await tester.pump();
    await tester.tap(find.bySemanticsIdentifier('tim.message.editEmoji'));
    await tester.pumpAndSettle();
    final insert =
        tester.widget<EmojiPicker>(find.byType(EmojiPicker)).onEmojiClick!;
    final confirm = find.byWidgetPredicate((w) =>
        w is Semantics && w.properties.identifier == 'tim.message.editSave');
    await tester.tap(confirm);
    await tester.tap(confirm);
    await tester.pump();
    expect(calls, 1);
    // 已按下的表情可能在另一根手指确认保存后才完成点击。
    insert({'name': '[ZDEmoji_Like]'});
    gate.complete('编辑内容保存失败，请稍后重试');
    await tester.pump();
    expect(
        tester
            .widget<ExtendedTextField>(find.byType(ExtendedTextField))
            .controller!
            .text,
        '保留这段修改');
    final cancel = find.byWidgetPredicate((w) =>
        w is Semantics && w.properties.identifier == 'tim.message.editCancel');
    await tester.tap(cancel);
    expect(cancelled, 1);
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原文可以提交，空白不可提交，普通发送入口不出现在编辑区', (tester) async {
    var saves = 0;
    await tester.pumpWidget(_host(Align(
      alignment: Alignment.bottomCenter,
      child: MessageEditComposer(
          text: '原文',
          onCancel: () {},
          onBounds: (_) {},
          onSave: (_, __) async {
            saves++;
            return null;
          }),
    )));
    final confirm = find.byWidgetPredicate((w) =>
        w is Semantics && w.properties.identifier == 'tim.message.editSave');
    await tester.tap(confirm);
    expect(saves, 1);
    await tester.pump();
    tester.testTextInput.enterText('  ');
    await tester.pump();
    await tester.tap(confirm);
    expect(saves, 1);
    expect(find.text('发送'), findsNothing);
  });

  testWidgets('普通文本气泡保留跨提及的组合样式，提及外的标记不可见', (tester) async {
    const source = '***~~@小明 ~~***';
    final message = MessageInfo(
      msgID: 'edited',
      conversationType: ConversationType.group,
      messageType: MessageType.text,
      messagePayload: TextMessagePayload(text: source),
      rawMessage: _MentionMessage(jsonEncode({
        'messageMentions': {
          'version': 1,
          'items': [
            {
              'kind': 'user',
              'userID': '42',
              'displayName': '小明',
              'blockIndex': 0,
              'start': 5,
              'length': 3
            }
          ]
        }
      })),
      status: MessageStatus.sendSuccess,
    );
    await tester.pumpWidget(_host(TextMessageWidget(
      message: message,
      isSelf: true,
      maxWidth: 350,
      config: const ChatMessageListConfig(),
    )));
    final root =
        tester.widget<ExtendedText>(find.byType(ExtendedText)).textSpan!;
    final visible = StringBuffer();
    TextStyle? mentionStyle;
    // 隐藏的格式符可能仍用于选区映射，按气泡实际继承的样式检查可见文字。
    void inspect(InlineSpan span, TextStyle parent) {
      if (span is! TextSpan) return;
      final style = parent.merge(span.style);
      if (style.color != Colors.transparent) visible.write(span.text ?? '');
      if (span.text == '@小明') mentionStyle = style;
      for (final child in span.children ?? const <InlineSpan>[]) {
        inspect(child, style);
      }
    }

    inspect(root, const TextStyle());
    expect(visible.toString().trim(), '@小明');
    expect(mentionStyle?.fontWeight, FontWeight.bold);
    expect(mentionStyle?.fontStyle, FontStyle.italic);
    expect(
        mentionStyle?.decoration?.contains(TextDecoration.lineThrough), isTrue);
  });

  testWidgets('已编辑标识仅附加展示，不写入原文本消息', (tester) async {
    final message = MessageInfo(
        msgID: 'edited',
        messageType: MessageType.text,
        messagePayload: TextMessagePayload(text: '正文'),
        status: MessageStatus.sendSuccess);
    await tester.pumpWidget(_host(MessageActionsScope(
      config: ChatMessageEditConfig(
          canEdit: (_) => true,
          prepare: (_) async =>
              (text: '正文', richData: null, cloudCustomData: null, error: null),
          save: (id, text, mentions) async => null,
          onMessageWindowChanged: (_) {},
          editedMessageIds: {'edited'}),
      showActions: (message, key, row, items, reaction) {},
      onMessagesChanged: (_) {},
      child: Align(
          alignment: Alignment.topLeft,
          child: TextMessageWidget(
              message: message,
              isSelf: false,
              maxWidth: 350,
              config: const ChatMessageListConfig())),
    )));
    final rendered = tester.widget<ExtendedText>(find.byType(ExtendedText));
    expect(rendered.textSpan!.toPlainText(), contains('(已编辑)'));
    expect((message.messagePayload as TextMessagePayload).text, '正文');
    expect(tester.takeException(), isNull);
  });

  for (final source in ['> 11111111111', '1. 1231322312232']) {
    testWidgets('群聊富文本按编辑记录显示一次标识，保留原文 $source', (tester) async {
      final data = RichContentMessage([RichTextBlock(source)]).toCustomData();
      final message = MessageInfo(
        msgID: 'rich',
        conversationType: ConversationType.group,
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(customData: data),
        status: MessageStatus.sendSuccess,
      );
      final bubble =
          CustomMessageWidget(message: message, isSelf: false, maxWidth: 350);

      // 复用同一气泡，模拟编辑记录晚于正文到达及切换到归档数据。
      for (final state in ['未编辑', '实时', '归档', '未编辑']) {
        await tester.pumpWidget(_host(MessageActionsScope(
          config: ChatMessageEditConfig(
            canEdit: (_) => false,
            prepare: (_) async =>
                (text: null, richData: null, cloudCustomData: null, error: null),
            save: (_, __, ___) async => null,
            onMessageWindowChanged: (_) {},
            editedMessageIds: {if (state == '实时') message.msgID},
            isArchivedMessageEdited: (_) => state == '归档',
          ),
          showActions: (message, key, row, items, reaction) {},
          onMessagesChanged: (_) {},
          child: bubble,
        )));
        expect(
            find.text('(已编辑)'), state == '未编辑' ? findsNothing : findsOneWidget);
        expect(
            (message.messagePayload as CustomMessagePayload).customData, data);
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('消息长按面板的转发按钮使用分享字形并打开转发', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final actions = <String>[];
    await tester.pumpWidget(_host(Align(
      alignment: Alignment.bottomCenter,
      child: MessageActionSheet(
        items: [
          MessageMenuItem(
              id: 'forward', title: '转发', onTap: () => actions.add('forward')),
        ],
        onClose: () => actions.add('close'),
        onBounds: (_) {},
      ),
    )));
    await tester.pumpAndSettle();

    final forward = find.bySemanticsIdentifier('tim.message.action.forward');
    expect(forward, findsOneWidget);
    expect(
        find.descendant(
            of: forward, matching: find.byIcon(AppIcons.shareAction)),
        findsOneWidget);
    await tester.tap(forward);
    expect(actions, ['close', 'forward']);
  });

  testWidgets('底部面板隐藏缺少回调的入口并收紧布局，保留已有动作', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var copied = 0, closed = 0;
    await tester.pumpWidget(_host(Align(
        alignment: Alignment.bottomCenter,
        child: MessageActionSheet(
          items: [
            MessageMenuItem(id: 'recall', title: '撤回', onTap: () {}),
            MessageMenuItem(id: 'edit', title: '编辑消息', onTap: () {}),
            MessageMenuItem(id: 'copy', title: '复制', onTap: () => copied++),
            MessageMenuItem(id: 'multiSelect', title: '多选', onTap: () {}),
            MessageMenuItem(title: '翻译', onTap: () {}),
            MessageMenuItem(title: '从当前听', onTap: () {}),
            MessageMenuItem(title: '其他扩展操作', onTap: () {}),
          ],
          onClose: () => closed++,
          onBounds: (_) {},
        ))));
    await tester.pumpAndSettle();
    for (final text in ['复制', '撤回', '编辑消息', '多选']) {
      expect(find.text(text), findsOneWidget);
    }
    for (final text in [
      '回复',
      '转发',
      '标记',
      '加急',
      '置顶消息',
      'Pin',
      '删除',
      '翻译',
      '从当前听',
      '其他扩展操作',
    ]) {
      expect(find.text(text), findsNothing);
    }
    expect(
        find.bySemanticsIdentifier('tim.message.reactionsMore'), findsNothing);
    expect(
        tester
            .getSize(find.bySemanticsIdentifier('tim.message.action.copy'))
            .width,
        358);
    expect(tester.getTopLeft(find.text('编辑消息')).dy,
        greaterThan(tester.getTopLeft(find.text('撤回')).dy));
    expect(tester.getTopLeft(find.text('编辑消息')).dy,
        lessThan(tester.getTopLeft(find.text('多选')).dy));
    expect(tester.getSize(find.byType(MessageActionSheet)).height, 288);
    expect(
        844 -
            tester
                .getBottomRight(find
                    .bySemanticsIdentifier('tim.message.action.multiSelect'))
                .dy,
        25);
    expect(find.byType(ListTile), findsNothing);
    expect(
        find.descendant(
            of: find.byWidgetPredicate((w) =>
                w is Semantics &&
                w.properties.identifier == 'tim.message.action.multiSelect'),
            matching: find.byIcon(AppIcons.multipleChoice)),
        findsOneWidget);
    expect(find.byIcon(AppIcons.selected), findsNothing);
    await tester.tap(find.text('复制'));
    expect(copied, 1);
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });
  final onlineMenu = ValueVariant({true, false});
  testWidgets('文件和业务大文件长按均保留灰态复制', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const conversationId = 'c2c_peer';
    final online = onlineMenu.currentValue!;
    for (final (type, payload) in [
      (
        MessageType.file,
        FileMessagePayload(fileName: '附件.pdf', fileSize: 1024),
      ),
      (
        MessageType.custom,
        CustomMessagePayload(
          customData: const BigFileMessage(
            url: 'https://files.test/attachment.pdf',
            name: '附件.pdf',
            size: 1024,
          ).toCustomData(),
        ),
      ),
    ]) {
      final bubble = Center(
        child: MessageBubble(
          message: MessageInfo(
            msgID: 'file',
            messageType: type,
            messagePayload: payload,
            status: MessageStatus.sendSuccess,
          ),
          isSelf: false,
          maxWidth: 310,
          conversationID: conversationId,
          messageListStore: online
              ? MessageListStore.create(conversationID: conversationId)
              : null,
          config: const ChatMessageListConfig(isSupportCopy: true),
        ),
      );
      await tester.pumpWidget(_host(
        online
            ? Builder(
                builder: (context) => MessageActionsScope(
                  config: null,
                  onMessagesChanged: (_) {},
                  showActions: (_, __, ___, items, ____) =>
                      unawaited(MessageActionSheet.show(
                    context,
                    items: items,
                    onBounds: (_) {},
                  )),
                  child: bubble,
                ),
              )
            : bubble,
      ));
      await tester.longPress(find.text('附件.pdf'));
      await tester.pumpAndSettle();
      for (final id in ['reply', 'forward']) {
        final action = find.bySemanticsIdentifier('tim.message.action.$id');
        expect(action, findsOneWidget);
        expect(tester.widget<Semantics>(action).properties.enabled, online);
        if (!online) {
          await tester.tap(action);
          await tester.pumpAndSettle();
          expect(action, findsOneWidget);
        }
      }
      final copy = find.bySemanticsIdentifier('tim.message.action.copy');
      expect(copy, findsOneWidget);
      expect(tester.widget<Semantics>(copy).properties.enabled, isFalse);
      final context = tester.element(copy);
      final label = tester.widget<Text>(
        find.descendant(of: copy, matching: find.text('复制')),
      );
      expect(
        label.style?.color,
        online
            ? context.appColors.textTertiary
            : SemanticColorScheme.of(context).textColorDisable,
      );
      expect(
        tester
            .widget<InkWell>(
              find.descendant(of: copy, matching: find.byType(InkWell)),
            )
            .onTap,
        isNull,
      );
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copy, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, variant: onlineMenu);

  testWidgets('公告会话长按混合文本隐藏被禁止的转发和引用，在线离线仍能复制', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const conversation = 'c2c_backend';
    final online = onlineMenu.currentValue!;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = SystemChannels.platform;
    String? copied;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    // 每项权限独立控制可见性。普通聊天即使没有权限也继续展示灰态入口。
    for (final (announcement, forward, quote) in [
      (true, false, false),
      (true, true, false),
      (true, false, true),
      (false, true, true),
    ]) {
      await tester.pumpWidget(_host(Center(
        child: MessageBubble(
          message: MessageInfo(
            msgID: 'mixed',
            status: MessageStatus.sendSuccess,
            messageType: MessageType.text,
            messagePayload: TextMessagePayload(text: '混合文本'),
          ),
          conversationID: conversation,
          isSelf: false,
          maxWidth: 310,
          messageListStore: online
              ? MessageListStore.create(conversationID: conversation)
              : null,
          config: ChatMessageListConfig(
            isAnnouncementConversation: announcement,
            isSupportCopy: true,
            isSupportForward: forward,
            isSupportQuote: quote,
          ),
        ),
      )));
      await tester.longPress(find.text('混合文本'));
      await tester.pumpAndSettle();
      for (final (id, permitted) in [('forward', forward), ('reply', quote)]) {
        final action = find.bySemanticsIdentifier('tim.message.action.$id');
        if (announcement && !permitted) {
          expect(action, findsNothing);
        } else {
          expect(tester.widget<Semantics>(action).properties.enabled,
              online && permitted);
        }
      }
      copied = null;
      await tester.tap(find.bySemanticsIdentifier('tim.message.action.copy'));
      await tester.pumpAndSettle();
      expect(copied, '混合文本');
      await tester.pump(AppToast.defaultDuration);
      await tester.pumpAndSettle();
    }
  }, variant: onlineMenu);

  testWidgets('会话关闭回复、转发和复制时，长按文本仍可看到灰态按钮', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const conversationId = 'c2c_peer';
    await tester.pumpWidget(_host(Center(
      child: MessageBubble(
        message: MessageInfo(
          msgID: 'text',
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: '文本消息'),
          status: MessageStatus.sendSuccess,
        ),
        isSelf: false,
        maxWidth: 310,
        conversationID: conversationId,
        messageListStore:
            MessageListStore.create(conversationID: conversationId),
        config: const ChatMessageListConfig(
          isSupportQuote: false,
          isSupportForward: false,
          isSupportCopy: false,
        ),
      ),
    )));
    await tester.longPress(find.text('文本消息'));
    await tester.pumpAndSettle();

    for (final id in ['reply', 'forward', 'copy']) {
      final action = find.bySemanticsIdentifier('tim.message.action.$id');
      expect(action, findsOneWidget);
      expect(tester.widget<Semantics>(action).properties.enabled, isFalse);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(action, findsOneWidget);
    }
  });

  testWidgets('屏蔽自定义卡片的长按和无障碍菜单，保留单击操作', (tester) async {
    var opened = 0;
    const conversationId = 'c2c_peer';
    await tester.pumpWidget(_host(Center(
      child: MessageBubble(
        message: MessageInfo(
          msgID: 'permission',
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(customData: '{}'),
          status: MessageStatus.sendSuccess,
        ),
        isSelf: false,
        maxWidth: 310,
        conversationID: conversationId,
        messageListStore:
            MessageListStore.create(conversationID: conversationId),
        config: ChatMessageListConfig(
          messageMenuPolicy: (_) => const ChatMessageMenuPolicy(hideMenu: true),
          customContentBuilder: (_, __, ___) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('权限卡片'),
              TextButton(
                onPressed: () => opened++,
                child: const Text('查看权限'),
              ),
            ],
          ),
        ),
      ),
    )));
    final semantics = tester.ensureSemantics();
    await tester.pump();
    try {
      final bubble = find.bySemanticsIdentifier('tim.chat.message.permission');
      final data = tester.getSemantics(bubble).getSemanticsData();
      expect(data.hasAction(SemanticsAction.longPress), isFalse);
    } finally {
      semantics.dispose();
    }
    await tester.longPress(find.text('权限卡片'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(MessageTooltip), findsNothing);
    expect(find.byType(MessageActionSheet), findsNothing);
    expect(opened, 0);
    await tester.tap(find.text('查看权限'));
    expect(opened, 1);
  });

  final cardMenu = ValueVariant({
    for (final useSheet in [true, false])
      for (final hidePicker in [true, false])
        for (final size in [const Size(360, 780), const Size(840, 900)])
          (useSheet: useSheet, hidePicker: hidePicker, size: size),
  });
  testWidgets('卡片菜单按策略显示表情行并保留三个灰态动作及可用转发', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final (:useSheet, :hidePicker, :size) = cardMenu.currentValue!;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late Rect sheetBounds;
    const conversationId = 'c2c_peer';
    final bubble = Center(
      child: MessageBubble(
        message: MessageInfo(
          msgID: 'recording',
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(customData: '{}'),
          status: MessageStatus.sendSuccess,
        ),
        isSelf: false,
        maxWidth: 310,
        conversationID: conversationId,
        messageListStore:
            MessageListStore.create(conversationID: conversationId),
        config: ChatMessageListConfig(
          isSupportQuote: false,
          isSupportMultiSelect: false,
          isSupportCopy: false,
          customContentBuilder: (_, __, ___) => const Text('会议录制'),
          messageMenuPolicy: (_) => ChatMessageMenuPolicy(
            hideReactionPicker: hidePicker,
            disabledActions: const {
              ChatMessageMenuAction.reply,
              ChatMessageMenuAction.multiSelect,
              ChatMessageMenuAction.copy,
            },
          ),
        ),
      ),
    );
    await tester.pumpWidget(_host(useSheet
        ? Builder(
            builder: (context) => MessageActionsScope(
              config: null,
              onMessagesChanged: (_) {},
              showActions: (_, __, ___, items, reaction) => unawaited(
                MessageActionSheet.show(
                  context,
                  items: items,
                  onBounds: (bounds) => sheetBounds = bounds,
                  onReaction: reaction,
                ),
              ),
              child: bubble,
            ),
          )
        : bubble));
    await tester.longPress(find.text('会议录制'));
    await tester.pumpAndSettle();

    final picker = useSheet
        ? find.bySemanticsIdentifier('tim.message.reactionsMore')
        : find.byType(ReactionEmojiPicker);
    expect(picker, hidePicker ? findsNothing : findsOneWidget);
    // 隐藏表情行后，首行动作上方只保留各自菜单的顶部内边距。
    if (hidePicker) {
      final top = useSheet
          ? sheetBounds.top
          : tester.getTopLeft(find.byType(MessageTooltip)).dy;
      final first = find.bySemanticsIdentifier('tim.message.action.forward');
      expect(tester.getTopLeft(first).dy - top, closeTo(useSheet ? 24 : 4, .1));
    }
    for (final id in ['reply', 'multiSelect', 'copy']) {
      final action = find.bySemanticsIdentifier('tim.message.action.$id');
      expect(action, findsOneWidget);
      expect(tester.widget<Semantics>(action).properties.enabled, isFalse);
      final context = tester.element(action);
      final label = tester.widget<Text>(
        find.descendant(of: action, matching: find.byType(Text)),
      );
      expect(
          label.style?.color,
          useSheet
              ? context.appColors.textTertiary
              : SemanticColorScheme.of(context).textColorDisable);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(action, findsOneWidget);
    }
    final forward = find.bySemanticsIdentifier('tim.message.action.forward');
    expect(tester.widget<Semantics>(forward).properties.enabled, isTrue);
  }, variant: cardMenu);

  for (final expired in [true, false]) {
    testWidgets('长按时${expired ? '已超过编辑时限' : '缺少编辑回调'}，隐藏编辑消息并保留灰态复制',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(_host(Align(
        alignment: Alignment.bottomCenter,
        child: MessageActionSheet(
          items: [
            MessageMenuItem(
                id: 'edit', title: '编辑消息', onTap: expired ? () {} : null),
            const MessageMenuItem(id: 'copy', title: '复制', onTap: null),
          ],
          editExpiresAt: expired
              ? DateTime.now().subtract(const Duration(seconds: 1))
              : null,
          onClose: () {},
          onBounds: (_) {},
        ),
      )));
      expect(find.text('编辑消息'), findsNothing);
      expect(
          find.bySemanticsIdentifier('tim.message.action.edit'), findsNothing);
      final copy = find.bySemanticsIdentifier('tim.message.action.copy');
      expect(copy, findsOneWidget);
      expect(
          tester
              .getSemantics(copy)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isFalse);
    }, variant: platforms);
  }

  testWidgets('已打开菜单跨过编辑时限后移除编辑行，多选仍可用', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var selected = false;
    await tester.pumpWidget(_host(Align(
      alignment: Alignment.bottomCenter,
      child: MessageActionSheet(
          items: [
            MessageMenuItem(id: 'edit', title: '编辑消息', onTap: () {}),
            MessageMenuItem(
                id: 'multiSelect', title: '多选', onTap: () => selected = true),
          ],
          editExpiresAt: DateTime.now().add(const Duration(seconds: 5)),
          onClose: () {},
          onBounds: (_) {}),
    )));
    final edit = find.bySemanticsIdentifier('tim.message.action.edit');
    final sheet = find.byType(MessageActionSheet);
    expect(find.text('编辑消息'), findsOneWidget);
    expect(edit, findsOneWidget);
    expect(
        tester
            .getSemantics(edit)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue);
    final initialHeight = tester.getSize(sheet).height;

    // 同组的多选留在原位，紧凑面板只收回一行的高度。
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('编辑消息'), findsNothing);
    expect(edit, findsNothing);
    expect(tester.getSize(sheet).height, closeTo(initialHeight - 48, .01));
    await tester
        .tap(find.bySemanticsIdentifier('tim.message.action.multiSelect'));
    expect(selected, isTrue);
  }, variant: platforms);

  testWidgets('上限提示使用20次，确认只关闭提示路由', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(Builder(
        builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const MessageEditLimitDialog()),
              child: const Text('打开提示'),
            ))));
    await tester.tap(find.text('打开提示'));
    await tester.pumpAndSettle();
    expect(find.text('单条消息最多编辑20次'), findsOneWidget);
    expect(find.textContaining('120次'), findsNothing);
    final content = find
        .descendant(of: find.byType(Dialog), matching: find.byType(SizedBox))
        .first;
    expect(tester.getSize(content), const Size(342, 120));
    await tester.tap(find.text('我知道了'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageEditLimitDialog), findsNothing);
    expect(find.text('打开提示'), findsOneWidget);
  });
  testWidgets('底部路由动画结束后报告实际顶部，单行编辑区为104高', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    double? top;
    await tester.pumpWidget(_host(Builder(
        builder: (context) => TextButton(
              onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => MessageActionSheet(
                      items: const [],
                      onClose: () {},
                      onBounds: (bounds) => top = bounds.top)),
              child: const Text('打开面板'),
            ))));
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    expect(top, tester.getTopLeft(find.byType(MessageActionSheet)).dy);
    await tester.pumpWidget(_host(Align(
        alignment: Alignment.bottomCenter,
        child: MessageEditComposer(
            text: '单行',
            onCancel: () {},
            onSave: (_, __) async => null,
            onBounds: (_) {}))));
    await tester.pump();
    expect(tester.getSize(find.byType(MessageEditComposer)).height, 104);
  });
}
