import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/android_group_call_window.dart';

void main() {
  testWidgets('全屏展示、缩小、恢复和退出按页面标识同步宿主', (tester) async {
    const channel = MethodChannel('oa/group_call_window');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => calls.add(call),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> show(bool enabled) => tester.pumpWidget(
      AndroidGroupCallWindow(enabled: enabled, child: const SizedBox.shrink()),
    );

    await show(true);
    final owner = calls.single.arguments;
    expect(owner, isA<int>());
    await show(true);
    expect(calls, hasLength(1));
    await show(false);
    await show(true);
    await tester.pumpWidget(const SizedBox.shrink());

    expect(calls.map((call) => call.method), [
      'enter',
      'leave',
      'enter',
      'leave',
    ]);
    expect(calls.map((call) => call.arguments), everyElement(owner));
  });
}
