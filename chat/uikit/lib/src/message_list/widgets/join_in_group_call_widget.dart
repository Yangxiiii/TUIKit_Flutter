import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tuikit_atomic_x/base_component/utils/tui_event_bus.dart';

import '../utils/calling_message_data_provider.dart'
    show CallMessageDeviceState;

/// 向群成员展示进行中的通话，并提供加入该场次或返回通话窗口的操作。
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
    super.key,
  });

  /// 群属性确认的去重参与者，顺序由腾讯数据决定。
  final List<String> userIDs;

  /// 当前通话的真实媒体类型，决定语音或视频文案。
  final CallMediaType mediaType;

  /// 用于查询参与者显示资料的群 ID。
  final String groupId;

  /// 传入既有加入事件链的真实场次 ID。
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

  /// 仅当前账号已接通同一场次时才显示“已加入”。
  bool _hasJoined(String account) {
    final device = deviceState?.value;
    if (device?.connectedCallId == callId &&
        (device?.invitedAccounts[callId] == account ||
            userIDs.contains(account))) {
      return true;
    }
    final store = _store;
    if (store == null) return false;
    final self = store.state.selfInfo.value;
    return self.id == account &&
        store.state.activeCall.value.callId == callId &&
        self.status == CallParticipantStatus.accept;
  }

  /// 群属性里的本人已实际参会，其他账号必须收到过同一场次的 SDK 邀请。
  bool _maySeeCall(String account) =>
      userIDs.contains(account) ||
      deviceState?.value.invitedAccounts[callId] == account ||
      _hasJoined(account);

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
    return account != null &&
            callId.isNotEmpty &&
            userIDs.length >= 2 &&
            _maySeeCall(account)
        ? account
        : null;
  }

  @override
  State<JoinInGroupCallWidget> createState() => _JoinInGroupCallWidgetState();
}

/// 订阅本端场次与成员状态；异步姓名只应用于仍匹配的群、场次和成员。
class _JoinInGroupCallWidgetState extends State<JoinInGroupCallWidget> {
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
        return _banner(
          context,
          joined: joined,
          acceptedElsewhere: !joined && widget.userIDs.contains(account),
          onJoin: () => _join(account, callId),
        );
      },
    );
  }

  /// 固定单行横幅只展示通话摘要与加入动作，超长姓名不挤压操作按钮。
  Widget _banner(BuildContext context,
      {required bool joined,
      required bool acceptedElsewhere,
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
        // 已由另一端参会时给出状态，保留本机可加入和返回的操作入口。
        if (acceptedElsewhere)
          Semantics(
            identifier: 'tim.groupCallBanner.status',
            child: Text('已在其它设备接听',
                style: TextStyle(fontSize: 12, color: colors.textSecondary)),
          )
        else
          Semantics(
            identifier: 'tim.groupCallBanner.action',
            label: joined ? '已加入，返回通话' : '立即加入通话',
            child: joined
                ? TextButton(
                    onPressed: onJoin,
                    style: TextButton.styleFrom(
                        foregroundColor: colors.textSecondary),
                    child: const Text('已加入'))
                : FilledButton(
                    onPressed: onJoin,
                    style: FilledButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: colors.onPrimary,
                        minimumSize: const Size(64, 28),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6)),
                        textStyle: const TextStyle(fontSize: 12)),
                    child: const Text('立即加入')),
          ),
      ]),
    );
  }

  /// 提交当前横幅的场次，其他设备正在参会时不发起重复加入。
  void _join(String account, String callId) {
    // 拒绝账号切换、场次切换或组件卸载后残留的点击回调。
    if (!mounted ||
        widget.visibleAccount != account ||
        widget.callId != callId ||
        (widget.userIDs.contains(account) && !widget._hasJoined(account))) {
      return;
    }
    final params = PublishParams()..isSticky = false;
    // 群属性记录同场正在通话的账号；保留具体账号，切换登录后不得复用这个状态。
    params.data = {
      'callId': callId,
      'mediaType': widget.mediaType,
      if (widget.userIDs.contains(account)) 'activeParticipantAccount': account,
    };
    TUIEventBus.shared.publish('call.startJoin', null, params);
  }
}
