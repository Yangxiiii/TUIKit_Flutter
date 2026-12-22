import 'package:flutter/foundation.dart';
import 'package:tuikit_atomic_x/atomicx.dart' show CallStore;

/// 小米音视频通话渠道。模板透传尚未验证，仅在显式开启的调试包中试发。
const String xiaomiCallChannelId =
    kDebugMode && bool.fromEnvironment('OA_TEST_XIAOMI_CALL_CHANNEL')
    ? '171594'
    : '';

/// 初次呼叫和通话中追加邀请共用通话 Store，不能覆盖其他厂商的渠道。
Future<void> configureCallPushChannel(CallStore store) async {
  if (xiaomiCallChannelId.isEmpty) return;
  try {
    await store.callExperimentalAPI(const {
      'api': 'setOfflinePushChannelIDs',
      'params': <String, dynamic>{'xiaomiChannelID': xiaomiCallChannelId},
    });
    debugPrint('通话 Store 已设置小米离线渠道 $xiaomiCallChannelId');
  } on Exception catch (error) {
    // 旧引擎拒绝实验接口时仍保留原有登录、呼叫和接听能力。
    debugPrint('小米通话渠道设置失败（${error.runtimeType}），沿用 SDK 配置');
  }
}
