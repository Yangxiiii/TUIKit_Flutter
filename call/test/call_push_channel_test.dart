import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart' hide CallEndReason;
import 'package:tencent_calls_uikit/src/manager/call_push_channel.dart';
import 'package:tencent_calls_uikit/src/state/group_call_metadata.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('语音、群视频和追加邀请只切换小米通话渠道', () async {
    final engine = _CaptureEngine();
    TUICallEngine.instance = engine;
    final original = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _Metrics();
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);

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
    expect(before['android_xiaomi_channel_id'], 'previous');
    expect(before['android_fcm_channel_id'], 'fcm');
    expect(before['android_oppo_channel_id'], 'oppo');
    await configureCallPushChannel(store);
    await store.calls(['a'], CallMediaType.audio, CallParams());
    await store.calls(
      ['a', 'b'],
      CallMediaType.video,
      CallParams(chatGroupId: 'g'),
    );
    // 验证真实转换器将追加邀请透传交给引擎，且不会影响原推送配置。
    const attempt = '0123456789abcdef0123456789abcdef';
    final userData = GroupCallMetadata.newGroupInvite(attempt);
    await store.invite(['c'], CallParams()..userData = userData);
    expect(engine.invites, ['', userData]);
    const enabled = bool.fromEnvironment('OA_TEST_XIAOMI_CALL_CHANNEL');
    expect(engine.pushes, [
      before,
      for (var i = 0; i < 3; i++)
        {
          ...before,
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

/// 在本地接收通话组件的使用统计，避免加载移动端 IM 库。
class _Metrics extends V2TIMManager {
  @override
  Future<V2TimValueCallback<Object>> callExperimentalAPI({
    required String api,
    Object? param,
  }) async => V2TimValueCallback<Object>(code: 0, desc: '');
}
