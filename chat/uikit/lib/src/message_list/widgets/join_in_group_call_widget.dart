import 'package:app_core/app_core.dart' show ActionGuard;
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tuikit_atomic_x/base_component/utils/tui_event_bus.dart';

import '../utils/call_ui_extension.dart' show CallUIExtension;
import '../utils/calling_message_data_provider.dart'
    show CallMessageDeviceState, LocalGroupCallBanner;
import 'message_actions_scope.dart';

/// 向同场参会者与被叫展示群通话，尚未入会或已离场的成员可操作。
class JoinInGroupCallWidget extends StatefulWidget {
  const JoinInGroupCallWidget({
    required this.userIDs,
    required this.mediaType,
    required this.groupId,
    required this.callId,
    this.callStore,
    this.loginStore,
    this.memberNameLoader,
    this.deviceState,
    this.previousParticipantId,
    this.confirmedDeparture,
    super.key,
  });

  /// 腾讯确认的群参与者，振铃早期可仅提供本机场次的原主叫。
  final List<String> userIDs;

  /// 当前通话的真实媒体类型，决定语音或视频文案。
  final CallMediaType mediaType;

  /// 用于查询参与者显示资料的群 ID。
  final String groupId;

  /// 加入动作需要真实场次 ID，主叫振铃初期允许为空。
  final String callId;

  /// Flutter 通话默认使用共享 Store，宿主或测试可注入相同公开状态契约。
  final CallStore? callStore;

  /// 当前账号来源；退出登录后收起横幅，切换账号后重新判断本端加入状态。
  final LoginStore? loginStore;

  /// 可复用宿主的成员资料缓存；未提供时查询腾讯群成员资料。
  final Future<String?> Function(String groupId, String userId)?
      memberNameLoader;

  /// 由宿主提供的本机接通状态，鸿蒙原生通话通过此入口更新横幅。
  final ValueListenable<CallMessageDeviceState>? deviceState;

  /// 从当前群、当前场次的可信历史记录恢复的参会账号。
  final String? previousParticipantId;

  /// 该横幅最近一次确认离场的账号及接听代次，换场和再邀后失效。
  final ({String account, int revision})? confirmedDeparture;

  /// 鸿蒙由原生通话引擎维护本端状态，横幅通过群属性取得可加入的场次。
  CallStore? get _store =>
      callStore ??
      (defaultTargetPlatform == TargetPlatform.ohos ? null : CallStore.shared);
  LoginStore get _loginStore => loginStore ?? LoginStore.shared;

  /// 只有 IM 已登录且身份明确时，才展示当前群的通话状态。
  String? get _loggedInAccount {
    final login = _loginStore.loginState;
    final account = login.loginUserInfo?.userID;
    return login.loginStatus == LoginStatus.logined &&
            account?.isNotEmpty == true
        ? account
        : null;
  }

  /// 只采用属于当前账号、群及场次的本机状态。
  LocalGroupCallBanner? _localCall(String account) {
    final local = deviceState?.value.localGroupBanner;
    return local != null &&
            local.accountId == account &&
            local.groupId == groupId &&
            local.callId == callId
        ? local
        : null;
  }

  /// 同场主叫、已在本机或其它设备参会的被叫均显示只读状态。
  bool _hasJoined(String account) {
    final device = deviceState?.value;
    // 历史跨端接听只在尚未确认离场时阻止加入，旧名单不能解锁新邀请。
    final revision = device?.remoteRevision(callId, account);
    if (revision != null &&
        (userIDs.contains(account) ||
            confirmedDeparture != (account: account, revision: revision))) {
      return true;
    }

    // 本机同场状态优先于群名单。待接听者可能已出现在名单中。
    final local = _localCall(account);
    if (local != null) {
      return local.callerId == account || local.joined;
    }
    final store = _store;
    if (store != null) {
      final self = store.state.selfInfo.value;
      final call = store.state.activeCall.value;
      if (self.id == account &&
          call.callId == callId &&
          self.status != CallParticipantStatus.none) {
        return self.status == CallParticipantStatus.accept ||
            call.inviterId == account;
      }
    }
    // 没有本机场次时，兼容仅有群属性的其它设备参会状态。
    return (device?.connectedCallId == callId &&
            device?.invitedAccounts[callId] == account) ||
        userIDs.contains(account);
  }

  /// 当前参会者、同场受邀者和曾经参会者均可查看仍在进行的场次。
  bool _maySeeCall(String account) {
    final device = deviceState?.value;
    final previous = device?.joinedGroupCalls[callId];
    return userIDs.contains(account) ||
        device?.remoteRevision(callId, account) != null ||
        device?.invitedAccounts[callId] == account ||
        previousParticipantId == account ||
        (previous?.groupId == groupId && previous?.accountId == account) ||
        _hasJoined(account);
  }

  /// 账号、邀请及接通状态变化时，横幅和聊天视口同步重算可见性。
  Listenable get visibilityChanges {
    final store = _store;
    return Listenable.merge([
      if (store != null) ...[store.state.activeCall, store.state.selfInfo],
      _loginStore,
      deviceState,
    ]);
  }

  /// 返回允许看到当前场次的登录账号，空值表示视口无需为横幅留白。
  String? get visibleAccount {
    final account = _loggedInAccount;
    if (account == null) return null;
    if (_localCall(account) != null) return account;
    return callId.isNotEmpty && userIDs.length >= 2 && _maySeeCall(account)
        ? account : null;
  }

  @override
  State<JoinInGroupCallWidget> createState() => _JoinInGroupCallWidgetState();
}

/// 订阅本端场次与成员状态；异步姓名只应用于仍匹配的群、场次和成员。
class _JoinInGroupCallWidgetState extends State<JoinInGroupCallWidget> {
  /// 本机状态或异端名单明确占用时展示相同提示。
  static const _busyText = '当前正在通话中，无法加入其他通话';

  /// 独立使用横幅时复用组件内的操作守卫，宿主聊天页优先使用已有守卫。
  late final _fallbackGuard = ActionGuard();

  /// 只采用最近一次点击发出的名单查询，避免慢回包在重试后再次提交。
  int _joinRevision = 0;

  /// 姓名加载失败时仍使用真实用户 ID，不编造发起人身份。
  String? _memberName;

  /// 区分快速切换群或场次后的迟到资料结果。
  int _nameGeneration = 0;

  @override
  void initState() {
    super.initState();
    _loadMemberName();
  }

  @override
  void didUpdateWidget(covariant JoinInGroupCallWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.groupId != widget.groupId ||
        oldWidget.callId != widget.callId ||
        oldWidget.deviceState != widget.deviceState) {
      _joinRevision++;
    }
    if (oldWidget.groupId != widget.groupId ||
        oldWidget.callId != widget.callId ||
        oldWidget.userIDs.firstOrNull != widget.userIDs.firstOrNull ||
        oldWidget.memberNameLoader != widget.memberNameLoader) {
      _memberName = null;
      _loadMemberName();
    }
  }

  /// 仅查询首个真实参与者的名称；其他参与者由人数表达，不再加载头像列表。
  Future<void> _loadMemberName() async {
    final generation = ++_nameGeneration;
    final userId = widget.userIDs.firstOrNull;
    if (userId == null) return;
    try {
      // 查询只携带当前群及目标成员，返回后再核对本次请求代次。
      final name = await (widget.memberNameLoader ?? _queryMemberName)(
          widget.groupId, userId);
      if (!mounted || generation != _nameGeneration) return;
      setState(
          () => _memberName = name?.trim().isNotEmpty == true ? name : null);
    } on Object {
      // 资料失败只影响名称，不把仍有效的 callId 或当前加入状态抹掉。
      if (mounted && generation == _nameGeneration) {
        setState(() => _memberName = null);
      }
    }
  }

  /// 使用 SDK 的公开群成员查询，返回同一个目标用户的群名片或个人昵称。
  Future<String?> _queryMemberName(String groupId, String userId) async {
    final result = await TencentImSDKPlugin.v2TIMManager
        .getGroupManager()
        .getGroupMembersInfo(groupID: groupId, memberList: [userId]);
    if (result.code != 0) return null;
    final member =
        result.data?.where((item) => item.userID == userId).firstOrNull;
    return [member?.nameCard, member?.nickName]
        .whereType<String>()
        .where((name) => name.trim().isNotEmpty)
        .firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.visibilityChanges,
      builder: (context, _) {
        final account = widget.visibleAccount;
        if (account == null) return const SizedBox.shrink();
        final callId = widget.callId;
        final joined = widget._hasJoined(account);
        // 捕获绘制按钮时的代次，避免旧按钮在同场再邀后变成接听操作。
        final revision = widget.deviceState?.value.remoteRevision(callId, account);
        return _banner(
          context,
          joined: joined,
          onJoin: () => _join(account, callId, revision),
        );
      },
    );
  }

  /// 固定单行横幅只展示通话摘要与加入动作，超长姓名不挤压操作按钮。
  Widget _banner(BuildContext context,
      {required bool joined,
      required VoidCallback onJoin}) {
    final colors = context.appColors;
    final name = AppUserAvatarScope.personName(
      context,
      widget.userIDs.first,
      groupId: widget.groupId,
      groupNickname: _memberName,
    );
    final people =
        widget.userIDs.length > 1 ? '$name等${widget.userIDs.length}人' : name;
    final media = widget.mediaType == CallMediaType.audio ? '语音' : '视频';
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
              color: colors.scrim.withValues(alpha: .2),
              blurRadius: 10,
              offset: const Offset(0, 4))
        ],
      ),
      child: Row(children: [
        // 固定通话图标与右侧按钮优先保留宽度，长名称只在正文区域省略。
        Icon(AppIcons.phone3, size: 24, color: colors.success),
        const SizedBox(width: 8),
        // 姓名与媒体独立绑定，人数来自已去重的腾讯群属性。
        Expanded(
            child: Text('$people正在$media通话',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 14, height: 20 / 14, color: colors.textPrimary))),
        const SizedBox(width: 8),
        // 设计中的灰色「已加入」只播报状态，避免重复接听或者误触发返回通话。
        if (joined)
          Semantics(
            identifier: 'tim.groupCallBanner.status',
            enabled: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text('已加入',
                  style: TextStyle(
                      fontSize: 14, height: 20 / 14, color: colors.textSecondary)),
            ),
          )
        else
          Semantics(
            identifier: 'tim.groupCallBanner.action',
            label: '立即加入通话',
            child: FilledButton(
              onPressed: onJoin,
              style: FilledButton.styleFrom(
                  backgroundColor: colors.success,
                  foregroundColor: colors.onPrimary,
                  minimumSize: const Size(64, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6)),
                  textStyle: const TextStyle(fontSize: 12)),
              child: const Text('立即加入'),
            ),
          ),
      ]),
    );
  }

  /// 点击和回查返回时都核对发起操作的账号、场次和原邀请。
  bool _mayJoin(String account, String callId, int? revision,
      {bool checkingRemote = false}) {
    if (!mounted ||
        callId.isEmpty ||
        widget.visibleAccount != account ||
        widget.callId != callId ||
        widget.deviceState?.value.remoteRevision(callId, account) != revision ||
        widget._hasJoined(account)) {
      return false;
    }
    // 点击时重读实时状态，鸿蒙通过设备回调同步接通。历史异端接听记录不能证明仍在通话。
    final device = widget.deviceState?.value;
    final connected = device?.connectedCallId;
    final state = widget._store?.state;
    final self = state?.selfInfo.value;
    if ((!checkingRemote && device?.blocksOtherCall(account, callId) == true) ||
        (connected != null && connected.isNotEmpty && connected != callId) ||
        (self != null &&
            self.id == account &&
            self.status != CallParticipantStatus.none &&
            state?.activeCall.value.callId != callId)) {
      AppToast.show(_busyText);
      return false;
    }
    return true;
  }

  /// 只回查已知的异端接听场次。原群继续通话但本人已离场时应放行。
  Future<bool?> _stillInOtherCall(
      String groupId, String callId, String account) async {
    try {
      // 沿用群横幅的五秒上限，只读取通话属性，避免普通群成员被判定为参会者。
      final result = await TencentImSDKPlugin.v2TIMManager
          .getGroupManager()
          .getGroupAttributes(
            groupID: groupId,
            keys: const [CallUIExtension.groupCallAttributeKey],
          )
          .timeout(const Duration(seconds: 5));
      // 查询失败或名单损坏不能认定已离场，允许用户重新点击。
      if (result.code != 0 || result.data == null) return null;
      final roster = CallUIExtension.readBanner(result.data, groupId: groupId);
      if (!roster.valid) return null;
      final call = roster.data;
      return call != null && call.callId == callId && call.userIds.contains(account);
    } on Object {
      return null;
    }
  }

  /// 有原群时使用名单。无原群且漏收结束时，仅在用户点击后查询本人占用。
  void _join(String account, String callId, int? revision) {
    final device = widget.deviceState?.value;
    final remote = device?.remoteAcceptance;
    final check = device?.recheckRemoteIdle;
    final elapsed = device?.remoteBusy?.elapsed();
    final verify = device?.blocksOtherCall(account, callId) == true &&
        check != null &&
        elapsed != null &&
        elapsed >= const Duration(seconds: 2);
    if (!_mayJoin(account, callId, revision, checkingRemote: verify)) return;
    if (verify) {
      final guard =
          MessageActionsScope.maybeOf(context)?.actionGuard ?? _fallbackGuard;
      // 查询期间连点只提交一次。等待中发生切号、换场或新接听时，丢弃旧结果。
      final key = ('tim.groupCall.checkIdle', account, callId, remote);
      guard.singleFlight(key, () async {
        final request = ++_joinRevision;
        final idle = await check();
        if (!mounted ||
            request != _joinRevision ||
            widget.deviceState?.value.remoteAcceptance != remote ||
            !_mayJoin(account, callId, revision, checkingRemote: idle != true)) {
          return;
        }
        if (idle != true) {
          AppToast.show(idle == false ? _busyText : '无法确认通话状态，请稍后重试');
          return;
        }
        _publishJoin(account, callId, revision);
      });
      return;
    }
    // 未在手机接通过的群来电也可通过原邀请确定群标识。
    final source = device?.remoteGroupId;
    if (remote == null ||
        remote.account != account ||
        remote.callId == callId ||
        source == null) {
      _joinRevision++;
      _publishJoin(account, callId, revision);
      return;
    }
    final guard =
        MessageActionsScope.maybeOf(context)?.actionGuard ?? _fallbackGuard;
    final key = ('tim.groupCall.checkRemote', account, callId, remote.revision);
    guard.throttleAsync(key, () async {
      final groupId = widget.groupId;
      final request = ++_joinRevision;
      // 以发出查询的时刻为准，慢回包不能让接听初期的旧名单越过同步窗口。
      final busy = await _stillInOtherCall(source, remote.callId, account);
      // 新邀请、切号或新的接听回调优先于旧名单。
      if (!mounted ||
          request != _joinRevision ||
          widget.groupId != groupId ||
          widget.deviceState?.value.remoteAcceptance != remote ||
          widget.deviceState?.value.remoteGroupId != source ||
          !_mayJoin(account, callId, revision)) {
        return;
      }
      // 接听回调可能先于原群名单更新，沿用同场横幅的两秒同步窗口。
      if (busy == false &&
          elapsed != null &&
          elapsed < const Duration(seconds: 2)) {
        AppToast.show(_busyText);
        return;
      }
      if (busy != false) {
        AppToast.show(busy == true ? _busyText : '无法确认通话状态，请稍后重试');
        return;
      }
      _publishJoin(account, callId, revision);
    });
  }

  /// 接听同场来电或重新加入仍在进行的场次，继续使用原有事件协议。
  void _publishJoin(String account, String callId, int? revision) {
    final params = PublishParams()..isSticky = false;
    // 同一轮接听的离场证明仅随本次本地事件传递，不修改腾讯邀请载荷。
    final departure = widget.confirmedDeparture;
    params.data = {
      'callId': callId,
      'mediaType': widget.mediaType,
      if (departure != null &&
          departure.account == account &&
          departure.revision > 0 &&
          revision == departure.revision)
        'confirmedDeparture': departure,
    };
    TUIEventBus.shared.publish('call.startJoin', null, params);
  }
}
