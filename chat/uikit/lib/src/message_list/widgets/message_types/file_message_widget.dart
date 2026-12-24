import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../file_picker/file_picker.dart';
import '../../../message_input/chat_media_sender.dart';
import '../../message_list_config.dart';
import '../../utils/big_file_message.dart';

/// 普通文件、大文件和图文附件共用卡片，远端业务文件由宿主下载。
class FileMessageWidget extends StatefulWidget {
  const FileMessageWidget(
      {super.key,
      required this.message,
      required this.isSelf,
      required this.maxWidth,
      required this.config,
      this.onLongPress,
      this.messageListStore,
      this.bubbleKey,
      this.isInMergedDetailView = false,
      this.bubbleColor,
      this.bigFile,
      this.attachment,
      this.reactionBar});

  /// SDK消息或上传占位；不把自定义消息伪装成SDK文件元素。
  final MessageInfo message;

  /// 消息在本人发送侧时为true。
  final bool isSelf;

  /// 消息行可用宽度，卡片不得侵入头像区域。
  final double maxWidth;

  /// 宿主提供图片、下载和本地传输状态。
  final MessageListConfigProtocol config;

  /// 沿用消息列表长按菜单。
  final VoidCallback? onLongPress;

  /// 保留SDK消息列表上下文供已有调用方使用。
  final MessageListStore? messageListStore;

  /// 列表用于定位卡片的Key。
  final GlobalKey? bubbleKey;

  /// 合并消息详情继续复用同一卡片。
  final bool isInMergedDetailView;

  /// 可选的文件气泡底色；未提供时沿用收发方向的主题色。
  final Color? bubbleColor;

  /// 表情胶囊和文件正文共享卡片边框，空值时不占用内容高度。
  final Widget? reactionBar;

  /// 已校验的独立大文件协议，提供 SDK 文件元素以外的下载信息。
  final BigFileMessage? bigFile;

  /// 已校验的图文附件使用独立语义标识，发送草稿仅展示文件信息。
  final ({
    BigFileMessage file,
    String semanticsIdentifier,
    bool localPreview
  })? attachment;

  @override
  State<FileMessageWidget> createState() => _FileMessageWidgetState();
}

/// 展示文件传输状态，在可见卡片内按字节采样，并管理打开和资源失效反馈。
class _FileMessageWidgetState extends State<FileMessageWidget> {
  /// 连续三个一秒采样周期无字节增长后，卡片显示零速率。
  static const _stalledRateAfterTicks = 3;

  /// 一次打开占用卡片直到结束，旧回调不能更新随后发起的尝试。
  Object? _openAttempt;

  /// 仅在重建卡片时接回已有任务，取消订阅不取消下载。
  ValueListenable<ChatFileDownloadProgress?>? _activeDownload;

  /// 当前下载已接收的比例，尚无有效总字节数时保留不定进度。
  double? _downloadProgress;

  bool get _opening => _openAttempt != null || _activeDownload != null;

  /// 仅明确资源失效时锁定，网络异常不改变此值。
  bool _expired = false;

  /// 本次成功下载的路径；持久化与账号隔离由宿主下载服务负责。
  String? _localPath;

  /// 只在有新传输样本时计时，每秒最多刷新一次速率。
  Timer? _rateTimer;

  /// 当前尝试的末次累计字节数，忽略只重复报告相同进度的回调。
  int? _lastTransferredBytes;

  /// 最近的字节每秒速率；零表示采样已建立但传输停滞，空值表示不展示。
  int? _bytesPerSecond;

  FileMessagePayload? get _payload =>
      widget.message.messagePayload is FileMessagePayload
          ? widget.message.messagePayload as FileMessagePayload
          : null;

  /// 图文附件和独立大文件均由宿主按 URL 下载。
  BigFileMessage? get _remoteFile => widget.attachment?.file ?? widget.bigFile;

  String get _name {
    final remoteName = _remoteFile?.name;
    if (remoteName?.trim().isNotEmpty == true) return remoteName!;
    // 使用腾讯原始附件名，避免媒体的缓存文件名被当成附件名称。
    // ignore: invalid_use_of_internal_member
    final originalName = widget.message.rawMessage?.fileElem?.fileName;
    if (originalName?.trim().isNotEmpty == true) return originalName!;
    return _payload?.fileName ?? '';
  }

  int get _size => _remoteFile?.size ?? _payload?.fileSize ?? 0;

  /// 直传保留原始字节；IM 仅提供整数百分比，按文件大小估算。
  int? get _uploadBytes {
    if (!widget.isSelf ||
        widget.attachment != null ||
        widget.message.status != MessageStatus.sending) {
      return null;
    }
    final transfer = widget.config.fileTransfers[widget.message.msgID];
    if (transfer != null) {
      return transfer.failed || transfer.interrupted || transfer.progress == 1
          ? null
          : transfer.uploadedBytes;
    }
    final percent = widget.message.uploadMediaProgress;
    if (_payload?.filePath?.isNotEmpty != true ||
        _size <= 0 ||
        percent <= 0 ||
        percent >= 100) {
      return null;
    }
    return _size * percent ~/ 100;
  }

  @override
  void initState() {
    super.initState();
    _sampleTransfer(_uploadBytes);
    _observeDownload();
  }

  @override
  void didUpdateWidget(covariant FileMessageWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.msgID != widget.message.msgID) {
      _openAttempt = null;
      _expired = false;
      _localPath = null;
      _resetTransferRate();
      _observeDownload();
    }
    if (!_opening) _sampleTransfer(_uploadBytes);
  }

  @override
  void dispose() {
    _activeDownload?.removeListener(_readDownload);
    _resetTransferRate();
    super.dispose();
  }

  /// 离页或滚出列表后，按原消息接回进度。完成时不代替原点击打开文件。
  void _observeDownload() {
    _activeDownload?.removeListener(_readDownload);
    _activeDownload = null;
    _downloadProgress = null;
    if (widget.attachment != null || widget.message.msgID.isEmpty) return;
    _activeDownload =
        widget.config.activeFileDownload?.call(widget.message.msgID);
    _activeDownload?.addListener(_readDownload);
    if (_activeDownload != null) _readDownload();
  }

  /// 首帧直接使用离页期间的最新进度，任务结束时清除进度和速率。
  void _readDownload() {
    final sample = _activeDownload?.value;
    if (sample == null) {
      _activeDownload?.removeListener(_readDownload);
      setState(() {
        _activeDownload = null;
        _downloadProgress = null;
        _resetTransferRate();
      });
      return;
    }
    _updateDownload(sample.received, sample.total);
  }

  /// 首次下载和重进使用同一字节比例。收齐后保持满格，等待落盘结果。
  void _updateDownload(int received, int total) {
    if (received < 0 || total <= 0 || _downloadProgress == 1) return;
    final fraction = (received / total).clamp(0.0, 1.0);
    if (_downloadProgress != fraction) {
      setState(() => _downloadProgress = fraction);
    }
    if (received >= total || received < (_lastTransferredBytes ?? 0)) {
      _clearDownloadRate();
    }
    if (received < total) _sampleTransfer(received);
  }

  /// 用同一秒级窗口采样上传或下载，分片重开不能沿用旧的累计字节。
  void _sampleTransfer(int? bytes) {
    if (bytes == null || bytes < (_lastTransferredBytes ?? 0)) {
      _resetTransferRate();
    }
    if (bytes == null || bytes == _lastTransferredBytes) return;
    _lastTransferredBytes = bytes;
    if (_rateTimer != null) return;

    // 首次回调可能包含续传前已完成的部分，只计算后续增长。
    var previousBytes = bytes;
    var previousTick = 0;
    _rateTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final currentBytes = _lastTransferredBytes!;
      final delta = currentBytes - previousBytes;
      final elapsedTicks = timer.tick - previousTick;
      if (delta == 0) {
        // 容忍稀疏进度，真正停滞时用零替代旧值，并保留上次有效采样时刻。
        if (elapsedTicks >= _stalledRateAfterTicks &&
            (_bytesPerSecond ?? 0) > 0) {
          setState(() => _bytesPerSecond = 0);
        }
        return;
      }
      final next = math.max(1, delta ~/ elapsedTicks);
      previousBytes = currentBytes;
      previousTick = timer.tick;
      if (next != _bytesPerSecond) setState(() => _bytesPerSecond = next);
    });
  }

  /// 释放采样窗口，完成、失败或更换消息后均不保留速率。
  void _resetTransferRate() {
    _rateTimer?.cancel();
    _rateTimer = null;
    _lastTransferredBytes = null;
    _bytesPerSecond = null;
  }

  /// 下载结束或字节回退时立即清除旧速率，不等到下一次采样。
  void _clearDownloadRate() {
    if (_bytesPerSecond != null) {
      setState(_resetTransferRate);
    } else {
      _resetTransferRate();
    }
  }

  /// 等导出与发送结束后才允许打开，403 与断网保留重试，不判为过期。
  Future<void> _open() async {
    if (_opening ||
        _expired ||
        widget.attachment?.localPreview == true ||
        widget.message.status == MessageStatus.sending ||
        widget.config.fileTransfers.containsKey(widget.message.msgID)) {
      return;
    }
    // 以本次打开动作隔离迟到的进度，即使同一消息已经开始重试。
    final message = widget.message;
    final attempt = Object();
    bool isCurrent() => mounted && identical(_openAttempt, attempt);
    setState(() => _openAttempt = attempt);
    try {
      // 优先打开本地文件，缺失时按文件来源调用对应下载入口。
      var path = _localPath ?? _payload?.filePath;
      if (path == null || !await File(path).exists()) {
        if (!isCurrent()) return;
        final file = _remoteFile;
        final downloadCard =
            widget.attachment == null && message.msgID.isNotEmpty
                ? widget.config.fileCardDownloader
                : null;
        if (downloadCard != null) {
          path = await downloadCard(message, file, (received, total) {
            if (isCurrent()) _updateDownload(received, total);
          });
        } else if (file != null) {
          final download = widget.config.fileDownloader;
          if (download == null && widget.attachment != null) {
            // 转发预览等未注入下载服务的宿主仍支持打开原有附件链接。
            final launched = await launchUrl(Uri.parse(file.url),
                mode: LaunchMode.externalApplication);
            if (!launched && mounted) {
              AppToast.show(AppLocalization.of(context).appFileOpenFailed);
            }
            return;
          }
          if (download == null) throw StateError('未配置文件下载');
          path = await download(file);
        } else {
          final result =
              await MessageActionStore.create(widget.message).downloadMedia();
          if (!result.isSuccess) throw StateError('文件下载失败');
          path = _payload?.filePath;
        }
      }
      if (path == null || !await File(path).exists()) throw StateError('文件不可用');
      // 页面已离开时保留下载缓存，跳过系统打开动作。
      if (!isCurrent()) return;
      _localPath = path;
      _clearDownloadRate();
      if (!await FilePicker.openFile(path,
              fileName: _name, canOpen: isCurrent) &&
          mounted &&
          isCurrent()) {
        AppToast.show(AppLocalization.of(context).appFileOpenFailed);
      }
    } on ChatFileExpiredException {
      if (mounted && isCurrent()) {
        setState(() => _expired = true);
        AppToast.show(AppLocalization.of(context).appFileExpiredHint);
      }
    } on Object {
      if (mounted && isCurrent()) {
        AppToast.show(AppLocalization.of(context).appFileDownloadFailed);
      }
    } finally {
      // 失败与完成都回收界面采样，下载服务仍自行管理文件缓存。
      if (isCurrent()) {
        setState(() {
          _openAttempt = null;
          _downloadProgress = null;
          _resetTransferRate();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final transfer = widget.config.fileTransfers[widget.message.msgID];
    final failed = transfer?.failed == true ||
        widget.message.status == MessageStatus.sendFail;
    final sending = transfer != null && !failed ||
        widget.message.status == MessageStatus.sending;
    final canOpen = !_expired &&
        !sending &&
        transfer == null &&
        widget.attachment?.localPreview != true;
    // 相册导出阶段尚无本地路径，用持续动画提示处理中，不把未知大小显示为 0 B。
    final preparing = sending &&
        transfer == null &&
        _payload != null &&
        _payload?.filePath?.isNotEmpty != true;
    final showSize = !preparing || _size > 0;
    final status = _expired
        ? AppLocalization.of(context).appFileExpired
        : transfer?.interrupted == true
            ? AppLocalization.of(context).appFileInterrupted
            : failed
                ? transfer?.failureMessage ??
                    AppLocalization.of(context).appFileFailed
                : preparing
                    ? AppLocalization.of(context)
                        .resolve(LocaleKeys.common_loading, '加载中…')
                    : null;
    final progress = transfer?.progress ??
        (sending && transfer == null && widget.attachment == null
            ? widget.message.uploadMediaProgress / 100
            : null);
    return Semantics(
      identifier: widget.attachment?.semanticsIdentifier ??
          'tim.fileMessage.open.${widget.message.msgID}',
      button: true,
      enabled: canOpen,
      child: GestureDetector(
        onTap: canOpen ? _open : null,
        onLongPress: widget.onLongPress,
        child: ChatFileCard(
          key: widget.bubbleKey,
          name: _name,
          size: showSize ? _size : null,
          transferBytesPerSecond: _bytesPerSecond,
          maxWidth: widget.maxWidth,
          fileIconBuilder: widget.config.fileIconBuilder,
          backgroundColor: widget.bubbleColor,
          expired: _expired,
          status: status,
          statusColor: _expired
              ? colors.textTertiary
              : preparing
                  ? colors.textSecondary
                  : colors.danger,
          // 共用卡片底边，下载按实际接收比例填充，上传仍沿用原进度。
          progressIndicator: sending || _opening
              ? LinearProgressIndicator(
                  value: _opening
                      ? _downloadProgress
                      : preparing
                          ? null
                          : progress?.clamp(0, 1),
                  minHeight: 2,
                  color: colors.primary,
                  backgroundColor: Colors.transparent,
                )
              : null,
          reactionBar: widget.reactionBar,
        ),
      ),
    );
  }
}

/// 共用气泡和输入框的文件卡片外观，打开、上传与删除由使用方管理。
final class ChatFileCard extends StatelessWidget {
  /// 文件正文与引用外框共用的卡片宽度，不超过消息项可用逻辑宽度。
  static double widthFor(double rowWidth) => math.min(284, rowWidth);

  /// 原始文件名，用于文案及选择相应的文件图标。
  final String name;

  /// 文件大小，单位为字节；导出阶段未知时不展示。
  final int? size;

  /// 当前传输的每秒字节数，显示时换算为 MB/s。缓存命中或空闲时为空。
  final int? transferBytesPerSecond;

  /// 由消息行或输入正文提供的可用逻辑宽度。
  final double maxWidth;

  /// 宿主的文件类型图标；未提供时展示文件扩展名。
  final ChatFileIconBuilder? fileIconBuilder;

  /// 调用方可沿用自身气泡底色；默认读取主题的表面颜色。
  final Color? backgroundColor;

  /// 已确认资源失效时，保留文件信息并弱化图标。
  final bool expired;

  /// 消息气泡的短状态文案；编辑预览只显示文件名和大小。
  final String? status;

  /// 由调用方按下载或上传状态选择的语义色。
  final Color? statusColor;

  /// 贴在文件信息底边的传输进度，空值时不占位。
  final Widget? progressIndicator;

  /// 消息气泡中的表情回应，与卡片共用外框。
  final Widget? reactionBar;

  const ChatFileCard({
    super.key,
    required this.name,
    required this.size,
    required this.maxWidth,
    this.transferBytesPerSecond,
    this.fileIconBuilder,
    this.backgroundColor,
    this.expired = false,
    this.status,
    this.statusColor,
    this.progressIndicator,
    this.reactionBar,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final icon = fileIconBuilder?.call(context, name) ??
        SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Text(name.split('.').last.toUpperCase(), maxLines: 1),
          ),
        );
    return Container(
      width: widthFor(maxWidth),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: backgroundColor ?? colors.surface,
        border: Border.all(color: colors.outline),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(children: [
            Padding(
              // 卡片边框计入内边距，文件信息距外缘共 12 像素。
              padding: const EdgeInsets.all(11),
              child: Row(children: [
                if (expired) _expiredIcon(icon) else icon,
                const SizedBox(width: 8),
                Expanded(child: _buildFileDetails(colors)),
              ]),
            ),
            if (progressIndicator case final progress?)
              Positioned(left: 0, right: 0, bottom: 0, child: progress),
          ]),
          if (reactionBar case final bar?) ...[
            // 文件主体与表情回应分行，二者共用卡片外框。
            Divider(height: 1, thickness: 1, color: colors.outline),
            const SizedBox(height: 10),
            bar,
          ],
        ],
      ),
    );
  }

  /// 固定文件大小的显示位置，较长的文件名和状态在各自的剩余宽度内省略。
  Widget _buildFileDetails(AppColorScheme colors) {
    final size = this.size;
    final status = this.status;
    final rate = transferBytesPerSecond;
    final infoStyle = TextStyle(
      fontSize: 14,
      height: 20 / 14,
      color: expired ? colors.textTertiary : colors.textSecondary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: infoStyle.copyWith(
            color: expired ? colors.textTertiary : colors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        // 窄屏或大字号时允许速率换行，优先保留完整的文件大小。
        if (status == null)
          Wrap(spacing: 4, children: [
            if (size != null) Text(formatChatFileSize(size), style: infoStyle),
            if (size != null && rate != null)
              Text('· ${_formatChatFileRate(rate)}', style: infoStyle),
          ])
        else
          Row(children: [
            if (size != null) Text(formatChatFileSize(size), style: infoStyle),
            if (size != null) const SizedBox(width: 4),
            Flexible(
              child: Text(
                status,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: infoStyle.copyWith(color: statusColor),
              ),
            ),
          ]),
      ],
    );
  }

  /// 文件失效时去色并降低图标对比度，保留原有类型轮廓。
  Widget _expiredIcon(Widget icon) => Opacity(
        opacity: .4,
        child: ColorFiltered(
          colorFilter: const ColorFilter.matrix([
            .2126,
            .7152,
            .0722,
            0,
            0,
            .2126,
            .7152,
            .0722,
            0,
            0,
            .2126,
            .7152,
            .0722,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
          ]),
          child: icon,
        ),
      );
}

/// 速率与卡片上的文件大小使用相同的换算方式，每 MB 按 1024 × 1024 字节计算。
String _formatChatFileRate(int bytesPerSecond) {
  if (bytesPerSecond == 0) return '0 MB/s';
  final megabytesPerSecond = bytesPerSecond / (1024 * 1024);
  // 保留停滞和仍有少量进度的区别，避免极低速率被显示成零。
  if (megabytesPerSecond < 0.01) return '<0.01 MB/s';
  return '${megabytesPerSecond.toStringAsFixed(2)} MB/s';
}

/// 文件卡片保留一位小数；分流始终使用原始字节数。
String formatChatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}
