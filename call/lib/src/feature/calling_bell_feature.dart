import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException, rootBundle;
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/common/utils/logger.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tencent_calls_uikit/src/common/utils/preference.dart';
import 'package:tencent_rtc_sdk/trtc_cloud.dart';
import 'package:tencent_rtc_sdk/tx_audio_effect_manager.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';

/// 区分铃声播放端，息屏静音后只保留本次来电的振动。
enum _RingPlayer { android, trtc, silenced }

/// 依据本机通话状态控制铃声和振动，停止时作废尚在准备的铃声。
class CallingBellFeature {
  static CallingBellFeature instance = CallingBellFeature._();

  static const String _keyRingPath = "key_ring_path";
  static const String _packagePrefix = "packages/";
  static const String _pluginName = "tencent_calls_uikit/";
  static const String _assetsPrefix = "assets/audios/";
  // OA 资源使用独立文件名，升级后不读取上版留在临时目录的铃声。
  static const String _callerRingName = 'oa_dialing.mp3';
  static const String _voiceRingName = 'oa_voice_incoming.mp3';
  static const String _videoRingName = 'oa_video_incoming.mp3';
  static const int _volume = 100;
  static const _channel = MethodChannel('tencent_calls_uikit');

  /// 铃声缓存所在的文件系统，测试可换成内存文件。
  FileSystem fileSystem = const LocalFileSystem();

  /// 异步取得当前引擎的音效管理器，测试可替换以验证实际播放和停止的顺序。
  @visibleForTesting
  Future<TXAudioEffectManager> Function() loadAudioEffects = () async =>
      (await TRTCCloud.sharedInstance()).getAudioEffectManager();

  /// 本轮提示从准备到结束均占用，防止息屏后等待状态刷新重播。
  bool isPlaying = false;

  /// 振动独立于息屏静音，退出等待状态时才释放。
  bool isVibrating = false;

  VoidCallback? _selfInfoListener;
  /// 按初始化时绑定的生命周期对象解绑，避免旧会话在解锁后继续响应。
  ValueListenable<AppLifecycleState?>? _iosLifecycle;
  bool _initialized = false;

  /// 用于区分异步准备中的铃声，防止上一通结束后开始响铃。
  int _ringGeneration = 0;

  /// 准备期间可先标记息屏静音，否则在提交播放时登记播放端。
  _RingPlayer? _ringPlayer;

  /// 音效回调按编号分发，每轮等待独占一个编号，停铃时使用原引擎解绑。
  ({TXAudioEffectManager effects, int id})? _playingMusic;

  /// 由 iOS 系统提示的来电，回到前台或收到迟到的等待事件时也不重新播放。
  String? _silencedIncomingCallId;

  /// Android 用同一场次的结束记录拦截迟到的等待状态，登录结束时解除绑定。
  bool Function(String)? _hasAndroidCallEnded;

  CallingBellFeature._();

  /// 监听通话状态，iOS 还要区分前台开始的振铃和后台新到的系统来电。
  void init({bool Function(String)? hasAndroidCallEnded}) {
    if (_initialized) {
      return;
    }
    _initialized = true;
    _hasAndroidCallEnded = hasAndroidCallEnded;
    _selfInfoListener = _onSelfInfoChanged;
    CallStore.shared.state.selfInfo.addListener(_selfInfoListener!);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      _iosLifecycle = AppLifecycle.instance.currentState;
      _iosLifecycle!.addListener(_onSelfInfoChanged);
    } else if (defaultTargetPlatform == TargetPlatform.android && _isCalled()) {
      // FCM 唤醒后 SDK 可能已写入等待状态，监听建立时复核当前来电的铃声。
      _onSelfInfoChanged();
    }
  }

  /// 登出时解绑监听，并作废尚未播放的铃声。
  void dispose() {
    if (!_initialized) {
      return;
    }
    if (_selfInfoListener != null) {
      CallStore.shared.state.selfInfo.removeListener(_selfInfoListener!);
      _selfInfoListener = null;
    }
    _iosLifecycle?.removeListener(_onSelfInfoChanged);
    _iosLifecycle = null;
    _initialized = false;
    _hasAndroidCallEnded = null;
    _silencedIncomingCallId = null;
    _stopRing();
  }

  /// 只静音已由系统界面处理的场次，其余通话继续按原状态提示。
  void silenceIncomingCall(String callId) {
    if (callId.isEmpty) return;
    _silencedIncomingCallId = callId;
    if (CallStore.shared.state.activeCall.value.callId == callId &&
        _isCalled()) {
      unawaited(_stopRing());
    }
  }

  /// 收到对应场次的结束事件后释放静音标记。
  void clearSilencedIncomingCall(String callId) {
    if (_silencedIncomingCallId == callId) _silencedIncomingCallId = null;
  }

  /// 仅静音本轮仍待接听的应用内来电，保留振动和接听操作。
  void silenceIncomingRing(int generation) {
    if (generation != _ringGeneration ||
        !isPlaying ||
        !_isCalled() ||
        CallStore.shared.state.selfInfo.value.status !=
            CallParticipantStatus.waiting) {
      return;
    }
    // 文件和音频实例都可能尚未就绪，先标记静音再停止已启动的播放器。
    final player = _ringPlayer;
    _ringPlayer = _RingPlayer.silenced;
    if (player == _RingPlayer.trtc) _stopByTRTC();
  }

  /// 绑定本轮振铃序号，传空解除监听。旧宿主缺少此方法时仍按原生命周期处理。
  void _observeIncomingScreenOff(int? generation) {
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)) {
      _channel
          .invokeMethod<void>('observeIncomingScreenOff', generation)
          .ignore();
    }
  }

  /// Android 收到结束事件时先停止原场次的铃声和振动，无需等待 SDK 写回空闲。
  void stopEndedAndroidCall(String callId) {
    if (callId.isNotEmpty && CallStore.shared.state.activeCall.value.callId == callId) {
      unawaited(_stopRing());
    }
  }

  /// 同场新邀请由 SDK 确认时，本机可能已经是等待状态，需重新检查铃声。
  void refreshAndroidIncomingCall() => _onSelfInfoChanged();

  /// 等待期间按当前场次及系统前后台状态决定是否播放 App 铃声。
  void _onSelfInfoChanged() {
    final activeCall = CallStore.shared.state.activeCall.value;
    if (activeCall.mediaType == null ||
        _hasAndroidCallEnded?.call(activeCall.callId) == true) {
      _stopRing();
      return;
    }

    final status = CallStore.shared.state.selfInfo.value.status;
    // 前台已开始的提示与后台新到的系统来电分开处理。
    if (status == CallParticipantStatus.waiting &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        _isCalled() &&
        !AppLifecycle.instance.isForeground) {
      if (isPlaying) {
        // 短暂失焦不代表锁屏。受保护数据通知可能迟到，真正进入后台时兜底静音。
        if (_iosLifecycle?.value == AppLifecycleState.paused) {
          silenceIncomingRing(_ringGeneration);
        }
        return;
      }
      // IM 邀请可能比系统推送早到，解锁后同一邀请不能补响。
      if (kDebugMode) debugPrint('OA来电诊断 iOS 后台来电交由系统提示');
      if (activeCall.callId.isNotEmpty) {
        _silencedIncomingCallId = activeCall.callId;
      }
      unawaited(_stopRing());
      return;
    }
    if (status == CallParticipantStatus.waiting &&
        activeCall.callId != _silencedIncomingCallId) {
      _startRing();
    } else {
      _stopRing();
    }
  }

  /// 等铃声文件就绪后仅启动当前场次仍有效的提示。
  Future<void> _startRing() async {
    if (isPlaying) {
      return;
    }

    Logger.info('CallingBellFeature startRing');
    isPlaying = true;
    final generation = ++_ringGeneration;

    // 系统路由与铃声文件并行准备，主叫须按本场确认的设备播放拨号音。
    final incoming = _isCalled();
    // 文件准备期间也可能锁屏，先登记本轮监听，主叫拨号音不参与。
    if (incoming && AppLifecycle.instance.isForeground) {
      _observeIncomingScreenOff(generation);
    }
    final manager = CallManager.instance;
    final outgoingRoute = incoming || kIsWeb
        ? null
        : switch (defaultTargetPlatform) {
            TargetPlatform.android => manager.prepareAndroidOutgoingAudio(),
            TargetPlatform.iOS => manager.prepareIosOutgoingVoiceAudio(),
            _ => null,
          };
    final filePath = await _getRingFilePath();
    if (generation != _ringGeneration) return;
    if (filePath.isEmpty) {
      unawaited(_stopRing());
      return;
    }

    if (outgoingRoute != null) {
      final ready = await outgoingRoute;
      // 等待期间可能已取消、接通或开始下一通，旧铃声不得重新开始播放。
      if (!ready || generation != _ringGeneration) return;
    }
    if (outgoingRoute != null && defaultTargetPlatform == TargetPlatform.android) {
      await _startAndroidDialing(filePath, generation);
    } else if (_ringPlayer != _RingPlayer.silenced) {
      unawaited(_playByTRTC(filePath, generation));
    }

    if (incoming) {
      TUICallKitPlatform.instance.startVibration();
      isVibrating = true;
      if (kDebugMode && defaultTargetPlatform == TargetPlatform.iOS) {
        debugPrint('OA来电诊断 iOS 已请求来电振动');
      }
    }
  }

  /// 先作废未完成的准备，再停止当前的铃声与振动。
  Future<void> _stopRing() async {
    if (!isPlaying) {
      return;
    }

    Logger.info('CallingBellFeature stopRing');
    isPlaying = false;
    _ringGeneration++;
    _observeIncomingScreenOff(null);

    // 先关闭本场振动，等待原生停止期间可能已经开始另一通来电。
    if (isVibrating) {
      isVibrating = false;
      TUICallKitPlatform.instance.stopVibration();
    }
    final player = _ringPlayer;
    _ringPlayer = null;
    if (player == _RingPlayer.android) {
      try {
        await _channel.invokeMethod<void>('stopCallDialingTone');
      } on PlatformException catch (error) {
        Logger.error('停止安卓拨号音失败 ${error.code}');
      } on MissingPluginException {
        // 旧宿主不持有原生播放器。
      }
    } else if (player == _RingPlayer.trtc) {
      _stopByTRTC();
    }
  }

  /// 安卓使用通信音轨跟随听筒选项，原生不可用时在原场次回退到 SDK 播放。
  Future<void> _startAndroidDialing(String filePath, int generation) async {
    _ringPlayer = _RingPlayer.android;
    try {
      await _channel.invokeMethod<void>('playCallDialingTone', {
        'path': filePath,
        'loop': true,
      });
      return;
    } on PlatformException catch (error) {
      Logger.error('启动安卓拨号音失败 ${error.code}');
    } on MissingPluginException {
      // 旧宿主仍可通过 SDK 播放拨号提示。
    }
    if (generation != _ringGeneration) return;
    _ringPlayer = null;
    await _playByTRTC(filePath, generation);
  }

  /// 主叫用拨打彩铃，被叫按当前场次的媒体类型使用默认铃声。
  Future<String> _getRingFilePath() async {
    if (_isCalled()) {
      if (GlobalState.instance.enableMuteMode) {
        return "";
      }

      final video =
          CallStore.shared.state.activeCall.value.mediaType ==
          CallMediaType.video;
      final customAssetName = GlobalState.instance.callingBellAssetName;
      if (customAssetName != null && customAssetName.isNotEmpty) {
        return await getAssetsFilePath(customAssetName);
      }

      final customFilePath = await PreferenceUtils.getInstance().getString(
        _keyRingPath,
      );
      if (customFilePath.isNotEmpty) {
        return customFilePath;
      }

      return await _getAssetsFilePath(
        defaultRingName(incoming: true, video: video),
      );
    } else {
      return await _getAssetsFilePath(
        defaultRingName(incoming: false, video: false),
      );
    }
  }

  /// 视频通话拨出时也使用同一拨打彩铃，只有被叫区分语音和视频。
  @visibleForTesting
  static String defaultRingName({required bool incoming, required bool video}) {
    if (!incoming) return _callerRingName;
    return video ? _videoRingName : _voiceRingName;
  }

  bool _isCalled() {
    final userId = CallStore.shared.state.selfInfo.value.id;
    final inviterId = CallStore.shared.state.activeCall.value.inviterId;
    return userId != inviterId;
  }

  Future<String> getAssetsFilePath(String assetName) async {
    if (assetName.isEmpty) {
      return "";
    }

    final tempDirectory = await getTempDirectory();
    final filePath = "$tempDirectory/$assetName";
    final file = fileSystem.file(filePath);

    if (!await file.exists()) {
      final byteData = await loadAsset(assetName);
      await file.create(recursive: true);
      await file.writeAsBytes(byteData.buffer.asUint8List());
    }

    return file.path;
  }

  Future<String> _getAssetsFilePath(String ringName) async {
    final assetPath = '$_packagePrefix$_pluginName$_assetsPrefix$ringName';
    return await getAssetsFilePath(assetPath);
  }

  /// SDK 只支持有限次循环，等待期间正常播完才续播，播放错误不得反复重试。
  Future<void> _playByTRTC(String filePath, int generation) async {
    final effects = await loadAudioEffects();
    if (generation != _ringGeneration || _ringPlayer == _RingPlayer.silenced) {
      return;
    }
    _ringPlayer = _RingPlayer.trtc;
    _playingMusic = (effects: effects, id: generation);
    final param = AudioMusicParam(
      id: generation,
      path: filePath,
      publish: false,
    );

    // 同一轮续播沿用音源和设备路由，不再触发振动或重新申请音频设备。
    void play() {
      effects.startPlayMusic(param);
      effects.setMusicPlayoutVolume(generation, _volume);
    }

    effects.setMusicObserver(
      generation,
      TXMusicPlayObserver(
        onStart: (id, error) {
          if (id == generation &&
              _playingMusic?.id == generation &&
              error != 0) {
            _stopByTRTC();
          }
        },
        onPlayProgress: (id, position, duration) {},
        onComplete: (id, error) {
          // 接通、息屏或重拨后，已入队的旧音源回调不能影响当前通话。
          if (id != generation || _playingMusic?.id != generation) return;
          if (error != 0 ||
              CallStore.shared.state.selfInfo.value.status !=
                  CallParticipantStatus.waiting) {
            _stopByTRTC();
            return;
          }
          play();
        },
      ),
    );
    play();
    if (kDebugMode &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        _isCalled()) {
      debugPrint('OA来电诊断 iOS 已提交来电铃声播放');
    }
  }

  /// 仅停止应用自己的提示音，不改变媒体会话和振动。
  void _stopByTRTC() {
    final music = _playingMusic;
    if (music == null) return;
    // 先撤销续播资格，避免停止动作产生的完成事件重新启动铃声。
    _playingMusic = null;
    music.effects.setMusicObserver(music.id, null);
    music.effects.stopPlayMusic(music.id);
  }

  @visibleForTesting
  Future<ByteData> loadAsset(String path) => rootBundle.load(path);

  @visibleForTesting
  Future<String> getTempDirectory() async =>
      (await getTemporaryDirectory()).path;
}
