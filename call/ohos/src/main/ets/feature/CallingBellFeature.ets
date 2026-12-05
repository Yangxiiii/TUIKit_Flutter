// Plays dialing / ringing / hangup audio via @ohos.multimedia.media AVPlayer.
// Each AVPlayer instance is single-shot; we recreate per playback.
//
// Background-ringtone deferral: when the callee ringtone is requested while
// the app is in the background, AVPlayer may be denied audio focus. We mark
// `pendingRing` and re-fire on the next foreground transition (only if the
// call is still in `waiting`).
//
// 通过 @ohos.multimedia.media 的 AVPlayer 播放拨号 / 响铃 / 挂断音，每个 AVPlayer 实例只能播放一次，每次播放都会重新创建。
//
// 后台铃声延迟：当应用在后台时请求被叫铃声，AVPlayer 可能无法获取音频焦点。我们会标记 `pendingRing` 并在下次切到前台时重新触发（仅当通话仍处于 `waiting` 状态）。

import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { common } from '@kit.AbilityKit';
import {
  CallStore,
  CallParticipantStatus,
  CallMediaType,
  DeviceStore,
  AudioRoute,
} from '@tencentcloud/atomicxcore';
import { Constants } from '../common/Constants';
import { Logger } from '../common/utils/Logger';
import { Preferences } from '../common/utils/Preferences';
import { GlobalState } from '../state/GlobalState';
import { AppStateObserver } from './AppStateObserver';
import { CallStatusObserver } from './CallStatusObserver';

enum BellKind {
  dialing,
  ringing,
  hangup,
}

/** 随本机通话状态播放和停止拨号音、来电铃声及挂断音。 */
export class CallingBellFeature {
  private static instance: CallingBellFeature | null = null;
  private context: common.Context | null = null;
  private player: media.AVPlayer | null = null;
  private currentKind: BellKind | null = null;
  private looping: boolean = false;
  private customRingPath: string = '';
  private pendingRing: boolean = false;
  private appStateUnsubscribe: (() => void) | null = null;
  /** 停止或重新播放时废弃旧的播放器创建、文件读取及状态回调。 */
  private playbackGeneration: number = 0;

  static shared(): CallingBellFeature {
    if (!CallingBellFeature.instance) {
      CallingBellFeature.instance = new CallingBellFeature();
    }
    return CallingBellFeature.instance;
  }

  init(context: common.Context): void {
    if (this.context) {
      return;
    }
    this.context = context;
    // Stop both dialing and ringing as soon as the local user leaves `waiting`
    // (call accepted / rejected / cancelled / remote hung up before pickup).
    // atomicxcore exposes no typed listener for status changes — this bridge
    // is the only event source.
    //
    // 本地用户一旦离开 `waiting`（通话被接听/拒绝/取消/远端挂机未接听），就立即停止拨号和响铃。atomicxcore 没有提供类型化的状态监听器——这个桥接是唯一的事件来源。
    CallStatusObserver().addListener((status: CallParticipantStatus): void => {
      if (status === CallParticipantStatus.waiting) {
        return;
      }
      this.stopAll();
    });
  }

  setCustomRingFilePath(path: string): void {
    this.customRingPath = path ?? '';
    void Preferences.setCallingBellPath(this.customRingPath);
  }

  startDialing(): void {
    void this.startBell(BellKind.dialing, true);
  }

  /** Skipped in mute mode; deferred to foreground when app is currently background. */

  /* 静音模式下跳过；如果应用当前在后台，则延迟到前台再播放。 */
  startRinging(): void {
    if (GlobalState().enableMuteMode) {
      Logger.info('CallingBellFeature: mute mode enabled, skip ringing');
      return;
    }
    if (AppStateObserver().isBackground()) {
      Logger.info('CallingBellFeature: app is background, defer ringing');
      this.pendingRing = true;
      this.subscribeAppStateOnce();
      return;
    }
    void this.startBell(BellKind.ringing, true);
  }

  playHangupOnce(): void {
    void this.startBell(BellKind.hangup, false);
  }

  stopAll(): void {
    this.pendingRing = false;
    this.unsubscribeAppState();
    this.releasePlayer();
  }

  syncWithCallState(): void {
    const state = CallStore.shared().state;
    const selfStatus = state.selfInfo.status;
    const isInviter = state.activeCall.inviterId === state.selfInfo.id;

    if (selfStatus === CallParticipantStatus.waiting) {
      if (isInviter) {
        this.startDialing();
      } else {
        this.startRinging();
      }
    } else {
      this.stopAll();
    }
  }

  private subscribeAppStateOnce(): void {
    if (this.appStateUnsubscribe !== null) {
      return;
    }
    this.appStateUnsubscribe = AppStateObserver().addListener((isBackground: boolean): void => {
      if (isBackground) {
        return;
      }
      // Foreground transition. Only re-fire if still pending and the call is
      // still in `waiting` (user might have answered / rejected via the
      // system notification while we were backgrounded).
      //
      // 前台切换。仅在仍处于待处理且通话仍在 `waiting` 状态时重新触发（用户可能在我们后台时通过系统通知已接听/拒绝）。
      if (!this.pendingRing) {
        this.unsubscribeAppState();
        return;
      }
      const status = CallStore.shared().state.selfInfo.status;
      if (status !== CallParticipantStatus.waiting) {
        Logger.info('CallingBellFeature: pending ring dropped, status =', status);
        this.pendingRing = false;
        this.unsubscribeAppState();
        return;
      }
      if (GlobalState().enableMuteMode) {
        Logger.info('CallingBellFeature: mute mode enabled on resume, skip pending ring');
        this.pendingRing = false;
        this.unsubscribeAppState();
        return;
      }
      Logger.info('CallingBellFeature: app resumed, firing pending ring');
      this.pendingRing = false;
      this.unsubscribeAppState();
      void this.startBell(BellKind.ringing, true);
    });
  }

  private unsubscribeAppState(): void {
    if (this.appStateUnsubscribe !== null) {
      this.appStateUnsubscribe();
      this.appStateUnsubscribe = null;
    }
  }

  /** 只允许仍有效的播放请求启动铃声，已停止的请求会释放迟到的播放器。 */
  private async startBell(kind: BellKind, loop: boolean): Promise<void> {
    if (!this.context) {
      Logger.warn('CallingBellFeature.startBell: context not initialized');
      return;
    }
    this.releasePlayer();
    const generation = this.playbackGeneration;
    this.currentKind = kind;
    this.looping = loop;
    // 锁定请求时的媒体类型，异步创建播放器期间不能读取下一场来电的类型。
    const isVideo = CallStore.shared().state.activeCall.mediaType === CallMediaType.video;
    const fileName = CallingBellFeature.fileNameFor(kind, this.customRingPath, isVideo);

    // Force the audio route BEFORE play() so the bell never leaks out of the
    // earpiece. Aligned with iOS:
    //   dial   → mediaType.audio   ⇒ earpiece
    //            mediaType.video   ⇒ speakerphone
    //   ring   → speakerphone (always — iOS uses
    //            `setAudioSessionForRingtone()` + `overrideOutputAudioPort(.speaker)`
    //            to make the incoming ringtone audible regardless of the
    //            currently-selected device).
    //
    // 在 play() 之前强制音频路由，这样铃声就不会从听筒漏出来。与 iOS 一致：拨号 → mediaType.audio ⇒ 听筒，mediaType.video ⇒ 扬声器，铃声 →
    // 扬声器（始终如此——iOS 使用 `setAudioSessionForRingtone()` + `overrideOutputAudioPort(.speaker)`
    // 来让来电铃声无论当前选中设备都是可听的）。
    CallingBellFeature.applyAudioRouteFor(kind);

    try {
      const player = await media.createAVPlayer();
      if (generation !== this.playbackGeneration) {
        await player.release();
        return;
      }
      this.player = player;
      const fd = await this.context.resourceManager.getRawFd(fileName);
      // 读取铃声文件期间可能已取消来电，不能再启动已释放的播放器。
      if (this.player !== player) return;
      player.fdSrc = { fd: fd.fd, offset: fd.offset, length: fd.length };

      player.on('stateChange', (state: media.AVPlayerState): void => {
        if (this.player !== player) return;
        if (state === 'initialized') {
          // 拨号音与对端声音共用通话路由。AVPlayer 的普通媒体流不会随听筒选项切换。
          if (kind === BellKind.dialing) {
            player.audioRendererInfo = {
              usage: isVideo ? audio.StreamUsage.STREAM_USAGE_VIDEO_COMMUNICATION :
                audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION,
              rendererFlags: 0,
            };
          }
          void player.prepare();
        } else if (state === 'prepared') {
          player.loop = loop;
          void player.play();
        } else if (state === 'completed' && !loop) {
          this.releasePlayer();
        } else if (state === 'error') {
          Logger.error('CallingBellFeature: AVPlayer entered error state');
          this.releasePlayer();
        }
      });
      player.on('error', (err: Object): void => {
        if (this.player !== player) return;
        Logger.error('CallingBellFeature: AVPlayer error', err);
        this.releasePlayer();
      });
    } catch (e) {
      Logger.error('CallingBellFeature.startBell failed', e);
      if (generation === this.playbackGeneration) this.releasePlayer();
    }
  }

  /** 本地自定义仍优先；默认被叫铃声按当前场次的语音或视频选择。 */
  private static fileNameFor(kind: BellKind, customRingPath: string, isVideo: boolean): string {
    switch (kind) {
      case BellKind.dialing: return Constants.DEFAULT_DIALING_FILE;
      case BellKind.ringing:
        return customRingPath && customRingPath.length > 0
          ? customRingPath
          : (isVideo ? Constants.DEFAULT_VIDEO_RINGING_FILE : Constants.DEFAULT_RINGING_FILE);
      case BellKind.hangup: return Constants.DEFAULT_HANGUP_FILE;
      default: return Constants.DEFAULT_RINGING_FILE;
    }
  }

  private static applyAudioRouteFor(kind: BellKind): void {
    let route: AudioRoute;
    switch (kind) {
      case BellKind.ringing:
        route = AudioRoute.speakerphone;
        break;
      case BellKind.dialing: {
        const mediaType = CallStore.shared().state.activeCall.mediaType;
        route = mediaType === CallMediaType.video
          ? AudioRoute.speakerphone
          : AudioRoute.earpiece;
        break;
      }
      case BellKind.hangup:
      default:
        return;
    }
    try {
      DeviceStore.shared().setAudioRoute(route);
    } catch (e) {
      Logger.warn('CallingBellFeature.applyAudioRouteFor failed', e);
    }
  }

  /** 同步撤销当前播放器和还在初始化的播放请求，再异步释放系统资源。 */
  private releasePlayer(): void {
    this.playbackGeneration++;
    const p = this.player;
    this.player = null;
    this.currentKind = null;
    this.looping = false;
    if (!p) {
      return;
    }
    try {
      p.off('stateChange');
      p.off('error');
    } catch (_e) { /* ignore */ }
    void p.release().catch((e: Object): void => {
      Logger.warn('CallingBellFeature.release failed', e);
    });
  }
}
