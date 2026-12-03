import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:app_ui/app_ui.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../../common/utils/chat_http_links.dart';
import '../../../third_party/visibility_detector/visibility_detector.dart';
import '../../chat_link_preview.dart';

/// 在消息原文下方逐个显示已完成的预览，加载或失败时不占气泡高度。
final class ChatLinkPreviewList extends StatefulWidget {
  const ChatLinkPreviewList({
    super.key,
    required this.messageId,
    required this.links,
    required this.load,
    required this.open,
    required this.bodyBuilder,
  });

  /// 语义标识所属的原消息身份。
  final String messageId;

  /// 按原文顺序排列，重复网址只展示一次。
  final List<ChatHttpLink> links;

  /// 宿主在聊天窗口内合并请求和管理结果。
  final Future<ChatLinkPreview?> Function(Uri) load;

  /// 传回原网址，而非网络解析后的重定向地址。
  final ValueChanged<Uri> open;

  /// 正文先渲染，只有当前链接的预览成功后才限制它的显示行数。
  final Widget Function(bool Function(Uri) hasPreview) bodyBuilder;

  @override
  State<ChatLinkPreviewList> createState() => _ChatLinkPreviewListState();
}

/// 只接收属于当前消息文本的异步结果，避免列表复用时显示旧卡片。
final class _ChatLinkPreviewListState extends State<ChatLinkPreviewList> {
  /// 屏幕当前消息的已完成预览，顺序由原文链接决定。
  final _previews = <Uri, ChatLinkPreview>{};

  /// 链接文本或宿主读取能力改变时使旧回调失效。
  int _generation = 0;

  /// 与消息列表的屏外构建解耦，同一个渲染对象共用观察标识。
  final _visibilityKey = UniqueKey();

  /// 已绘制在视窗中的气泡才可启动解析。
  bool _visible = false;

  /// 离开后滚回同一气泡时沿用已开始的读取。
  bool _requested = false;

  @override
  void didUpdateWidget(ChatLinkPreviewList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.load != widget.load ||
        !listEquals(oldWidget.links, widget.links)) {
      _generation++;
      _previews.clear();
      _requested = false;
      _observePreviews();
    }
  }

  void _observePreviews() {
    if (!_visible || _requested) return;
    _requested = true;
    final generation = _generation;
    final load = widget.load;
    for (final uri in widget.links.map((link) => link.uri).toSet()) {
      unawaited(_observeLink(uri, load, generation));
    }
  }

  /// 仅完整解析的数据进入气泡，失败继续走正文已有的点击和复制。
  Future<void> _observeLink(
    Uri uri,
    Future<ChatLinkPreview?> Function(Uri) load,
    int generation,
  ) async {
    try {
      final preview = await load(uri);
      if (!mounted || generation != _generation || preview == null) return;
      setState(() => _previews[uri] = preview);
    } on Exception {
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final seen = <Uri>{};
    final cards = [
      for (final link in widget.links)
        if (_previews.containsKey(link.uri) && seen.add(link.uri))
          _LinkCard(
            identifier: 'tim.chat.link.preview.${widget.messageId}.'
                '${sha256.convert(utf8.encode(link.uri.toString()))}',
            url: link.text,
            preview: _previews[link.uri]!,
            onTap: () => widget.open(link.uri),
          ),
    ];
    return VisibilityDetector(
      key: _visibilityKey,
      onVisibilityChanged: (info) {
        if (!mounted) return;
        _visible = info.visibleFraction > 0;
        _observePreviews();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          widget.bodyBuilder(_previews.containsKey),
          if (cards.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: cards,
              ),
            ),
        ],
      ),
    );
  }
}

/// 在气泡内显示网页预览，整张卡片打开原网址。
final class _LinkCard extends StatelessWidget {
  const _LinkCard({
    required this.identifier,
    required this.url,
    required this.preview,
    required this.onTap,
  });

  /// 使用消息 ID 和规范网址的摘要区分自动化目标。
  final String identifier;

  /// 用户发送的原网址，用于简介缺失时的详情展示。
  final String url;

  /// 站点解析结果，图标可以独立加载。
  final ChatLinkPreview preview;

  /// 卡片正文打开原网址。
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final description = preview.description?.trim();
    final details =
        description == null || description.isEmpty ? null : description;
    final textStyle = TextStyle(color: colors.textPrimary, height: 1.5);
    return Semantics(
      identifier: identifier,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Row(
                  spacing: 10,
                  children: [
                    _LinkIcon(favicon: preview.favicon),
                    // favicon 保持 24 像素槽位，域名占据余宽。
                    Expanded(
                      child: Text(
                        preview.host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textStyle.copyWith(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(
                      preview.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textStyle.copyWith(fontSize: 14),
                    ),
                    Text(
                      details ?? url,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textStyle.copyWith(
                        fontSize: 14,
                        color: details == null
                            ? colors.chatLink
                            : colors.chatHistoryMediaSecondary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 图标使用宿主校验后的字节，读取或解码失败时沿用聊天的链接占位。
final class _LinkIcon extends StatelessWidget {
  const _LinkIcon({required this.favicon});

  /// 已完成连接校验的图标读取结果，空值时直接显示占位。
  final Future<Uint8List?>? favicon;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final placeholder = Icon(AppIcons.link, size: 12, color: colors.primary);
    return Container(
      width: 24,
      height: 24,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.outline, width: 0.55),
        borderRadius: BorderRadius.circular(8.73),
      ),
      child: FutureBuilder<Uint8List?>(
        future: favicon,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (bytes == null) return placeholder;
          return Image.memory(
            bytes,
            width: 12,
            height: 12,
            cacheWidth: (12 * MediaQuery.devicePixelRatioOf(context)).ceil(),
            fit: BoxFit.contain,
            excludeFromSemantics: true,
            frameBuilder: (_, child, frame, __) =>
                frame == null ? placeholder : child,
            errorBuilder: (_, __, ___) => placeholder,
          );
        },
      ),
    );
  }
}
