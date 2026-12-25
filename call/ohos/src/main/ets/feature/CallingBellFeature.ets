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
import { commonEventManager, power } from '@kit.BasicServicesKit';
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
  /** 仅为已在前台开始准备的被叫铃声订阅息屏，随该播放器释放。 */
  private screenOffSubscriber: commonEventManager.CommonEventSubscriber | null = null;
  /** 同轮等待状态刷新不能补响，离开等待后允许同一群通话再次邀请。 */
  private silencedCallId: string | null = null;
  /** 本次拨号音在准备前绑定的用途。语音主叫手动外放时与腾讯外放音轨一致，不改变邀请类型。 */
  private dialingUsage: audio.StreamUsage = audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION;
  /** 只保存当前播放器已确认的输出，旧音轨回执不能确认新播放器。 */
  private voiceOutput: audio.DeviceType | undefined = undefined;
  /** 准备前已存在的通话音轨可能属于腾讯引擎，不能用来确认拨号音。 */
  private existingStreams: number[] | undefined = undefined;
  /** 只在新出现的语音音轨唯一时绑定，设备回调比音轨列表更直接。 */
  private voiceStreamId: number | undefined = undefined;
  /** 播放器已直接回报设备后，迟到的系统快照不能覆盖该回执。 */
  private receivedOutputEvent: boolean = false;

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

  /** 新呼叫按媒体类型选择初始设备，手动切换不重复走此入口。 */
  startDialing(): void {
    void this.startBell(BellKind.dialing, true);
  }

  /** 主叫等待时区分无拨号音和音轨尚未确认，后者不能用系统首选设备代替。 */
  dialingOutput(): audio.DeviceType | null | undefined {
    return this.currentKind === BellKind.dialing ? this.voiceOutput : null;
  }

  /** 主叫等待时按目标设备重建不同用途的拨号音，已匹配的重复选择继续播放。 */
  async confirmDialingOutput(target: audio.DeviceType, current: () => boolean): Promise<void> {
    const generation = this.playbackGeneration;
    const valid = (): boolean => generation === this.playbackGeneration && current() &&
      this.currentKind === BellKind.dialing;
    if (!valid()) return;
    // 真机上原语音音轨能回报扬声器但仍从听筒出音。等腾讯切换及外设回执后同时核对用途。
    const usage = target === audio.DeviceType.SPEAKER ? audio.StreamUsage.STREAM_USAGE_VIDEO_COMMUNICATION :
      audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION;
    const confirmed = await this.waitForOutput(target, valid, 3);
    if (!valid() || (confirmed && this.dialingUsage === usage)) return;
    const player = this.player;
    const previous = this.voiceOutput;
    if (previous !== undefined && previous !== audio.DeviceType.SPEAKER &&
      previous !== audio.DeviceType.EARPIECE) throw new Error('当前正在使用外接音频设备');
    // 首次准备尚未结束时从头切换，已播放则接续原进度。只重建本地铃声，不重设通话路由。
    const position = player?.state === 'playing' ? player.currentTime : 0;
    const retry = this.startBell(BellKind.dialing, true, position, current, usage);
    const retryGeneration = this.playbackGeneration;
    await retry;
    const sameCall = (): boolean => retryGeneration === this.playbackGeneration && current();
    const ready = await this.waitForOutput(target, sameCall, 10);
    if (!ready && current() && (sameCall() || this.currentKind === null)) {
      throw new Error('新拨号音轨未切换至所选设备');
    }
  }

  /** 每隔 40 毫秒复核一次，接通、取消或换场后不再操作新播放器。 */
  private async waitForOutput(target: audio.DeviceType, current: () => boolean, checks: number): Promise<boolean> {
    for (let i = 0; i <= checks && current(); i++) {
      if (this.player?.state === 'playing') {
        this.readVoiceStream();
        if (this.voiceOutput === target) return true;
      }
      if (i < checks) await new Promise<void>((resolve) => { setTimeout(resolve, 40); });
    }
    return false;
  }

  /** 仅按本次播放用途查找候选音轨，避免用另一条通话流确认回铃音。 */
  private voiceStreams(): audio.AudioRendererChangeInfo[] {
    return audio.getAudioManager().getStreamManager().getCurrentAudioRendererInfoArraySync()
      .filter((stream: audio.AudioRendererChangeInfo) => stream.rendererInfo.usage === this.dialingUsage);
  }

  /** 初次播放和重建后设备没有发生变化时，播放器可能不发事件，用新建音轨确认实际设备。 */
  private readVoiceStream(): void {
    const existing = this.existingStreams;
    if (this.receivedOutputEvent || existing === undefined) return;
    try {
      const streams = this.voiceStreams().filter((stream: audio.AudioRendererChangeInfo) =>
        this.voiceStreamId === undefined ? !existing.includes(stream.streamId) :
          stream.streamId === this.voiceStreamId);
      if (streams.length !== 1) return;
      this.voiceStreamId = streams[0].streamId;
      this.voiceOutput = streams[0].deviceDescriptors[0]?.deviceType ?? this.voiceOutput;
    } catch (error) {
      this.existingStreams = undefined;
      Logger.warn('读取拨号音输出失败', error);
    }
  }

  /** 直接监听本播放器的设备变化，系统音轨列表只补充没有设备事件的初始输出。 */
  private observeVoiceOutput(player: media.AVPlayer): void {
    try {
      player.on('audioOutputDeviceChangeWithInfo', (info: audio.AudioStreamDeviceChangeInfo): void => {
        if (this.player !== player || !info.devices.length) return;
        this.receivedOutputEvent = true;
        this.voiceOutput = info.devices[0].deviceType;
      });
    } catch (error) {
      Logger.warn('监听拨号音设备失败', error);
    }
    // 订阅与回读独立降级。无法获得旧音轨基线时，不能把已有的腾讯音轨当作新播放器。
    try {
      this.existingStreams = this.voiceStreams().map((stream: audio.AudioRendererChangeInfo) => stream.streamId);
    } catch (error) {
      Logger.warn('读取拨号前的语音音轨失败', error);
    }
  }

  /** 静音时跳过提示，后台新来电沿用系统通知，返回前台再检查待接听状态。 */
  startRinging(): void {
    if (this.silencedCallId === CallStore.shared().state.activeCall.callId) return;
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

  /** 离开本轮等待时清理静音和待播状态，允许下一轮重新响铃。 */
  stopAll(): void {
    this.silencedCallId = null;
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

  /** 只停本轮被叫铃声，保持振动、接听入口及后台通话任务。 */
  private silenceIncoming(generation: number): void {
    if (generation !== this.playbackGeneration || this.currentKind !== BellKind.ringing) return;
    const state = CallStore.shared().state;
    if (state.selfInfo.status !== CallParticipantStatus.waiting ||
      state.activeCall.inviterId === state.selfInfo.id) return;
    this.silencedCallId = state.activeCall.callId;
    this.pendingRing = false;
    this.unsubscribeAppState();
    // 同步作废正在取音源或准备播放的请求，异步释放已经出声的播放器。
    void this.releasePlayer();
  }

  /** 监听本轮开始后的息屏，普通切后台不触发。订阅建立前的快速息屏由电源状态补查。 */
  private observeScreenOff(generation: number): void {
    try {
      // 最低支持版本已提供同步创建接口，在请求播放器之前就建立监听。
      const event = commonEventManager.Support.COMMON_EVENT_SCREEN_OFF;
      const subscriber = commonEventManager.createSubscriberSync({ events: [event] });
      commonEventManager.subscribe(subscriber, (error, data) => {
        if (error?.code || !data) {
          Logger.warn('接收来电息屏事件失败', error);
          return;
        }
        if (data.event === event) this.silenceIncoming(generation);
      });
      this.screenOffSubscriber = subscriber;
      if (!power.isActive()) this.silenceIncoming(generation);
    } catch (error) {
      // 系统事件不可用时仍允许来电正常提示。
      Logger.warn('监听来电息屏失败', error);
    }
  }

  /** 后台新邀请仅在返回前台且仍然待接听时开始播放。 */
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
  private async startBell(kind: BellKind, loop: boolean, resumeMs?: number, current?: () => boolean,
    usage?: audio.StreamUsage): Promise<void> {
    if (!this.context) {
      Logger.warn('CallingBellFeature.startBell: context not initialized');
      return;
    }
    const released = this.releasePlayer();
    const generation = this.playbackGeneration;
    const valid = (): boolean => generation === this.playbackGeneration && (!current || current());
    this.currentKind = kind;
    this.looping = loop;
    if (kind === BellKind.ringing) {
      this.observeScreenOff(generation);
      if (!valid()) return;
    }
    // 锁定请求时的媒体类型，异步创建播放器期间不能读取下一场来电的类型。
    const isVideo = CallStore.shared().state.activeCall.mediaType === CallMediaType.video;
    const fileName = CallingBellFeature.fileNameFor(kind, this.customRingPath, isVideo);
    // 音频用途须在准备前确定。视频仍使用原外放用途，语音仅本次续播采用指定用途。
    this.dialingUsage = usage ?? (isVideo ? audio.StreamUsage.STREAM_USAGE_VIDEO_COMMUNICATION :
      audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION);

    // 只有首次响铃设置默认路由；恢复播放前等旧播放器释放同一音源。
    const voice = kind === BellKind.dialing && !isVideo;
    if (resumeMs === undefined) {
      CallingBellFeature.applyAudioRouteFor(kind);
    } else {
      await released;
      if (!valid()) return;
    }

    try {
      const player = await media.createAVPlayer();
      if (!valid()) {
        await player.release();
        return;
      }
      this.player = player;
      const fd = await this.context.resourceManager.getRawFd(fileName);
      // 读取铃声文件期间可能已取消来电，不能再启动已释放的播放器。
      if (!valid()) {
        if (this.player === player) void this.releasePlayer();
        return;
      }
      // 先注册监听再交付音源，避免本地文件立即就绪时漏掉初始化事件。
      if (voice) this.observeVoiceOutput(player);
      const fail = (err: Object): void => {
        if (this.player !== player) return;
        Logger.error('铃声播放器异常', err);
        void this.releasePlayer();
      };
      player.on('stateChange', (state: media.AVPlayerState): void => {
        if (this.player !== player) return;
        if (!valid()) {
          void this.releasePlayer();
          return;
        }
        if (state === 'initialized') {
          // 拨号音与对端声音共用通话路由。AVPlayer 的普通媒体流不会随听筒选项切换。
          if (kind === BellKind.dialing) {
            player.audioRendererInfo = {
              usage: this.dialingUsage,
              rendererFlags: 0,
            };
          }
          void player.prepare().catch(fail);
        } else if (state === 'prepared') {
          player.loop = loop;
          // 定位失败时仍从头播放，避免切换设备后整场静音。
          if (resumeMs !== undefined && resumeMs > 0 && resumeMs < player.duration) {
            try {
              player.seek(resumeMs);
            } catch (error) {
              Logger.warn('恢复拨号音进度失败', error);
            }
          }
          void player.play().catch(fail);
        } else if (state === 'playing' && voice) {
          this.readVoiceStream();
        } else if (state === 'completed' && !loop) {
          this.releasePlayer();
        } else if (state === 'error') {
          Logger.error('CallingBellFeature: AVPlayer entered error state');
          this.releasePlayer();
        }
      });
      player.on('error', fail);
      player.fdSrc = { fd: fd.fd, offset: fd.offset, length: fd.length };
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
  private async releasePlayer(): Promise<void> {
    this.playbackGeneration++;
    // 先废弃事件序号，系统注销期间到达的回调不得影响下一通。
    const subscriber = this.screenOffSubscriber;
    this.screenOffSubscriber = null;
    if (subscriber) {
      try {
        commonEventManager.unsubscribe(subscriber);
      } catch (error) {
        Logger.warn('注销来电息屏监听失败', error);
      }
    }
    this.voiceOutput = undefined;
    this.existingStreams = undefined;
    this.voiceStreamId = undefined;
    this.receivedOutputEvent = false;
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
      p.off('audioOutputDeviceChangeWithInfo');
    } catch (_e) { /* 播放器释放时会一并清理未解绑的回调。 */ }
    await p.release().catch((e: Object): void => {
      Logger.warn('CallingBellFeature.release failed', e);
    });
  }
}
