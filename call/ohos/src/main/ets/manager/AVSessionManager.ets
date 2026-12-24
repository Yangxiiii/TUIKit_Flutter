import avSession from '@ohos.multimedia.avsession';
import deviceInfo from '@ohos.deviceInfo';
import appManager from '@ohos.app.ability.appManager';
import process from '@ohos.process';
import backgroundTaskManager from '@ohos.resourceschedule.backgroundTaskManager';
import wantAgent from '@ohos.app.ability.wantAgent';
import { WantAgent } from '@kit.AbilityKit';
import bundleManager from '@ohos.bundle.bundleManager';
import common from '@ohos.app.ability.common';
import ApplicationStateChangeCallback from '@ohos.app.ability.ApplicationStateChangeCallback';

/** 通话全程保留系统媒体会话，仅在应用退到后台时按振铃或通话阶段持有长时任务。 */
export class AVSessionManager {
  /** 入会回调和主动加入可能同时启动会话，结束后才能为下一通创建同名会话。 */
  private transition: Promise<void> = Promise.resolve();

  /** 被叫待接时只保障后台播放，主叫和主动加入退后台时需要双向音频。 */
  public start(type: avSession.AVSessionType, ringing: boolean = false): Promise<void> {
    this.transition = this.transition.then((): Promise<void> => this.startForCall(type, ringing));
    return this.transition;
  }

  /** 本机接通后原地升级振铃任务，保留媒体会话及用户选定的音频路由。 */
  public acceptIncoming(): Promise<void> {
    this.transition = this.transition.then((): Promise<void> => this.upgradeRingingTask());
    return this.transition;
  }

  /** 通话结束时先等待可能尚未完成的会话创建，再卸载系统路由和后台任务。 */
  public stop(): Promise<void> {
    this.transition = this.transition.then((): Promise<void> => this.stopForCall());
    return this.transition;
  }

  /** 同一通话同步收到多次开始通知时只激活一份系统会话。 */
  private async startForCall(type: avSession.AVSessionType, ringing: boolean): Promise<void> {
    if (this.isStarted) {
      if (!ringing) await this.upgradeRingingTask();
      return;
    }
    this.ringing = ringing;
    // 先监听前后台变化，覆盖锁屏来电和媒体会话创建期间的快速切换。
    await this.observeVisibility();
    await this.startAVSession(type);
    this.isStarted = true;
    if (this.inBackground) await this.ensureBackgroundTask();
  }

  /** 重复接通和已结束的回调都不能再创建任务。 */
  private async upgradeRingingTask(): Promise<void> {
    if (!this.isStarted || !this.ringing) return;
    this.ringing = false;
    // 前台接听只记录通话阶段，下一次切后台再直接申请双向音频任务。
    if (this.inBackground) await this.ensureBackgroundTask();
  }

  /** 先取消前后台监听，再释放系统会话和后台任务。 */
  private async stopForCall(): Promise<void> {
    this.isStarted = false;
    this.ringing = false;
    const listener = this.visibilityListener;
    this.visibilityListener = undefined;
    this.inBackground = undefined;
    if (listener) {
      try {
        getContext().getApplicationContext().off('applicationStateChange', listener);
      } catch (error) {
        console.warn('通话前后台监听注销失败' + JSON.stringify(error));
      }
    }
    // 先撤销关联通知，媒体会话销毁失败也不应遗留任务。
    await this.stopBackgroundTask();
    await this.stopAVSession();
  }

  /** 登记监听后置真，用于忽略同场重复启动并限制后台任务的重启。 */
  private isStarted: boolean = false;
  /** 正在服务当前通话的系统会话，通话结束后释放。 */
  private avSession: avSession.AVSession | null = null;
  /** 仅在本机被叫尚未接听时为真，退后台重申任务时也须保留此限制。 */
  private ringing: boolean = false;
  /** 新接口允许多个任务并存，更新与停止必须指定本场申请返回的标识。 */
  private taskId: number | undefined = undefined;
  /** API 12 至 21 按当前界面实例管理唯一任务，首次申请成功后才能更新。 */
  private legacyTaskStarted: boolean = false;
  /** 尚未读到初始状态时为未定义，实时回调优先于异步进程快照。 */
  private inBackground: boolean | undefined = undefined;
  /** 每场单独注册，旧场次的迟到回调不能操作下一场的后台任务。 */
  private visibilityListener: ApplicationStateChangeCallback | undefined = undefined;

  /** 先订阅再补读本进程，避免后台收到第一通来电时等不到切后台事件。 */
  private async observeVisibility(): Promise<void> {
    const listener: ApplicationStateChangeCallback = {
      onApplicationForeground: (): void => this.changeVisibility(listener, false),
      onApplicationBackground: (): void => this.changeVisibility(listener, true),
    };
    try {
      const context = getContext().getApplicationContext();
      context.on('applicationStateChange', listener);
      this.visibilityListener = listener;
      const processes = await context.getRunningProcessInformation();
      const current = processes.find(item => item.pid === process.pid);
      // 辅助进程可能仍在后台，不能借此推断主界面已不可见。
      if (this.inBackground === undefined) {
        this.inBackground = current?.state !== appManager.ProcessState.STATE_FOREGROUND &&
          current?.state !== appManager.ProcessState.STATE_ACTIVE;
      }
    } catch (error) {
      // 系统未提供可靠状态时沿用原来的后台保障，避免锁屏接听后失声。
      if (this.inBackground === undefined) this.inBackground = true;
      console.warn('通话前后台状态读取失败' + JSON.stringify(error));
    }
  }

  /** 只切换长时任务，保留小窗、用户已选设备及当前系统媒体会话。 */
  private changeVisibility(listener: ApplicationStateChangeCallback, background: boolean): void {
    if (this.visibilityListener !== listener) return;
    this.inBackground = background;
    if (!this.isStarted) return;
    // 等待接听或上次系统调用完成后复核可见性，跳过已被反向切换或挂断取代的操作。
    this.transition = this.transition.then(async (): Promise<void> => {
      if (this.visibilityListener !== listener || this.inBackground !== background) return;
      if (background) await this.ensureBackgroundTask();
      else await this.stopBackgroundTask();
    });
  }

  /** 创建与路由控件 sessionType 一致的会话，激活后系统才识别为正在通话。 */
  private async startAVSession(type: avSession.AVSessionType): Promise<void> {
    try {
      this.avSession = await avSession.createAVSession(getContext(), "liteavdemo", type);
      await this.avSession.activate();

      console.error('AVSessionManager create and activate AVSession');
    } catch (err) {
      console.error('AVSessionManager Failed to create or activate AVSession' + JSON.stringify(err));
      // 创建成功但激活失败时也需释放，振铃改走不依赖媒体会话的播放子类型。
      await this.stopAVSession();
    }
  }

  /** 停用失败也尝试销毁，防止遗留会话阻塞下一通的设备面板。 */
  private async stopAVSession(): Promise<void> {
    const session = this.avSession;
    this.avSession = null;
    if (session === null) return;
    try {
      try {
        await session.deactivate();
      } finally {
        await session.destroy();
      }

      console.error('AVSessionManager deactivate and destroy AVSession');
    } catch (err) {
      console.error('AVSessionManager Failed to deactivate or destroy AVSession' + JSON.stringify(err));
    }
  }

  /** 在退后台时重新确认任务，系统已回收原任务时按当前阶段重新申请。 */
  private async ensureBackgroundTask(): Promise<void> {
    try {
      // 点击系统通知时回到当前通话所在的界面实例。
      const wantAgentInfo: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: this.getBundleName(),
            abilityName: this.getUIAbilityName(),
          }
        ],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const want = await wantAgent.getWantAgent(wantAgentInfo);
      if (!this.inBackground) return;
      // 旧系统不支持多媒体任务子类型，更新和停止都必须与申请时的接口配套。
      if (deviceInfo.sdkApiVersion >= 22) {
        await this.ensureMediaTask(want);
      } else {
        await this.ensureLegacyTask(want);
      }
    } catch (err) {
      console.error('通话后台任务申请失败' + JSON.stringify(err));
    }
  }

  /** API 22 起将通话标记为语音聊天，避免系统把双向通话显示成录制。 */
  private async ensureMediaTask(want: WantAgent): Promise<void> {
    const request = new backgroundTaskManager.ContinuousTaskRequest();
    request.wantAgent = want;
    request.backgroundTaskModes = [backgroundTaskManager.BackgroundTaskMode.MODE_AV_PLAYBACK_AND_RECORD];
    // 媒体会话已激活时由系统媒体控件承载播放状态，来电操作仍由来电通知提供。
    const playback = this.avSession
      ? backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_AVSESSION_AUDIO_PLAYBACK
      : backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_AUDIO_PLAYBACK_NORMAL_NOTIFICATION;
    request.backgroundTaskSubmodes = [this.ringing ? playback :
      backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_VOICE_CHAT_NORMAL_NOTIFICATION];
    if (this.taskId !== undefined) {
      request.continuousTaskId = this.taskId;
      try {
        await backgroundTaskManager.updateBackgroundRunning(getContext(), request);
        return;
      } catch (error) {
        // 旧任务可能已被系统撤销，尝试按原标识清理，避免重建后并存两条通知。
        console.warn('通话后台任务更新失败，重新申请' + JSON.stringify(error));
        await this.stopBackgroundTask();
        request.continuousTaskId = -1;
      }
    }
    if (!this.inBackground) return;
    const task = await backgroundTaskManager.startBackgroundRunning(getContext(), request);
    this.taskId = task.continuousTaskId;
  }

  /** 旧系统没有通话子类型，仅在需要双向音频时才允许后台录制。 */
  private async ensureLegacyTask(want: WantAgent): Promise<void> {
    const modes = this.ringing ? ['audioPlayback'] : ['audioRecording', 'audioPlayback'];
    if (this.legacyTaskStarted) {
      try {
        await backgroundTaskManager.updateBackgroundRunning(getContext(), modes);
        return;
      } catch (error) {
        console.warn('旧版通话后台任务更新失败，重新申请' + JSON.stringify(error));
        await this.stopBackgroundTask();
      }
    }
    if (!this.inBackground) return;
    await backgroundTaskManager.startBackgroundRunning(getContext(), modes, want);
    this.legacyTaskStarted = true;
  }

  /** 停止时沿用申请接口对应的标识，未申请成功时不撤销其他业务的任务。 */
  private async stopBackgroundTask(): Promise<void> {
    try {
      if (this.taskId !== undefined && deviceInfo.sdkApiVersion >= 22) {
        await backgroundTaskManager.stopBackgroundRunning(getContext(), this.taskId);
      } else if (this.legacyTaskStarted) {
        await backgroundTaskManager.stopBackgroundRunning(getContext());
      }
    } catch (err) {
      console.error('通话后台任务停止失败' + JSON.stringify(err));
    } finally {
      this.taskId = undefined;
      this.legacyTaskStarted = false;
    }
  }

  private getBundleName(): string {
    let bundleInfo = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    return bundleInfo.name;
  }

  private getUIAbilityName(): string {
    let context = getContext() as common.UIAbilityContext;
    return context.abilityInfo.name;
  }
}
