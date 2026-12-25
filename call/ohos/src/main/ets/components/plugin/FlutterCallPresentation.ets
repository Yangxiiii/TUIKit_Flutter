import { common } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { audio } from '@kit.AudioKit';
import deviceInfo from '@ohos.deviceInfo';
import { MethodChannel } from '@ohos/flutter_ohos';
import {
  AudioRoute, CallMediaType, CallParams, CallParticipantInfo, CallParticipantStatus, CallState, CallStore,
  DeviceStatus, DeviceStore, LoginStore, NetworkQuality,
} from '@tencentcloud/atomicxcore';
import { Permission } from '../../common/utils/Permission';
import { Logger } from '../../common/utils/Logger';
import { TimerUtil } from '../../common/utils/TimerUtil';
import { isWaitingCallForeground, prepareWaitingCallMedia } from '../../common/utils/WaitingCallMedia';
import { CallingBellFeature } from '../../feature/CallingBellFeature';
import { CallingVibratorFeature } from '../../feature/CallingVibratorFeature';
import { CallStatusObserver } from '../../feature/CallStatusObserver';
import { RouterManager } from '../../manager/RouterManager';
import { NetworkQualityToastManager } from '../../manager/NetworkQualityToastManager';
import { CallEndedFlag } from '../../state/CallEndedFlag';
import { CallRoute, ViewState } from '../../state/ViewState';

/** 将单聊和多人展示交给 Flutter，设备、成员和信令仍取自鸿蒙 SDK。 */
export class FlutterCallPresentation {
  /** 主叫和等待中的受邀者均计入腾讯群通话人数上限。 */
  private static readonly maxParticipants: number = 9;
  /** 群聊或临时多人主叫的未接结果展示时长，单位为毫秒。 */
  private static readonly unansweredDurationMs: number = 10000;
  /** 只在接通后的两秒内修复迟到的摄像头状态。 */
  private static readonly cameraHandoffDurationMs: number = 2000;
  /** 页面会话序号只随通话开始和结束变化，SDK 更新信令 ID 时沿用原序号。 */
  private presentationSequence: number = 0;
  private presentationId: string = '';
  /** 权限、设备或信令未返回前，结束和再次接听都会使旧动作失效。 */
  private answerRevision: number = 0;
  /** 已拒接但 SDK 仍可能报告本机接通，仅在原展示及通话内补挂一次。 */
  private declinedCallId: string = '';
  /** 等待通话信令的上限，单位毫秒，不重发原请求。 */
  private static readonly signalTimeoutMs: number = 10000;
  /** SDK 当前信令标识只用于记录确认阶段的更新，不参与按钮校验。 */
  private observedSdkCallId: string = '';
  /** 默认设备按展示和等待/接通阶段各准备一次。 */
  private initializedId: string = '';
  /** 等待页已完成的主动选择由原生记录，接通后交给单聊准备或多人会控。 */
  private readonly selectedWaitingDevices: Map<string, boolean> = new Map<string, boolean>();
  /** 权限或 SDK 回包尚未完成时，同一设备不重复执行，接听等待现有操作。 */
  private readonly waitingDeviceChanges: Map<string, Promise<void>> = new Map<string, Promise<void>>();
  /** 单聊语音接通后的镜头复核，已开始的原生开启操作先于随后点按的关闭收尾。 */
  private connectedVoiceCamera: Promise<boolean> | null = null;
  /** 原生回读使用同一接通期限，空闲、换场或本人操作后不再补开。 */
  private cameraHandoffUntil: number = 0;
  /** SDK 在正式 ID 到达后才开始交接，后续只能恢复原场次。 */
  private cameraHandoffCallId: string = '';
  /** 限制实际恢复次数，避免 SDK 重复上报关闭时循环开启摄像头。 */
  private cameraHandoffAttempts: number = 0;
  /** 接通后本人再次操作镜头，等待期选择不能再启动采集。 */
  private connectedCameraSelected: boolean = false;
  /** 同一展示只等待它自己已经提交的本地采集，换场立即丢弃引用。 */
  private waitingMedia: Promise<boolean> | null = null;
  /** 原生 SDK 时长暂未更新时，使用接通时间补齐展示，单位为毫秒。 */
  private connectedAt: number = 0;
  /** 无人接听前的主叫群快照，SDK 清空成员后仍可还原头像。 */
  private outgoingGroup: Map<string, Object> | null = null;
  /** 本场已经进入 SDK 成员列表的账号；离开后不能再用初始邀请名单补回。 */
  private readonly observedGroupParticipants: Set<string> = new Set<string>();
  /** SDK 已终结的多人通话只读结果，到期或离开后丢弃。 */
  private unanswered: Map<string, Object> | null = null;
  /** 由原生结果持有计时，Flutter 全屏、小窗和快照回读共用原截止时间。 */
  private unansweredTimer: number | undefined = undefined;

  private readonly channel: MethodChannel;
  private readonly context: common.UIAbilityContext;
  /** 系统外设选择器只在用户点外设入口后创建，供窗口存续期间回收和复用。 */
  private audioPicker: avSession.AVCastPickerHelper | null = null;
  /** 内置路由切换和恢复按顺序执行，避免旧通话的清理覆盖新通话的选择。 */
  private audioOutputTransition: Promise<void> = Promise.resolve();
  /** 通话发起的音频会话由本类释放，SDK 或其他功能已激活的会话保持有效。 */
  private ownsAudioSession: boolean = false;
  /** 共享音频会话原有的默认设备，退出通话展示后恢复。 */
  private previousAudioOutput: audio.DeviceType | null = null;
  /** 用户已操作音频输出时，迟到的单聊媒体初始化不再设置默认路由。 */
  private audioOutputSelected: boolean = false;
  /** 构建指定原生回退时，视频全屏不经过 Flutter 的纹理合成。 */
  private readonly nativeVideo: boolean;

  constructor(channel: MethodChannel, context: common.UIAbilityContext, nativeVideo: boolean) {
    this.channel = channel;
    this.context = context;
    this.nativeVideo = nativeVideo;
  }

  /** Flutter 承载单聊和多人页面。显式视频回退时继续使用原生窗口。 */
  present(route: CallRoute, unansweredCallId?: string): boolean {
    if (route === CallRoute.none) {
      const outgoing = this.outgoingGroup;
      // SDK 偶尔重复上报结束，同场终态继续使用已冻结的结果。
      if (this.unanswered !== null && unansweredCallId === this.unanswered.get('callId')) return false;
      const result = unansweredCallId !== undefined && unansweredCallId.length > 0 &&
        outgoing?.get('callId') === unansweredCallId &&
        this.connectedAt === 0 ? outgoing : null;
      result?.set('unanswered', true);
      this.clearPresentation(result);
      return false;
    }
    const state = CallStore.shared().state;
    const call = state.activeCall;
    if (this.usesNativeVideoWindow(route, call.mediaType)) {
      // 让 ArkUI 窗口直接合成 SDK 的视频 Surface，避免嵌入 Flutter 纹理后画面不可见。
      if (this.presentationId.length > 0 || this.unanswered !== null) {
        this.clearPresentation();
        NetworkQualityToastManager.start();
      }
      return false;
    }
    // 主叫振铃时信令标识可能未回填，Flutter 页面仍用独立展示序号接管。
    const outgoingWaiting = route === CallRoute.fullView && call.mediaType !== undefined &&
      state.selfInfo.status === CallParticipantStatus.waiting && state.selfInfo.id.length > 0 &&
      call.inviterId === state.selfInfo.id && call.inviteeIds.length > 0;
    if (call.callId.length === 0 && !outgoingWaiting) {
      return false;
    }
    this.cancelUnansweredTimer();
    this.unanswered = null;
    if (this.presentationId.length === 0) {
      // 原生路由在结束时清空；同一通话的横幅与全屏沿用同一页面会话。
      this.presentationId = (++this.presentationSequence).toString();
      this.observedSdkCallId = call.callId;
    }
    // 弱网提示由共享 Flutter 操作区展示，停止原生 Toast 防止重复提示。
    NetworkQualityToastManager.stop();
    if (route === CallRoute.fullView) this.initializeFullViewMedia(state);
    this.channel.invokeMethod('harmonyPresentationChanged', true);
    return true;
  }

  /** 回退模式保留 Flutter 来电横幅，打开全屏后才切到原生窗口。 */
  private usesNativeVideoWindow(route: CallRoute, mediaType: CallMediaType | undefined): boolean {
    return this.nativeVideo && route === CallRoute.fullView && mediaType === CallMediaType.video;
  }

  /** 使旧浮层操作失效并通知 Flutter 移除界面。跨到原生窗口时保持同一通话。 */
  private clearPresentation(result: Map<string, Object> | null = null): void {
    this.cancelUnansweredTimer();
    this.presentationId = '';
    this.answerRevision++;
    this.declinedCallId = '';
    this.observedSdkCallId = '';
    this.initializedId = '';
    this.selectedWaitingDevices.clear();
    this.waitingDeviceChanges.clear();
    this.connectedVoiceCamera = null;
    this.cameraHandoffUntil = 0;
    this.cameraHandoffCallId = '';
    this.cameraHandoffAttempts = 0;
    this.connectedCameraSelected = false;
    this.waitingMedia = null;
    this.connectedAt = 0;
    this.outgoingGroup = null;
    this.observedGroupParticipants.clear();
    this.unanswered = result;
    this.audioPicker = null;
    this.audioOutputSelected = false;
    this.audioOutputTransition = this.audioOutputTransition.then((): Promise<void> => this.restoreAudioOutput());
    // 冻结结果时只启动一次，旧计时到期时不能撤掉新的来电或重呼页面。
    if (result !== null) {
      this.unansweredTimer = TimerUtil.delay(FlutterCallPresentation.unansweredDurationMs, (): void => {
        if (this.unanswered === result) this.dismissUnanswered();
      });
    }
    this.channel.invokeMethod('harmonyPresentationChanged', result !== null);
  }

  /** 切换展示或卸载宿主时撤销旧计时，避免向已解绑的通道发送通知。 */
  private cancelUnansweredTimer(): void {
    if (this.unansweredTimer === undefined) return;
    TimerUtil.cancelDelay(this.unansweredTimer);
    this.unansweredTimer = undefined;
  }

  /** 卸载宿主只清除本实例的结果和计时，通话状态仍归原生 SDK。 */
  dispose(): void {
    this.cancelUnansweredTimer();
    this.unanswered = null;
  }

  /** 切号或关闭旧结果只清理结果页，当前通话仍由 SDK 负责回收。 */
  dismissUnanswered(): void {
    if (this.unanswered !== null) this.clearPresentation();
  }

  /** 只读投影共享界面需要的资料和设备事实。铃声监听沿用原生接通状态。 */
  snapshot(): Map<string, Object> | null {
    if (this.unanswered !== null) return this.unanswered;
    if (this.presentationId.length === 0) return null;
    const state = CallStore.shared().state;
    const call = state.activeCall;
    const self = state.selfInfo;
    // SDK 状态可先于结束事件回到空闲，原生收起后立即停止投影旧场次。
    CallStatusObserver().notify(self.status);
    if (this.presentationId.length === 0 || ViewState().router === CallRoute.none) return null;
    // 等待中的拒接可能与接通交叉，消费一次结束意图，不重开全屏和采集。
    if (self.status === CallParticipantStatus.accept && this.declinedCallId.length > 0 &&
      this.declinedCallId === call.callId) {
      this.declinedCallId = '';
      const id = this.presentationId;
      void this.action(id, 'end').catch((error: Error): void => {
        if (this.isCurrent(id)) {
          Logger.warn('接通后补挂失败', error);
          const message = new Map<string, Object>();
          message.set('message', '挂断失败，请重试');
          this.channel.invokeMethod('harmonyToast', message);
        }
      });
    }
    // 原生回退模式下，SDK 补齐早期缺失的媒体类型后仍须交还窗口。
    if (this.usesNativeVideoWindow(ViewState().router, call.mediaType)) {
      RouterManager.showCallingView();
      return null;
    }
    // 后台预建全屏没有权限启动采集，宿主回到前台后的快照重新尝试。
    if (ViewState().router === CallRoute.fullView) this.initializeFullViewMedia(state);
    if (call.callId.length > 0 && call.callId !== this.observedSdkCallId) {
      Logger.info('Flutter call signaling identifier updated within the same presentation');
      this.observedSdkCallId = call.callId;
    }
    const device = DeviceStore.shared().state;
    // 为接通后时长暂未更新的 SDK 版本补齐本地时钟。
    const accepted = self.status === CallParticipantStatus.accept;
    if (accepted && this.connectedAt === 0) {
      this.connectedAt = Date.now() - call.duration * 1000;
      // 从系统通知接听也应进入全屏，并初始化本通话的媒体设备。
      if (ViewState().router === CallRoute.banner) {
        RouterManager.showCallingView();
        if (this.presentationId.length === 0) return null;
      }
    }
    const group = this.isGroupCall(state);
    const targetId = call.inviterId === self.id ? call.inviteeIds[0] ?? '' : call.inviterId;
    // 用信令的对端标识绑定姓名和组织；只有标识尚未下发的单聊才回退到参与者列表。
    const peer = state.allParticipants.find((user: CallParticipantInfo): boolean =>
      targetId.length > 0 ? user.id === targetId : !group && user.id !== self.id);
    const peerId = peer?.id ?? targetId;
    // Flutter 接管时没有原生子窗观察者，轮询快照也需补齐身份资料。
    const view = ViewState();
    view.refreshPeerOrganization(call, self, true);
    const peerData = this.user(peer, peerId, peer?.isCameraOpened === true);
    peerData.set('organization', view.organizationFor(self.id, call.callId, peerId));
    // 平台通道只传共享组件所需的只读值，不传登录凭证或 SDK 对象。
    const data = new Map<string, Object>();
    data.set('id', this.presentationId);
    data.set('banner', ViewState().router === CallRoute.banner && !accepted);
    data.set('video', call.mediaType === CallMediaType.video);
    data.set('accepted', accepted);
    data.set('incoming', !accepted && call.inviterId !== self.id);
    data.set('microphone', device.microphoneStatus === DeviceStatus.on);
    const microphoneChoice = this.selectedWaitingDevices.get('microphone');
    const cameraChoice = this.selectedWaitingDevices.get('camera');
    if (microphoneChoice !== undefined) data.set('waitingMicrophoneChoice', microphoneChoice);
    if (cameraChoice !== undefined) data.set('waitingCameraChoice', cameraChoice);
    data.set('speaker', this.isSpeakerActive(call.mediaType));
    data.set('duration', accepted ? Math.max(call.duration, Math.floor((Date.now() - this.connectedAt) / 1000)) : 0);
    data.set('selfPoor', this.isPoor(state.networkQualities.get(self.id)));
    data.set('peerPoor', this.isPoor(state.networkQualities.get(peerId)));
    data.set('self', this.user(self, self.id, this.localCameraOn(state)));
    data.set('peer', peerData);
    if (group) {
      data.set('callId', call.callId);
      // 云端录制使用同一原生场次的字符串房间号，Flutter 的通话 Store 不持有该场次。
      data.set('roomId', call.roomId);
      data.set('groupId', call.chatGroupId);
      // 部分鸿蒙 SDK 在接通后返回十位 Unix 秒，桥接值统一为毫秒。
      const start = call.startTime;
      const startMs = start >= 1000000000 && start < 10000000000 ? start * 1000 : start;
      data.set('connectedAtMs', startMs > 0 ? startMs : this.connectedAt);
      data.set('chatGroup', call.chatGroupId.length > 0);
      data.set('inviterId', call.inviterId);
      // 主叫只为初始邀请范围之外的实际参会成员单独创建记录。
      data.set('inviteeIds', call.inviteeIds);
      const occupied = this.occupiedGroupIds(state);
      data.set('members', this.groupMembers(state, occupied));
      // 只缓存仍在等候的本组主叫，接通后不能恢复无人接听的结果页。
      if (!accepted && self.id.length > 0 && self.id === call.inviterId &&
        call.callId.length > 0 && self.status === CallParticipantStatus.waiting) {
        // 结果页仍显示原来呼叫过的成员，历史名单只用于展示和显式重呼。
        this.outgoingGroup = new Map<string, Object>(data);
        this.outgoingGroup.set('members', this.groupMembers(
          state, new Set<string>([self.id, ...call.inviteeIds, ...Array.from(occupied)])));
      }
    }
    return data;
  }

  /** SDK 群来源或独立多人标记决定是否进入共享会控。 */
  private isGroupCall(state: CallState): boolean {
    const call = state.activeCall;
    return call.chatGroupId.length > 0 || call.inviteeIds.length > 1 || ViewState().temporaryMulti;
  }

  /** 选人和提交共用实际占位；振铃时仅为尚未收到 SDK 成员状态的初始邀请补位。 */
  private occupiedGroupIds(state: CallState): Set<string> {
    const occupied = new Set<string>([state.selfInfo.id]);
    state.allParticipants.forEach((member: CallParticipantInfo): void => {
      if (member.id.length === 0) return;
      this.observedGroupParticipants.add(member.id);
      if (member.status !== CallParticipantStatus.none) occupied.add(member.id);
    });
    if (state.selfInfo.status === CallParticipantStatus.waiting) {
      // SDK 有时先给信令名单。已经出现又被移除的成员以实际终态为准。
      const call = state.activeCall;
      [call.inviterId, ...call.inviteeIds].forEach((id: string): void => {
        if (id.length > 0 && !this.observedGroupParticipants.has(id)) occupied.add(id);
      });
    }
    return occupied;
  }

  /** 按信令名单顺序投影需要展示的人员，媒体状态取自 SDK 实时成员。 */
  private groupMembers(state: CallState, visible: Set<string>): Array<Map<string, Object>> {
    const call = state.activeCall;
    const self = state.selfInfo;
    const device = DeviceStore.shared().state;
    const ids = new Set<string>([call.inviterId, ...call.inviteeIds, ...Array.from(visible)]);
    const members: Array<Map<string, Object>> = [];
    ids.forEach((id: string): void => {
      if (id.length === 0 || !visible.has(id) || members.length >= FlutterCallPresentation.maxParticipants) return;
      const local = id === self.id;
      const member = local ? self : state.allParticipants.find((row: CallParticipantInfo): boolean => row.id === id);
      const joined = member?.status === CallParticipantStatus.accept;
      const data = this.user(member, id, joined &&
        (local ? device.cameraStatus === DeviceStatus.on : member?.isCameraOpened === true));
      data.set('organization', ViewState().organizationFor(self.id, call.callId, id));
      data.set('joined', joined);
      data.set('microphone', joined &&
        (local ? device.microphoneStatus === DeviceStatus.on : member?.isMicrophoneOpened === true));
      data.set('volume', joined ? state.speakerVolumes[id] ?? 0 : 0);
      members.push(data);
    });
    return members;
  }

  /** 向原多人场次发邀请，等待中的主叫也可提交；人数以原生最新状态复核。 */
  async invite(presentationId: string, callId: string, accountId: string, userIds: string[],
    userData: string = ''): Promise<number> {
    const store = CallStore.shared();
    const state = store.state;
    const self = state.selfInfo;
    const call = state.activeCall;
    // 等待阶段 SDK 可能尚未回填信令 ID，展示序号仍可校验场次。
    const outgoingWaiting = self.status === CallParticipantStatus.waiting && call.inviterId === self.id;
    const connected = self.status === CallParticipantStatus.accept && call.callId.length > 0;
    if (!this.isCurrent(presentationId) || (callId.length > 0 && call.callId !== callId) ||
      call.mediaType === undefined || (!outgoingWaiting && !connected) ||
      accountId.length === 0 || self.id !== accountId || LoginStore.shared().state.loginUserInfo?.userID !== accountId ||
      !this.isGroupCall(state)) {
      return 101002;
    }
    const occupied = this.occupiedGroupIds(state);
    const targets = Array.from(new Set<string>(userIds)).filter((id: string): boolean => !occupied.has(id));
    if (targets.length === 0) return 101002;
    if (occupied.size + targets.length > FlutterCallPresentation.maxParticipants) return 101010;
    // 仅设置本批邀请的透传，群归属和通话场次仍取原生当前会话。
    const params = userData ? new CallParams() : undefined;
    if (params !== undefined) params.userData = userData;
    await store.invite(targets, params);
    return 0;
  }

  /** 按当前媒体类型查询实际首选输出和可用外设，设备断开后不再显示其入口。 */
  audioOutputs(presentationId: string): Map<string, Object> | null {
    const media = CallStore.shared().state.activeCall.mediaType;
    if (!this.isCurrent(presentationId) || (media !== CallMediaType.audio && media !== CallMediaType.video)) {
      return null;
    }
    const routing = audio.getAudioManager().getRoutingManager();
    const outputs = routing.getAvailableDevices(audio.DeviceUsage.CALL_OUTPUT_DEVICES);
    const external = outputs.some((device: audio.AudioDeviceDescriptor): boolean =>
      device.deviceType !== audio.DeviceType.EARPIECE && device.deviceType !== audio.DeviceType.SPEAKER);
    const current = this.callOutput(media);
    const result = new Map<string, Object>([['external', external]]);
    if (current === audio.DeviceType.SPEAKER) result.set('current', 'speaker');
    else if (current === audio.DeviceType.EARPIECE) result.set('current', 'earpiece');
    else if (current !== undefined && external) result.set('current', 'external');
    return result;
  }

  /** 按钮和菜单共用正在播放的拨号音回执，接通后继续读取系统通话路由。 */
  private callOutput(media: CallMediaType): audio.DeviceType | undefined {
    if (media === CallMediaType.audio && this.waitingVoiceCaller()) {
      const output = CallingBellFeature.shared().dialingOutput();
      if (output !== null) return output;
    }
    return this.preferredCallOutput(media);
  }

  /** 被叫铃声、视频和已接通的腾讯音轨不参与语音拨号音补偿。 */
  private waitingVoiceCaller(): boolean {
    const state = CallStore.shared().state;
    return state.selfInfo.status === CallParticipantStatus.waiting &&
      state.activeCall.mediaType === CallMediaType.audio && state.activeCall.inviterId === state.selfInfo.id;
  }

  /** 查询当前媒体类型对应的系统首选设备。 */
  private preferredCallOutput(media: CallMediaType): audio.DeviceType | undefined {
    const renderer: audio.AudioRendererInfo = {
      usage: media === CallMediaType.video
        ? audio.StreamUsage.STREAM_USAGE_VIDEO_COMMUNICATION : audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION,
      rendererFlags: 0,
    };
    return audio.getAudioManager().getRoutingManager().getPreferredOutputDeviceForRendererInfoSync(renderer)[0]?.deviceType;
  }

  /** 手动切换后用系统输出更新按钮，系统暂时无法查询时沿用 SDK。 */
  private isSpeakerActive(media: CallMediaType | undefined): boolean {
    if (this.audioOutputSelected && media !== undefined) {
      try {
        const current = this.callOutput(media);
        if (current !== undefined || this.waitingVoiceCaller()) return current === audio.DeviceType.SPEAKER;
      } catch (error) {
        // 音频服务暂不可用时仍需向 Flutter 提供通话快照。
      }
    }
    return DeviceStore.shared().state.currentAudioRoute === AudioRoute.speakerphone;
  }

  /** 权限返回后只等待原展示的设备，不在此处提交信令。 */
  private async prepareAnswer(id: string, revision: number, mediaType: CallMediaType): Promise<boolean> {
    if (!await Permission.hasPermission(this.context, mediaType) ||
      !this.isCurrent(id) || revision !== this.answerRevision) return false;
    await this.waitingMedia;
    await Promise.allSettled(Array.from(this.waitingDeviceChanges.values()));
    return true;
  }

  /** 超时仅结束本次等待，实际是否接通或结束由原生状态回读确认。 */
  private async waitForSignal<T>(operation: Promise<T>): Promise<T> {
    let timer: number = -1;
    try {
      const timeout = new Promise<T>((_resolve, reject): void => {
        timer = setTimeout((): void => reject(new Error('通话操作超时')), FlutterCallPresentation.signalTimeoutMs);
      });
      return await Promise.race([operation, timeout]);
    } finally {
      clearTimeout(timer);
    }
  }

  /** 将 Flutter 按钮转为当前通话的 SDK 操作，权限返回后再次校验通话标识。 */
  async action(presentationId: string, action: string): Promise<void> {
    if (action === 'end' && this.unanswered?.get('id') === presentationId) {
      this.dismissUnanswered();
      return;
    }
    if (!this.isCurrent(presentationId)) {
      // 已结束或换场时不能把未执行的到期挂断回报为成功。
      if (action === 'endAtDurationLimit') throw new Error('原通话已结束');
      Logger.warn('Flutter call action ignored for inactive call:', action);
      return;
    }
    Logger.info('Flutter call action:', action);
    const store = CallStore.shared();
    switch (action) {
      case 'expand':
        RouterManager.showCallingView();
        break;
      case 'accept': {
        // 权限弹窗结束时，原邀请可能已取消或在其他设备接听。
        const callId = store.state.activeCall.callId;
        if (callId.length === 0 || store.state.selfInfo.status !== CallParticipantStatus.waiting ||
          store.state.activeCall.inviterId === store.state.selfInfo.id) return;
        const revision = ++this.answerRevision;
        this.declinedCallId = '';
        const mediaType = store.state.activeCall.mediaType ?? CallMediaType.audio;
        // 权限和媒体准备共用一段等待时间，超时后的授权结果不再触发接听。
        const ready = await this.waitForSignal(this.prepareAnswer(presentationId, revision, mediaType));
        if (!ready) return;
        if (revision !== this.answerRevision || !this.isCurrent(presentationId) ||
          store.state.activeCall.callId !== callId || store.state.selfInfo.status !== CallParticipantStatus.waiting) return;
        try {
          await this.waitForSignal(store.accept());
        } catch (error) {
          // 接听已被拒接取代时不再显示旧错误，真实接通优先于缺失的成功回执。
          if (revision !== this.answerRevision || !this.isCurrent(presentationId)) return;
          if (CallStore.shared().state.selfInfo.status !== CallParticipantStatus.accept) {
            throw new Error((error as Error).message);
          }
        }
        if (revision !== this.answerRevision || !this.isCurrent(presentationId) ||
          store.state.activeCall.callId !== callId) return;
        CallingBellFeature.shared().stopAll();
        CallingVibratorFeature.shared().stop();
        RouterManager.showCallingView();
        break;
      }
      case 'endAtDurationLimit': {
        if (store.state.selfInfo.status !== CallParticipantStatus.accept) {
          throw new Error('原通话未接通');
        }
        // 本端挂断由 Flutter 显示专用提示，避免原生再提示对方挂断。
        CallEndedFlag().markSelfEnded();
        try {
          await store.hangup();
        } catch (error) {
          if (this.isCurrent(presentationId)) CallEndedFlag().clear();
          // ArkTS 要求抛出明确的 Error，保留 SDK 消息供 Flutter 错误回调使用。
          throw new Error((error as Error).message);
        }
        break;
      }
      case 'end': {
        const revision = ++this.answerRevision;
        const reject = store.state.selfInfo.status === CallParticipantStatus.waiting &&
          store.state.activeCall.inviterId !== store.state.selfInfo.id;
        this.declinedCallId = reject ? store.state.activeCall.callId : '';
        CallEndedFlag().markSelfEnded();
        if (reject) {
          CallingBellFeature.shared().stopAll();
          CallingVibratorFeature.shared().stop();
        }
        try {
          await this.waitForSignal(reject ? store.reject() : store.hangup());
        } catch (error) {
          if (!this.isCurrent(presentationId) || revision !== this.answerRevision) return;
          CallEndedFlag().clear();
          throw new Error((error as Error).message);
        }
        break;
      }
      case 'microphone':
      case 'camera':
        await this.toggleDevice(presentationId, action);
        break;
      case 'speaker':
        await this.selectBuiltInAudioOutput(presentationId,
          this.isSpeakerActive(store.state.activeCall.mediaType) ? AudioRoute.earpiece : AudioRoute.speakerphone);
        break;
      case 'selectSpeaker':
        await this.selectBuiltInAudioOutput(presentationId, AudioRoute.speakerphone);
        break;
      case 'selectEarpiece':
        await this.selectBuiltInAudioOutput(presentationId, AudioRoute.earpiece);
        break;
      case 'selectExternalAudio':
        // 鸿蒙的公开设备接口只能直接选择内置路由，外设交由系统设备选择器。
        if (this.audioOutputs(presentationId)?.get('external') !== true) {
          throw new Error('当前没有可用的外接音频设备');
        }
        this.audioPicker ??= new avSession.AVCastPickerHelper(this.context);
        // 与创建 AVSession 时的媒体类型一致，语音外设不走视频会话。
        const sessionType: avSession.AVSessionType =
          store.state.activeCall.mediaType === CallMediaType.video ? 'video_call' : 'voice_call';
        await this.audioPicker.select({ sessionType: sessionType });
        break;
      case 'flip':
        if (DeviceStore.shared().state.cameraStatus === DeviceStatus.on) ViewState().flipCamera();
        break;
    }
  }

  /** 等默认设备准备结束再按真实值切换，避免迟到的默认动作覆盖本人选择。 */
  private async toggleDevice(presentationId: string, device: string): Promise<void> {
    if (ViewState().router !== CallRoute.fullView || this.waitingDeviceChanges.has(device)) return;
    const store = CallStore.shared();
    const status = store.state.selfInfo.status;
    const waiting = status === CallParticipantStatus.waiting;
    const operation = this.applyDeviceToggle(presentationId, device, status);
    if (waiting) this.waitingDeviceChanges.set(device, operation);
    try {
      await operation;
    } finally {
      if (this.waitingDeviceChanges.get(device) === operation) this.waitingDeviceChanges.delete(device);
    }
  }

  /** 权限返回后复核原展示和阶段，成功后才保存接通需要的设备选择。 */
  private async applyDeviceToggle(presentationId: string, device: string,
    status: CallParticipantStatus): Promise<void> {
    const state = CallStore.shared().state;
    const current = (): boolean => this.isCurrent(presentationId) && ViewState().router === CallRoute.fullView;
    const sameStage = (): boolean => current() && state.selfInfo.status === status &&
      status !== CallParticipantStatus.none;
    if (!sameStage()) return;
    const devices = DeviceStore.shared();
    const camera = device === 'camera';
    const isOn = (): boolean => (camera ? devices.state.cameraStatus : devices.state.microphoneStatus) === DeviceStatus.on;
    // 点按与默认采集回包可能交错，目标按点按时的状态确定。
    const enabled = camera ? !this.localCameraOn(state) : !isOn();
    await this.waitingMedia;
    if (!sameStage()) return;
    if (camera && status === CallParticipantStatus.accept) {
      this.connectedCameraSelected = true;
      await this.connectedVoiceCamera;
      if (!sameStage()) return;
    }
    const close = (): void => {
      if (camera) devices.closeLocalCamera();
      else devices.closeLocalMicrophone();
    };
    if (enabled && !isOn()) {
      // 隐藏或换场后不会弹授权，也不允许迟到授权重新启动采集。
      const waiting = status === CallParticipantStatus.waiting;
      if (waiting && (!await isWaitingCallForeground(this.context) || !sameStage())) return;
      const allowed = camera ? await Permission.requestCameraInCall(this.context) :
        await Permission.hasPermission(this.context, CallMediaType.audio);
      if (!allowed || (waiting && !await isWaitingCallForeground(this.context)) || !sameStage()) return;
      if (camera) await devices.openLocalCamera(ViewState().isFrontCamera);
      else await devices.openLocalMicrophone();
      // 只回收空闲时落地的旧采集，新通话中的设备由新场次管理。
      if (state.selfInfo.status === CallParticipantStatus.none) close();
    } else if (!enabled) {
      close();
    }
    if (current() && status === CallParticipantStatus.waiting) {
      if (isOn() === enabled) this.selectedWaitingDevices.set(device, enabled);
    }
  }

  /** 串行处理内置设备选择，同时更新腾讯 SDK 和鸿蒙通话音频会话。 */
  private selectBuiltInAudioOutput(presentationId: string, route: AudioRoute): Promise<void> {
    this.audioOutputSelected = true;
    const selection = this.audioOutputTransition.then(async (): Promise<void> => {
      if (!this.isCurrent(presentationId)) return;
      const speaker = route === AudioRoute.speakerphone;
      const target = speaker ? audio.DeviceType.SPEAKER : audio.DeviceType.EARPIECE;
      const waiting = (): boolean => this.isCurrent(presentationId) && this.waitingVoiceCaller();
      // 应用级默认设备从系统接口版本 20 起提供，旧系统由腾讯设备选择及拨号音回执确认。
      if (waiting() && deviceInfo.sdkApiVersion < 20) {
        DeviceStore.shared().setAudioRoute(route);
        await CallingBellFeature.shared().confirmDialingOutput(target, waiting);
        return;
      }
      const session = audio.getAudioManager().getSessionManager();
      // 鸿蒙要求音频会话先激活才接受应用级路由，媒体 AVSession 与此会话相互独立。
      if (!session.isAudioSessionActivated()) {
        session.setAudioSessionScene(audio.AudioSessionScene.AUDIO_SESSION_SCENE_VOICE_COMMUNICATION);
        await session.activateAudioSession({ concurrencyMode: audio.AudioConcurrencyMode.CONCURRENCY_MIX_WITH_OTHERS });
        this.ownsAudioSession = true;
      } else if (!this.ownsAudioSession && this.previousAudioOutput === null) {
        this.previousAudioOutput = session.getDefaultOutputDevice();
      }
      if (!this.isCurrent(presentationId)) return;

      // SDK 更新通话设备，系统应用级设置让同场的拨号音和通话流也使用该设备。
      DeviceStore.shared().setAudioRoute(route);
      await session.setDefaultOutputDevice(target);
      if (!this.isCurrent(presentationId)) return;
      // 会话默认设备只代表系统接受了选择，已有拨号音可能仍从原设备播放。
      const current = this.audioOutputs(presentationId)?.get('current');
      Logger.info('Harmony call audio output requested/current:', target, current ?? 'unknown');
      // 外设的优先级由系统决定，保留真实设备勾选并让用户知道内置输出未接管。
      if (current === 'external') throw new Error('当前正在使用外接音频设备');
      if (session.getDefaultOutputDevice() !== target) throw new Error('系统未接受音频输出设置');
      if (waiting()) await CallingBellFeature.shared().confirmDialingOutput(target, waiting);
    });
    this.audioOutputTransition = selection.catch((): void => {});
    return selection;
  }

  /** 退出通话时撤销应用级输出设置，只停用本场创建的系统音频会话。 */
  private async restoreAudioOutput(): Promise<void> {
    const owned = this.ownsAudioSession;
    const previous = this.previousAudioOutput;
    this.ownsAudioSession = false;
    this.previousAudioOutput = null;
    if (!owned && previous === null) return;
    try {
      const session = audio.getAudioManager().getSessionManager();
      if (!session.isAudioSessionActivated()) return;
      try {
        // 默认设备设置可跨会话激活保留，需要显式归还路由选择权。
        await session.setDefaultOutputDevice(previous ?? audio.DeviceType.DEFAULT);
      } finally {
        if (owned) await session.deactivateAudioSession();
      }
    } catch (error) {
      Logger.warn('Harmony call audio output restore failed', error);
    }
  }

  /** 仅已接通的原多人场次可以申请权限或操作设备；权限结束后由 Flutter 复核会控版本。 */
  async groupDevice(presentationId: string, callId: string, device: string,
    enabled: boolean | null): Promise<boolean> {
    if (!this.isGroupDeviceCurrent(presentationId, callId, device)) return false;
    await this.waitingMedia;
    if (!this.isGroupDeviceCurrent(presentationId, callId, device)) return false;
    const camera = device === 'camera';
    if (enabled === null) {
      return camera ? Permission.requestCameraInCall(this.context) :
        Permission.hasPermission(this.context, CallMediaType.audio);
    }
    // 使用指令的目标状态；重复关闭不能翻转为开启。
    const devices = DeviceStore.shared();
    const on = (camera ? devices.state.cameraStatus : devices.state.microphoneStatus) === DeviceStatus.on;
    if (enabled === on) return true;
    if (camera) {
      if (enabled) {
        await devices.openLocalCamera(ViewState().isFrontCamera);
      } else {
        devices.closeLocalCamera();
      }
    } else if (enabled) {
      await devices.openLocalMicrophone();
    } else {
      devices.closeLocalMicrophone();
    }
    // 这里只报告 SDK 调用已完成，Flutter 还须核对实际设备快照再回执。
    return this.isGroupDeviceCurrent(presentationId, callId, device);
  }

  /** 信令 ID 和展示序号必须对应本次接通；多人的两种邀请类型都可操作本机摄像头。 */
  private isGroupDeviceCurrent(presentationId: string, callId: string, device: string): boolean {
    const state = CallStore.shared().state;
    return this.isCurrent(presentationId) && callId.length > 0 && state.activeCall.callId === callId &&
      state.selfInfo.status === CallParticipantStatus.accept && this.isGroupCall(state) &&
      (device === 'microphone' || device === 'camera');
  }

  /** 只允许原页面会话操作当前通话，已结束或被替换的页面请求立即失效。 */
  private isCurrent(presentationId: string): boolean {
    return presentationId.length > 0 && presentationId === this.presentationId &&
      ViewState().router !== CallRoute.none;
  }

  /** 全屏等待期准备本地采集；直接接通时沿用单聊默认值，多人默认值交给会控。 */
  private initializeFullViewMedia(state: CallState): void {
    const call = state.activeCall;
    const self = state.selfInfo;
    const mediaType = call.mediaType;
    const id = this.presentationId;
    const initialization = `${id}:${self.status}`;
    // 使用现有快照回读捕获接通后迟到的设备关闭，首次显示开启也保留复核机会。
    if (mediaType === CallMediaType.audio && call.callId.length > 0 && self.status === CallParticipantStatus.accept &&
      !this.isGroupCall(state) && !this.connectedCameraSelected) {
      if (this.cameraHandoffUntil === 0) {
        this.cameraHandoffUntil = Date.now() + FlutterCallPresentation.cameraHandoffDurationMs;
        this.cameraHandoffCallId = call.callId;
      }
      if (this.cameraHandoffActive(state) && this.cameraHandoffAttempts < 2 &&
        this.connectedVoiceCamera === null && DeviceStore.shared().state.cameraStatus !== DeviceStatus.on) {
        const operation = this.reconcileConnectedVoiceCamera(id, call.callId);
        this.connectedVoiceCamera = operation;
        void operation.then((handled: boolean): void => {
          if (this.connectedVoiceCamera !== operation) return;
          this.connectedVoiceCamera = null;
          if (handled) this.cameraHandoffAttempts++;
        });
      }
    }
    if (mediaType === undefined || initialization === this.initializedId ||
      (self.status !== CallParticipantStatus.waiting && self.status !== CallParticipantStatus.accept)) return;
    this.initializedId = initialization;
    if (self.status === CallParticipantStatus.accept) {
      if (this.isGroupCall(state)) {
        if (!this.audioOutputSelected) this.setDefaultAudioRoute(mediaType);
      } else {
        void this.initializeMedia(id, mediaType);
      }
      return;
    }
    if (!this.audioOutputSelected) this.setDefaultAudioRoute(mediaType);
    const account = self.id;
    const callId = call.callId;
    const inviter = call.inviterId;
    const store = CallStore.shared();
    // 主叫的 SDK ID 可稍后回填，展示序号和账号仍须保持一致。
    const current = (): boolean => this.isCurrent(id) && ViewState().router === CallRoute.fullView &&
      store.state.selfInfo.status === CallParticipantStatus.waiting && store.state.selfInfo.id === account &&
      store.state.activeCall.inviterId === inviter && (callId.length === 0 || store.state.activeCall.callId === callId);
    const operation = prepareWaitingCallMedia(this.context, mediaType, ViewState().isFrontCamera, current,
      (): boolean => store.state.selfInfo.status === CallParticipantStatus.none);
    this.waitingMedia = operation;
    void operation.then((prepared: boolean): void => {
      if (this.waitingMedia !== operation) return;
      this.waitingMedia = null;
      if (!prepared && this.initializedId === initialization) this.initializedId = '';
    });
  }

  /** 交接只适用于等待页已开启镜头的语音单聊。 */
  private cameraHandoffActive(state: CallState): boolean {
    return Date.now() < this.cameraHandoffUntil && !this.connectedCameraSelected &&
      state.activeCall.callId === this.cameraHandoffCallId &&
      state.selfInfo.status === CallParticipantStatus.accept && state.activeCall.mediaType === CallMediaType.audio &&
      !this.isGroupCall(state) && this.selectedWaitingDevices.get('camera') === true;
  }

  /** 预览、按钮和点按共用本端状态，手动关闭后只读取真实设备回包。 */
  private localCameraOn(state: CallState): boolean {
    return DeviceStore.shared().state.cameraStatus === DeviceStatus.on ||
      this.cameraHandoffActive(state);
  }

  /** 与原生通话页一致，权限成功后设置默认路由，再初始化麦克风和视频预览。 */
  private async initializeMedia(presentationId: string, mediaType: CallMediaType): Promise<void> {
    try {
      await this.waitingMedia;
      await Promise.allSettled(Array.from(this.waitingDeviceChanges.values()));
      if (!await Permission.hasPermission(this.context, mediaType) || !this.isCurrent(presentationId)) return;
      const devices = DeviceStore.shared();
      if (!this.audioOutputSelected) this.setDefaultAudioRoute(mediaType);
      if (this.selectedWaitingDevices.get('microphone') !== false && devices.state.microphoneStatus !== DeviceStatus.on) {
        await devices.openLocalMicrophone();
      }
      if (mediaType === CallMediaType.video && this.selectedWaitingDevices.get('camera') !== false &&
        !this.connectedCameraSelected && this.isCurrent(presentationId) && devices.state.cameraStatus !== DeviceStatus.on) {
        await devices.openLocalCamera(ViewState().isFrontCamera);
      }
    } catch (error) {
      Logger.warn('Flutter call media setup failed', error);
    }
  }

  /** 语音接通时复核同场已开启的镜头，设备回读和纹理仍使用原生设备状态。 */
  private async reconcileConnectedVoiceCamera(presentationId: string, callId: string): Promise<boolean> {
    const store = CallStore.shared();
    const current = (): boolean => this.isCurrent(presentationId) && ViewState().router === CallRoute.fullView &&
      store.state.activeCall.callId === callId && this.cameraHandoffActive(store.state);
    try {
      // 等待已提交的本机操作后才能读取最终选择，期间接通不会丢掉成功回包。
      await this.waitingMedia;
      await Promise.allSettled(Array.from(this.waitingDeviceChanges.values()));
      const devices = DeviceStore.shared();
      // 权限回包前后分别读取设备状态，避免用异步前的值判断采集是否已恢复。
      const cameraOn = (): boolean => devices.state.cameraStatus === DeviceStatus.on;
      if (!current() || cameraOn()) return false;
      if (!await isWaitingCallForeground(this.context)) return false;
      if (!current() || !await Permission.canUseWaitingDevice(true)) return true;
      if (!await isWaitingCallForeground(this.context)) return false;
      if (!current() || cameraOn()) return false;

      // 重新确认本机采集后由既有视频节点绑定纹理，不修改当前邀请媒体类型。
      await devices.openLocalCamera(ViewState().isFrontCamera);
      if (store.state.selfInfo.status === CallParticipantStatus.none) devices.closeLocalCamera();
      return true;
    } catch (error) {
      Logger.warn('语音接通后复核摄像头失败', error);
      return true;
    }
  }

  /** 默认视频用扬声器，语音用听筒，后续由用户自行调整。 */
  private setDefaultAudioRoute(mediaType: CallMediaType): void {
    DeviceStore.shared().setAudioRoute(
      mediaType === CallMediaType.video ? AudioRoute.speakerphone : AudioRoute.earpiece);
  }

  private isPoor(quality: NetworkQuality | undefined): boolean {
    return quality === NetworkQuality.bad || quality === NetworkQuality.veryBad || quality === NetworkQuality.down;
  }

  private user(info: CallParticipantInfo | undefined, id: string, camera: boolean): Map<string, Object> {
    const user = new Map<string, Object>();
    user.set('id', id);
    user.set('name', info?.remark || info?.name || id);
    user.set('avatar', info?.avatarURL ?? '');
    user.set('camera', camera);
    return user;
  }
}
