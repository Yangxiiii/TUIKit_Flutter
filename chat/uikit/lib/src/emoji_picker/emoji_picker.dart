import '../message_list/utils/recent_emoji_manager.dart';
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_manager.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import '../message_input/message_input_config.dart';
import 'emoji_picker_config.dart';
import 'emoji_picker_model.dart';

/// 展示常用表情及完整目录，宿主配置图片分类时可直接点选独立图片。
class EmojiPicker extends StatefulWidget {
  /// 选择后返回完整文字令牌，由输入框决定插入和发送时机。
  final Function(Map<String, dynamic> data)? onEmojiClick;

  /// 退格交由活动输入框处理；为空时仍可保留禁用态。
  final VoidCallback? onDeleteClick;

  /// iOS 普通输入在默认分类提供发送入口，未传入时保留原分类栏布局。
  final VoidCallback? onSendClick;

  /// 由输入框校验当前草稿，禁用时仍保留发送按钮的位置。
  final bool canSend;

  /// 图片分类仅用于普通聊天输入区，其他选择器仍保留自己的目录。
  final ChatImageStickerPack? imageStickerPack;

  /// 图片直发单独回调，避免进入文字令牌或常用统计。
  final ValueChanged<ChatImageSticker>? onImageStickerClick;

  /// 语音编辑采用带分区标题的目录，确认发送仍由浮层提供，不在面板另放发送按钮。
  final bool voicePreview;

  const EmojiPicker({
    super.key,
    this.onEmojiClick,
    this.onDeleteClick,
    this.onSendClick,
    this.canSend = false,
    this.voicePreview = false,
    this.imageStickerPack,
    this.onImageStickerClick,
  });

  @override
  State<StatefulWidget> createState() => EmojiPickerState();
}

/// 管理分类选中态和常用表情排序，语音预览继续读取近期记录。
class EmojiPickerState extends State<EmojiPicker> {
  /// 保留本次面板的排序结果，父级重建时不重新异步加载或清空面板。
  late Future<List<EmojiPickerModelItem>> _quickEmojis;

  /// 每次重新打开面板先显示普通表情，切换仅影响当前面板。
  String? _selectedGroupId;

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
    final pack = widget.imageStickerPack;
    // 整个面板接收空白处点击，阻止聊天页祖先的收起手势；子级表情和按钮仍优先响应。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: () {},
      child: EmojiPickerConfig.customStickerLists.isEmpty
          ? const EmojiPickerError()
          : widget.voicePreview
              ? _voicePanel(context)
              : _composerPanel(context, pack),
    );
  }

  /// 仅普通聊天在打开面板时挂载宿主提供的动态目录。
  Widget _composerPanel(BuildContext context, ChatImageStickerPack? pack) {
    final builder = pack?.catalogBuilder;
    if (builder != null) {
      return builder(context, (groups) => _groupPanel(context, pack, groups));
    }
    return _groupPanel(context, pack, [
      if (pack != null)
        ChatImageStickerGroup(
          id: 'image_stickers',
          label: pack.label,
          cover: pack.cover,
          stickers: pack.stickers,
        ),
    ]);
  }

  /// 按稳定 ID 保持分类，已下架的分组退回默认表情。
  Widget _groupPanel(BuildContext context, ChatImageStickerPack? pack,
      List<ChatImageStickerGroup> groups) {
    final selected = groups.where((g) => g.id == _selectedGroupId).firstOrNull;
    if (selected == null) _selectedGroupId = null;
    final panel = Column(
      children: [
        // 默认和图片网格都在固定分类栏上方独立滚动。
        if (selected != null)
          Expanded(child: _imageGrid(context, selected))
        else
          FutureBuilder<List<EmojiPickerModelItem>>(
            future: _quickEmojis,
            initialData: _initialQuickEmojis,
            builder: (context, snapshot) => EmojiPickerContent(
              activeTabIndex: 0,
              quickEmojis: snapshot.data!,
              onEmojiClick: _onEmojiClick,
              includeBottomSafeArea: pack == null,
              floatingDeleteButton: pack != null && widget.onSendClick != null
                  ? _floatingDeleteButton(context)
                  : null,
            ),
          ),
        // 分类栏统一承载底部安全区，网格不会再为系统留白。
        if (pack != null) _categoryBar(context, pack, groups),
      ],
    );
    return pack == null
        ? panel
        : ColoredBox(
            color: context.appColors.groupedPageBackground, child: panel);
  }

  /// 动态表情与桌面预览同为四列，固定目录保留原布局。
  Widget _imageGrid(BuildContext context, ChatImageStickerGroup pack) {
    final colors = context.appColors;
    final labelColor = Theme.of(context).brightness == Brightness.light
        ? const Color(0xFF7E7E89)
        : colors.textSecondary;
    return GridView.builder(
      key: ValueKey(pack.id),
      cacheExtent: 0,
      addAutomaticKeepAlives: false,
      primary: false,
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 16),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: widget.imageStickerPack?.catalogBuilder == null ? 5 : 4,
        mainAxisExtent: 69,
        mainAxisSpacing: 16,
      ),
      itemCount: pack.stickers.length,
      itemBuilder: (context, index) {
        final sticker = pack.stickers[index];
        final thumbnail = sticker.thumbnail;
        Widget fallback() => SizedBox.square(
              dimension: 50,
              child: Icon(AppIcons.emoji, color: colors.textTertiary),
            );
        Widget poster() => thumbnail == null
            ? fallback()
            : Image(
                image: thumbnail,
                width: 50,
                height: 50,
                errorBuilder: (_, __, ___) => fallback(),
              );
        final onTap = widget.onImageStickerClick == null
            ? null
            : () => widget.onImageStickerClick!(sticker);
        return _panelButton(
          identifier: 'tim.emoji.sticker.${sticker.id}',
          label: sticker.label,
          onTap: onTap,
          child: Column(
            children: [
              Image(
                image: sticker.image,
                width: 50,
                height: 50,
                frameBuilder: thumbnail == null
                    ? null
                    : (_, child, frame, __) => frame == null ? poster() : child,
                errorBuilder: (_, __, ___) => poster(),
              ),
              const SizedBox(height: 4),
              Flexible(
                child: Text(
                  sticker.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppThemeFactory.fontFamily,
                    fontSize: 12,
                    height: 15 / 12,
                    fontWeight: FontWeight.w400,
                    fontStyle: FontStyle.normal,
                    color: labelColor,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 退格与下方发送按钮共用右侧宽度，底色遮住经过按钮下方的表情。
  Widget _floatingDeleteButton(BuildContext context) {
    final colors = context.appColors;
    return _panelButton(
      identifier: 'tim.emoji.delete',
      label: '删除表情或文字',
      onTap: widget.onDeleteClick,
      child: Container(
        width: 56,
        height: 56,
        color: colors.groupedPageBackground,
        // 项目字体尚缺退格字形，沿用语音预览表情键盘的退格图标。
        child: Icon(Icons.backspace_outlined,
            size: 24,
            color: widget.onDeleteClick == null
                ? colors.textTertiary
                : colors.textPrimary),
      ),
    );
  }

  /// 发送按钮贴合分类栏右侧，底部安全区仍由分类栏统一处理。
  Widget _sendButton(BuildContext context) {
    final colors = context.appColors;
    final label = AppLocalization.of(context).send;
    return _panelButton(
      identifier: 'tim.emoji.send',
      label: label,
      onTap: widget.canSend ? widget.onSendClick : null,
      child: Container(
        width: 56,
        height: 40,
        alignment: Alignment.center,
        color: widget.canSend
            ? colors.primary
            : colors.primary.withValues(alpha: .5),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label,
              style: TextStyle(fontSize: 15, color: colors.onPrimary)),
        ),
      ),
    );
  }

  /// 默认分类和操作按钮固定，图片分类过多时只滚动中间区域。
  Widget _categoryBar(BuildContext context, ChatImageStickerPack pack,
      List<ChatImageStickerGroup> groups) {
    final colors = context.appColors;
    final defaultCover = pack.defaultEmojiCover;
    return ColoredBox(
      color: colors.surface,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 40,
          child: Row(
            children: [
              const SizedBox(width: 10),
              _categoryButton(
                context,
                identifier: 'tim.emoji.category.default',
                label: '默认表情',
                groupId: null,
                child: defaultCover == null
                    ? const Icon(AppIcons.emoji, size: 24)
                    : Image(image: defaultCover, width: 24, height: 24),
              ),
              Expanded(
                child: ListView.builder(
                  primary: false,
                  scrollDirection: Axis.horizontal,
                  itemCount: groups.length,
                  itemBuilder: (_, index) {
                    final group = groups[index];
                    return Padding(
                      key: ValueKey(group.id),
                      padding: const EdgeInsets.only(left: 16),
                      child: _categoryButton(
                        context,
                        identifier: 'tim.emoji.category.${group.id}',
                        label: group.label,
                        groupId: group.id,
                        child: Image(
                          image: group.cover,
                          width: 24,
                          height: 24,
                          errorBuilder: (_, __, ___) => Text(
                            group.label.characters.take(1).toString(),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              // 仅默认表情编辑草稿，图片分类点选直发，右侧空间交还分类列表。
              if (_selectedGroupId == null && widget.onSendClick != null)
                _sendButton(context)
              else if (_selectedGroupId == null)
                _panelButton(
                  identifier: 'tim.emoji.delete',
                  label: '删除表情或文字',
                  onTap: widget.onDeleteClick,
                  child: ColoredBox(
                    color: colors.groupedPageBackground,
                    child: SizedBox(
                      width: 58,
                      height: 40,
                      child: Icon(
                        AppIcons.close,
                        size: 18,
                        color: widget.onDeleteClick == null
                            ? colors.textPrimary.withValues(alpha: .5)
                            : colors.textPrimary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 选中态跟随当前分类，重复点击已选项保留当前滚动位置。
  Widget _categoryButton(
    BuildContext context, {
    required String identifier,
    required String label,
    required String? groupId,
    required Widget child,
  }) {
    final selected = _selectedGroupId == groupId;
    return _panelButton(
      identifier: identifier,
      label: label,
      selected: selected,
      onTap: () {
        if (!selected) setState(() => _selectedGroupId = groupId);
      },
      child: Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? context.appColors.groupedPageBackground : null,
          borderRadius: BorderRadius.circular(6),
        ),
        child: child,
      ),
    );
  }

  /// 合并图案和名称的语义，读屏、自动化和普通手势触发同一个操作。
  Widget _panelButton({
    required String identifier,
    required String label,
    required VoidCallback? onTap,
    required Widget child,
    bool? selected,
  }) =>
      Semantics(
        identifier: identifier,
        label: label,
        button: true,
        enabled: onTap != null,
        selected: selected,
        excludeSemantics: true,
        onTap: onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: onTap,
          child: child,
        ),
      );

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

  /// 普通内容独立挂载时处理安全区，带分类栏时交给分类栏处理。
  final bool includeBottomSafeArea;

  /// 普通输入的固定退格入口，滚到末尾时须为它留出整行空间。
  final Widget? floatingDeleteButton;

  const EmojiPickerContent({
    super.key,
    required this.activeTabIndex,
    this.onEmojiClick,
    this.quickEmojis = const [],
    this.includeBottomSafeArea = true,
    this.floatingDeleteButton,
  });

  @override
  Widget build(BuildContext context) {
    final group =
        EmojiPickerConfig.customStickerLists.elementAtOrNull(activeTabIndex);
    // 标题和两组网格一起滚动，末行可以完整滑到退格按钮上方。
    final scrollView = CustomScrollView(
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
        SliverToBoxAdapter(
            child: SizedBox(height: floatingDeleteButton == null ? 20 : 64)),
      ],
    );
    return Expanded(
      child: SafeArea(
        top: false,
        bottom: includeBottomSafeArea,
        // 退格紧贴下方的分类栏，滚动表情时与发送按钮保持对齐。
        child: floatingDeleteButton == null
            ? scrollView
            : Stack(
                fit: StackFit.expand,
                children: [
                  scrollView,
                  Positioned(right: 0, bottom: 0, child: floatingDeleteButton!),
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
