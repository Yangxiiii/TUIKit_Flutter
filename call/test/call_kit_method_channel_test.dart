import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';

void main() {
  const channel = MethodChannel('tencent_calls_uikit');
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets('停播回执未到时，下一场仍立即按顺序发送恢复指令', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <(String, Object?)>[];
    final pending = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add((call.method, call.arguments));
      if (call.arguments == true) await pending.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    TUICallKitPlatform.instance.setRemoteCallMuted(true);
    TUICallKitPlatform.instance.setRemoteCallMuted(false);
    expect(calls, [
      ('setRemoteCallMuted', true),
      ('setRemoteCallMuted', false),
    ]);
    pending.complete();
    await tester.pump();
    expect(calls, hasLength(2));
  }, variant: mobile);

  testWidgets('旧插件缺少停播接口或原生恢复播放失败时不阻断通话', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.arguments);
      if (call.arguments == true) throw MissingPluginException();
      throw PlatformException(code: 'NOT_READY');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    TUICallKitPlatform.instance.setRemoteCallMuted(true);
    await tester.pump();
    TUICallKitPlatform.instance.setRemoteCallMuted(false);
    await tester.pump();
    expect(calls, [true, false]);
    expect(tester.takeException(), isNull);
  }, variant: mobile);

  testWidgets(
    '不向桌面端提交移动通话的远端播放指令',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      TUICallKitPlatform.instance.setRemoteCallMuted(true);
      TUICallKitPlatform.instance.setRemoteCallMuted(false);
      await tester.pump();
      expect(calls, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
