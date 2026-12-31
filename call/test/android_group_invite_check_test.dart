import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/android_group_invite_check.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_group_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, String> roster(
    List<Object> users, {
    String group = 'group',
    String id = 'call',
  }) => {
    'inner_attr_kit_info': jsonEncode({
      'business_type': 'callkit',
      'group_id': group,
      'call_id': id,
      'user_list': [
        for (final user in users) {'userid': user},
      ],
    }),
  };

  late _Roster source;
  late int expired;
  late bool waiting;
  AndroidGroupInviteCheck watch() => AndroidGroupInviteCheck(
    groupId: 'group',
    callId: 'call',
    account: 'me',
    stillWaiting: () => waiting,
    expire: () {
      expired++;
      return true;
    },
  );

  setUp(() {
    final manager = TencentImSDKPlugin.v2TIMManager;
    final previous = manager.v2TIMGroupManager;
    manager.v2TIMGroupManager = source = _Roster(roster(['caller']));
    addTearDown(() => manager.v2TIMGroupManager = previous);
    expired = 0;
    waiting = true;
  });

  const window = Duration(seconds: 45);
  const confirm = Duration(seconds: 3);

  testWidgets('群属性缺失、损坏、名单仍含本人或跨群跨场都保留邀请', (tester) async {
    final check = watch();
    await tester.pump(window);
    expect(source.reads, 1);
    expect(source.group, 'group');
    expect(source.keys, ['inner_attr_kit_info']);
    for (final data in [
      <String, String>{},
      {'inner_attr_kit_info': '{'},
      roster([1]),
      roster(['']),
      roster(['me']),
      roster(['me', 'caller']),
      roster(['caller', 'peer']),
      roster(['caller'], group: 'other'),
      roster(['caller'], id: 'old'),
    ]) {
      source.data = data;
      check.refresh();
      await tester.pump();
      await tester.pump(confirm);
      expect(expired, 0);
    }
    check.dispose();
  });

  testWidgets('振铃末尾接听成功，名单推送不能越过接通等待期', (tester) async {
    final check = watch();
    await tester.pump(const Duration(seconds: 44));
    check.actionChanged(pending: true);
    check.actionChanged(pending: false, succeeded: true);
    await tester.pump(confirm);
    check.refresh();
    await tester.pump(confirm);
    expect(source.reads, 0);
    check.dispose();
    await tester.pump(window);
    expect(expired, 0);
  });

  testWidgets('接听等待期间不复核，失败后必须重新确认两次', (tester) async {
    final check = watch();
    await tester.pump(window);
    check.actionChanged(pending: true);
    await tester.pump(const Duration(seconds: 12));
    expect(source.reads, 1);
    check.actionChanged(pending: false);
    await tester.pump();
    expect(expired, 0);
    await tester.pump(confirm);
    expect(expired, 1);
    expect(source.reads, 3);
    check.dispose();
  });

  for (final change in ['离场或切号', '旧版同场重邀', '已接通', '开始接听']) {
    testWidgets('第二次查询迟到不能误清：$change', (tester) async {
      final check = watch();
      await tester.pump(window);
      final reply = source.pending = Completer<void>();
      await tester.pump(confirm);
      expect(source.reads, 2);
      switch (change) {
        case '离场或切号':
          check.dispose();
        case '旧版同场重邀':
          check.restartWindow();
        case '已接通':
          waiting = false;
        case '开始接听':
          check.actionChanged(pending: true);
      }
      reply.complete();
      await tester.pump();
      expect(expired, 0);
      check.dispose();
    });
  }
}

/// 单独控制第二次查询的回包时间，核对真实 SDK 调用参数。
final class _Roster extends Fake implements V2TIMGroupManager {
  _Roster(this.data);

  /// 下一次主动读取的群属性。
  Map<String, String> data;

  /// 模拟网络阻塞，完成后仍按原查询的名单返回。
  Completer<void>? pending;

  /// 区分首查、确认以及操作失败后重新查询。
  int reads = 0;

  /// 记录实际查询的原始群号及属性，避免在异步回查内部抛出测试断言。
  String? group;

  /// 本次读取的群属性键。
  List<String>? keys;

  @override
  Future<V2TimValueCallback<Map<String, String>>> getGroupAttributes({
    required String groupID,
    List<String>? keys,
  }) async {
    group = groupID;
    this.keys = keys;
    reads++;
    final snapshot = data;
    await pending?.future;
    return V2TimValueCallback(code: 0, desc: '', data: snapshot);
  }
}
