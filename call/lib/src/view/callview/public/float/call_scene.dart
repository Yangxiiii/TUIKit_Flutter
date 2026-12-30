import 'dart:math' as math;
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import '../participant/call_participant_pane.dart';

/// 单个画面的展示事实：用户标识、用于资料未加载时的名称、头像地址、独立机构职务子标题及对应端摄像头状态。
typedef CallSceneUser = ({
  String id,
  String name,
  String avatarUrl,
  String subtitle,
  bool cameraOn,
});

const _detailsInset = 24.0;
const _voiceDetailsTopFraction = 250 / 844;

/// 以已解析事实展示单聊画面；不订阅 SDK，使生产和本地预览共用同一布局。
class CallScene extends StatelessWidget {
  const CallScene({
    super.key,
    required this.self,
    this.remote,
    required this.video,
    required this.accepted,
    required this.localInMainView,
    required this.onSwap,
    required this.videoBuilder,
    this.combinedVideo,
    required this.controls,
    required this.hint,
    required this.timer,
  });

  /// 本端展示资料与摄像头事实。
  final CallSceneUser self;

  /// 对端资料尚未返回时不伪造姓名或机构。
  final CallSceneUser? remote;

  /// 是否由视频邀请发起，会中摄像头状态不改变单聊布局。
  final bool video;

  /// 当前是否已经接通。
  final bool accepted;

  /// 主次互换只影响布局。
  final bool localInMainView;

  /// 通知持有者交换画面。
  final VoidCallback onSwap;

  /// 生产传入腾讯视频视图，预览只传本地画面。
  final Widget Function(String userId) videoBuilder;

  /// 视频等待接听时可以使用腾讯组合视图显示本端预览。
  /// 接通后的大小画面由本组件固定，摄像头切换只改变对应画面的内容。
  final Widget? combinedVideo;

  /// 由同一媒体与角色事实生成的操作区域。
  final Widget controls;

  /// 当前连接或网络提示。
  final Widget hint;

  /// SDK 时长或本地预览时长。
  final Widget timer;

  @override
  Widget build(BuildContext context) {
    // 原邀请决定布局，摄像头回调只在视频通话中影响对应画面。
    final main = video && (!accepted || localInMainView) ? self : remote;
    final small = localInMainView ? remote : self;
    final padding = MediaQuery.paddingOf(context);
    final controlsBottom = math.max(video ? 50.0 : 84.0, padding.bottom);
    // 画面位于底层；资料、状态、操作和小窗分别叠加，摄像头关闭不影响另一端。
    return Stack(
      fit: StackFit.expand,
      children: [
        if (video && combinedVideo != null)
          combinedVideo!
        else
          _pane(
            context,
            main,
            remote,
            main: true,
            showAvatar: accepted && video,
          ),
        if (video)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    context.appColors.scrim.withValues(alpha: .8),
                    Colors.transparent,
                    Colors.transparent,
                    context.appColors.scrim.withValues(alpha: .8),
                  ],
                  stops: const [0, .2, .4, 1],
                ),
              ),
            ),
          ),
        // 单人等待页按按钮的实测高度分配上方空间，语音接通时保留原操作区节点。
        if (!video || !accepted)
          ClipRect(
            child: CustomMultiChildLayout(
              delegate: _SingleCallLayout(
                video: video,
                accepted: accepted,
                safeTop: padding.top,
                controlsBottom: controlsBottom,
              ),
              children: [
                LayoutId(
                  id: _CallSlot.details,
                  // 极矮窗口优先露出姓名和职位，资料再长也只能在操作区上方滚动。
                  child: SingleChildScrollView(
                    primary: false,
                    reverse: true,
                    child: _userInfo(context, remote),
                  ),
                ),
                LayoutId(id: _CallSlot.hint, child: hint),
                LayoutId(id: _CallSlot.controls, child: controls),
              ],
            ),
          ),
        if (video && accepted && combinedVideo == null)
          _CallSmallWindow(
            onSwap: onSwap,
            child: _pane(
              context,
              small,
              remote,
              main: false,
              showAvatar: true,
            ),
          ),
        // 视频接通后只在操作区上方展示网络提示，主画面不再显示对端资料。
        if (video && accepted)
          Positioned(
            left: 0,
            right: 0,
            bottom: controlsBottom,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: Center(child: hint),
                ),
                controls,
              ],
            ),
          ),
        Positioned(
          top: padding.top + 16,
          left: 80,
          right: 80,
          child: Center(child: timer),
        ),
      ],
    );
  }

  /// 无画面背景取对方头像；本端与远端分别检查自己的摄像头，互换后仍遵守该规则。
  Widget _pane(
    BuildContext context,
    CallSceneUser? info,
    CallSceneUser? remote, {
    required bool main,
    required bool showAvatar,
  }) {
    return CallParticipantPane(
      userId: info?.id ?? '',
      name: _name(context, info),
      avatarUrl: info?.avatarUrl ?? '',
      hasVideo: video && info?.cameraOn == true,
      video: video && info != null && info.id.isNotEmpty
          ? videoBuilder(info.id)
          : const SizedBox.shrink(),
      isMainView: main,
      showAvatar: showAvatar,
      backgroundUserId: main ? remote?.id : null,
      backgroundName: main ? _name(context, remote) : null,
      backgroundAvatarUrl: main ? remote?.avatarUrl : null,
    );
  }

  /// 资料使用消息列表同源头像并独立展示子标题；缺少真实资料时保留布局空间。
  Widget _userInfo(BuildContext context, CallSceneUser? remote) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      AppUserAvatar(
        userId: remote?.id,
        name: _name(context, remote),
        url: remote?.avatarUrl,
        size: video ? 72 : 96,
      ),
      const SizedBox(height: 20),
      Text(
        _name(context, remote),
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 20,
          height: 1.4,
          fontWeight: FontWeight.w500,
          color: context.appColors.onScrim,
        ),
      ),
      // 子标题独立展示；生产资料缺失时留白，不能用姓名或虚构机构补齐。
      if (remote?.subtitle.isNotEmpty == true) ...[
        const SizedBox(height: 16),
        Text(
          remote!.subtitle,
          textAlign: TextAlign.center,
          softWrap: true,
          style: TextStyle(
            fontSize: 16,
            height: 22 / 16,
            fontWeight: FontWeight.w500,
            color: context.appColors.callStatusText,
          ),
        ),
      ] else
        const SizedBox(height: 38),
    ],
  );

  /// 全屏画面与缩略头像使用当前登录账号解析出的同一姓名。
  String _name(BuildContext context, CallSceneUser? info) =>
      AppUserAvatarScope.personName(context, info?.id, fallback: info?.name);
}

enum _CallSlot { details, hint, controls }

/// 固定单人通话操作区，按剩余高度排列对端资料和状态提示。
class _SingleCallLayout extends MultiChildLayoutDelegate {
  _SingleCallLayout({
    required this.video,
    required this.accepted,
    required this.safeTop,
    required this.controlsBottom,
  });

  /// 语音和视频等待页各自保留原有的资料与提示起始位置。
  final bool video;

  /// 顶部系统安全区高度，单位为逻辑像素。
  final double safeTop;

  /// 接通后的状态提示紧贴操作区上方，等待提示则跟随对端资料。
  final bool accepted;

  /// 操作区距窗口底部的距离，已计入底部安全区。
  final double controlsBottom;

  @override
  void performLayout(Size size) {
    const gap = 8.0;
    final contentWidth = math.max(0.0, size.width - 2 * _detailsInset);
    // 按钮始终贴原底边，来电接听、拒绝和主叫取消均不参与资料换行。
    final controls = layoutChild(
      _CallSlot.controls,
      BoxConstraints.tightFor(width: size.width),
    );
    final controlsTop = size.height - controlsBottom - controls.height;
    positionChild(_CallSlot.controls, Offset(0, controlsTop));

    // 给提示和通话计时预留空间，剩余高度作为资料的最大可见范围。
    final hint = layoutChild(
      _CallSlot.hint,
      BoxConstraints(maxWidth: contentWidth),
    );
    final latestHintTop = controlsTop - hint.height - (accepted ? 16 : gap);
    final minTop = safeTop + (accepted ? 44 : 0);
    final details = layoutChild(
      _CallSlot.details,
      BoxConstraints.tightFor(width: contentWidth).copyWith(
        maxHeight: math.max(0, latestHintTop - gap - minTop),
      ),
    );

    // 优先保留头像位置，提示下移到按钮上沿后，才将资料整体上移。
    final anchor = video
        ? safeTop + 80
        : size.height * _voiceDetailsTopFraction;
    final detailsTop = math.min(anchor, latestHintTop - gap - details.height);
    final waitingTop = video ? (size.height - 20) / 2 : size.height * .578;
    final hintTop = accepted
        ? latestHintTop
        : math.min(
            latestHintTop,
            math.max(waitingTop, detailsTop + details.height + gap),
          );
    positionChild(_CallSlot.details, Offset(_detailsInset, detailsTop));
    positionChild(
      _CallSlot.hint,
      Offset((size.width - hint.width) / 2, hintTop),
    );
  }

  @override
  bool shouldRelayout(_SingleCallLayout oldDelegate) =>
      video != oldDelegate.video ||
      safeTop != oldDelegate.safeTop ||
      accepted != oldDelegate.accepted ||
      controlsBottom != oldDelegate.controlsBottom;
}

/// 接通后统一处理小画面的拖动和互换，避免手势落到原生视频纹理。
class _CallSmallWindow extends StatefulWidget {
  const _CallSmallWindow({required this.onSwap, required this.child});

  /// 由通话页交换主次参与者，拖动位置留在当前小画面。
  final VoidCallback onSwap;

  /// 当前小画面的头像或视频。
  final Widget child;

  @override
  State<_CallSmallWindow> createState() => _CallSmallWindowState();
}

/// 在安全区内记录小画面的拖动位置。
class _CallSmallWindowState extends State<_CallSmallWindow> {
  /// 记录用户拖动后的左上角坐标，尺寸变化后重新限制在安全区。
  Offset? _position;

  @override
  Widget build(BuildContext context) {
    const width = 98.0;
    const height = 211.0;
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final maxLeft = math.max(0.0, size.width - width);
    final maxTop = math.max(padding.top, size.height - padding.bottom - height);
    final position = _position ?? Offset(maxLeft - 8, padding.top + 62);
    // 拖动和屏幕尺寸变化后都把小画面约束在可点击区域内。
    final left = position.dx.clamp(0.0, maxLeft).toDouble();
    final top = position.dy.clamp(padding.top, maxTop).toDouble();
    return Positioned(
      left: left,
      top: top,
      width: width,
      height: height,
      child: Semantics(
        identifier: 'call.swap',
        label: AppLocalization.of(
          context,
        ).resolve('chat.uikit.callSwapViews', '交换主次画面'),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onSwap,
          onPanUpdate: (details) => setState(() {
            _position = Offset(left, top) + details.delta;
          }),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
