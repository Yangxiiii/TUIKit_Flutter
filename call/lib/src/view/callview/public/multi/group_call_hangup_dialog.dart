import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

/// 在群通话自己的导航栈中确认退出，换场或关闭通话页时一并收起弹窗。
Future<bool> confirmGroupCallHangup(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    useRootNavigator: false,
    useSafeArea: false,
    barrierDismissible: false,
    barrierColor: context.appColors.scrim,
    builder: (context) {
      // 连点按钮只能关闭当前确认路由，避免在退场动画期间误关闭通话页。
      final route = ModalRoute.of(context);
      void close(bool confirmed) {
        if (route?.isCurrent == true) Navigator.of(context).pop(confirmed);
      }

      return AppAlertDialog(
        semanticsIdentifier: 'call.group.hangupConfirm',
        title: '挂断通话',
        content: '确定要退出本次群通话吗？退出后其他人可继续通话，你仍可以重新加入。',
        // 系统默认字距会挤掉首行最后一个汉字，正文使用设计稿的零字距。
        contentStyle: const TextStyle(letterSpacing: 0),
        cancelText: '取消',
        confirmText: '退出',
        onCancel: () => close(false),
        onConfirm: () => close(true),
      );
    },
  );
  return confirmed == true;
}
