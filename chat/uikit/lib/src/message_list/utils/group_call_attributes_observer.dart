import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimGroupListener.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

import 'call_ui_extension.dart';

/// 在群聊页面存续期间读取腾讯维护的通话群属性，页面离开后移除群监听。
final class GroupCallAttributesObserver {
  GroupCallAttributesObserver(this._groupId, this._onAttributes)
      : _sdk = TencentImSDKPlugin.v2TIMManager;

  /// SDK 查询使用原始群 ID，不能传入带前缀的会话 ID。
  final String _groupId;

  /// 成功读取时回传最新快照；属性为空表示收起横幅。
  final ValueChanged<Map<String, String>?> _onAttributes;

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
  Future<void> refresh() async {
    if (_disposed) return;
    final version = ++_requestVersion;
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    bool isCurrent() =>
        !_disposed &&
        version == _requestVersion &&
        account == LoginStore.shared.loginState.loginUserInfo?.userID;

    await _registration;
    if (!isCurrent()) return;
    try {
      // 直接读通话属性，避免群资料的入群时间判断和群列表缓存拦截首次查询。
      final result = await _sdk.getGroupManager().getGroupAttributes(
        groupID: _groupId,
        keys: const [CallUIExtension.groupCallAttributeKey],
      );
      if (isCurrent() && result.code == 0) _onAttributes(result.data);
    } on Object catch (error) {
      debugPrint('群通话属性查询失败: $error');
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
    await _registration;
    try {
      await _sdk.removeGroupListener(listener: _listener);
    } on Object catch (error) {
      debugPrint('群通话属性监听注销失败: $error');
    }
  }
}
