import 'dart:io';
import 'dart:math' as math;

import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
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

/// 展示文件导出和上传状态，管理卡片打开动作及资源失效反馈。
class _FileMessageWidgetState extends State<FileMessageWidget> {
  /// 一个卡片只接受一次在途打开操作，结束后允许再次点击。
  bool _opening = false;

  /// 仅明确资源失效时锁定，网络异常不改变此值。
  bool _expired = false;

  /// 本次成功下载的路径；持久化与账号隔离由宿主下载服务负责。
  String? _localPath;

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

  /// 等导出与发送结束后才允许打开，403 与断网保留重试，不判为过期。
  Future<void> _open() async {
    if (_opening ||
        _expired ||
        widget.attachment?.localPreview == true ||
        widget.message.status == MessageStatus.sending ||
        widget.config.fileTransfers.containsKey(widget.message.msgID)) {
      return;
    }
    setState(() => _opening = true);
    try {
      // 优先打开本地文件，缺失时按文件来源调用对应下载入口。
      var path = _localPath ?? _payload?.filePath;
      if (path == null || !await File(path).exists()) {
        final file = _remoteFile;
        if (file != null) {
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
      _localPath = path;
      // 页面已离开时保留下载缓存，跳过系统打开动作。
      if (!mounted) return;
      if (!await FilePicker.openFile(path,
              fileName: _name, canOpen: () => mounted) &&
          mounted) {
        AppToast.show(AppLocalization.of(context).appFileOpenFailed);
      }
    } on ChatFileExpiredException {
      if (mounted) {
        setState(() => _expired = true);
        AppToast.show(AppLocalization.of(context).appFileExpiredHint);
      }
    } on Object {
      if (mounted) {
        AppToast.show(AppLocalization.of(context).appFileDownloadFailed);
      }
    } finally {
      if (mounted) setState(() => _opening = false);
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
          // 上传及下载进度共用卡片底边，打开文件期间用不定进度提示。
          progressIndicator: sending || _opening
              ? LinearProgressIndicator(
                  value: _opening || preparing ? null : progress?.clamp(0, 1),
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
  /// 原始文件名，用于文案及选择相应的文件图标。
  final String name;

  /// 文件大小，单位为字节；导出阶段未知时不展示。
  final int? size;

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
      width: math.min(284, maxWidth),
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
        Row(children: [
          if (size != null) Text(formatChatFileSize(size), style: infoStyle),
          if (status != null) ...[
            if (size != null) const SizedBox(width: 4),
            Flexible(
              child: Text(
                status,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: infoStyle.copyWith(color: statusColor),
              ),
            ),
          ],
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

/// 文件卡片保留一位小数；分流始终使用原始字节数。
String formatChatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}
