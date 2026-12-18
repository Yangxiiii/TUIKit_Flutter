import 'package:flutter/widgets.dart';

import '../../../third_party/visibility_detector/visibility_detector.dart';
import '../../utils/oa_sticker_message.dart';

/// 可见时挂载动画，离屏或等待可见性回调时只展示宿主提供的静态画面。
final class OaStickerView extends StatefulWidget {
  const OaStickerView({
    super.key,
    required this.name,
    required this.builder,
    this.placeholder,
  });

  /// 仅使用已缓存的画面，不为列表预布局启动下载或动画。
  final Widget? placeholder;

  /// 消息快照中的辅助说明，不作为摘要。
  final String name;

  /// 由宿主在当前账号下读取并校验资源。
  final WidgetBuilder builder;

  @override
  State<OaStickerView> createState() => _OaStickerViewState();
}

/// 独立跟踪每个窗口的可见性，同一消息在会话和回复页可同时出现。
final class _OaStickerViewState extends State<OaStickerView> {
  /// 一个视口使用独立的可见性标识，避免重复消息互相覆盖回调。
  final _visibilityKey = UniqueKey();

  /// 首次可见通知到达前不为预布局的消息请求资源。
  bool _visible = false;

  @override
  Widget build(BuildContext context) => Semantics(
        label: widget.name,
        image: true,
        child: VisibilityDetector(
          key: _visibilityKey,
          onVisibilityChanged: (info) {
            final visible = info.visibleFraction > 0;
            if (mounted && visible != _visible) {
              setState(() => _visible = visible);
            }
          },
          child: SizedBox.square(
            dimension: OaStickerMessage.extent.toDouble(),
            child: _visible
                ? Builder(builder: widget.builder)
                : widget.placeholder,
          ),
        ),
      );
}
