// Keeps the AVSession active and the long-running background task alive for
// the duration of each call, so that backgrounding the app does not freeze
// the process or mute mic/speaker. The background task is re-asserted on
// every onApplicationBackground transition since the OS may reclaim the slot
// after a few foreground/background flips.
//
// 保持 AVSession 活动，并在每次调用期间保持长时间运行的后台任务活跃，这样将应用切到后台不会冻结进程或静音麦克风/扬声器。由于操作系统可能在几次前台/后台切换后回收后台任务位，所以每次
// onApplicationBackground 转换时都重新确认后台任务。

import avSession from '@ohos.multimedia.avsession';
import { BusinessError } from '@ohos.base';
import backgroundTaskManager from '@ohos.resourceschedule.backgroundTaskManager';
import wantAgent from '@ohos.app.ability.wantAgent';
import bundleManager from '@ohos.bundle.bundleManager';
import common from '@ohos.app.ability.common';
import ApplicationStateChangeCallback from '@ohos.app.ability.ApplicationStateChangeCallback';
import audio from '@ohos.multimedia.audio';
import appManager from '@ohos.app.ability.appManager';

/** 在通话生命周期内激活系统媒体会话，并维持后台采集。 */
export class AVSessionManager {
  /** 入会回调和主动加入可能同时启动会话，结束后才能为下一通创建同名会话。 */
  private transition: Promise<void> = Promise.resolve();

  /** 视频路由面板只枚举与视频通话会话匹配的设备。 */
  public start(type: avSession.AVSessionType): Promise<void> {
    this.transition = this.transition.then((): Promise<void> => this.startForCall(type));
    return this.transition;
  }

  /** 通话结束时先等待可能尚未完成的会话创建，再卸载系统路由和后台任务。 */
  public stop(): Promise<void> {
    this.transition = this.transition.then((): Promise<void> => this.stopForCall());
    return this.transition;
  }

  /** 同一通话同步收到多次开始通知时只激活一份系统会话。 */
  private async startForCall(type: avSession.AVSessionType): Promise<void> {
    if (this.isStarted) return;
    // 先激活指定类型的会话，再登记后台采集任务。
    await this.startAVSession(type);
    await this.startBackgroundTask();
    try {
      getContext().getApplicationContext().on('applicationStateChange', this.applicationStateChangeCallback);

      let processInfo = await getContext().getApplicationContext().getRunningProcessInformation();
      this.isOnBackground = (processInfo[0].state == appManager.ProcessState.STATE_BACKGROUND);
    } catch (err) {
      console.error("AVSessionManager failed to listen applicationStateChange" + JSON.stringify(err));
    }

    this.isStarted = true;
  }

  /** 先取消前后台监听，再释放系统会话和后台任务。 */
  private async stopForCall(): Promise<void> {
    this.isStarted = false;
    try {
      getContext().getApplicationContext().off('applicationStateChange', this.applicationStateChangeCallback);
    } catch (err) {}

    await this.stopAVSession();
    await this.stopBackgroundTask();
  }

  /** 登记监听后置真，用于忽略同场重复启动并限制后台任务的重启。 */
  private isStarted: boolean = false;
  /** 正在服务当前通话的系统会话，通话结束后释放。 */
  private avSession: avSession.AVSession | null = null;
  private audioSessionManager: audio.AudioSessionManager = audio.getAudioManager().getSessionManager();
  private isOnBackground: boolean = false;

  private applicationStateChangeCallback: ApplicationStateChangeCallback = {
    onApplicationForeground: () => {
      this.isOnBackground = false;
    },
    onApplicationBackground: () => {
      this.isOnBackground = true;
      if (this.isStarted) {
        this.startBackgroundTask();
      }
    }
  };

  /** 创建与路由控件 sessionType 一致的会话，激活后系统才识别为正在通话。 */
  private async startAVSession(type: avSession.AVSessionType): Promise<void> {
    try {
      this.avSession = await avSession.createAVSession(getContext(), "liteavdemo", type);
      await this.avSession.activate();

      console.error('AVSessionManager create and activate AVSession');
    } catch (err) {
      console.error('AVSessionManager Failed to create or activate AVSession' + JSON.stringify(err));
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

  private async startBackgroundTask(): Promise<void> {
    try {
      let wantAgentInfo: wantAgent.WantAgentInfo = {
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
      let want = await wantAgent.getWantAgent(wantAgentInfo);
      await backgroundTaskManager.startBackgroundRunning(getContext(), ['audioRecording', 'audioPlayback'], want);

      console.error('AVSessionManager start background task');
    } catch (err) {
      console.error('AVSessionManager Failed to start background task' + JSON.stringify(err));
    }
  }

  private async stopBackgroundTask(): Promise<void> {
    try {
      await backgroundTaskManager.stopBackgroundRunning(getContext());
      console.error('AVSessionManager stop background task');
    } catch (err) {
      console.error('AVSessionManager Failed to stop background task' + JSON.stringify(err));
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
