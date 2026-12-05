import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tuikit_atomic_x/permission/permission.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('atomic_x/permission');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  const cases = [
    (TargetPlatform.iOS, 'notDetermined', 'permanentlyDenied', false, true),
    (TargetPlatform.iOS, 'permanentlyDenied', 'permanentlyDenied', true, false),
    (TargetPlatform.android, 'denied', 'permanentlyDenied', false, true),
    (TargetPlatform.android, 'permanentlyDenied', 'permanentlyDenied', true, true),
    (TargetPlatform.android, 'permanentlyDenied', 'granted', false, true),
    (TargetPlatform.ohos, 'denied', 'denied', false, true),
    (TargetPlatform.ohos, 'denied', 'permanentlyDenied', true, true),
  ];
  for (final (platform, initial, response, blocked, requestsSystem) in cases) {
    testWidgets('$platform $initial -> $response', (tester) async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'checkPermissionStatus' => initial,
          'requestPermissions' => {'camera': response},
          'openAppSettings' => true,
          _ => throw MissingPluginException(),
        };
      });
      bool? granted;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(builder: (context) => TextButton(
            onPressed: () async {
              granted = await Permission.checkAndRequest(
                context,
                [PermissionType.camera],
              );
            },
            child: const Text('启动'),
          )),
        ),
      ));
      await tester.tap(find.text('启动'));
      await tester.pumpAndSettle();

      expect(calls, [
        'checkPermissionStatus',
        if (requestsSystem) 'requestPermissions',
      ]);
      final settings = find.byKey(const ValueKey('app.permission.confirm'));
      expect(settings, blocked ? findsOneWidget : findsNothing);
      if (blocked) {
        await tester.tap(find.byKey(const ValueKey('app.permission.cancel')));
        await tester.pumpAndSettle();
        expect(calls, isNot(contains('openAppSettings')));
        await tester.tap(find.text('启动'));
        await tester.pumpAndSettle();
        await tester.tap(settings);
        await tester.pumpAndSettle();
        expect(calls.last, 'openAppSettings');
      }
      expect(granted, response == 'granted');
      // 鸿蒙测试框架会延迟采集触摸动画，先处理定时任务再结束用例。
      await tester.pump(const Duration(milliseconds: 600));
    }, variant: TargetPlatformVariant({platform}));
  }
}
