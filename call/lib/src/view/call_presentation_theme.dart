import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

/// 为通话浮层保留原有基础配色，沿用宿主的尺寸与未勾选圆框描边。
class CallPresentationTheme extends StatelessWidget {
  const CallPresentationTheme({super.key, required this.builder});

  /// 在通话主题内构建内容，供直接读取语义色的布局使用。
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) => Theme(
    data: AppThemeFactory.create(
      const AppNormalColorScheme().copyWith(
        uncheckedCircleOutline: context.appColors.uncheckedCircleOutline,
      ),
      Brightness.light,
      sizes: context.appSizes,
    ),
    child: Builder(builder: builder),
  );
}
