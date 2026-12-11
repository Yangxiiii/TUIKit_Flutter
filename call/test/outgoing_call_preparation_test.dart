import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/view/outgoing_call_preparation.dart';

void main() {
  Finder cancelButton() => find.bySemanticsIdentifier('tim.call.preparing.cancel');

  testWidgets('设备权限前不入页，业务失败先关页再提示一次', (tester) async {
    final cancel = cancelButton();
    final navigator = await _host(tester);
    final permission = Completer<bool>();
    final checking = Completer<void>();
    var checks = 0;
    final errors = <Object>[];
    final preparation = OutgoingCallPreparation();
    final result = preparation.start(
      navigator: navigator,
      isCurrent: () => true,
      authorize: () => permission.future,
      validate: () {
        checks++;
        return checking.future;
      },
      submit: () async => fail('忙线时不得发送邀请'),
      onFailure: (error) {
        expectSync(navigator.canPop(), isFalse);
        errors.add(error);
        AppToast.show('当前正在通话中，无法发起新通话');
      },
    );
    await tester.pump();
    expect(cancel, findsNothing);
    expect(checks, 0);
    permission.complete(true);
    await tester.pump();
    await tester.pump();
    expect(cancel, findsOneWidget);
    expect(checks, 1);
    checking.completeError(StateError('当前正在通话中，无法发起新通话'));
    await tester.pumpAndSettle();
    await result;
    expect(cancel, findsNothing);
    expect(errors, hasLength(1));
    expect(find.text('当前正在通话中，无法发起新通话'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('取消立即释放入口，迟到失败不提示且新请求只提交一次', (tester) async {
    final cancel = cancelButton();
    final navigator = await _host(tester);
    final checking = Completer<void>();
    final preparation = OutgoingCallPreparation();
    var checks = 0;
    var submissions = 0;
    Future<void> start() => preparation.start(
      navigator: navigator,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () => ++checks == 1 ? checking.future : Future.value(),
      submit: () async => submissions++,
      onFailure: (_) => fail('旧请求取消后不得提示'),
    );
    final first = start();
    await tester.pump();
    await tester.pump();
    await start();
    expect(checks, 1);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    await first;
    expect(cancel, findsNothing);
    expect(submissions, 0);
    final second = start();
    checking.completeError(StateError('旧请求超时'));
    await tester.pump();
    await tester.pumpAndSettle();
    await second;
    expect(checks, 2);
    expect(submissions, 1);
  });

  testWidgets('权限拒绝或准备中切号都不发邀请', (tester) async {
    final cancel = cancelButton();
    final navigator = await _host(tester);
    final preparation = OutgoingCallPreparation();
    final checking = Completer<void>();
    var current = true;
    var checks = 0;
    Future<void> start(bool allowed) => preparation.start(
      navigator: navigator,
      isCurrent: () => current,
      authorize: () async => allowed,
      validate: () {
        checks++;
        return checking.future;
      },
      submit: () async => fail('没有授权或账号过期时不得拨号'),
      onFailure: (_) => fail('账号过期不提示'),
    );
    await start(false);
    expect(checks, 0);
    expect(cancel, findsNothing);
    final result = start(true);
    await tester.pump();
    await tester.pump();
    expect(cancel, findsOneWidget);
    current = false;
    checking.complete();
    await tester.pumpAndSettle();
    await result;
    expect(cancel, findsNothing);
  });

  testWidgets('SDK 提交回包失败时先收起准备页再显示原文案', (tester) async {
    final cancel = cancelButton();
    final navigator = await _host(tester);
    final remote = Completer<void>();
    final errors = <String>[];
    final result = OutgoingCallPreparation().start(
      navigator: navigator,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () => remote.future,
      onFailure: (error) {
        expectSync(navigator.canPop(), isFalse);
        errors.add((error as StateError).message);
      },
    );
    await tester.pump();
    await tester.pump();
    expect(cancel, findsOneWidget);
    remote.completeError(StateError('对方忙'));
    await tester.pumpAndSettle();
    await result;
    expect(cancel, findsNothing);
    expect(errors, ['对方忙']);
  });
}

Future<NavigatorState> _host(WidgetTester tester) async {
  final key = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        navigatorKey: key,
        builder: AppDialog.init(),
        home: const Scaffold(body: Text('原页面')),
      ),
    ),
  );
  return key.currentState!;
}
