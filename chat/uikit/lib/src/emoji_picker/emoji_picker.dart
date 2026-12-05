import '../message_list/utils/recent_emoji_manager.dart';
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_manager.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import 'emoji_picker_config.dart';
import 'emoji_picker_model.dart';

/// 展示常用表情与完整目录，选择后将令牌交给活动输入框。
class EmojiPicker extends StatefulWidget {
  /// 选择后返回完整文字令牌，由输入框决定插入和发送时机。
  final Function(Map<String, dynamic> data)? onEmojiClick;

  /// 语音预览的退格交由预览文字输入框处理。
  final VoidCallback? onDeleteClick;

  /// 语音编辑采用带分区标题的目录，确认发送仍由浮层提供，不在面板另放发送按钮。
  final bool voicePreview;

  const EmojiPicker({
    super.key,
    this.onEmojiClick,
    this.onDeleteClick,
    this.voicePreview = false,
  });

  @override
  State<StatefulWidget> createState() => EmojiPickerState();
}

/// 加载常用表情并保持默认目录顺序，语音预览继续读取近期记录。
class EmojiPickerState extends State<EmojiPicker> {
  /// 保留本次面板的排序结果，父级重建时不重新异步加载或清空面板。
  late Future<List<EmojiPickerModelItem>> _quickEmojis;

  /// 首帧使用本机已加载的排名，后台读取完成后更新。
  late final _initialQuickEmojis =
      RecentEmojiManager.cachedMostUsedEmojis(_quickEmojiCount);

  /// 聊天输入面板显示两行常用项，语音预览仍显示一行。
  int get _quickEmojiCount => widget.voicePreview ? 7 : 14;

  @override
  void initState() {
    super.initState();
    _quickEmojis = _loadQuickEmojis();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    EmojiPickerConfig.loadData(context);
  }

  /// 先记录已选表情再读取排名，存储不可用时按目录顺序展示。
  Future<List<EmojiPickerModelItem>> _loadQuickEmojis(
      [String? selected]) async {
    final count = _quickEmojiCount;
    try {
      if (selected != null) {
        await RecentEmojiManager.addRecentEmoji(selected).onError<Object>(
          (_, __) => debugPrint('表情已插入，更新使用记录失败'),
        );
      }
      if (!mounted) return const [];
      if (!widget.voicePreview) {
        return await RecentEmojiManager.getMostUsedEmojis(count);
      }
      // 语音预览仍按近期顺序展示，不足一行时按目录补足。
      final recent = await RecentEmojiManager.getRecentEmojiIds();
      return {...recent, ...EmojiManager.emojis.map((item) => item.name)}
          .take(count)
          .map((id) => EmojiManager.getEmoji(id)!)
          .toList();
    } on Object {
      // 本地统计失效时，目录仍然可选，已触发的文字插入也不受影响。
      return EmojiManager.emojis.take(count).toList();
    }
  }

  /// 顶部常用项与网格共用完整令牌回调，点击后保持表情面板展开。
  void _onEmojiClick(EmojiPickerModelItem emoji) {
    final onEmojiClick = widget.onEmojiClick;
    if (onEmojiClick == null) return;
    onEmojiClick({
      'type': 0,
      'name': emoji.name,
      'stickerIndex': 0,
      'eventType': 'stickClick',
    });
    if (mounted) {
      final quickEmojis = _loadQuickEmojis(emoji.name);
      setState(() {
        _quickEmojis = quickEmojis;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // 整个面板接收空白处点击，阻止聊天页祖先的收起手势；子级表情和按钮仍优先响应。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: () {},
      child: EmojiPickerConfig.customStickerLists.isEmpty
          ? const EmojiPickerError()
          : widget.voicePreview
              ? _voicePanel(context)
              : Column(children: [
                  FutureBuilder<List<EmojiPickerModelItem>>(
                    future: _quickEmojis,
                    initialData: _initialQuickEmojis,
                    builder: (context, snapshot) => EmojiPickerContent(
                      activeTabIndex: 0,
                      quickEmojis: snapshot.data!,
                      onEmojiClick: _onEmojiClick,
                    ),
                  ),
                ]),
    );
  }

  /// 常用行、完整目录与底部退格分别定位，目录只滚动自身，不挤压语音确认操作。
  Widget _voicePanel(BuildContext context) {
    final colors = context.appColors;
    // 面板独立遮住聊天底图，网格空白和底部安全区也不能透出原会话。
    return ColoredBox(
        color: colors.groupedPageBackground,
        child: Stack(children: [
          Positioned.fill(
            child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 64),
                children: [
                  Text('最常使用',
                      style: TextStyle(
                          fontSize: 12,
                          height: 17 / 12,
                          color: colors.textTertiary)),
                  const SizedBox(height: 12),
                  FutureBuilder<List<EmojiPickerModelItem>>(
                    future: _quickEmojis,
                    initialData: EmojiManager.emojis.take(7).toList(),
                    builder: (_, snapshot) =>
                        _voiceGrid(snapshot.data!, 'recent'),
                  ),
                  const SizedBox(height: 20),
                  Text('默认表情',
                      style: TextStyle(
                          fontSize: 12,
                          height: 17 / 12,
                          color: colors.textTertiary)),
                  const SizedBox(height: 12),
                  _voiceGrid(EmojiManager.emojis.toList(), 'default'),
                ]),
          ),
          Positioned(
            right: 16,
            bottom: MediaQuery.paddingOf(context).bottom + 8,
            child: Semantics(
              identifier: 'chat.voice.emoji_delete',
              button: true,
              enabled: widget.onDeleteClick != null,
              label: '删除表情或文字',
              child: GestureDetector(
                onTap: widget.onDeleteClick,
                child: Container(
                    width: 48,
                    height: 40,
                    decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(8)),
                    // 项目字体暂无退格字形，保留既有表情键盘图标，待字体补齐后统一替换。
                    child: Icon(Icons.backspace_outlined,
                        size: 24,
                        color: widget.onDeleteClick == null
                            ? colors.textTertiary
                            : colors.textPrimary)),
              ),
            ),
          ),
        ]));
  }

  /// 两个分区使用独立语义命名空间，近期表情同时出现在完整目录时仍可唯一定位。
  Widget _voiceGrid(List<EmojiPickerModelItem> emojis, String section) =>
      GridView.builder(
        // 安全区已由面板统一承载，内嵌网格不能再次自动添加状态栏及底部留白。
        padding: EdgeInsets.zero,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisExtent: 32,
            mainAxisSpacing: 20,
            crossAxisSpacing: 20),
        itemCount: emojis.length,
        itemBuilder: (_, index) {
          final emoji = emojis[index];
          return Semantics(
              identifier: 'chat.voice.emoji.$section.${emoji.name}',
              label: emoji.label,
              button: true,
              child: GestureDetector(
                  onTap: () => _onEmojiClick(emoji),
                  child: Image.asset(emoji.path,
                      package: EmojiManager.assetPackage,
                      width: 32,
                      height: 32)));
        },
      );
}

/// 目录为空时展示配置错误，不回退到已经弃用的腾讯表情。
class EmojiPickerError extends StatelessWidget {
  const EmojiPickerError({super.key});

  @override
  Widget build(BuildContext context) {
    return const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      Padding(
        padding: EdgeInsets.only(right: 10),
        child: Icon(Icons.error_outline),
      ),
    ]);
  }
}

/// 在同一滚动区域展示常用表情与默认目录，由外层面板处理点击后的输入。
class EmojiPickerContent extends StatelessWidget {
  /// 当前显示的分组编号，不作为表情的业务编号。
  final int activeTabIndex;

  /// 选择当前目录项，令牌事件由外层面板统一构造。
  final ValueChanged<EmojiPickerModelItem>? onEmojiClick;

  /// 已按频次排序的常用项；为空时省略常用分组。
  final List<EmojiPickerModelItem> quickEmojis;

  const EmojiPickerContent({
    super.key,
    required this.activeTabIndex,
    this.onEmojiClick,
    this.quickEmojis = const [],
  });

  @override
  Widget build(BuildContext context) {
    final group =
        EmojiPickerConfig.customStickerLists.elementAtOrNull(activeTabIndex);
    return Expanded(
      child: SafeArea(
        top: false,
        // 标题和两组网格一起滚动，短面板也能滑到完整目录。
        child: CustomScrollView(
          primary: false,
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 20)),
            if (quickEmojis.isNotEmpty) ...[
              _heading(context, '最常使用'),
              _grid(quickEmojis, 'quick', 7),
              const SliverToBoxAdapter(child: SizedBox(height: 14)),
            ],
            if (group != null) ...[
              _heading(context, '默认表情'),
              _grid(group.stickers, 'insert', group.rowNum),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 20)),
          ],
        ),
      ),
    );
  }

  /// 单元格上下各保留 6 逻辑像素点击区，与标题间距共同对齐可见图案。
  SliverToBoxAdapter _heading(BuildContext context, String title) =>
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Semantics(
            header: true,
            child: Text(title,
                style: TextStyle(
                  fontSize: 14,
                  height: 17 / 14,
                  color: context.appColors.textSecondary,
                )),
          ),
        ),
      );

  /// 两组可以复用同一表情，独立的语义前缀让两个点击入口都能唯一定位。
  SliverPadding _grid(
          List<EmojiPickerModelItem> emojis, String section, int columns) =>
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: 44,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
          ),
          itemCount: emojis.length,
          itemBuilder: (_, index) {
            final emoji = emojis[index];
            return Semantics(
              identifier: 'tim.emoji.$section.${emoji.name}',
              label: emoji.label,
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onEmojiClick == null ? null : () => onEmojiClick!(emoji),
                child: Center(
                  child: Image.asset(emoji.path,
                      package: EmojiManager.assetPackage,
                      width: 32,
                      height: 32),
                ),
              ),
            );
          },
        ),
      );
}
