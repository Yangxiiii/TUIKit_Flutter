import 'package:app_core/app_core.dart' show ActionGuard;
import 'package:app_service/app_service.dart' show AppServiceLocator;
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart' hide CallEndReason;
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/manager/call_push_channel.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/state/group_call_metadata.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

import 'support/call_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('语音、群视频和追加邀请替换默认英文，保留铃声、推送类型和厂商渠道', () async {
    final engine = _CaptureEngine();
    TUICallEngine.instance = engine;
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Metrics();
    addTearDown(() async {
      await LoginStore.shared.setSelfInfo(
        userInfo: const UserProfile(userID: '', customInfo: {}, nickname: ''),
      );
      TencentImSDKPlugin.v2TIMManager = original;
    });

    // 走真实 Store 和转换器，在引擎边界核对序列化后的所有离线字段。
    final store = CallStore.shared;
    await store.callExperimentalAPI({
      'api': 'setOfflinePushChannelIDs',
      'params': <String, dynamic>{
        'xiaomiChannelID': 'previous',
        'fcmChannelID': 'fcm',
        'oppoChannelID': 'oppo',
      },
    });
    await store.invite(['before'], CallParams());
    final before = engine.pushes.single;
    expect(before['desc'], 'you have a new call');
    expect(before['android_xiaomi_channel_id'], 'previous');
    expect(before['android_fcm_channel_id'], 'fcm');
    expect(before['android_oppo_channel_id'], 'oppo');
    await configureCallPushChannel(store);
    await LoginStore.shared.setSelfInfo(
      userInfo: const UserProfile(
        userID: 'self',
        nickname: '小张',
        customInfo: {'RealName': ' 张三 '},
      ),
    );
    // 换号期间旧资料不能出现在新邀请的锁屏通知中。
    expect(callPushDescription('other', CallMediaType.audio), '有人邀请你语音通话');
    // 先截获管理层真正提交的参数，再经真实转换器核对最终推送载荷。
    await AppServiceLocator.registerOrReplace(ActionGuard());
    addTearDown(AppServiceLocator.unregister<ActionGuard>);
    addTearDown(GlobalState.instance.clearGroupCall);
    final submitted = FakeCallStore();
    final manager = CallManager.testing(
      store: submitted,
      accountId: () => 'self',
      requestPermission: (_) async => null,
    );
    await manager.callsPrepared(['a'], CallMediaType.audio, CallParams());
    await store.calls(['a'], CallMediaType.audio, submitted.lastParams);
    await manager.callsPrepared(
      ['a', 'b'],
      CallMediaType.video,
      CallParams(chatGroupId: 'g'),
    );
    await store.calls(['a', 'b'], CallMediaType.video, submitted.lastParams);
    // 模拟其他成员发起的场次，本人追加邀请应按本人资料署名。
    submitted.state.activeCall.value = FakeCallInfo(
      callId: 'active',
      inviterId: 'peer',
      mediaType: CallMediaType.video,
    );
    submitted.state.selfInfo.value =
        FakeParticipant('self', status: CallParticipantStatus.accept);
    await manager.invite(['c'], expectedCallId: 'active');
    final userData = submitted.inviteUserData.single;
    expect(GroupCallMetadata.groupInviteAttempt(userData), isNotNull);
    await store.invite(['c'], submitted.lastInviteParams);
    expect(engine.invites, ['', userData]);
    const enabled = bool.fromEnvironment('OA_TEST_XIAOMI_CALL_CHANNEL');
    expect(engine.pushes, [
      before,
      for (final desc in ['张三邀请你语音通话', '张三邀请你视频通话', '张三邀请你视频通话'])
        {
          ...before,
          'desc': desc,
          'android_xiaomi_channel_id': enabled ? '171594' : 'previous',
        },
    ]);
  });
}

/// 在引擎边界截取离线参数和邀请透传，避免测试发送真实邀请。
class _CaptureEngine extends Fake implements TUICallEngine {
  /// 每次呼叫或追加邀请产生的完整离线推送配置。
  final pushes = <Map<String, dynamic>>[];

  /// 按追加邀请顺序记录序列化后的透传内容。
  final invites = <String>[];

  @override
  Future<void> addObserver(TUICallObserver observer) async {}

  @override
  Future<TUIActionCallback> calls(
    List<String> userIdList,
    TUICallMediaType mediaType,
    TUICallParams params,
  ) async {
    pushes.add(params.toJson()['offline_push_info'] as Map<String, dynamic>);
    return TUIActionCallback(code: TUIError.success, message: null);
  }

  @override
  Future<TUIValueCallBack<List<String>>> inviteUser(
    List<String> userIdList,
    TUICallParams params,
  ) async {
    final data = params.toJson();
    pushes.add(data['offline_push_info'] as Map<String, dynamic>);
    invites.add(data['user_data'] as String);
    return TUIValueCallBack(code: TUIError.success, message: null, data: []);
  }
}

/// 在本地接收通话组件的资料更新和使用统计，避免加载移动端 IM 库。
class _Metrics extends V2TIMManager {
  @override
  Future<V2TimCallback> setSelfInfo({
    required V2TimUserFullInfo userFullInfo,
  }) async => V2TimCallback(code: 0, desc: '');

  @override
  Future<V2TimValueCallback<Object>> callExperimentalAPI({
    required String api,
    Object? param,
  }) async => V2TimValueCallback<Object>(code: 0, desc: '');
}
