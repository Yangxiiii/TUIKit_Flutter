import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimGroupListener.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

import 'call_ui_extension.dart';
import 'calling_message_data_provider.dart' show CallMessageDeviceState;

/// 在前台可见的群聊核对腾讯通话名单，按本轮跨端接听判断能否重新加入。
final class GroupCallAttributesObserver {
  GroupCallAttributesObserver(this._groupId, this._onAttributes)
      : _sdk = TencentImSDKPlugin.v2TIMManager {
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      _foreground = state == AppLifecycleState.resumed;
      _syncVisibility();
    });
  }

  /// SDK 查询使用原始群 ID，不能传入带前缀的会话 ID。
  final String _groupId;

  /// 成功读取时回传最新快照；属性为空表示收起横幅。
  final ValueChanged<GroupCallBannerData?> _onAttributes;

  /// 仅在可见且前台时查询，切回页面或恢复前台立即复查。
  bool _visible = false;

  /// 初次挂载可能尚未收到系统生命周期通知。
  bool _foreground = WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// 页面销毁时解除应用状态监听。
  late final AppLifecycleListener _lifecycle;

  /// 保留最近有效场次，前台首查失败也要恢复该场次的轮询。
  String? _activeCallId;

  /// 仅有活跃群场次时维持兜底查询。离场复查同样随页面退出取消。
  Timer? _poll;

  /// 首查失败或等待第二次缺席确认时安排的单次查询。
  Timer? _recheck;

  /// 监听接听代次变化，避免接听事件之前发出的查询解锁新一轮邀请。
  ValueListenable<CallMessageDeviceState>? _device;

  /// 同一轮接听只触发一次额外查询。
  ({String account, String callId, int revision})? _acceptance;

  /// 仅跨端接听之后的同群同场名单可作为在场或离场证据。
  ({String account, String callId, int revision})? _observed;

  /// 本轮接听后确实在有效名单中出现过本人。
  bool _seenInRoster = false;

  /// 未见入场时，两次有效缺席查询至少间隔两秒，过滤接听前的旧名单。
  static const _settle = Duration(seconds: 2);

  /// 使用单调时钟，手动调整系统时间不会跳过等待窗口。
  final _absence = WidgetsBinding.instance.samplingClock.stopwatch();

  /// 页面或宿主替换设备状态源时解除旧监听。
  void bindDevice(ValueListenable<CallMessageDeviceState>? device) {
    if (identical(device, _device)) return;
    _device?.removeListener(_onDeviceChanged);
    _device = device;
    _device?.addListener(_onDeviceChanged);
    _onDeviceChanged();
  }

  /// 同账号收到新的接听结果时，作废旧场次的查询，避免无关来电干扰当前群。
  void _onDeviceChanged() {
    final current = _device?.value.remoteAcceptance;
    if (current == _acceptance) return;
    final previous = _acceptance;
    _acceptance = current;
    if (_activeCallId != null &&
        current?.callId != _activeCallId &&
        previous?.callId != _activeCallId) {
      return;
    }
    _resetEvidence();
    unawaited(refresh());
  }

  /// 路由与应用生命周期必须同时允许，首次可见时订阅并首查。
  void setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    _syncVisibility();
  }

  /// 路由和系统状态任一不可见时，都不能发起查询或采用迟到结果。
  bool get _active => !_disposed && _visible && _foreground;

  /// 切后台使在途结果失效，恢复前台后不等待下一次定时器。
  void _syncVisibility() {
    if (_active) {
      _syncPolling();
      unawaited(refresh());
    } else {
      _requestVersion++;
      _poll?.cancel();
      _poll = null;
      _recheck?.cancel();
    }
  }

  /// 推送为主，仅为前台当前页的活跃场次每十五秒补查一次。
  void _syncPolling() {
    if (_activeCallId == null) {
      _poll?.cancel();
      _poll = null;
    } else {
      _poll ??= Timer.periodic(
          const Duration(seconds: 15), (_) => unawaited(refresh()));
    }
  }

  /// 换账号、换场或重新接听后，旧名单和延迟复查均失效。
  void _resetEvidence() {
    _observed = null;
    _seenInRoster = false;
    _absence.stop();
    _recheck?.cancel();
  }

  /// 仅同一轮已见入场再离场，或延迟复查依旧缺席，才允许手机接替。
  GroupCallBannerData? _reconcile(GroupCallBannerData? data, String? account,
      {required bool afterSettle}) {
    final revision = data == null || account == null
        ? null
        : _device?.value.remoteRevision(data.callId, account);
    if (data == null || account == null || revision == null) {
      _resetEvidence();
      return data;
    }
    final target = (account: account, callId: data.callId, revision: revision);
    if (_observed != target) {
      _resetEvidence();
      _observed = target;
    }
    _recheck?.cancel();
    if (data.userIds.contains(account)) {
      _seenInRoster = true;
      _absence.stop();
      return data;
    }
    // 接听回调可能先于群名单，等待后必须再查成功，计时到期本身不放行。
    if (!_seenInRoster && (!afterSettle || !_absence.isRunning)) {
      if (!_absence.isRunning) {
        _absence
          ..reset()
          ..start();
      }
      _recheck = Timer(_settle - _absence.elapsed, refresh);
      return data;
    }
    return GroupCallBannerData(
      callId: data.callId,
      mediaType: data.mediaType,
      userIds: data.userIds,
      confirmedDeparture: (account: account, revision: revision),
    );
  }

  /// 绑定注册时的实例，注销不能转到后续切换的 SDK 实例。
  final V2TIMManager _sdk;

  /// 注册完成后才执行首查和移除，兼容异步注册的 SDK 实现。
  late final Future<void> _registration = _register();

  /// 只在本群属性发生变化时回查当前通话，推送内容不作为快照直接展示。
  late final V2TimGroupListener _listener = V2TimGroupListener(
    onGroupAttributeChanged: (groupId, _) {
      if (groupId == _groupId) unawaited(refresh());
    },
  );

  /// 推送或重连触发新查询时，较早的结果不得恢复旧横幅。
  int _requestVersion = 0;

  /// 页面退出后忽略在途查询和排队中的属性回调。
  bool _disposed = false;

  /// 进入或重连群聊时主动查询，未收到过邀请的成员也使用同一份群属性。
  Future<void> refresh({bool retryOnce = true}) async {
    if (!_active) return;
    if (_activeCallId == null) _recheck?.cancel();
    final version = ++_requestVersion;
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    bool isCurrent() =>
        _active &&
        version == _requestVersion &&
        account == LoginStore.shared.loginState.loginUserInfo?.userID;

    await _registration;
    if (!isCurrent()) return;
    var valid = false;
    try {
      // 以发起时间核对间隔，慢回包不能将刚接听时发出的请求变成延迟复查。
      final afterSettle = _absence.isRunning && _absence.elapsed >= _settle;
      // 直接读通话属性，避免群资料的入群时间判断和群列表缓存拦截首次查询。
      final result = await _sdk.getGroupManager().getGroupAttributes(
        groupID: _groupId,
        keys: const [CallUIExtension.groupCallAttributeKey],
      ).timeout(const Duration(seconds: 5));
      if (!isCurrent() || result.code != 0 || result.data == null) return;
      final snapshot =
          CallUIExtension.readBanner(result.data, groupId: _groupId);
      if (!snapshot.valid) return;
      valid = true;
      final data = _reconcile(snapshot.data, account, afterSettle: afterSettle);
      _activeCallId = data?.callId;
      _syncPolling();
      _onAttributes(data);
    } on Object catch (error) {
      debugPrint('群通话属性查询失败: $error');
    } finally {
      // 未取得首份有效快照时还没有轮询，失败只补查一次，空闲群不长期请求。
      if (!valid && retryOnce && _activeCallId == null && isCurrent()) {
        _recheck = Timer(_settle, () => unawaited(refresh(retryOnce: false)));
      }
    }
  }

  /// 监听注册失败时，进入群聊时的主动查询仍可独立完成。
  Future<void> _register() async {
    try {
      await _sdk.addGroupListener(listener: _listener);
    } on Object catch (error) {
      debugPrint('群通话属性监听注册失败: $error');
    }
  }

  /// 先阻止迟到结果，再通过原 SDK 实例注销本页面的监听。
  Future<void> dispose() async {
    _disposed = true;
    _lifecycle.dispose();
    _device?.removeListener(_onDeviceChanged);
    _poll?.cancel();
    _resetEvidence();
    await _registration;
    try {
      await _sdk.removeGroupListener(listener: _listener);
    } on Object catch (error) {
      debugPrint('群通话属性监听注销失败: $error');
    }
  }
}
