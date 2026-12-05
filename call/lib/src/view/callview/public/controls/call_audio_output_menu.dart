import 'dart:math' as math;

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

/// 锚定在扬声器上方，提供内置音频路由和系统外设入口。
class CallAudioOutputMenu extends StatelessWidget {
  const CallAudioOutputMenu({
    super.key,
    required this.anchor,
    required this.speakerOn,
    required this.externalAvailable,
    this.current,
    required this.onSelect,
    required this.onDismiss,
    this.externalDevices,
    this.systemPicker,
  });

  /// 扬声器圆钮在通话窗口内的逻辑坐标。
  final Rect anchor;

  /// 控制区最近一次收到的 SDK 内置扬声器状态。
  final bool speakerOn;

  /// 系统发现可用于通话的外接设备时才显示外设入口。
  final bool externalAvailable;

  /// 系统确认的当前输出。设备信息读取前沿用 SDK 扬声器状态。
  final String? current;

  /// 展开外设入口后显示系统可选设备，空值表示仍在主菜单。
  final List<({String id, String label})>? externalDevices;

  /// 系统支持的扩展输出入口，只在外设列表内显示。
  final Widget? systemPicker;

  /// 返回原生通话操作名，实际切换的结果由通话快照回读。
  final ValueChanged<String> onSelect;

  /// 点空白处关闭菜单，结束后用户可继续操作通话。
  final VoidCallback onDismiss;

  static const _width = 140.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final colors = context.appColors;
      final left = (anchor.center.dx - _width / 2)
          .clamp(0.0, math.max(0.0, constraints.maxWidth - _width))
          .toDouble();
      return Stack(
        children: [
          // 手势拦截只在菜单可见时生效，避免点外侧同时触发通话按钮。
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onDismiss,
            ),
          ),
          Positioned(
            left: left,
            bottom: constraints.maxHeight - anchor.top + 22,
            width: _width,
            child: Material(
              color: colors.callAudioOutputMenuBackground,
              borderRadius: BorderRadius.circular(4),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (externalDevices case final devices?) ...[
                      _row(context, 'back', '返回', AppIcons.ear, false, 'back'),
                      for (final device in devices) ...[
                        _divider(context),
                        _row(
                          context,
                          device.id,
                          device.label,
                          AppIcons.ear,
                          current == device.id,
                          device.id,
                        ),
                      ],
                      if (systemPicker case final picker?) ...[
                        _divider(context),
                        picker,
                      ],
                    ] else ...[
                      if (externalAvailable) ...[
                        _row(
                          context,
                          'external',
                          '其他音频设备',
                          AppIcons.ear,
                          current == 'external',
                          'selectExternalAudio',
                        ),
                        _divider(context),
                      ],
                      _row(
                        context,
                        'earpiece',
                        '听筒',
                        AppIcons.ear,
                        current == null ? !speakerOn : current == 'earpiece',
                        'selectEarpiece',
                      ),
                      _divider(context),
                      _row(
                        context,
                        'speaker',
                        '扬声器',
                        AppIcons.voiceOn,
                        current == null ? speakerOn : current == 'speaker',
                        'selectSpeaker',
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          // 箭头维持与按钮中心对齐，小窗口时菜单本身可独立贴边。
          Positioned(
            left: anchor.center.dx - 4,
            bottom: constraints.maxHeight - anchor.top + 18,
            child: IgnorePointer(
              child: Transform.rotate(
                angle: math.pi / 4,
                child: SizedBox.square(
                  dimension: 8,
                  child: ColoredBox(
                    color: colors.callAudioOutputMenuBackground,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _divider(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Divider(
      height: 1,
      thickness: .5,
      color: context.appColors.outline.withValues(alpha: .4),
    ),
  );

  /// 每行同时暴露点击和当前选择状态，便于读屏与真机自动化定位。
  Widget _row(
    BuildContext context,
    String id,
    String label,
    IconData icon,
    bool selected,
    String action,
  ) {
    final colors = context.appColors;
    return InkWell(
      onTap: () => onSelect(action),
      child: Semantics(
        identifier: 'call.audio.output.$id',
        selected: selected,
        button: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          child: Row(
            children: [
              Icon(icon, size: 20, color: colors.onScrim),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 20 / 12,
                    color: colors.onScrim,
                  ),
                ),
              ),
              if (selected)
                Icon(AppIcons.check, size: 20, color: colors.chatLink),
            ],
          ),
        ),
      ),
    );
  }
}
