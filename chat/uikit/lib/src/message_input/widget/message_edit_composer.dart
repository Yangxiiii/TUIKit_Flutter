import 'dart:ui';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    show SemanticColorScheme;
import '../../emoji_picker/emoji_picker.dart';
import '../../third_party/extended_text_field/extended_text_field.dart';
import '../input_keyboard_panel.dart';
import '../chat_media_sender.dart';
import '../message_input.dart';
import '../rich_message_edit.dart';
import '../../message_list/utils/rich_content_message.dart';
import '../mention/mention_text_editing_controller.dart';
import '../mention/message_mentions.dart';
import '../rich_content_draft.dart';
import '../rich_content_selection_format.dart';
import '../src/chat_special_text_span_builder.dart';

/// 原地编辑文字或图文的独立输入区；普通草稿保持挂载，取消及失败不会清空草稿。
class MessageEditComposer extends StatefulWidget {
  const MessageEditComposer(
      {super.key,
      required this.text,
      this.richData,
      this.conversationID = '',
      this.config = const ChatMessageInputConfig(),
      this.fileIconBuilder,
      this.cloudCustomData,
      required this.onCancel,
      required this.onSave,
      required this.onBounds});

  /// SDK查询取得的最新原文，仅在本次编辑开始时回填。
  final String text;

  /// 非空时使用图文协议，确认后仍只修改原自定义消息。
  final String? richData;

  /// 用于剪贴板的会话隔离，不参与普通聊天草稿读写。
  final String conversationID;

  /// 沿用聊天页的媒体选择、预览与附件上传配置。
  final ChatMessageInputConfig config;

  /// 与原聊天文件卡片共用的类型图标。
  final ChatFileIconBuilder? fileIconBuilder;

  /// 与原文同一次查询返回的云端扩展，仅恢复通过正文校验的提及。
  final String? cloudCustomData;

  /// 取消后由聊天页恢复普通输入模式，不调用SDK。
  final VoidCallback onCancel;

  /// 文字原文或图文序列化结果与最终提及一并保存，失败时保留当前输入。
  final Future<String?> Function(
      String text, List<Map<String, Object>> mentions) onSave;

  /// 整个编辑区域的实测边界，包含展开或表情面板时增加的高度。
  final ValueChanged<Rect> onBounds;

  @override
  State<MessageEditComposer> createState() => _MessageEditComposerState();
}

/// 管理本次编辑的输入连接与可见面板，保存忙碌态仅限制当前组件的提交交互。
class _MessageEditComposerState extends State<MessageEditComposer> {
  /// 原图文只在首次挂载时回填，消息列表刷新不能覆盖已经输入的内容。
  late final _initialDraft = RichContentDraft.fromMessage(
      RichContentMessage.tryParse(widget.richData)!,
      cloudCustomData: widget.cloudCustomData);

  /// 上传结果只属于本次编辑，失败可继续确认，无需再次上传已有附件。
  final _uploads = RichMessageEditUploads();

  /// 编辑区仅恢复原消息已有的提及，手动输入的 @ 按普通文本保存。
  final _text = MentionTextEditingController();

  /// 当前光标的后续输入样式，与普通输入框共用标记规则。
  final Set<String> _activeFormats = {};
  late final _formatter =
      activeMarkdownFormatInputFormatter(() => _activeFormats);

  /// 区分光标移动和输入法提交，后者不能覆盖用户主动选择的样式。
  late TextEditingValue _previous;

  final FocusNode _focus = FocusNode();
  final GlobalKey _bounds = GlobalKey();

  /// 本次编辑独占键盘占位与过渡请求，不借用仍挂载的普通输入框状态。
  InputKeyboardPanel? _keyboardPanel;

  /// 原消息保存期间冻结正文与工具栏，避免重复提交。
  bool _saving = false;

  /// 表情面板与系统键盘互斥。
  bool _emojis = false;

  /// 仅改变本次编辑框的可见行数。
  bool _expanded = false;

  /// 工具栏关闭后不再给后续输入套用格式。
  bool _formats = false;

  @override
  void initState() {
    super.initState();
    if (widget.richData != null) return;
    _text
      ..text = widget.text
      ..selection = TextSelection.collapsed(offset: widget.text.length);
    for (final mention in MessageMentions.readCloudData(
        widget.cloudCustomData, widget.text, 0)) {
      _text.addMention(mention);
    }
    _previous = _text.value;
    _text.addListener(_syncSelection);
    _focus.addListener(_onFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focus.requestFocus();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.richData != null) return;
    _keyboardPanel ??= InputKeyboardPanel(
        view: View.of(context),
        onChanged: () {
          if (mounted) setState(() {});
        });
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    _keyboardPanel?.dispose();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 系统隐藏键盘时可能断开输入连接，表情和切回阶段都要保留正文选区。
  ExtendedKeyboardMode get _keyboardMode => _emojis
      ? ExtendedKeyboardMode.custom
      : _keyboardPanel!.returningToSystem
          ? ExtendedKeyboardMode.returningToSystem
          : ExtendedKeyboardMode.system;

  /// 点击列表等真正失焦时清除占位，并撤销尚未送达的键盘请求。
  void _onFocusChanged() {
    if (_focus.hasFocus) return;
    final panel = _keyboardPanel!;
    final wasVisible = panel.hasReservedSpace;
    panel.clear();
    if (wasVisible) setState(() => _emojis = false);
  }

  /// 切换面板时保留焦点，点正文与点键盘图标共用系统输入连接的恢复逻辑。
  void _showEmojiPanel(bool show) {
    if (_saving || show == _emojis) return;
    final panel = _keyboardPanel!;
    setState(() => _emojis = show);
    if (show) {
      // 系统键盘升起途中反向切换，沿用上次完整高度，避免面板缩到动画中间值。
      panel.showEmoji(_focus,
          previousHeight: panel.returningToSystem ? panel.height : null);
    } else {
      panel.showSystem(_focus);
    }
  }

  /// 选区移动或退格时同步按钮，正文变化时同时刷新提及高亮和保存状态。
  void _syncSelection() {
    final value = _text.value;
    final sync = shouldSyncRichContentSelectionFormats(_previous, value);
    final changed = _previous.text != value.text;
    _previous = value;
    if (sync) {
      _activeFormats
        ..clear()
        ..addAll(
            richContentSelectionFormats(value, mentionEnds: _text.mentionEnds));
    }
    if (changed || sync) setState(() {});
  }

  /// 选区直接套用或撤销格式，只有光标时切换后续输入样式。
  void _toggleFormat(String marker) {
    final value = _text.value;
    if (value.selection.isValid && !value.selection.isCollapsed) {
      // 标记会改变底层偏移，正文与成员位置必须一起更新。
      final result = toggleSelectedMarkdownFormat(value, marker,
          mentionEnds: _text.mentionEnds);
      _text.applySelectionFormat(result.value, result.mentionOffsets);
      _activeFormats
        ..clear()
        ..addAll(richContentSelectionFormats(result.value,
            mentionEnds: _text.mentionEnds));
    } else {
      // 离开已闭合标记后再切换，避免新光标反过来覆盖所选样式。
      _previous = exitActiveMarkdownFormats(value, _activeFormats);
      _text.value = _previous;
      if (!_activeFormats.remove(marker)) _activeFormats.add(marker);
    }
    setState(() {});
    _focus.requestFocus();
  }

  /// 关闭工具栏时结束连续格式，已套用的正文不变。
  void _toggleToolbar() {
    if (_formats) {
      _text.value = exitActiveMarkdownFormats(_text.value, _activeFormats);
      _activeFormats.clear();
    }
    setState(() => _formats = !_formats);
  }

  /// 插入普通文本或TUIKit表情令牌，保持选区和正文偏移一致。
  void _insert(String value) {
    final selection = _text.selection;
    final start = selection.isValid ? selection.start : _text.text.length;
    final end = selection.isValid ? selection.end : start;
    _text.value = TextEditingValue(
      text: _text.text.replaceRange(start, end, value),
      selection: TextSelection.collapsed(offset: start + value.length),
    );
  }

  /// 忙碌态只限制当前编辑器交互，真正的重复请求合并由宿主统一保存入口负责。
  Future<void> _save() async {
    if (_saving || _text.text.trim().isEmpty) {
      return;
    }
    setState(() => _saving = true);
    try {
      // 编辑对象只有一个文本块，按最终 Markdown 原文校验并编码 UTF-16 位置。
      final mentions = MessageMentions.encode(_text.text, _text.mentionList, 0);
      await widget.onSave(_text.text, mentions);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  /// 图文使用同一确认入口。先补齐本地附件，再提交原消息，失败时保留编辑器和选区。
  Future<void> _saveRich(RichContentDraft draft) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      // 切换会话、撤回或取消后，迟到的上传回调不能提交给新的编辑目标。
      final ready = await _uploads.prepare(
          draft, widget.config.richContentAttachmentUploader, checkCurrent: () {
        if (!mounted) throw StateError('本次编辑已结束');
      });
      if (!mounted) return;
      final content = ready.toMessage();
      if (content == null) {
        AppToast.show('编辑内容超出最大长度', context: context);
        return;
      }
      // 旧客户端的空白和可选字段可能不同，未编辑时使用原始载荷，不消耗编辑次数。
      final data = draft.hasSameContentAs(_initialDraft)
          ? widget.richData!
          : content.toCustomData(preserveLegacyDimensions: true);
      await widget.onSave(data, ready.messageMentions);
    } on Object {
      if (mounted) AppToast.show('保存失败，请稍后重试', context: context);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 两种编辑框共用固定宽度的取消和确认按钮，不显示普通发送入口。
  Widget _editActions(VoidCallback? save) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        _button('editCancel', AppIcons.close, _saving ? null : widget.onCancel,
            cancel: true, label: '取消编辑'),
        const SizedBox(width: 12),
        _button('editSave', AppIcons.check, _saving ? null : save,
            filled: true, label: '保存编辑'),
      ]);

  /// 为编辑工具、取消和确认提供稳定语义标识，禁用态不触发业务回调。
  Widget _button(String id, IconData icon, VoidCallback? action,
      {bool filled = false,
      bool cancel = false,
      bool? selected,
      String? label}) {
    final colors = context.appColors;
    return Semantics(
        identifier: 'tim.message.$id',
        label: label,
        button: true,
        enabled: action != null,
        selected: selected,
        child: SizedBox(
            width: filled || cancel ? 40 : 50,
            height: 32,
            child: Material(
                color: filled
                    ? colors.primary
                    : cancel
                        ? colors.outline
                        : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                child: InkWell(
                    onTap: action,
                    borderRadius: BorderRadius.circular(8),
                    child: Center(
                        child: Icon(icon,
                            size: 24,
                            color: filled
                                ? colors.onPrimary
                                : cancel
                                    ? colors.textSecondary
                                    : selected == true
                                        ? colors.primary
                                        : colors.textPrimary))))));
  }

  /// 输入行独立测量换行高度，展开仅改变本次编辑视图。
  Widget _buildInputRow() {
    final colors = context.appColors;
    return Padding(
        padding: const EdgeInsets.all(8),
        child: Stack(children: [
          // 展开入口覆盖输入区右上角，正文右侧预留空间，避免文字被遮挡。
          Semantics(
              identifier: 'tim.message.editInput',
              child: ExtendedTextField(
                controller: _text,
                inputFormatters: [_formatter],
                focusNode: _focus,
                keyboardMode: _keyboardMode,
                onTap: () => _showEmojiPanel(false),
                readOnly: _saving,
                minLines: _expanded ? 6 : 1,
                maxLines: _expanded ? 10 : 6,
                style: TextStyle(
                    fontSize: 16, height: 1.5, color: colors.textPrimary),
                specialTextSpanBuilder: ChatSpecialTextSpanBuilder(
                    onTapUrl: (_) {},
                    mapMarkdownMarkers: true,
                    mentionRanges: _text.mentionEnds,
                    colorScheme: SemanticColorScheme.of(context)),
                decoration: InputDecoration(
                    filled: true,
                    isDense: true,
                    fillColor: colors.surface,
                    contentPadding: const EdgeInsets.fromLTRB(12, 10, 40, 10),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide.none)),
              )),
          Positioned(
            top: 8,
            right: 8,
            child: Semantics(
                identifier: 'tim.message.editExpand',
                button: true,
                child: GestureDetector(
                    onTap: () => setState(() => _expanded = !_expanded),
                    child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                            _expanded ? AppIcons.narrow : AppIcons.expand,
                            size: 20,
                            color: colors.textSecondary)))),
          ),
        ]));
  }

  /// 工具栏保持普通发送入口隐藏，取消与确认固定在右侧。
  Widget _buildToolbar(bool canSave) => SizedBox(
      height: 44,
      child: Padding(
          padding: const EdgeInsets.only(right: 10),
          child: Row(children: [
            _button(
                'editEmoji',
                _emojis ? AppIcons.inputKeyboard : AppIcons.emoji,
                _saving ? null : () => _showEmojiPanel(!_emojis),
                label: _emojis ? '显示键盘' : '表情'),
            _button(
                'editFormat', AppIcons.format, _saving ? null : _toggleToolbar),
            const Spacer(),
            _editActions(canSave ? _save : null),
          ])));

  /// 聊天页已避让系统键盘，只在剩余高度内显示完整布局的表情面板。
  Widget _buildEmojiPanel() {
    final panel = _keyboardPanel!;
    return SizedBox(
      height: panel.remainingHeight,
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: panel.height,
          maxHeight: panel.height,
          // 切回键盘时面板仅作过渡，保存期间也不接受新点击。
          child: IgnorePointer(
            ignoring: !_emojis || _saving,
            child: EmojiPicker(onEmojiClick: (data) {
              // 多指操作时，已开始的手势可能晚于保存或切换完成。
              if (!_emojis || _saving) return;
              final value = data['name'];
              if (value is String) _insert(value);
            }),
          ),
        ),
      ),
    );
  }

  /// 输入区高度变化后按实际边界避让原气泡，兼容多行附件和表情面板。
  void _reportBounds() {
    // 键盘、表情和展开高度均以布局后的屏幕边界通知列表，不能用固定高度猜测。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final box = _bounds.currentContext?.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        widget.onBounds(box.localToGlobal(Offset.zero) & box.size);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    _reportBounds();
    if (widget.richData != null) {
      // 保留原底部编辑区和取消、确认动作，正文与展开面板由聊天输入组件统一管理。
      return NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          _reportBounds();
          return false;
        },
        child: SizeChangedLayoutNotifier(
          key: _bounds,
          child: MessageInput(
            conversationID: widget.conversationID,
            // 只开放草稿内工具，禁止通过表情包、通话或更多面板发送另一条消息。
            config: ChatMessageInputConfig(
              enableMention: false,
              isShowAudioRecorder: false,
              isShowMore: false,
              isShowAlbum: widget.config.isShowAlbum,
              isShowFile: false,
              videoPlayIcon: widget.config.videoPlayIcon,
              imageLoadingPlaceholder: widget.config.imageLoadingPlaceholder,
              videoLoadingPlaceholder: widget.config.videoLoadingPlaceholder,
              richContentAttachmentUploader:
                  widget.config.richContentAttachmentUploader,
            ),
            fileIconBuilder: widget.fileIconBuilder,
            placeholder: '编辑消息',
            edit: (
              draft: _initialDraft,
              save: _saveRich,
              actions: _editActions,
              saving: _saving
            ),
          ),
        ),
      );
    }
    final colors = context.appColors;
    final canSave = !_saving && _text.text.trim().isNotEmpty;
    // 工具栏与表情属于编辑区，鼠标或触笔点击也应保留正文焦点。
    return TextFieldTapRegion(
        child: ClipRect(
            child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 40, sigmaY: 40),
                child: Material(
                    key: _bounds,
                    color: colors.chatInputBackground.withValues(alpha: 0.85),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      _buildInputRow(),
                      _buildToolbar(canSave),
                      // 格式与表情只展开当前编辑视图，不改动普通输入区的面板状态。
                      if (_formats)
                        SizedBox(
                            height: 44,
                            child: Row(children: [
                              for (final format in [
                                ('editBold', AppIcons.bold, '**'),
                                ('editItalic', AppIcons.tilt, '*'),
                                ('editUnderline', AppIcons.underline, '~'),
                                ('editStrike', AppIcons.strikethrough, '~~'),
                              ])
                                _button(
                                    format.$1,
                                    format.$2,
                                    _saving
                                        ? null
                                        : () => _toggleFormat(format.$3),
                                    selected:
                                        _activeFormats.contains(format.$3)),
                            ])),
                      if (_emojis || _keyboardPanel!.returningToSystem)
                        _buildEmojiPanel(),
                    ])))));
  }
}
