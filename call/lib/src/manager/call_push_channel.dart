import 'package:app_service/app_service.dart'
    show AppServiceLocator, AuthService;
import 'package:flutter/foundation.dart';
import 'package:tuikit_atomic_x/atomicx.dart'
    show CallMediaType, CallStore, LoginStore;

/// 发起和追加邀请共用离线正文，保留调用方明确设置的文案，不为推送额外请求资料。
String callPushDescription(
  String accountId,
  CallMediaType mediaType, {
  String description = '',
  LoginStore? loginStore,
}) {
  if (description.trim().isNotEmpty) return description;
  // 切换账号时两侧资料可能先后更新，只使用与本次邀请人匹配的姓名或昵称。
  final account = AppServiceLocator.maybeGet<AuthService>()?.currentUser;
  final profile = (loginStore ?? LoginStore.shared).loginState.loginUserInfo;
  final sameProfile = accountId.isNotEmpty && profile?.userID == accountId;
  final names = [
    if (sameProfile) profile?.customInfo?['RealName'],
    if (accountId.isNotEmpty && account?.id == accountId) account?.name,
    if (sameProfile) profile?.nickname,
  ];
  final name = names
      .whereType<String>()
      .map((value) => value.trim())
      .firstWhere((value) => value.isNotEmpty, orElse: () => '有人');
  return mediaType == CallMediaType.video ? '$name邀请你视频通话' : '$name邀请你语音通话';
}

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
