import 'dart:async';
import 'dart:math' as math;
import 'package:app_core/app_core.dart';
import 'package:app_ui/app_ui.dart'
    show AppIcons, AppColorBuildContext, AppColorScheme;

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:tencent_chat_uikit/src/audio_player/audio_player.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_status_mixin.dart';
import '../../utils/asr_display_manager.dart';
import '../../utils/voice_message_media.dart';
import '../message_actions_scope.dart';

/// 聊天和合并记录共用语音气泡，播放状态由共享播放器协调。
class SoundMessageWidget extends StatefulWidget {
  /// 腾讯消息模型，音频时长按秒读取，ASR沿用SDK缓存。
  final MessageInfo message;

  /// 己方语音不展示未播放红点及接收方转换提示。
  final bool isSelf;

  /// 宿主固定气泡位置时指定左右侧。未指定时跟随消息列表布局，不改变收发身份。
  final bool? isRightAligned;

  /// 宿主消息行可用逻辑宽度，供旧气泡与大字体布局约束。
  final double maxWidth;

  /// 播放操作前通知宿主收起输入等临时界面。
  final VoidCallback? onTap;

  /// 沿用气泡统一菜单入口。
  final VoidCallback? onLongPress;

  /// 当前会话的SDK列表，作为同消息异步请求的作用域。
  final MessageListStore? messageListStore;

  /// 表情回应跟随语音气泡，播放和转写状态仍由各自的入口处理。
  final Widget? reactionBar;

  /// 只标记主气泡边界，不能包含识别附件以免回执和菜单锚点偏移。
  final GlobalKey? bubbleKey;

  /// 沿用宿主的回执、时间与合并转发展示配置。
  final MessageListConfigProtocol config;

  /// 当前聊天窗口的会话标识，用于识别在线和离线语音所属的聊天类型。
  final String? conversationID;

  /// 与文字附件和消息菜单共用状态，避免重复维护转换及过期事实。
  final AsrDisplayManager? asrDisplayManager;

  /// 点击转换时交给气泡统一动作入口，不在展示组件另起识别请求。
  final VoidCallback? onConvertToText;

  /// 合并记录复用主气泡，未播放红点和识别入口属于实时聊天。
  final bool isInMergedDetailView;

  /// 可选的语音气泡底色；未提供时沿用收发方向的主题色。
  final Color? bubbleColor;

  const SoundMessageWidget({
    super.key,
    required this.message,
    required this.isSelf,
    this.isRightAligned,
    required this.maxWidth,
    required this.config,
    this.onTap,
    this.onLongPress,
    this.messageListStore,
    this.bubbleKey,
    this.reactionBar,
    this.isInMergedDetailView = false,
    this.bubbleColor,
    this.conversationID,
    this.asrDisplayManager,
    this.onConvertToText,
  });

  @override
  State<SoundMessageWidget> createState() => _SoundMessageWidgetState();
}

/// 下载只驱动局部忙碌态，播放与暂停位置由AudioPlayer保持唯一事实来源。
class _SoundMessageWidgetState extends State<SoundMessageWidget>
    with MessageStatusMixin, WidgetsBindingObserver {
  /// 记录中最后点选的播放器，切换时让旧下载失效，原生播放仍由 AudioPlayer 串行调度。
  static AudioPlayer? _selectedRecordPlayer;

  /// 当前气泡独占的播放位置和事件监听，销毁时只释放自己的音源。
  late final AudioPlayer _audioPlayer;
  final _fallbackGuard = ActionGuard();

  /// 仅驱动加载图标，实际重复操作由ActionGuard保护。
  bool _isDownloading = false;

  /// 仅供无列表管理器的独立气泡使用，有管理器时不维护第二份状态。
  bool _localPlayed = false;

  /// 独立气泡没有列表管理器时保留已确认的资源过期状态。
  bool _localExpired = false;
  bool get _isC2C =>
      widget.conversationID?.startsWith('c2c_') == true ||
      widget.message.conversationType == ConversationType.c2c;

  /// 合并记录即使缺少原会话类型，也采用聊天窗口的主气泡。
  bool get _usesChatVoiceBubble =>
      widget.isInMergedDetailView ||
      _isC2C ||
      widget.conversationID?.startsWith('group_') == true ||
      widget.message.conversationType == ConversationType.group;

  bool get _isPlaying => _audioPlayer.isPlaying;

  /// 与消息行的对齐规则一致，只有双侧布局才按发送者决定声波和时长的顺序。
  bool get _isRightAligned =>
      widget.isRightAligned ??
      switch (widget.config.alignment) {
        AppBuilder.MESSAGE_ALIGNMENT_LEFT => false,
        AppBuilder.MESSAGE_ALIGNMENT_RIGHT => true,
        _ => widget.isSelf,
      };

  Duration get _currentPosition =>
      Duration(milliseconds: _audioPlayer.getCurrentPosition());

  /// 合并记录使用自己的音源，原会话中同 ID 资源的过期状态不适用。
  bool get _expired =>
      !widget.isInMergedDetailView &&
      (widget.asrDisplayManager?.isExpired(widget.message.msgID) ??
          _localExpired);
  bool get _played =>
      widget.asrDisplayManager?.wasPlayed(widget.message.msgID) ?? _localPlayed;
  ActionGuard get _guard =>
      MessageActionsScope.maybeOf(context)?.actionGuard ?? _fallbackGuard;

  /// 包内子消息可能没有 ID 或与原会话重复，每个记录气泡单独防重。
  Object get _requestScope => widget.isInMergedDetailView
      ? this
      : widget.asrDisplayManager ?? widget.messageListStore ?? this;

  /// 切换记录或进入后台后，迟到的下载不能抢回播放或弹出错误。
  bool get _isSelected =>
      !widget.isInMergedDetailView ||
      identical(_selectedRecordPlayer, _audioPlayer);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.asrDisplayManager?.addListener(_refreshVoiceState);
    _audioPlayer =
        AudioPlayer.createInstance().setListener(_AudioPlayerListenerImpl(
      refresh: () {
        if (mounted) setState(() {});
      },
      started: () {
        if (mounted && !widget.isSelf) _markPlayed();
      },
      failure: (_) {
        if (mounted && _isSelected) {
          setState(() {});
          Toast.error(context, '语音播放失败，请重试');
        }
      },
    ));
    // 只从在线聊天的本地消息恢复未播放红点，记录页没有这项状态。
    if (!widget.isInMergedDetailView &&
        _usesChatVoiceBubble &&
        !widget.isSelf &&
        LoginStore.shared.loginState.loginStatus == LoginStatus.logined) {
      final id = widget.message.msgID;
      unawaited(VoiceMessageMedia(widget.message).wasPlayed().then((played) {
        if (mounted && played && widget.message.msgID == id) {
          if (widget.asrDisplayManager case final AsrDisplayManager manager) {
            manager.markPlayed(id);
          } else {
            setState(() => _localPlayed = true);
          }
        }
      }).catchError((Object _) {}));
    }
  }

  void _refreshVoiceState() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(SoundMessageWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asrDisplayManager != widget.asrDisplayManager) {
      oldWidget.asrDisplayManager?.removeListener(_refreshVoiceState);
      widget.asrDisplayManager?.addListener(_refreshVoiceState);
    }
  }

  /// 原生已经开始播放或资源明确过期后才清除红点，元数据写入不覆盖ASR缓存。
  void _markPlayed() {
    // 预览只读取音源，不能修改来源会话同 ID 语音的红点或本地标记。
    if (widget.isInMergedDetailView) return;
    if (widget.asrDisplayManager case final AsrDisplayManager manager) {
      manager.markPlayed(widget.message.msgID);
    } else {
      _localPlayed = true;
    }
    if (LoginStore.shared.loginState.loginStatus == LoginStatus.logined) {
      unawaited(VoiceMessageMedia(widget.message)
          .markPlayed()
          .catchError((Object _) {}));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      if (identical(_selectedRecordPlayer, _audioPlayer)) {
        _selectedRecordPlayer = null;
      }
      unawaited(_audioPlayer.pause().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    if (identical(_selectedRecordPlayer, _audioPlayer)) {
      _selectedRecordPlayer = null;
    }
    widget.asrDisplayManager?.removeListener(_refreshVoiceState);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_audioPlayer.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_usesChatVoiceBubble) {
      return _buildVoiceMessage(context);
    }
    final colors = SemanticColorScheme.of(context);

    final statusAndTimeWidgets = buildStatusAndTimeWidgets(
      message: widget.message,
      isSelf: widget.isSelf,
      colors: colors,
      isShowTimeInBubble: widget.config.isShowTimeInBubble,
      enableReadReceipt: widget.config.enableReadReceipt,
      isInMergedDetailView: widget.isInMergedDetailView,
    );

    // The ASR (voice → text) bubble used to be rendered here as a sibling
    // of the voice bubble inside a Column. That made the read-receipt
    // and status-icon (placed by MessageItem with
    // CrossAxisAlignment.end) drift to the bottom of the column whenever
    // the ASR bubble was present, see Bug-956459. The ASR bubble is now
    // built by `MessageAttachmentBuilder` and rendered by `MessageItem`
    // *outside* the row that holds the receipt — see
    // `lib/src/message_list/widgets/message_attachments.dart`.
    //
    // ASR（语音→文字）气泡以前是在 Column 内作为语音气泡的兄弟元素渲染的。那样的话，每当 ASR 气泡出现时，由 MessageItem 使用 CrossAxisAlignment.end
    // 放置的已读回执和状态图标会漂移到列的底部，见 Bug-956459。ASR 气泡现在由 `MessageAttachmentBuilder` 构建，并由 `MessageItem` 渲染在放置回执的行
    // *外部* —— 参见 `lib/src/message_list/widgets/message_attachments.dart`。
    return GestureDetector(
      onTap: _handleTap,
      onLongPress: widget.onLongPress,
      child: Container(
        key: widget.bubbleKey,
        constraints: BoxConstraints(
          maxWidth: widget.maxWidth * 0.7,
        ),
        margin: EdgeInsets.zero,
        decoration: BoxDecoration(
          color: _getBubbleColor(colors),
          borderRadius: _getBubbleBorderRadius(),
        ),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          crossAxisAlignment:
              widget.isSelf ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            _buildSoundContent(colors),
            if (widget.reactionBar != null) widget.reactionBar!,
            if (statusAndTimeWidgets.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: statusAndTimeWidgets,
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _handleTap() => unawaited(_playSoundMessage());

  /// 气泡与侧边标记分属不同容器，回执仍锚定主气泡而非识别附件底部。
  Widget _buildVoiceMessage(BuildContext context) {
    final colors = context.appColors;
    final payload = widget.message.messagePayload as AudioMessagePayload?;
    final duration = (payload?.audioDuration ?? 0).clamp(0, 60);
    // 设计2秒参考气泡宽80，60秒上限182；短音频留足字形空间。
    final labelStyle = DefaultTextStyle.of(context)
        .style
        .copyWith(fontSize: 16, height: 22 / 16, color: colors.textPrimary);
    final label = TextPainter(
        text: TextSpan(text: '$duration″', style: labelStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context))
      ..layout();
    final width =
        math.max(80 + (duration - 2).clamp(0, 58) * 102 / 58, 60 + label.width);
    final height = math.max(40.0, label.height + 16);
    final converting =
        widget.asrDisplayManager?.isConverting(widget.message.msgID) ?? false;
    final showConvert = !widget.isInMergedDetailView &&
        !widget.isSelf &&
        !_expired &&
        !converting &&
        (payload?.asrText?.isEmpty ?? true) &&
        widget.onConvertToText != null;
    // 主气泡保持回执锚点，红点和转换入口属于气泡右侧的独立状态区。
    final bubble = _voiceBubble(colors, duration, width, height, labelStyle);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      bubble,
      if (!widget.isInMergedDetailView && !widget.isSelf && !_played)
        Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Semantics(
                identifier: 'chat.voice.unheard.${widget.message.msgID}',
                label: '未播放',
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: colors.danger, shape: BoxShape.circle),
                    child: const SizedBox(width: 8, height: 8)))),
      if (_expired || showConvert)
        Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Semantics(
                identifier: widget.isInMergedDetailView
                    ? null
                    : 'chat.voice.${_expired ? 'expired' : 'convert'}.${widget.message.msgID}',
                button: showConvert,
                child: GestureDetector(
                  onTap: showConvert ? widget.onConvertToText : null,
                  child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                          color: colors.outline.withValues(alpha: .5),
                          borderRadius: BorderRadius.circular(8)),
                      child: Text(_expired ? '已过期' : '转文字',
                          style: TextStyle(
                              fontSize: 10,
                              height: 14 / 10,
                              color: colors.textTertiary))),
                ))),
    ]);
  }

  /// 主气泡宽度按时长与实际字体测量，播放动画只改变图标，不移动时长或回执。
  Widget _voiceBubble(AppColorScheme colors, int duration, double width,
      double height, TextStyle labelStyle) {
    final right = _isRightAligned;
    return Semantics(
        // 记录页的播放动作随语义合并，沿用外层消息行的稳定标识。
        identifier: widget.isInMergedDetailView
            ? null
            : 'chat.voice.bubble.${widget.message.msgID}',
        button: true,
        label: '$duration秒语音',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _handleTap,
          onLongPress: widget.onLongPress,
          child: Container(
            key: widget.bubbleKey,
            // 有回应时气泡可容纳胶囊，语音播放区保持原宽高。
            constraints: BoxConstraints(minWidth: width),
            decoration: BoxDecoration(
                color: widget.bubbleColor ??
                    (widget.isSelf
                        ? colors.chatOutgoingBubble
                        : colors.chatIncomingBubble),
                borderRadius: BorderRadius.circular(12)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment:
                  right ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: width,
                  height: height,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      textDirection:
                          right ? TextDirection.rtl : TextDirection.ltr,
                      children: [
                        if (_isDownloading)
                          SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: colors.primary))
                        else
                          AnimatedOpacity(
                              opacity: _isPlaying &&
                                      (_audioPlayer.getCurrentPosition() ~/ 250)
                                          .isOdd
                                  ? .45
                                  : 1,
                              duration: const Duration(milliseconds: 180),
                              // 右侧声波向左展开，播放动画仅改变透明度。
                              child: Transform.flip(
                                flipX: right,
                                child: Icon(AppIcons.voice,
                                    size: 20, color: colors.textPrimary),
                              )),
                        const SizedBox(width: 8),
                        Text('$duration″', style: labelStyle),
                      ],
                    ),
                  ),
                ),
                if (widget.reactionBar != null) widget.reactionBar!,
              ],
            ),
          ),
        ));
  }

  Widget _buildSoundContent(SemanticColorScheme colorsTheme) {
    final int soundDuration =
        (widget.message.messagePayload as AudioMessagePayload?)
                ?.audioDuration ??
            0;

    return SizedBox(
      width: 160,
      child: Row(
        textDirection: widget.isSelf ? TextDirection.rtl : TextDirection.ltr,
        children: [
          Icon(
            widget.isSelf ? Icons.volume_up : Icons.volume_down,
            color: widget.isSelf
                ? colorsTheme.textColorAntiPrimary
                : colorsTheme.textColorPrimary,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: List.generate(
                8,
                (index) {
                  final height = 4.0 + (index % 3) * 4.0;
                  final isActive = _isPlaying && (index % 2 == 0);

                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    width: 2,
                    height: isActive ? height * 1.5 : height,
                    decoration: BoxDecoration(
                      color: widget.isSelf
                          ? colorsTheme.textColorAntiPrimary
                          : colorsTheme.textColorPrimary,
                      borderRadius: BorderRadius.circular(1),
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _isPlaying
                ? _formatDuration(_currentPosition.inSeconds)
                : _formatDuration(soundDuration),
            style: FontScheme.caption3Medium.copyWith(
              color: widget.isSelf
                  ? colorsTheme.textColorAntiPrimary
                  : colorsTheme.textColorPrimary,
            ),
          ),
          if (_isDownloading)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    widget.isSelf
                        ? colorsTheme.textColorAntiPrimary
                        : colorsTheme.textColorPrimary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 下载、播放和错误提示共用同消息守卫，退出后的结果不再启动播放。
  Future<void> _playSoundMessage() => _guard.singleFlight<void>(
          ('chat.voice.play', _requestScope, widget.message.msgID), () async {
        final userId = LoginStore.shared.loginState.loginUserInfo?.userID;
        widget.onTap?.call();
        if (_expired) {
          Toast.error(context, '语音已过期');
          _markPlayed();
          setState(() {});
          return;
        }
        try {
          // 记录内按点选顺序切换，暂停和续播直接使用已装载音源。
          if (widget.isInMergedDetailView) {
            final previous = _selectedRecordPlayer;
            _selectedRecordPlayer = _audioPlayer;
            if (previous != null && previous != _audioPlayer) {
              await previous.stop();
              if (!mounted ||
                  !_isSelected ||
                  LoginStore.shared.loginState.loginUserInfo?.userID !=
                      userId) {
                return;
              }
            }
            if (_audioPlayer.isPlaying) return await _audioPlayer.pause();
            if (_audioPlayer.isPaused) return await _audioPlayer.resume();
          }
          setState(() => _isDownloading = true);
          final path = await _guard.singleFlight<String>(
              ('chat.voice.download', _requestScope, widget.message.msgID),
              () => VoiceMessageMedia(widget.message)
                  .load(mergedRecord: widget.isInMergedDetailView));
          // 下载完成后再次核对账号，避免旧会话在账号切换的下一帧启动播放。
          if (!mounted ||
              !_isSelected ||
              LoginStore.shared.loginState.loginUserInfo?.userID != userId) {
            return;
          }
          if (!_isC2C && _audioPlayer.isPlaying) {
            await _audioPlayer.stop();
          } else {
            await _audioPlayer.play(path);
          }
        } on VoiceMediaFailure catch (error) {
          if (!mounted || !_isSelected) return;
          if (error.expired) {
            if (widget.asrDisplayManager case final AsrDisplayManager manager) {
              manager.setExpired(widget.message.msgID);
            } else {
              _localExpired = true;
            }
            _markPlayed();
          }
          Toast.error(context, error.expired ? '语音已过期' : '语音播放失败，请重试');
        } catch (_) {
          if (mounted && _isSelected) Toast.error(context, '语音播放失败，请重试');
        } finally {
          if (mounted) setState(() => _isDownloading = false);
        }
      });

  String _formatDuration(int seconds) {
    int minutes = seconds ~/ 60;
    int remainingSeconds = seconds % 60;
    return '$minutes:${remainingSeconds.toString().padLeft(2, '0')}';
  }

  Color _getBubbleColor(SemanticColorScheme colorsTheme) {
    if (widget.bubbleColor != null) return widget.bubbleColor!;
    if (widget.isSelf) {
      return colorsTheme.bgColorBubbleOwn;
    } else {
      return colorsTheme.bgColorBubbleReciprocal;
    }
  }

  BorderRadius _getBubbleBorderRadius() {
    if (widget.isSelf) {
      return const BorderRadius.only(
        topLeft: Radius.circular(18),
        topRight: Radius.circular(18),
        bottomLeft: Radius.circular(18),
        bottomRight: Radius.circular(0),
      );
    } else {
      return const BorderRadius.only(
        topLeft: Radius.circular(18),
        topRight: Radius.circular(18),
        bottomLeft: Radius.circular(0),
        bottomRight: Radius.circular(18),
      );
    }
  }
}

/// 把原生状态变化转为界面重建，不在气泡中再保存一份播放位置。
class _AudioPlayerListenerImpl extends AudioPlayerListener {
  _AudioPlayerListenerImpl(
      {required this.refresh, required this.started, required this.failure});

  /// 组件仍存活时重建图标及状态，位置始终由播放器维护。
  final VoidCallback refresh;

  /// 只在原生开始或恢复时标记已播放，进度回调不重复写缓存。
  final VoidCallback started;

  /// 将原生失败交给当前组件反馈，不把失败当作播放完成。
  final ValueChanged<String> failure;
  @override
  void onPlay() {
    started();
    refresh();
  }

  @override
  void onPause() => refresh();
  @override
  void onResume() {
    started();
    refresh();
  }

  @override
  void onProgressUpdate(int position, int duration) => refresh();
  @override
  void onCompletion() => refresh();
  @override
  void onError(String error) => failure(error);
}
