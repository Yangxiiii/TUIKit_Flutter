import '../mention/mention_text_editing_controller.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../emoji_picker/emoji_manager.dart';
import '../../emoji_picker/emoji_picker.dart';
import '../message_clipboard.dart';
import 'message_clipboard_menu.dart';
import '../input_keyboard_panel.dart';
import '../../message_list/widgets/chat_media_placeholder.dart';
import 'package:app_ui/app_ui.dart'
    show AppIcons, AppColorBuildContext, AppToast;
import 'package:tencent_chat_uikit/src/file_picker/file_picker.dart';
import 'package:tencent_chat_uikit/src/message_input/message_input_config.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_selection_format.dart';
import 'package:tencent_chat_uikit/src/message_input/src/chat_special_text_span_builder.dart';
import 'package:tencent_chat_uikit/src/message_input/utils/image_size_reader.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_content_video_preview.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:tuikit_atomic_x/album_picker/album_picker.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    hide IconButton;

const _editorBodyTopPadding = 12.0;
const _editorBodyBottomPadding = 20.0;

/// 媒体与相邻正文或媒体之间的间隔，单位为逻辑像素。
const _editorImageVerticalMargin = 8.0;

/// 在显示物理像素上保留清晰度余量，不改变媒体的逻辑展示尺寸。
const _editorMediaDecodeScale = 1.5;

/// 按当前行内最高图片或视频封面计算光标高度，普通文字行返回 null。
double? richContentAttachmentCursorHeight({
  required BuildContext context,
  required TextEditingController controller,
  required Map<int, RichContentDraftAttachmentBlock> attachments,
  required double maxImageWidth,
  required TextStyle textStyle,
}) {
  if (attachments.isEmpty) return null;
  final text = controller.text;
  final selection = controller.selection;
  if (!selection.isValid || !selection.isCollapsed) return null;
  final caret = selection.extentOffset.clamp(0, text.length);
  final lineStart = caret == 0 ? 0 : text.lastIndexOf('\n', caret - 1) + 1;
  final separator = text.indexOf('\n', caret);
  final lineEnd = separator < 0 ? text.length : separator;
  final line = text.substring(lineStart, lineEnd);
  double? imageLineHeight;
  for (final match in richContentAttachmentTokenPattern.allMatches(line)) {
    final block = attachments[int.parse(match.group(1)!)];
    if (block == null || !block.attachment.isInlineMedia) continue;
    final height = richContentEditorImageSize(
      block.attachment,
      maxImageWidth,
    ).height;
    if (imageLineHeight == null || height > imageLineHeight) {
      imageLineHeight = height;
    }
  }
  if (imageLineHeight == null) return null;
  final textLineHeight = TextPainter(
    text: TextSpan(text: ' ', style: textStyle),
    textDirection: Directionality.of(context),
  ).preferredLineHeight;
  return imageLineHeight > textLineHeight ? imageLineHeight : textLineHeight;
}

/// 富文本编辑器关闭时返回的草稿和发送结果。
final class RichContentEditorResult {
  /// 关闭时的最新草稿。
  final RichContentDraft draft;

  /// 是否已经成功发送；成功时调用方应清空普通输入框草稿。
  final bool sent;

  const RichContentEditorResult({required this.draft, required this.sent});
}

/// 将编辑器绘制在普通输入区之上，并让共享工具条保持在编辑器之上。
final class RichContentEditorOverlayLayout extends StatelessWidget {
  /// 编辑器区域从页面顶部延伸到共享工具条上沿。
  final double editorBottom;

  /// 共享工具条在根 Overlay 中的位置和尺寸。
  final Rect toolbarRect;

  /// 包含遮罩和上升动画的编辑器。
  final Widget editor;

  /// 与普通输入区共用状态和回调的顶层工具条视图。
  final Widget toolbar;

  const RichContentEditorOverlayLayout({
    super.key,
    required this.editorBottom,
    required this.toolbarRect,
    required this.editor,
    required this.toolbar,
  });

  @override
  Widget build(BuildContext context) {
    return BlockSemantics(
      child: Stack(
        children: [
          // 编辑器和遮罩覆盖聊天窗口，底层聊天控件退出无障碍树。
          Positioned(
            key: const Key('rich_content_editor_layer'),
            top: 0,
            left: 0,
            right: 0,
            height: editorBottom,
            child: editor,
          ),
          // 工具条单独绘制在编辑器上方，不参与面板的位移动画。
          Positioned.fromRect(
            key: const Key('rich_content_toolbar_layer'),
            rect: toolbarRect,
            child: toolbar,
          ),
        ],
      ),
    );
  }
}

/// 为普通输入和展开编辑器提供同一套快捷操作与文字格式工具条。
final class RichContentInputToolbar extends StatelessWidget {
  /// 工具条切换动画的稳定身份，普通输入与展开态分别持有。
  final Key _switcherKey;

  /// 当前工具条的键与无障碍标识前缀。
  final String _keyPrefix;

  /// 为真时展示格式操作，为假时展示当前输入模式支持的快捷操作。
  final bool _showFormatting;

  /// 当前草稿已启用的格式标记，组件不维护第二份格式状态。
  final Set<String> _activeFormats;

  /// 调用方已校验内容上限及发送状态，禁用时不触发发送回调。
  final bool _canSend;

  /// 标题聚焦时禁用正文工具，发送仍独立校验整份草稿。
  final bool _enabled;

  /// 表情面板展开时，原表情入口显示键盘字形。
  final bool _showKeyboard;

  final String _emojiTooltip;
  final String _imageTooltip;
  final String _fileTooltip;
  final String _sendTooltip;
  final VoidCallback? _onEmoji;
  final VoidCallback? _onMention;
  final VoidCallback? _onVideo;
  final VoidCallback? _onImage;
  final VoidCallback? _onFile;

  /// 普通输入区提供的更多动作，展开编辑器不持有该面板。
  final VoidCallback? _onMore;

  /// 更多面板展开时显示关闭字形及主色。
  final bool _moreOpen;

  final VoidCallback _onShowFormatting;
  final VoidCallback _onCloseFormatting;
  final ValueChanged<String> _onToggleFormat;
  final VoidCallback? _onSend;

  /// 根据调用方的编辑状态构建统一工具条，事件仍由各自输入区处理。
  const RichContentInputToolbar({
    super.key,
    required Key switcherKey,
    required String keyPrefix,
    required bool showFormatting,
    required Set<String> activeFormats,
    required bool canSend,
    bool enabled = true,
    bool showKeyboard = false,
    required String emojiTooltip,
    required String imageTooltip,
    required String fileTooltip,
    required String sendTooltip,
    required VoidCallback? onEmoji,
    required VoidCallback? onMention,
    required VoidCallback? onVideo,
    required VoidCallback? onImage,
    required VoidCallback? onFile,
    VoidCallback? onMore,
    bool moreOpen = false,
    required VoidCallback onShowFormatting,
    required VoidCallback onCloseFormatting,
    required ValueChanged<String> onToggleFormat,
    required VoidCallback? onSend,
  })  : _switcherKey = switcherKey,
        _keyPrefix = keyPrefix,
        _showFormatting = showFormatting,
        _activeFormats = activeFormats,
        _canSend = canSend,
        _enabled = enabled,
        _showKeyboard = showKeyboard,
        _emojiTooltip = emojiTooltip,
        _imageTooltip = imageTooltip,
        _fileTooltip = fileTooltip,
        _sendTooltip = sendTooltip,
        _onEmoji = onEmoji,
        _onMention = onMention,
        _onVideo = onVideo,
        _onImage = onImage,
        _onFile = onFile,
        _onMore = onMore,
        _moreOpen = moreOpen,
        _onShowFormatting = onShowFormatting,
        _onCloseFormatting = onCloseFormatting,
        _onToggleFormat = onToggleFormat,
        _onSend = onSend;

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    return ClipRect(
      child: AnimatedSwitcher(
        key: _switcherKey,
        duration: const Duration(milliseconds: 180),
        reverseDuration: const Duration(milliseconds: 180),
        transitionBuilder: (child, animation) {
          final isFormatting =
              child.key == ValueKey('${_keyPrefix}_formatting');
          // 切换动画的旧工具条仍在绘制，但不能保留可操作的重复语义入口。
          return ExcludeSemantics(
            excluding: child.key !=
                ValueKey(
                  _showFormatting
                      ? '${_keyPrefix}_formatting'
                      : '${_keyPrefix}_main',
                ),
            child: SlideTransition(
              position: Tween<Offset>(
                begin: Offset(0, isFormatting ? 1 : -1),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          );
        },
        child: KeyedSubtree(
          key: ValueKey(
            _showFormatting ? '${_keyPrefix}_formatting' : '${_keyPrefix}_main',
          ),
          child: _showFormatting
              ? _buildFormattingToolbar(colors)
              : _buildMainToolbar(colors),
        ),
      ),
    );
  }

  /// 快捷操作由调用方的回调决定，展开态不为不支持的操作预留位置。
  Widget _buildMainToolbar(SemanticColorScheme colors) => _buildActionRow(
        [
          _iconButton(_showKeyboard ? AppIcons.inputKeyboard : AppIcons.emoji,
              _emojiTooltip, _onEmoji, colors),
          if (_onMention != null)
            Semantics(
              identifier: 'tim.$_keyPrefix.mention',
              child: _iconButton(AppIcons.a, '提及成员', _onMention, colors),
            ),
          if (_onVideo != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.call',
                child: _iconButton(AppIcons.cameraOn, '视频通话', _onVideo, colors),
              ),
            ),
          if (_onImage != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.album',
                child: _iconButton(
                    AppIcons.photo, _imageTooltip, _onImage, colors),
              ),
            ),
          if (_onFile != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.file',
                child:
                    _iconButton(AppIcons.flile, _fileTooltip, _onFile, colors),
              ),
            ),
          _formatButton(
              AppIcons.format, '文字格式', 'show', _onShowFormatting, colors),
          if (_onMore != null)
            Semantics(
              identifier: 'tim.$_keyPrefix.more',
              child: _iconButton(
                _moreOpen ? AppIcons.circleX : AppIcons.circleAdd,
                _moreOpen ? '关闭更多' : '更多',
                _onMore,
                colors,
                highlight: _moreOpen,
              ),
            ),
        ],
        _buildSendButton(colors, _sendTooltip),
      );

  /// 格式切换只改变工具条内容，发送仍使用同一个字形和可用状态。
  Widget _buildFormattingToolbar(SemanticColorScheme colors) => _buildActionRow(
        [
          _formatButton(
              AppIcons.expand, '关闭文字格式', 'close', _onCloseFormatting, colors),
          for (final format in [
            (AppIcons.bold, '粗体', '**', 'bold'),
            (AppIcons.strikethrough, '删除线', '~~', 'strikethrough'),
            (AppIcons.tilt, '斜体', '*', 'italic'),
            (AppIcons.underline, '下划线', '~', 'underline'),
          ])
            _formatButton(format.$1, format.$2, format.$4,
                () => _onToggleFormat(format.$3), colors,
                selected: _activeFormats.contains(format.$3)),
        ],
        _buildSendButton(colors, '发送富文本消息'),
      );

  /// 格式操作属于输入区，鼠标按下时也要保留正文焦点和选区。
  Widget _formatButton(
    IconData icon,
    String tooltip,
    String action,
    VoidCallback onPressed,
    SemanticColorScheme colors, {
    bool selected = false,
  }) =>
      TextFieldTapRegion(
        child: MergeSemantics(
          child: Semantics(
            identifier: 'tim.$_keyPrefix.format.$action',
            child: _iconButton(icon, tooltip, onPressed, colors,
                selected: selected),
          ),
        ),
      );

  /// 可见快捷操作从左连续排列，发送按钮在右侧保留独立触控区。
  Widget _buildActionRow(List<Widget> actions, Widget send) => SizedBox(
        height: 44,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: LayoutBuilder(builder: (context, constraints) {
            // 窄屏只收缩操作触控区，避免七个入口与发送间隔挤出可用宽度。
            // 更多占用原空白区，群聊 390 宽度仍能容纳八个 44 宽触控区。
            final sendGap = _onMore == null ? 34.0 : 2.0;
            final actionWidth =
                ((constraints.maxWidth - 44 - sendGap) / actions.length)
                    .clamp(0.0, 44.0);
            return Row(
              children: [
                // 快捷栏将剩余空间留在末尾，隐藏入口时后续按钮会自动前移。
                Expanded(
                  child: Row(
                    mainAxisAlignment: _showFormatting
                        ? MainAxisAlignment.spaceBetween
                        : MainAxisAlignment.start,
                    children: [
                      for (final action in actions)
                        SizedBox(width: actionWidth, child: action),
                    ],
                  ),
                ),
                SizedBox(width: sendGap),
                send,
              ],
            );
          }),
        ),
      );

  /// 合并按钮语义，禁用时保留实心发送字形并关闭点击动作。
  Widget _buildSendButton(SemanticColorScheme colors, String tooltip) =>
      MergeSemantics(
        child: Semantics(
          identifier: 'tim.$_keyPrefix.send',
          child: _iconButton(
              AppIcons.send1, tooltip, _canSend ? _onSend : null, colors,
              highlight: true, isSend: true),
        ),
      );

  Widget _iconButton(
    IconData icon,
    String tooltip,
    VoidCallback? onPressed,
    SemanticColorScheme colors, {
    bool highlight = false,
    bool selected = false,
    bool isSend = false,
  }) {
    final action = _enabled || isSend ? onPressed : null;
    return SizedBox(
      width: 44,
      height: 44,
      child: IconButton(
        tooltip: tooltip,
        onPressed: action,
        isSelected: _enabled && selected,
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: _enabled && selected
              ? colors.buttonColorPrimaryDefault.withValues(alpha: 0.12)
              : null,
        ),
        icon: Icon(
          icon,
          size: 24,
          color: action == null
              ? colors.textColorTertiary
              : highlight || selected
                  ? colors.buttonColorPrimaryDefault
                  : colors.textColorPrimary,
        ),
      ),
    );
  }
}

/// 按 MasterGo 展开态展示标题、有序正文块和格式工具栏。
final class RichContentEditorSheet extends StatefulWidget {
  /// 当前会话名称，用于正文空态提示。
  final String conversationName;

  /// 上次收起时保存的富文本草稿。
  final RichContentDraft initialDraft;

  /// 宿主是否支持编辑期间上传本地附件及失败重试；远端草稿不依赖此能力。
  final bool canUploadAttachments;

  /// 保留宿主原有播放图标配置入口；展开和普通编辑态均使用视频时长角标。
  final ImageProvider? videoPlayIcon;

  /// 图片导出或首帧解码期间展示的宿主占位图。
  final ImageProvider? imageLoadingPlaceholder;

  /// 视频导出或首帧封面解码期间展示的宿主占位图。
  final ImageProvider? videoLoadingPlaceholder;

  /// 把草稿交给 MessageInput 创建本地发送气泡，接管成功返回 true。
  final Future<bool> Function(RichContentDraft draft) onSend;

  /// 群聊宿主选择真实成员；未提供时按普通字符插入 @。
  final ChatMentionPicker? mentionPicker;

  /// 关闭时把最新草稿和发送结果交回输入区。
  final ValueChanged<RichContentEditorResult>? onClose;

  /// 编辑状态变化时通知外部共享工具条刷新。
  final VoidCallback? onToolbarChanged;

  /// 编辑内容变化时把完整草稿交给输入区执行防抖持久化。
  final ValueChanged<RichContentDraft>? onDraftChanged;

  /// 聊天宿主可复用其回复或普通输入的超限提示。
  final VoidCallback? onInputLimit;

  /// 与普通输入框同款的引用块，在标题与富文本正文之间展示。
  final Widget? quotePreview;

  /// 媒体处理结果交给宿主合并，编辑器收起或重开后仍只能替换原占位。
  final void Function(RichContentDraftAttachmentBlock original,
      RichContentDraftAttachmentBlock result)? onMediaPrepared;

  /// 是否在编辑器内嵌工具条；生产聊天页使用外部共享工具条。
  final bool showToolbar;

  /// 打开前共享工具条是否已切换到 Markdown 格式模式。
  final bool initialShowFormatting;

  /// 打开前共享工具条已选中的 Markdown 标记。
  final Set<String> initialActiveFormats;

  /// 从普通输入展开时沿用表情模式，避免正文首次聚焦触发系统键盘。
  final bool initialShowEmojiPanel;

  /// 上一个编辑区的键盘高度，单位为逻辑像素；未提供时使用当前系统遮挡或默认值。
  final double? initialKeyboardHeight;

  /// 普通输入区扁平原文中的UTF-16选区，附件按编辑态令牌长度计算。
  final TextSelection? initialSelection;

  /// iOS 已显示系统键盘时提供旧输入焦点，供正文挂载后接管连接。
  final FocusNode? initialFocusSource;

  /// iOS 键盘收起时，先完成面板入场，再自动聚焦正文。
  final bool focusAfterEntrance;

  /// 底层聊天布局保持原位时，收起沿用面板位移和遮罩动画。
  final bool animateClose;

  const RichContentEditorSheet({
    super.key,
    required this.conversationName,
    required this.initialDraft,
    required this.onSend,
    this.mentionPicker,
    this.canUploadAttachments = false,
    this.videoPlayIcon,
    this.imageLoadingPlaceholder,
    this.videoLoadingPlaceholder,
    this.onClose,
    this.onToolbarChanged,
    this.onDraftChanged,
    this.onInputLimit,
    this.quotePreview,
    this.onMediaPrepared,
    this.showToolbar = true,
    this.initialShowFormatting = false,
    this.initialActiveFormats = const {},
    this.initialShowEmojiPanel = false,
    this.initialKeyboardHeight,
    this.initialSelection,
    this.initialFocusSource,
    this.focusAfterEntrance = false,
    this.animateClose = false,
  });

  @override
  State<RichContentEditorSheet> createState() => RichContentEditorSheetState();
}

/// 管理编辑器的正文、焦点、表情键盘与本地媒体占位；上传在发送时由宿主接管。
final class RichContentEditorSheetState extends State<RichContentEditorSheet> {
  /// 键盘收起时的面板入场时长，动画结束后才请求显示系统键盘。
  static const _entranceBeforeKeyboard = Duration(milliseconds: 200);

  /// 入场绘制完成前保留初始正文焦点目标，关闭时取消。
  FocusNode? _pendingEntranceFocus;

  /// 退场期间禁止点击编辑器操作，动画结束后再交接草稿和焦点。
  bool _isClosing = false;

  /// 外部工具条在退场期间暂停响应点击。
  bool get isClosing => _isClosing;

  late final TextEditingController _titleController;

  /// 标题也能主动切回系统键盘，焦点生命周期与编辑器一致。
  final FocusNode _titleFocusNode = FocusNode();

  /// 当前窗口的输入区域过渡，宿主通过只读入口复用几何，不复制其状态。
  InputKeyboardPanel? _keyboardPanel;
  final List<_EditorBlock> _blocks = [];

  /// 正文图片和视频令牌对应的草稿块；令牌被删除时同步移除，避免已删媒体参与发送。
  final Map<int, RichContentDraftAttachmentBlock> _inlineMedia = {};

  /// 已处理媒体兼容入口的去重记录；原生选择流程按各次选择会话单独去重。
  final Set<int> _insertedAlbumMediaIds = {};
  int _nextBlockId = 1;
  int? _activeTextBlockId;
  late bool _showFormatting;

  /// 当前编辑器是否使用表情键盘，宿主只读取该状态，不维护第二份展开标志。
  bool _showEmojiPanel = false;

  /// 仅限制本编辑器的提交交互；跨入口业务防重仍由宿主发送入口处理。
  bool _isSending = false;

  /// 当前格式栏中处于选中状态的 Markdown 标记。
  final Set<String> _activeFormats = {};
  late final _formatInputFormatter = activeMarkdownFormatInputFormatter(
    () => _activeFormats,
  );

  /// 外部共享工具条和底部面板共同读取的表情键盘状态。
  bool get showEmojiPanel => _showEmojiPanel;

  /// 当前正文选区在普通输入扁平原文中的偏移，失效选区交给宿主按末尾回填。
  TextSelection? get inlineSelection {
    var offset = 0;
    // 非内联附件在普通输入中占一个完整令牌，不能把其前缀误算成可见字符数。
    for (final block in _blocks) {
      if (block is _TextEditorBlock) {
        if (block.id == _activeTextBlockId) {
          final selection = block.controller.selection;
          return selection.isValid
              ? selection.copyWith(
                  baseOffset: offset + selection.baseOffset,
                  extentOffset: offset + selection.extentOffset)
              : null;
        }
        offset += block.controller.text.length;
      } else if (block is _AttachmentEditorBlock) {
        offset += richContentAttachmentToken(block.block.id).length;
      }
    }
    return null;
  }

  /// 普通输入区复用展开编辑器的面板高度与切回系统键盘的过渡占位。
  InputKeyboardPanel? get keyboardPanel => _keyboardPanel;

  /// 外部共享工具条当前是否显示文字格式操作。
  bool get showFormatting => _showFormatting;

  /// 共享工具条在标题聚焦时暂停正文编辑动作。
  bool get isTitleFocused => _titleFocusNode.hasFocus;

  /// 外部共享工具条当前的格式选中集合。
  Set<String> get activeFormats => Set.unmodifiable(_activeFormats);

  /// 当前发送按钮是否可用；上传失败且内容未超限时，点击只重试上传。
  bool get canSend {
    final draft = _buildDraft();
    return !_isSending &&
        (draft.canSend ||
            (widget.canUploadAttachments && draft.canRetryUploads));
  }

  /// 应用编辑状态后同步最新草稿和共享工具条，保证持久化读取更新后的内容。
  void _setEditorState(VoidCallback change) {
    setState(change);
    widget.onDraftChanged?.call(_buildDraft());
    widget.onToolbarChanged?.call();
  }

  @override
  void initState() {
    super.initState();
    _showFormatting = widget.initialShowFormatting;
    _showEmojiPanel = widget.initialShowEmojiPanel;
    _activeFormats.addAll(widget.initialActiveFormats);
    _titleController = TextEditingController(text: widget.initialDraft.title)
      ..addListener(_refresh);
    _titleFocusNode.addListener(_refresh);
    _restoreDraft(widget.initialDraft);
    if (_blocks.isEmpty) _blocks.add(_newTextBlock());
    // 初始选区先于监听器恢复，避免覆盖层首帧创建时反向触发宿主setState。
    final initialBlock = _restoreInitialSelection();
    _activeTextBlockId = initialBlock.id;
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      block.lastValue = block.controller.value;
      block.controller.addListener(_refresh);
      block.focusNode.addListener(_refresh);
    }
    final waitsForEntrance = widget.focusAfterEntrance && !widget.showToolbar;
    if (waitsForEntrance) _pendingEntranceFocus = initialBlock.focusNode;
    // 首帧同步实际富文本大小；即使键盘延迟聚焦，也能立即校验恢复的草稿。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onDraftChanged?.call(_buildDraft());
      if (!waitsForEntrance) {
        // 已打开键盘时沿用原输入连接，避免收起后重新弹出。
        final sourceEditable = widget.initialFocusSource?.context
            ?.findAncestorStateOfType<ExtendedEditableTextState>();
        if (sourceEditable == null) {
          initialBlock.focusNode.requestFocus();
        } else {
          sourceEditable.transferKeyboardFocusTo(initialBlock.focusNode);
        }
      }
      widget.onToolbarChanged?.call();
    });
  }

  /// 等入场最后一帧绘制后唤起键盘，保留用户在动画期间手动选择的焦点。
  void _focusAfterEntrance() {
    if (_pendingEntranceFocus == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final focus = _pendingEntranceFocus;
      _pendingEntranceFocus = null;
      if (focus == null || _showEmojiPanel || _titleFocusNode.hasFocus) return;
      if (_blocks
          .whereType<_TextEditorBlock>()
          .any((block) => block.focusNode.hasFocus)) {
        return;
      }
      focus.requestFocus();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final firstLayout = _keyboardPanel == null;
    _keyboardPanel ??= InputKeyboardPanel(
        view: View.of(context),
        onChanged: () {
          if (!mounted) return;
          setState(() {});
          widget.onToolbarChanged?.call();
        });
    if (firstLayout && _showEmojiPanel) {
      _keyboardPanel!.showEmoji(_activeTextBlock!.focusNode,
          previousHeight: widget.initialKeyboardHeight);
    }
  }

  @override
  void dispose() {
    _keyboardPanel?.dispose();
    _titleFocusNode
      ..removeListener(_refresh)
      ..dispose();
    _titleController
      ..removeListener(_refresh)
      ..dispose();
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      block.controller
        ..removeListener(_refresh)
        ..dispose();
      block.focusNode
        ..removeListener(_refresh)
        ..dispose();
    }
    super.dispose();
  }

  /// 同步当前正文块的选区样式并清理已删除附件，再刷新编辑器及外部工具栏。
  void _refresh() {
    if (!mounted) return;
    // 只在选区变化或切换正文块时派生格式；文字提交不能覆盖用户刚选择的输入样式。
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      final value = block.controller.value;
      final previous = block.lastValue;
      block.lastValue = value;
      final moved = value.text == previous.text &&
          previous.selection.isValid &&
          value.selection != previous.selection;
      final activated =
          block.focusNode.hasFocus && block.id != _activeTextBlockId;
      if ((moved || activated) && value.selection.isValid) {
        _activeTextBlockId = block.id;
        _activeFormats
          ..clear()
          ..addAll(richContentSelectionFormats(value));
      }
    }
    final source = _blocks
        .whereType<_TextEditorBlock>()
        .map((block) => block.controller.text)
        .join();
    // ExtendedTextField 会整体删除图片令牌，此处以控制器原文为准回收图片状态。
    _inlineMedia.removeWhere(
      (id, _) => !source.contains(richContentAttachmentToken(id)),
    );
    _setEditorState(() {});
  }

  /// 将普通输入的选区定位到对应正文块；跨独立附件的端点钳制到该正文块边界。
  _TextEditorBlock _restoreInitialSelection() {
    final selection = widget.initialSelection;
    final fallback = _blocks.whereType<_TextEditorBlock>().first;
    if (selection == null || !selection.isValid) return fallback;
    var offset = 0;
    // 合并后的正文保留内联媒体令牌，独立文件按普通输入的令牌长度推进偏移。
    for (final block in _blocks) {
      if (block is _TextEditorBlock) {
        if (selection.baseOffset <= offset + block.controller.text.length) {
          block.controller.selection = selection.copyWith(
            baseOffset: (selection.baseOffset - offset)
                .clamp(0, block.controller.text.length),
            extentOffset: (selection.extentOffset - offset)
                .clamp(0, block.controller.text.length),
          );
          return block;
        }
        offset += block.controller.text.length;
      } else if (block is _AttachmentEditorBlock) {
        offset += richContentAttachmentToken(block.block.id).length;
      }
    }
    return fallback;
  }

  _TextEditorBlock _newTextBlock([String text = '']) {
    return _TextEditorBlock(
      _nextBlockId++,
      MentionTextEditingController()..text = text,
      FocusNode(),
    );
  }

  /// 把已保存图片和视频还原为同一文本控制器中的原子占位元素。
  void _restoreDraft(RichContentDraft draft) {
    for (final block in draft.blocks) {
      _nextBlockId = _nextBlockId > block.id ? _nextBlockId : block.id + 1;
    }
    _TextEditorBlock? currentText;
    for (final block in draft.blocks) {
      switch (block) {
        case RichContentDraftTextBlock block:
          currentText ??= _TextEditorBlock(
            block.id,
            MentionTextEditingController(),
            FocusNode(),
          );
          if (!_blocks.contains(currentText)) _blocks.add(currentText);
          final controller = currentText.controller;
          final start = controller.text.length;
          controller.text += block.text;
          for (final mention in block.mentions) {
            controller.addMention(
                mention.copyWith(startIndex: start + mention.startIndex));
          }
        case RichContentDraftAttachmentBlock block
            when block.attachment.isInlineMedia:
          currentText ??= _newTextBlock();
          if (!_blocks.contains(currentText)) _blocks.add(currentText);
          _inlineMedia[block.id] = block;
          currentText.controller.text += richContentAttachmentToken(block.id);
        case RichContentDraftAttachmentBlock block:
          currentText = null;
          _blocks.add(_AttachmentEditorBlock(block));
      }
    }
  }

  /// 按正文中的文字和媒体令牌顺序还原发送草稿。
  RichContentDraft _buildDraft({int? editedId, String? body, String? title}) {
    final draftBlocks = <RichContentDraftBlock>[];
    var nextDraftId = _nextBlockId;
    // 媒体令牌只用于编辑态；发送前拆回有序文字块及各自的媒体协议。
    for (final block in _blocks) {
      if (block is _AttachmentEditorBlock) {
        draftBlocks.add(block.block);
        continue;
      }
      final textBlock = block as _TextEditorBlock;
      final source =
          textBlock.id == editedId ? body! : textBlock.controller.text;
      var offset = 0;
      for (final match in richContentAttachmentTokenPattern.allMatches(
        source,
      )) {
        final text = source.substring(offset, match.start);
        if (text.isNotEmpty) {
          draftBlocks.add(RichContentDraftTextBlock(nextDraftId++, text,
              mentions: textBlock.controller.mentionsIn(offset, match.start)));
        }
        final image = _inlineMedia[int.parse(match.group(1)!)];
        if (image != null) draftBlocks.add(image);
        offset = match.end;
      }
      final trailing = source.substring(offset);
      if (trailing.isNotEmpty) {
        draftBlocks.add(RichContentDraftTextBlock(nextDraftId++, trailing,
            mentions: textBlock.controller.mentionsIn(offset, source.length)));
      }
    }
    return RichContentDraft(
      title: title ?? _titleController.text,
      blocks: draftBlocks,
    );
  }

  /// 普通输入和展开编辑器按同一发送预算截断，保留独立编辑页的提示能力。
  TextEditingValue _limitInput(TextEditingValue before, TextEditingValue next,
      int Function(String) measure) {
    final limited = limitRichContentInput(before, next, measure);
    if (limited == next) return limited;
    final notify = widget.onInputLimit;
    if (notify != null) {
      notify();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          AppToast.show(AppLocalization.of(context).messageTextLimitExceeded,
              context: context);
        }
      });
    }
    return limited;
  }

  /// 保持系统键盘和底层聊天布局，待面板滑出后才交接焦点。
  void _close() {
    if (_isClosing) return;
    if (!widget.showToolbar &&
        widget.animateClose &&
        !_showEmojiPanel &&
        View.of(context).viewInsets.bottom > 0) {
      setState(() => _isClosing = true);
      widget.onToolbarChanged?.call();
      return;
    }
    _finishClose();
  }

  /// 读取退场结束时的草稿，保留动画期间键盘已提交的输入。
  void _finishClose() {
    _pendingEntranceFocus = null;
    final result = RichContentEditorResult(draft: _buildDraft(), sent: false);
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose(result);
    } else {
      Navigator.of(context).pop(result);
    }
  }

  /// 提交当前快照；发送成功后关闭未继续编辑的草稿，提交失败时释放忙碌态。
  Future<void> send() async {
    final composing = _activeTextBlock?.controller.value.composing;
    if (composing != null && composing.isValid && !composing.isCollapsed)
      return;
    final draft = _buildDraft();
    if (!canSend) return;
    _setEditorState(() => _isSending = true);
    var closed = false;
    try {
      final sent = await widget.onSend(draft);
      // 发送期间允许继续编辑，旧消息成功不能带走用户新增的内容。
      if (!mounted || !sent || !_buildDraft().hasSameContentAs(draft)) {
        return;
      }
      _pendingEntranceFocus = null;
      const result = RichContentEditorResult(
        draft: RichContentDraft(),
        sent: true,
      );
      final onClose = widget.onClose;
      if (onClose != null) {
        onClose(result);
      } else {
        Navigator.of(context).pop(result);
      }
      closed = true;
    } finally {
      // 已关闭的编辑器不能再回传旧草稿，未关闭时保证失败后可以重试。
      if (mounted && !closed) _setEditorState(() => _isSending = false);
    }
  }

  /// 保留正文焦点与选区，只切换系统键盘和同一区域的ZDEmoji面板。
  void toggleEmojiPanel() {
    final focus =
        (_activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last)
            .focusNode;
    if (_showEmojiPanel) {
      _setEditorState(() => _showEmojiPanel = false);
      _keyboardPanel!.showSystem(focus);
    } else {
      _setEditorState(() => _showEmojiPanel = true);
      _keyboardPanel!.showEmoji(focus);
    }
  }

  /// 在当前正文选区插入完整业务令牌，选择期间不重新唤起系统键盘。
  void insertEmoji(String code) {
    if (EmojiManager.getEmoji(code) == null) return;
    _insertText(code, requestFocus: !_showEmojiPanel);
  }

  /// 正文可从菜单或系统键盘恢复格式和媒体，标题继续使用纯文本粘贴。
  Future<void> _restoreCopiedMessage(
    _TextEditorBlock block, {
    ExtendedEditableTextState? editor,
    TextSelection? preview,
  }) async {
    final original = block.controller.value;
    final copied = await MessageClipboard.read('');
    // 编辑器可能已经关闭或焦点已经切换，旧选区不能覆盖后续输入。
    if (!mounted ||
        (editor != null && !editor.mounted) ||
        _isClosing ||
        !block.focusNode.hasFocus ||
        block.controller.value != original) {
      return;
    }
    if (copied == null) {
      await editor?.pasteText(SelectionChangedCause.toolbar);
      return;
    }
    final selection = preview ?? original.selection;
    if (!selection.isValid) return;
    final message = copied.message;
    final draft = message.richDraft;
    final insertion = draft != null
        ? richContentClipboardFragment(
            draft, () => _nextBlockId++, _inlineMedia)
        : message.text.isEmpty
            ? message.preview
            : message.text;
    // 直接更新目标正文块，保留附件令牌和显式格式，不套用当前工具条样式。
    final next = original.replaced(selection, insertion).copyWith(
          selection: TextSelection.collapsed(
              offset: selection.start + insertion.length),
          composing: TextRange.empty,
        );
    block.controller.value = _limitInput(original, next,
        (body) => _buildDraft(editedId: block.id, body: body).byteCount);
    editor?.hideToolbar();
  }

  /// 富文本与普通输入共用群选人页，按打开时的选区回填。
  Future<void> insertMention() async {
    final picker = widget.mentionPicker;
    if (picker == null) {
      _insertText('@');
      return;
    }
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final before = block.controller.value;
    if (before.composing.isValid && !before.composing.isCollapsed) return;
    final members = await picker(context);
    // 选择期间用户可能关闭面板或更换文字块，失效结果不得写入草稿。
    if (!mounted ||
        !_blocks.contains(block) ||
        _isClosing ||
        block.controller.text != before.text) return;
    if (members != null && members.isNotEmpty) {
      final selection = before.selection.isValid
          ? before.selection
          : TextSelection.collapsed(offset: before.text.length);
      block.controller.insertMentions(selection, members);
    }
    block.focusNode.requestFocus();
  }

  /// 按原文选区替换正文；面板选择只更新内容和光标，其他插入入口保持焦点行为。
  void _insertText(String value, {bool requestFocus = true}) {
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final current = block.controller.value;
    final selection = current.selection.isValid
        ? current.selection
        : TextSelection.collapsed(offset: current.text.length);
    final next = TextEditingValue(
      text: current.text.replaceRange(selection.start, selection.end, value),
      selection: TextSelection.collapsed(
        offset: selection.start + value.length,
      ),
    );
    block.controller.value = _limitInput(current, next,
        (body) => _buildDraft(editedId: block.id, body: body).byteCount);
    if (requestFocus) {
      if (_showEmojiPanel) {
        _setEditorState(() => _showEmojiPanel = false);
        _keyboardPanel!.showSystem(block.focusNode);
      } else {
        block.focusNode.requestFocus();
      }
    }
  }

  _TextEditorBlock? get _activeTextBlock {
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      if (block.id == _activeTextBlockId) return block;
    }
    return null;
  }

  /// 点击正文时同步当前块的选区格式；空正文保留已手动选择、尚待输入的样式。
  void _activateTextBlock(_TextEditorBlock block) {
    if (_activeTextBlockId == block.id && !_showEmojiPanel) return;
    final returnToKeyboard = _showEmojiPanel;
    _setEditorState(() {
      _showEmojiPanel = false;
      _activeTextBlockId = block.id;
      final value = block.controller.value;
      if (value.text.isNotEmpty && value.selection.isValid) {
        _activeFormats
          ..clear()
          ..addAll(richContentSelectionFormats(value));
      }
    });
    if (returnToKeyboard) _keyboardPanel!.showSystem(block.focusNode);
  }

  /// 对正文选区立即应用格式；只有光标时切换后续输入的格式。
  void toggleFormat(String marker) {
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final current = block.controller.value;
    final hasSelection =
        current.selection.isValid && !current.selection.isCollapsed;
    final formatted = hasSelection
        ? toggleSelectedMarkdownFormat(current, marker,
            mentionEnds: block.controller.mentionEnds)
        : null;
    final value =
        formatted?.value ?? exitActiveMarkdownFormats(current, _activeFormats);
    if (hasSelection) {
      _activeFormats
        ..clear()
        ..addAll(richContentSelectionFormats(value));
    } else if (!_activeFormats.remove(marker)) {
      _activeFormats.add(marker);
    }
    // 先记录改写后的选区，控制器监听器才能区分程序更新与用户拖动。
    block.lastValue = value;
    if (formatted == null) {
      block.controller.value = value;
    } else {
      block.controller.applySelectionFormat(value, formatted.mentionOffsets);
    }
    _setEditorState(() {});
    block.focusNode.requestFocus();
  }

  /// 返回快捷工具条，并结束当前格式范围。
  void closeFormattingToolbar() {
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final value = exitActiveMarkdownFormats(
      block.controller.value,
      _activeFormats,
    );
    block.lastValue = value;
    block.controller.value = value;
    _setEditorState(() {
      _activeFormats.clear();
      _showFormatting = false;
    });
  }

  /// 确认选择即按光标顺序预留位置，导出、压缩和尺寸读取完成后只替换原占位。
  Future<void> pickAlbumMedia() async {
    // 各次选择独立记录原占位，重叠选择同一媒体时不能把旧结果写入新位置。
    final placeholders = <int, RichContentDraftAttachmentBlock>{};
    final completed = <int>{};
    void reserve(AlbumMedia media) {
      if (!mounted ||
          placeholders.containsKey(media.id) ||
          completed.contains(media.id)) {
        return;
      }
      placeholders[media.id] = beginMediaPreparation(media)!;
    }

    final locale = Localizations.localeOf(context);
    final platform = Theme.of(context).platform;
    await AlbumPicker.pickMedia(
      config: AlbumPickerConfig(
        mediaFilter: AlbumPickerMediaFilter.imageAndVideo,
        maxSelectionCount: 9,
        itemsPerRow: 3,
        showsCameraItem: platform == TargetPlatform.iOS ||
            platform == TargetPlatform.android,
        // 图文附件在宿主上传，相册保留本地导出能力。
        maxOutputFileSizeInMB: AlbumPickerConfig.unrestrictedOutputFileSizeInMB,
        iosInitialAlbum: AlbumPickerIosInitialAlbum.smartAlbumRecentlyAdded,
        style: AlbumPickerStyle.likeWeChat,
        language: locale.languageCode == 'zh'
            ? AlbumPickerLanguage.zhHans
            : AlbumPickerLanguage.en,
      ),
      theme:
          AlbumPickerTheme(primaryColor: Theme.of(context).colorScheme.primary),
      onPickConfirm: (media, _) {
        for (final item in media) {
          reserve(item);
        }
      },
      onMediaProcessing: (media, progress, error) async {
        if (completed.contains(media.id)) return;
        // 兼容先到进度再到确认的系统回调，首次事件只预留一次，删除后不重新插入。
        reserve(media);
        final original = placeholders[media.id];
        if (original == null || (!error && progress < 1)) return;
        completed.add(media.id);
        if (error) {
          _publishPreparedMedia(
              original,
              original.copyWith(
                  status: RichContentAttachmentStatus.preparationFailed));
        } else {
          await completeMediaPreparation(original, media);
        }
      },
      onMediaProcessed: () {
        // 原生流程已结束但没有成功结果的元素转为失败，不能永久显示 loading。
        for (final entry in placeholders.entries) {
          if (completed.add(entry.key)) {
            _publishPreparedMedia(
                entry.value,
                entry.value.copyWith(
                    status: RichContentAttachmentStatus.preparationFailed));
          }
        }
      },
    );
  }

  /// 在任何本地耗时处理之前插入可整体删除的占位，尚无沙盒路径时也可预留位置。
  @visibleForTesting
  RichContentDraftAttachmentBlock? beginMediaPreparation(AlbumMedia media) {
    if (!mounted) return null;
    final isImage = media.mediaType == AlbumMediaType.image;
    return _insertAttachment(
        RichContentLocalAttachment(
          type: isImage
              ? RichContentAttachmentType.image
              : RichContentAttachmentType.file,
          localPath: media.mediaPath,
          fileName: media.mediaPath.isNotEmpty
              ? _fileName(media.mediaPath)
              : 'media_${media.id}',
          fileSize: media.fileSize,
          mimeType: isImage
              ? _mimeType(media.fileExtension, image: true)
              : _videoMimeType(media.fileExtension),
          durationMs: isImage ? null : math.max(0, media.duration),
        ),
        status: RichContentAttachmentStatus.preparing);
  }

  /// 兼容已经取得沙盒文件的入口，读取尺寸期间同样先展示占位，重复完成事件不再插入。
  @visibleForTesting
  Future<bool> insertProcessedMedia(
    AlbumMedia media, {
    Future<ImageSize?> Function(String path)? readSize,
  }) async {
    if (!mounted ||
        media.mediaPath.isEmpty ||
        !_insertedAlbumMediaIds.add(media.id)) {
      return false;
    }
    final original = beginMediaPreparation(media)!;
    return completeMediaPreparation(original, media, readSize: readSize);
  }

  /// 用处理后的本地媒体替换原占位，结果晚到时保留当前正文及删除操作。
  @visibleForTesting
  Future<bool> completeMediaPreparation(
      RichContentDraftAttachmentBlock original, AlbumMedia media,
      {Future<ImageSize?> Function(String path)? readSize}) async {
    try {
      final isImage = media.mediaType == AlbumMediaType.image;
      final previewPath = isImage ? media.mediaPath : media.videoThumbnailPath;
      if (media.mediaPath.isEmpty ||
          previewPath == null ||
          previewPath.isEmpty) {
        throw StateError('媒体预览不可用');
      }
      // 只在原生导出完成后读取实际预览尺寸；结果替换固定块 ID，不再移动光标或追加元素。
      final size = await (readSize ?? ImageSizeReader.read)(previewPath);
      if (size == null || size.width <= 0 || size.height <= 0) {
        throw StateError('媒体尺寸不可用');
      }
      _publishPreparedMedia(
          original,
          RichContentDraftAttachmentBlock(
            original.id,
            attachment: RichContentLocalAttachment(
              type: isImage
                  ? RichContentAttachmentType.image
                  : RichContentAttachmentType.file,
              localPath: media.mediaPath,
              fileName: _fileName(media.mediaPath),
              fileSize: media.fileSize,
              mimeType: isImage
                  ? _mimeType(media.fileExtension, image: true)
                  : _videoMimeType(media.fileExtension),
              width: size.width,
              height: size.height,
              thumbnailPath: isImage ? null : previewPath,
              durationMs: isImage ? null : math.max(0, media.duration),
            ),
          ));
      return true;
    } on Object {
      // 失败占位可继续删除，禁止把未处理的文件作为可发送媒体。
      _publishPreparedMedia(
          original,
          original.copyWith(
              status: RichContentAttachmentStatus.preparationFailed));
      return false;
    }
  }

  /// 编辑器不再存活时把迟到结果交给宿主，宿主按相同附件实例检查是否仍在当前草稿中。
  void _publishPreparedMedia(RichContentDraftAttachmentBlock original,
      RichContentDraftAttachmentBlock result) {
    final publish = widget.onMediaPrepared;
    if (publish != null) {
      publish(original, result);
    } else {
      applyPreparedMedia(original, result);
    }
  }

  /// 只更新仍在正文中的同一附件，避免处理或上传结果复活已删除的块。
  void applyPreparedMedia(RichContentDraftAttachmentBlock original,
      RichContentDraftAttachmentBlock result) {
    if (!mounted) return;
    if (identical(_inlineMedia[original.id]?.attachment, original.attachment)) {
      _setEditorState(() => _inlineMedia[original.id] = result);
      return;
    }
    // 非媒体文件在编辑器内仍使用独立卡片，也需要同步远端地址及上传状态。
    final index = _blocks.indexWhere(
      (block) =>
          block is _AttachmentEditorBlock &&
          block.id == original.id &&
          identical(block.block.attachment, original.attachment),
    );
    if (index != -1) {
      _setEditorState(() => _blocks[index] = _AttachmentEditorBlock(result));
    }
  }

  /// 选择文件并插入当前正文位置。
  Future<void> pickFiles() async {
    final files = await FilePicker.pickFiles(
      context: context,
      config: FilePickerConfig(maxCount: 9),
    );
    for (final file in files) {
      if (!mounted) return;
      _insertAttachment(
        RichContentLocalAttachment(
          type: RichContentAttachmentType.file,
          localPath: file.filePath,
          fileName: file.fileName,
          fileSize: file.fileSize,
          mimeType: _mimeType(file.extension),
        ),
      );
    }
  }

  /// 把附件插入当前光标位置，并用稳定块 ID 防止已删除附件被异步结果复活。
  RichContentDraftAttachmentBlock _insertAttachment(
      RichContentLocalAttachment attachment,
      {RichContentAttachmentStatus status =
          RichContentAttachmentStatus.pending}) {
    final active =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final selection = active.controller.selection.isValid
        ? active.controller.selection
        : TextSelection.collapsed(offset: active.controller.text.length);
    final before = active.controller.text.substring(0, selection.start);
    final after = active.controller.text.substring(selection.end);
    final attachmentBlock = RichContentDraftAttachmentBlock(
      _nextBlockId++,
      attachment: attachment,
      status: status,
    );
    // 图片和视频共用原子令牌、换行、选区替换和删除；旧文件草稿仍保留独立块。
    if (attachment.isInlineMedia) {
      final token = richContentAttachmentToken(attachmentBlock.id);
      final leadingBreak = before.isEmpty || before.endsWith('\n') ? '' : '\n';
      // 媒体独占一行；复用后文已有换行，光标落到下一行继续输入。
      final trailingBreak = after.startsWith('\n') ? '' : '\n';
      final inserted = '$leadingBreak$token$trailingBreak';
      _inlineMedia[attachmentBlock.id] = attachmentBlock;
      active.controller.value = TextEditingValue(
        text: '$before$inserted$after',
        selection: TextSelection.collapsed(
          offset: before.length + leadingBreak.length + token.length + 1,
        ),
      );
      active.focusNode.requestFocus();
    } else {
      final index = _blocks.indexOf(active);
      final trailing = _newTextBlock(after);
      trailing.controller.addListener(_refresh);
      trailing.focusNode.addListener(_refresh);
      active.controller.text = before;
      _setEditorState(() {
        _blocks.insert(index + 1, _AttachmentEditorBlock(attachmentBlock));
        _blocks.insert(index + 2, trailing);
        _activeTextBlockId = trailing.id;
      });
      trailing.focusNode.requestFocus();
    }
    return attachmentBlock;
  }

  void _removeAttachment(int id) {
    _setEditorState(() => _blocks.removeWhere((block) => block.id == id));
  }

  /// 显示文字格式工具条。
  void showFormattingToolbar() {
    _setEditorState(() => _showFormatting = true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final renderEmojis =
        _showEmojiPanel || (_keyboardPanel?.returningToSystem ?? false);
    final panel = Material(
      color: colors.bgColorOperate,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _buildTitle(colors),
          if (widget.quotePreview case final quote?) quote,
          Expanded(child: _buildBody(colors)),
          if (widget.showToolbar) ...[
            Divider(height: 1, color: colors.strokeColorModule),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: RichContentInputToolbar(
                switcherKey: const Key('rich_content_toolbar_switcher'),
                keyPrefix: 'rich_content_toolbar',
                showFormatting: _showFormatting,
                activeFormats: _activeFormats,
                canSend: canSend,
                enabled: !isTitleFocused,
                showKeyboard: _showEmojiPanel,
                emojiTooltip: _showEmojiPanel ? '显示键盘' : '表情',
                imageTooltip: '插入图片/视频',
                fileTooltip: '插入文件',
                sendTooltip: '发送富文本消息',
                onEmoji: toggleEmojiPanel,
                onMention: insertMention,
                onVideo: null,
                onImage: pickAlbumMedia,
                onFile: null,
                onShowFormatting: showFormattingToolbar,
                onCloseFormatting: closeFormattingToolbar,
                onToggleFormat: toggleFormat,
                onSend: send,
              ),
            ),
            // 表情面板只负责插入，发送由当前工具栏统一处理。
            if (renderEmojis)
              SizedBox(
                height: _keyboardPanel!.remainingHeight,
                child: ClipRect(
                    child: OverflowBox(
                  alignment: Alignment.topCenter,
                  minHeight: _keyboardPanel!.height,
                  maxHeight: _keyboardPanel!.height,
                  child: EmojiPicker(
                    onEmojiClick: (data) => insertEmoji(data['name'] as String),
                  ),
                )),
              ),
          ],
        ],
      ),
    );
    final editor = widget.showToolbar
        ? panel
        : TweenAnimationBuilder<double>(
            key: const Key('rich_content_editor_entrance'),
            tween: Tween(begin: 0, end: _isClosing ? 0 : 1),
            duration: widget.focusAfterEntrance
                ? _entranceBeforeKeyboard
                : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            onEnd: _isClosing ? _finishClose : _focusAfterEntrance,
            builder: (context, progress, child) {
              // 遮罩覆盖工具条上方全部区域，面板从下边界进入，确保共享工具条始终露出。
              return Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned.fill(
                    key: const Key('rich_content_editor_backdrop'),
                    child: Opacity(
                      key: const Key('rich_content_editor_backdrop_opacity'),
                      opacity: progress,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {},
                        child: ColoredBox(color: colors.bgColorMask),
                      ),
                    ),
                  ),
                  Positioned(
                    key: const Key('rich_content_editor_panel_position'),
                    top: 57,
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: FractionalTranslation(
                      translation: Offset(0, 1 - progress),
                      child: child,
                    ),
                  ),
                ],
              );
            },
            // 位移动画复用编辑器绘制结果，键盘焦点和选区仍由原组件持有。
            child: RepaintBoundary(
              child: AbsorbPointer(absorbing: _isClosing, child: panel),
            ),
          );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: widget.showToolbar
          ? Padding(
              padding: EdgeInsets.only(bottom: keyboardInset),
              child: SizedBox(
                height: MediaQuery.sizeOf(context).height - keyboardInset - 57,
                child: editor,
              ),
            )
          : editor,
    );
  }

  Widget _buildTitle(SemanticColorScheme colors) {
    return SizedBox(
      height: 54,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              identifier: 'tim.rich.title',
              // 标题与正文共用焦点交接机制，收起时都能保留系统键盘。
              child: ExtendedTextField(
                key: const Key('rich_content_title'),
                controller: _titleController,
                focusNode: _titleFocusNode,
                onTap: () {
                  if (_showEmojiPanel) {
                    _setEditorState(() => _showEmojiPanel = false);
                    _keyboardPanel!.showSystem(_titleFocusNode);
                  }
                },
                maxLines: 1,
                textInputAction: TextInputAction.next,
                onEditingComplete: () => _blocks
                    .whereType<_TextEditorBlock>()
                    .first
                    .focusNode
                    .requestFocus(),
                // 标题按可见字素截断，保留输入法的候选词合成过程。
                inputFormatters: [
                  FilteringTextInputFormatter.singleLineFormatter,
                  LengthLimitingTextInputFormatter(40,
                      maxLengthEnforcement:
                          MaxLengthEnforcement.truncateAfterCompositionEnds),
                  TextInputFormatter.withFunction((before, next) => _limitInput(
                      before,
                      next,
                      (title) => _buildDraft(title: title).byteCount)),
                ],
                style: TextStyle(
                  color: colors.textColorPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  hintText: '无标题',
                  hintStyle: TextStyle(color: colors.textColorTertiary),
                  border: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '收起富文本编辑器',
            onPressed: _close,
            icon: Icon(AppIcons.narrow, color: colors.textColorPrimary),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  Widget _buildBody(SemanticColorScheme colors) {
    return ListView.builder(
      key: const Key('rich_content_body'),
      padding: const EdgeInsets.fromLTRB(
        16,
        _editorBodyTopPadding,
        16,
        _editorBodyBottomPadding,
      ),
      itemCount: _blocks.length,
      itemBuilder: (context, index) {
        final block = _blocks[index];
        return switch (block) {
          _TextEditorBlock block => LayoutBuilder(
              builder: (context, constraints) {
                final style = TextStyle(
                  color: colors.textColorPrimary,
                  fontSize: 16,
                );
                final maxImageWidth = constraints.maxWidth;
                final defaultMinLines =
                    _blocks.length == 1 && index == 0 ? 5 : 1;
                return Semantics(
                  identifier: 'tim.rich.text.${block.id}',
                  child: ExtendedTextField(
                    key: Key('rich_content_text_${block.id}'),
                    controller: block.controller,
                    extendedContextMenuBuilder: (context, editor) =>
                        buildMessageClipboardMenu(
                      context,
                      editor,
                      () => _restoreCopiedMessage(block, editor: editor),
                    ),
                    onPlatformTextChanged: (before, submitted, applied) {
                      final preview = MessageClipboard.richPreviewSelection(
                          before, submitted, applied);
                      if (preview != null) {
                        unawaited(
                            _restoreCopiedMessage(block, preview: preview));
                      }
                    },
                    focusNode: block.focusNode,
                    keyboardMode: _showEmojiPanel
                        ? ExtendedKeyboardMode.custom
                        : _keyboardPanel?.returningToSystem == true
                            ? ExtendedKeyboardMode.returningToSystem
                            : ExtendedKeyboardMode.system,
                    inputFormatters: [
                      _formatInputFormatter,
                      TextInputFormatter.withFunction((before, next) =>
                          _limitInput(
                              before,
                              next,
                              (body) =>
                                  _buildDraft(editedId: block.id, body: body)
                                      .byteCount)),
                    ],
                    onTap: () => _activateTextBlock(block),
                    keyboardType: TextInputType.multiline,
                    minLines: defaultMinLines,
                    maxLines: null,
                    style: style,
                    // 图片需要参与真实行高，固定 strut 会把图片绘制到上一行之上。
                    strutStyle: StrutStyle.disabled,
                    cursorHeight: richContentAttachmentCursorHeight(
                      context: context,
                      controller: block.controller,
                      attachments: _inlineMedia,
                      maxImageWidth: maxImageWidth,
                      textStyle: style,
                    ),
                    // 正文只由外层列表滚动，避免图片撑高后内外滚动手势互相抢占。
                    scrollPhysics: const NeverScrollableScrollPhysics(),
                    decoration: InputDecoration(
                      hintText:
                          index == 0 ? '发送给 ${widget.conversationName}' : null,
                      hintStyle: TextStyle(color: colors.textColorTertiary),
                      border: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 6),
                    ),
                    specialTextSpanBuilder: RichContentAttachmentSpanBuilder(
                      videoPlayIcon: widget.videoPlayIcon,
                      imageLoadingPlaceholder: widget.imageLoadingPlaceholder,
                      videoLoadingPlaceholder: widget.videoLoadingPlaceholder,
                      attachments: _inlineMedia,
                      mentionRanges: block.controller.mentionEnds,
                      maxImageWidth: maxImageWidth,
                      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                      onTapUrl: (_) {},
                      colorScheme: colors,
                      mapMarkdownMarkers: true,
                    ),
                  ),
                );
              },
            ),
          _AttachmentEditorBlock block => _buildAttachment(block.block, colors),
        };
      },
    );
  }

  /// 展示旧文件草稿的名称和上传状态，图片和视频统一由行内预览处理。
  Widget _buildAttachment(
    RichContentDraftAttachmentBlock block,
    SemanticColorScheme colors,
  ) {
    final attachment = block.attachment;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Stack(
        children: [
          // 旧文件保留附件卡片，图片和视频不进入此布局。
          Container(
            constraints: const BoxConstraints(minHeight: 72),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.bgColorInput,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.insert_drive_file,
                  color: colors.textColorSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    attachment.fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.textColorPrimary),
                  ),
                ),
              ],
            ),
          ),
          // 删除按稳定块ID操作，迟到的上传结果找不到旧块时直接丢弃。
          Positioned(
            top: 0,
            right: 0,
            child: Semantics(
              identifier: 'tim.rich.remove_attachment.${block.id}',
              child: IconButton(
                tooltip: '删除附件',
                onPressed: () => _removeAttachment(block.id),
                icon: Icon(Icons.close, color: colors.textColorSecondary),
              ),
            ),
          ),
          Positioned(
            left: 10,
            bottom: 10,
            child: Text(
              _uploadStatusText(block.status),
              style: TextStyle(fontSize: 12, color: colors.textColorSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

sealed class _EditorBlock {
  final int id;
  const _EditorBlock(this.id);
}

/// 保存正文块的输入与光标状态，由编辑器统一注册监听并释放资源。
final class _TextEditorBlock extends _EditorBlock {
  /// 当前块的原文及选区，偏移包含隐藏的格式标签。
  final MentionTextEditingController controller;

  /// 当前块的输入焦点，用于切换共享工具条所对应的正文。
  final FocusNode focusNode;

  /// 上次原文与选区，用于区分光标移动和文字提交，并保护工具条的主动格式切换。
  TextEditingValue lastValue;
  _TextEditorBlock(super.id, this.controller, this.focusNode)
      : lastValue = controller.value;
}

final class _AttachmentEditorBlock extends _EditorBlock {
  final RichContentDraftAttachmentBlock block;
  _AttachmentEditorBlock(this.block) : super(block.id);
}

/// 把附件令牌渲染为可由 ExtendedTextField 整体选择和删除的元素。
final class RichContentAttachmentSpanBuilder
    extends ChatSpecialTextSpanBuilder {
  /// 在同一次扫描中查找媒体、表情和链接令牌。
  static RegExp? _attachmentTokenStartPattern;

  /// 保留宿主原有配置入口；编辑态统一使用右下角的视频字形。
  final ImageProvider? videoPlayIcon;

  /// 图片导出或首帧解码期间展示的宿主占位图。
  final ImageProvider? imageLoadingPlaceholder;

  /// 视频导出或首帧封面解码期间展示的宿主占位图。
  final ImageProvider? videoLoadingPlaceholder;

  /// 按稳定 ID 索引的附件草稿块。
  final Map<int, RichContentDraftAttachmentBlock> attachments;

  /// 图片及视频封面在当前输入区可使用的最大宽度。
  final double maxImageWidth;

  /// 当前屏幕的物理像素倍率，必须为正数；按显示尺寸计算媒体解码上限。
  final double devicePixelRatio;

  /// 本次构建中有效媒体令牌的结束偏移，用于合并连续媒体的上下间隔。
  Set<int> _mediaEnds = {};

  RichContentAttachmentSpanBuilder({
    this.videoPlayIcon,
    this.imageLoadingPlaceholder,
    this.videoLoadingPlaceholder,
    required this.attachments,
    required this.maxImageWidth,
    this.devicePixelRatio = 1,
    required super.onTapUrl,
    required super.colorScheme,
    required super.mapMarkdownMarkers,
    super.mentionRanges,
  }) : assert(devicePixelRatio > 0);

  @override
  RegExp get tokenStartPattern => _attachmentTokenStartPattern ??= RegExp(
        '${super.tokenStartPattern.pattern}|$richContentAttachmentTokenStart',
      );

  /// 媒体行只使用封面和间隔决定高度，文字行保留主题行距及原文偏移。
  @override
  TextSpan build(
    String data, {
    TextStyle? textStyle,
    SpecialTextGestureTapCallback? onTap,
  }) {
    // 相邻媒体共用一份 8px 间隔，避免上下边距叠加成 16px。
    _mediaEnds = attachments.isEmpty
        ? const {}
        : {
            for (final match
                in richContentAttachmentTokenPattern.allMatches(data))
              if (attachments[int.parse(match.group(1)!)]
                      ?.attachment
                      .isInlineMedia ==
                  true)
                match.end,
          };
    final source = super.build(data, textStyle: textStyle, onTap: onTap);
    if (_mediaEnds.isEmpty) return source;
    final children = <InlineSpan>[];
    var afterMedia = false;
    for (final span in source.children ?? const <InlineSpan>[]) {
      final isMedia =
          span is ExtendedWidgetSpan && _mediaEnds.contains(span.textRange.end);
      // 媒体行的高度由封面及边距决定，不叠加主题的文字行距。
      if (isMedia) {
        children
            .add(TextSpan(style: const TextStyle(height: 1), children: [span]));
      } else if (afterMedia &&
          span is TextSpan &&
          span.children == null &&
          (span.text?.startsWith('\n') ?? false)) {
        children.add(const TextSpan(text: '\n', style: TextStyle(height: 1)));
        if (span.text!.length > 1) {
          children.add(TextSpan(
              text: span.text!.substring(1),
              style: span.style ?? source.style));
        }
      } else {
        children.add(TextSpan(style: source.style, children: [span]));
      }
      afterMedia = isMedia;
    }
    // 段落末尾只有换行时，引擎会把上一媒体行高再计入空行；用无原文的字形恢复正常文字行高。
    if (data.endsWith('\n')) {
      children.add(SpecialTextSpan(
        text: '\u200B',
        actualText: '',
        start: data.length,
        deleteAll: false,
        style: source.style,
      ));
    }
    return TextSpan(
        style: (source.style ?? const TextStyle()).copyWith(height: 1),
        children: children);
  }

  @override
  SpecialText? createSpecialText(
    String flag, {
    TextStyle? textStyle,
    SpecialTextGestureTapCallback? onTap,
    int? index,
  }) {
    if (isStart(flag, richContentAttachmentTokenStart)) {
      return _EditorAttachmentText(
        attachments: attachments,
        imageLoadingPlaceholder: imageLoadingPlaceholder,
        videoLoadingPlaceholder: videoLoadingPlaceholder,
        maxImageWidth: maxImageWidth,
        devicePixelRatio: devicePixelRatio,
        start: index!,
        margin: EdgeInsets.only(
          top: _mediaEnds.contains(index - 1) ? 0 : _editorImageVerticalMargin,
          bottom: _editorImageVerticalMargin,
        ),
        textStyle: textStyle,
      );
    }
    return super.createSpecialText(
      flag,
      textStyle: textStyle,
      onTap: onTap,
      index: index,
    );
  }
}

/// 将附件令牌转换成单个可编辑元素，actualText 保持控制器偏移可逆。
final class _EditorAttachmentText extends SpecialText {
  /// 按稳定块 ID 查找草稿，未知令牌保留原文以免误删内容。
  final Map<int, RichContentDraftAttachmentBlock> attachments;

  /// 当前输入区可用宽度，最终媒体仍受 120×160 上限约束。
  final double maxImageWidth;

  /// 将逻辑展示尺寸换算为解码所需的物理像素，避免缓存整张原图。
  final double devicePixelRatio;

  /// 令牌在控制器原文中的起始偏移，用于原子选择和删除。
  final int start;

  /// 连续媒体的上边距已合并；与正文相邻的两侧各保留 8px。
  final EdgeInsets margin;

  /// 图片处理及解码期间展示的占位图，和外层加载状态共用。
  final ImageProvider? imageLoadingPlaceholder;

  /// 视频处理及封面解码期间展示的占位图，和外层加载状态共用。
  final ImageProvider? videoLoadingPlaceholder;

  _EditorAttachmentText({
    required this.attachments,
    this.imageLoadingPlaceholder,
    this.videoLoadingPlaceholder,
    required this.maxImageWidth,
    required this.devicePixelRatio,
    required this.start,
    required this.margin,
    required TextStyle? textStyle,
  }) : super(
          richContentAttachmentTokenStart,
          richContentAttachmentTokenEnd,
          textStyle,
        );

  @override
  InlineSpan finishText() {
    final id = int.tryParse(getContent());
    final block = id == null ? null : attachments[id];
    if (block == null) return TextSpan(text: toString(), style: textStyle);
    final attachment = block.attachment;
    if (!attachment.isInlineMedia) {
      return SpecialTextSpan(
        text: attachment.fileName,
        actualText: toString(),
        start: start,
        deleteAll: true,
        style: textStyle,
      );
    }
    final size = richContentEditorImageSize(
      attachment,
      maxImageWidth,
    );
    final loadingPlaceholder =
        attachment.isVideo ? videoLoadingPlaceholder : imageLoadingPlaceholder;
    // 未完成本地处理时不读取原文件，宿主占位与真实媒体共用原子令牌及整体删除行为。
    if (block.status == RichContentAttachmentStatus.preparing ||
        block.status == RichContentAttachmentStatus.preparationFailed) {
      final loading = block.status == RichContentAttachmentStatus.preparing;
      return ExtendedWidgetSpan(
        actualText: toString(),
        start: start,
        deleteAll: true,
        alignment: PlaceholderAlignment.bottom,
        child: Padding(
          padding: margin,
          child: Builder(
              builder: (context) => Semantics(
                    identifier:
                        'tim.rich_content.media_${loading ? 'loading' : 'failed'}.$id',
                    container: true,
                    label: loading ? '媒体加载中' : '媒体加载失败，请删除后重新选择',
                    child: IgnorePointer(
                        child: Container(
                      width: size.width,
                      height: size.height,
                      decoration: BoxDecoration(
                        color: context.appColors.scrim.withAlpha(255),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      alignment: Alignment.center,
                      child: loading
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: ChatMediaPlaceholder(
                                  image: loadingPlaceholder, showLoading: true))
                          : Icon(Icons.broken_image_outlined,
                              color: context.appColors.onScrim, size: 20),
                    )),
                  )),
        ),
      );
    }
    final path = attachment.thumbnailPath;
    final ImageProvider? original = attachment.isVideo
        ? path != null && path.isNotEmpty
            ? FileImage(File(path))
            : block.thumbnailUrl != null
                ? NetworkImage(block.thumbnailUrl!)
                : null
        : attachment.localPath.isNotEmpty || block.remoteUrl == null
            ? FileImage(File(attachment.localPath))
            : NetworkImage(block.remoteUrl!);
    // 解码按展示物理像素的 1.5 倍保留清晰度；fit 保留原比例且不放大小图。
    final image = original == null
        ? null
        : ResizeImage(
            original,
            width: math.max(
                1,
                (size.width * devicePixelRatio * _editorMediaDecodeScale)
                    .ceil()),
            height: math.max(
                1,
                (size.height * devicePixelRatio * _editorMediaDecodeScale)
                    .ceil()),
            policy: ResizeImagePolicy.fit,
          );
    if (attachment.isVideo) {
      return ExtendedWidgetSpan(
        actualText: toString(),
        start: start,
        deleteAll: true,
        alignment: PlaceholderAlignment.bottom,
        child: Padding(
          key: Key('rich_content_inline_video_$id'),
          padding: margin,
          child: RichContentVideoPreview(
            image: image,
            loadingPlaceholder: videoLoadingPlaceholder,
            size: size,
            isEditing: true,
            durationMs: attachment.durationMs,
          ),
        ),
      );
    }
    return ImageSpan(
      image!,
      key: Key('rich_content_inline_image_$id'),
      imageWidth: size.width,
      imageHeight: size.height,
      actualText: toString(),
      start: start,
      alignment: PlaceholderAlignment.bottom,
      fit: BoxFit.contain,
      frameBuilder: (_, child, frame, synchronous) => ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: synchronous || frame != null
            ? child
            : SizedBox(
                width: size.width,
                height: size.height,
                child: ChatMediaPlaceholder(
                  image: imageLoadingPlaceholder,
                  showLoading: imageLoadingPlaceholder == null,
                )),
      ),
      margin: margin,
    );
  }
}

/// 在 120×160 及正文可用宽度内等比缩小媒体，小图保持原尺寸。
Size richContentEditorImageSize(
  RichContentLocalAttachment attachment,
  double maxWidth,
) {
  final widthLimit = math.min(maxWidth, 120.0);
  final sourceWidth = attachment.width ?? 0;
  final sourceHeight = attachment.height ?? 0;
  if (sourceWidth <= 0 || sourceHeight <= 0) {
    // 旧远端草稿可能缺少尺寸，在读取前用不超限的方形占位。
    return Size.square(widthLimit);
  }
  final scale =
      math.min(1.0, math.min(widthLimit / sourceWidth, 160.0 / sourceHeight));
  return Size(sourceWidth * scale, sourceHeight * scale);
}

String _fileName(String path) => path.split(Platform.pathSeparator).last;

/// 视频媒体类型已由相册确认，扩展名只决定 MIME 子类型，不改变附件业务类型。
String _videoMimeType(String extension) =>
    switch (extension.toLowerCase().replaceFirst('.', '')) {
      'mov' => 'video/quicktime',
      'm4v' => 'video/x-m4v',
      'avi' => 'video/x-msvideo',
      'mkv' => 'video/x-matroska',
      '3gp' => 'video/3gpp',
      '' => 'video/*',
      final value => 'video/$value',
    };

String _mimeType(String extension, {bool image = false}) {
  final normalized = extension.toLowerCase().replaceFirst('.', '');
  if (image) return 'image/${normalized == 'jpg' ? 'jpeg' : normalized}';
  return switch (normalized) {
    'pdf' => 'application/pdf',
    'txt' => 'text/plain',
    'doc' => 'application/msword',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls' => 'application/vnd.ms-excel',
    'xlsx' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    _ => 'application/octet-stream',
  };
}

String _uploadStatusText(RichContentAttachmentStatus status) {
  return switch (status) {
    RichContentAttachmentStatus.pending => '等待上传',
    RichContentAttachmentStatus.uploading => '上传中',
    RichContentAttachmentStatus.uploaded => '已上传',
    RichContentAttachmentStatus.failed => '上传失败',
    RichContentAttachmentStatus.preparing => '加载中',
    RichContentAttachmentStatus.preparationFailed => '加载失败，请删除后重新选择',
  };
}
