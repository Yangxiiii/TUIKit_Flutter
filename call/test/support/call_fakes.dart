import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_group_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tencent_rtc_sdk/tx_audio_effect_manager.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

/// 记录通话组件实际交给音效接口的播放与停止操作。
final class FakeIncomingEffects extends Fake implements TXAudioEffectManager {
  /// 仅记录与停铃时序有关的音效指令。
  final actions = <String>[];

  /// 按实际播放编号保存回调，允许测试在重拨后投递上一通的迟到事件。
  final observers = <int, TXMusicPlayObserver>{};

  /// 每次提交的本地音源，用于核对续播没有更换铃声或向远端推送。
  final tracks = <AudioMusicParam>[];

  @override
  void setMusicObserver(int musicId, TXMusicPlayObserver? observer) {
    if (observer == null) {
      observers.remove(musicId);
    } else {
      observers[musicId] = observer;
    }
  }

  @override
  void startPlayMusic(AudioMusicParam musicParam) {
    tracks.add(musicParam);
    actions.add('播放');
  }

  @override
  void stopPlayMusic(int id) => actions.add('停止');

  @override
  void setMusicPlayoutVolume(int id, int volume) {}
}

/// 模拟腾讯群属性查询，不启动原生 IM，并在用例结束后恢复查询入口。
final class FakeCallGroupAttributes extends V2TIMGroupManager {
  FakeCallGroupAttributes() {
    final manager = TencentImSDKPlugin.v2TIMManager;
    final original = manager.v2TIMGroupManager;
    manager.v2TIMGroupManager = this;
    addTearDown(() => manager.v2TIMGroupManager = original);
  }

  /// 与发起者无关的两名成员已在同一场次中。
  static const occupied = {
    'inner_attr_kit_info': '{"business_type":"callkit","call_id":"existing",'
        '"call_media_type":"audio","user_list":[{"userid":"a"},{"userid":"b"}]}',
  };

  /// 下次查询返回的群属性，清空后模拟原通话结束。
  Map<String, String> attributes = const {};

  /// 模拟 SDK 查询成功或失败，失败时仍可提供用于区分的响应数据。
  int code = 0;

  /// 记录原始群 ID 和属性键，供测试区分群发起、单聊和临时多人。
  final queries = <(String, List<String>?)>[];

  @override
  Future<V2TimValueCallback<Map<String, String>>> getGroupAttributes({
    required String groupID,
    List<String>? keys,
  }) async {
    queries.add((groupID, keys));
    return V2TimValueCallback(code: code, desc: '', data: attributes);
  }
}

/// 提供不可通过公开构造函数创建的 SDK 通话资料，仅用于边界测试。
class FakeCallInfo extends Fake implements CallInfo {
  FakeCallInfo(
      {this.callId = '',
      this.mediaType,
      this.inviterId = 'self',
      this.chatGroupId = '',
      this.inviteeIds = const [],
      this.startTime = 0});

  /// 本测试场次的 SDK 标识。
  @override
  final String callId;

  /// 空类型表示没有有效通话。
  @override
  final CallMediaType? mediaType;

  /// 测试主叫身份。
  @override
  final String inviterId;

  /// 测试群来源，空值表示临时多人。
  @override
  final String chatGroupId;

  /// 初始受邀人员。
  @override
  final List<String> inviteeIds;

  /// SDK 接通时间，零表示尚未接通。
  @override
  final int startTime;
}

/// 模拟成员真实状态，不构造任何原生媒体资源。
class FakeParticipant extends Fake implements CallParticipantInfo {
  FakeParticipant(this.id,
      {this.status = CallParticipantStatus.waiting,
      this.name = '',
      this.avatarURL = '',
      this.isMicrophoneOpened = false,
      this.isCameraOpened = false});

  /// 测试成员标识。
  @override
  final String id;

  /// SDK 等待或已接通状态。
  @override
  final CallParticipantStatus status;

  /// 用于验证移除成员后仍保留显示资料。
  @override
  final String name;

  /// 用于验证头像资料补齐。
  @override
  final String avatarURL;

  /// 模拟 SDK available 事件，仅测试主动更新该字段时才改变设备事实。
  @override
  final bool isMicrophoneOpened, isCameraOpened;
}

/// 可通知的 SDK 状态替身，用于权限等待期间改变场次。
class FakeCallState extends Fake implements CallState {
  /// 当前测试场次。
  @override
  final ValueNotifier<CallInfo> activeCall =
      ValueNotifier<CallInfo>(FakeCallInfo());

  /// 当前账号的入会状态。
  @override
  final ValueNotifier<CallParticipantInfo> selfInfo =
      ValueNotifier<CallParticipantInfo>(
          FakeParticipant('self', status: CallParticipantStatus.none));

  /// 实时成员列表，不含已经移出的拒绝和超时成员。
  @override
  final ValueNotifier<List<CallParticipantInfo>> allParticipants =
      ValueNotifier<List<CallParticipantInfo>>([]);
}

/// 仅记录经过校验的 SDK 请求，并允许延迟或抛错验证调用者恢复行为。
class FakeCallStore extends Fake implements CallStore {
  /// 由每个测试独立控制的 SDK 当前状态。
  @override
  final FakeCallState state = FakeCallState();

  /// 所有实际发出的发起请求。
  final List<List<String>> starts = [];

  /// 所有实际发出的追加邀请。
  final List<List<String>> invitations = [];

  /// 按实际提交批次记录透传，失败的请求也消耗本轮标识。
  final List<String> inviteUserData = [];

  /// 保留追加邀请的实际参数，供真实 SDK 转换器核对离线正文和透传。
  CallParams? lastInviteParams;

  /// 所有实际发出的加入请求。
  final List<String> joins = [];

  /// 记录真实发送到替身的结束动作，验证迟到交接不会误挂新通话。
  int hangups = 0;

  /// 记录已提交的接听和拒绝，用于检查媒体授权后的信令顺序。
  final List<String> responses = [];

  /// SDK 收到的最新参数，验证调用方参数未被改写。
  CallParams? lastParams;

  /// 测试选择延迟完成或抛出异常。
  Future<CompletionHandler> Function()? operation;

  @override
  Future<CompletionHandler> calls(
      List<String> ids, CallMediaType mediaType, CallParams? params) {
    starts.add(ids);
    lastParams = params;
    return operation?.call() ?? Future.value(CompletionHandler());
  }

  @override
  Future<CompletionHandler> invite(List<String> ids, CallParams? params) {
    invitations.add(ids);
    inviteUserData.add(params?.userData ?? '');
    lastInviteParams = params;
    return operation?.call() ?? Future.value(CompletionHandler());
  }

  @override
  Future<CompletionHandler> join(String callId) {
    joins.add(callId);
    return operation?.call() ?? Future.value(CompletionHandler());
  }

  @override
  Future<CompletionHandler> hangup() {
    hangups++;
    return operation?.call() ?? Future.value(CompletionHandler());
  }

  @override
  Future<CompletionHandler> accept() {
    responses.add('accept');
    return operation?.call() ?? Future.value(CompletionHandler());
  }

  @override
  Future<CompletionHandler> reject() {
    responses.add('reject');
    return operation?.call() ?? Future.value(CompletionHandler());
  }
}
