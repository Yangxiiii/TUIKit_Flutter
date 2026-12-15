import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/call_full_screen_route.dart';

void main() {
  testWidgets('iOS 只提交 Cupertino 边缘返回，取消后继续保留全屏路由', (
    tester,
  ) async {
    var minimized = 0;
    var exposed = true;
    final route = CallFullScreenRoute(
      settings: const RouteSettings(name: '/calling'),
      isExposed: () => exposed,
      builder: (_) => const Scaffold(body: Text('全屏')),
    )..prepareMinimize = () => () => minimized++;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.iOS),
      navigatorKey: navigator,
      onGenerateRoute: (settings) => settings.name == '/calling'
          ? route
          : MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => const Scaffold(body: Text('聊天')),
            ),
      initialRoute: '/calling',
    ));
    await tester.pumpAndSettle();

    // 屏幕内部横滑和短距离边缘拖动均保留当前全屏。
    await tester.dragFrom(const Offset(150, 300), const Offset(500, 0));
    final short = await tester.startGesture(const Offset(5, 300));
    await short.moveBy(const Offset(120, 0));
    await tester.pump(const Duration(milliseconds: 300));
    await short.up();
    await tester.pumpAndSettle();
    expect(minimized, 0);
    expect(route.isCurrent, isTrue);

    // 即使拖动超过提交阈值，系统取消也不应触发缩小。
    final cancelled = await tester.startGesture(const Offset(5, 300));
    await cancelled.moveBy(const Offset(580, 0));
    await tester.pump();
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(minimized, 0);
    expect(route.isCurrent, isTrue);

    exposed = false;
    await tester.dragFrom(const Offset(5, 300), const Offset(650, 0));
    await tester.pumpAndSettle();
    expect(minimized, 0);

    exposed = true;
    await tester.dragFrom(const Offset(5, 300), const Offset(650, 0));
    await tester.pumpAndSettle();
    expect(minimized, 1);
    expect(route.isCurrent, isTrue);
    expect(find.text('全屏'), findsOneWidget);
  });
}
