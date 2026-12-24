// 前台由应用内横幅或通话页承接来电，后台和锁屏状态改用系统社交通信通知。
// 通知动作携带 action 与 callId，宿主拉起后可校验目标通话再执行接听或拒绝，
// 避免冷启动恢复期间误操作后续到达的另一通电话。

import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { CallStore, CallInfo, CallParticipantInfo, CallMediaType, CallParticipantStatus } from '@tencentcloud/atomicxcore';
import { TUICallKitLocalize } from '../common/Localized';
import { Logger } from '../common/utils/Logger';
import { UserManager } from '../manager/UserManager';
import { AppStateObserver } from './AppStateObserver';

/** 同一时刻只保留一条来电通知，更新与撤回均使用该标识。 */
const NOTIFICATION_ID: number = 0xCA11_001;
/** 鸿蒙通知大图标按解码后的像素字节数限制为 192 KB。 */
const MAX_ICON_BYTES: number = 192 * 1024;

export const NOTIFICATION_CALL_ACTION_KEY: string = 'callkitAction';
export const NOTIFICATION_CALL_ID_KEY: string = 'callkitCallId';
export const NOTIFICATION_CALL_ACTION_ACCEPT: string = 'accept';
export const NOTIFICATION_CALL_ACTION_REJECT: string = 'reject';

/// 在后台发布当前来电的系统通知，通话结束后撤回同一个通知。
export class IncomingNotificationFeature {
  private static _instance: IncomingNotificationFeature | null = null;

  static shared(): IncomingNotificationFeature {
    if (!IncomingNotificationFeature._instance) {
      IncomingNotificationFeature._instance = new IncomingNotificationFeature();
    }
    return IncomingNotificationFeature._instance;
  }

  private context: common.UIAbilityContext | null = null;
  /** 记录系统已确认发布的通知，供串行撤回使用。 */
  private hasPublished: boolean = false;
  /** 每次更换或取消来电通知都废弃尚在准备资料的旧请求。 */
  private revision: number = 0;
  /** 序列化系统发布与撤回，避免旧通知晚到或撤掉下一通来电。 */
  private notificationTask: Promise<void> = Promise.resolve();

  init(context: common.UIAbilityContext): void {
    if (this.context) {
      return;
    }
    this.context = context;
  }

  /** 只处理后台有效邀请，缺少主叫资料时仍提供接听和拒绝操作。 */
  async publish(): Promise<void> {
    if (!this.context) {
      Logger.warn('IncomingNotificationFeature.publish: not initialized');
      return;
    }
    if (!AppStateObserver().isBackground()) {
      Logger.info('IncomingNotificationFeature.publish: foreground, skip');
      return;
    }
    const state = CallStore.shared().state;
    const activeCall: CallInfo = state.activeCall;
    const callId = activeCall.callId;
    if (callId.length === 0) {
      Logger.warn('IncomingNotificationFeature.publish: no active call');
      return;
    }
    const caller: CallParticipantInfo | undefined = state.allParticipants
      .find((p: CallParticipantInfo): boolean => p.id === activeCall.inviterId);
    const callerName: string = UserManager.getUserDisplayName(caller);
    const tipKey: string = this.tipKey(activeCall);
    const revision = ++this.revision;

    try {
      const acceptAgent = await this.buildWantAgent(
        NOTIFICATION_CALL_ACTION_ACCEPT,
        callId,
        1,
      );
      const rejectAgent = await this.buildWantAgent(
        NOTIFICATION_CALL_ACTION_REJECT,
        callId,
        2,
      );
      const tapAgent = await this.buildWantAgent('', callId, 0);
      const largeIcon: image.PixelMap | undefined = await this.tryLoadAvatarPixelMap(caller?.avatarURL);

      const request: notificationManager.NotificationRequest = {
        id: NOTIFICATION_ID,
        notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
        wantAgent: tapAgent,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: callerName.length > 0 ? callerName : TUICallKitLocalize('TUICallKit.have_new_invitation'),
            text: TUICallKitLocalize(tipKey),
          },
        },
        actionButtons: [
          { title: TUICallKitLocalize('TUICallKit.decline'), wantAgent: rejectAgent },
          { title: TUICallKitLocalize('TUICallKit.answer'), wantAgent: acceptAgent },
        ],
      };

      // 鸿蒙会校验显式传入的 undefined 并拒绝整条通知，缺少有效头像时必须省略字段。
      if (largeIcon) request.largeIcon = largeIcon;

      // 头像或系统动作准备期间可能已经取消来电，提交系统前复核场次与本机状态。
      this.notificationTask = this.notificationTask.then(async (): Promise<void> => {
        const current = CallStore.shared().state;
        if (revision !== this.revision || current.activeCall.callId !== callId ||
          current.selfInfo.status !== CallParticipantStatus.waiting || !AppStateObserver().isBackground()) return;
        await notificationManager.publish(request);
        this.hasPublished = true;
        Logger.info('IncomingNotificationFeature.publish: posted');
      }).catch((error: Object): void => {
        Logger.warn('IncomingNotificationFeature.publish failed', error);
      });
      // 发布完成或场次已失效后，系统不再需要本次解码的头像。
      try {
        await this.notificationTask;
      } finally {
        if (largeIcon) await largeIcon.release();
      }
    } catch (e) {
      Logger.warn('IncomingNotificationFeature.publish failed', e);
    }
  }

  /** 取消准备中的请求，并在已提交系统的发布结束后撤回通知。 */
  cancel(): Promise<void> {
    this.revision++;
    this.notificationTask = this.notificationTask.then(async (): Promise<void> => {
      if (!this.hasPublished) return;
      await notificationManager.cancel(NOTIFICATION_ID);
      this.hasPublished = false;
    }).catch((error: Object): void => {
      Logger.warn('IncomingNotificationFeature.cancel failed', error);
    });
    return this.notificationTask;
  }

  async destroy(): Promise<void> {
    await this.cancel();
    this.context = null;
  }

  private tipKey(call: CallInfo): string {
    if ((call.chatGroupId?.length ?? 0) > 0) {
      return 'TUICallKit.Group.inviteToGroupCall';
    }
    return call.mediaType === CallMediaType.video
      ? 'TUICallKit.inviteToVideoCall'
      : 'TUICallKit.inviteToAudioCall';
  }

  private async buildWantAgent(action: string, callId: string, requestCode: number): Promise<WantAgent> {
    if (!this.context) {
      throw new Error('IncomingNotificationFeature: context not bound');
    }
    const parameters: Record<string, string> = {};
    if (action.length > 0) {
      parameters[NOTIFICATION_CALL_ACTION_KEY] = action;
      parameters[NOTIFICATION_CALL_ID_KEY] = callId;
    }
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: this.context.abilityInfo.name,
        parameters,
      }],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    };
    return wantAgent.getWantAgent(info);
  }

  /** 只将符合通知限制的头像交给发布方，下载和解码异常均降级为无头像通知。 */
  private async tryLoadAvatarPixelMap(url: string | undefined): Promise<image.PixelMap | undefined> {
    if (!url || url.length === 0 || !url.startsWith('http')) {
      return undefined;
    }
    try {
      const req = http.createHttp();
      const resp = await req.request(url, { method: http.RequestMethod.GET }).finally(() => req.destroy());
      if (resp.responseCode !== http.ResponseCode.OK) {
        return undefined;
      }
      const buffer: ArrayBuffer = resp.result as ArrayBuffer;
      const source = image.createImageSource(buffer);
      const pixelMap = await source.createPixelMap().finally(() => source.release());
      const bytes = pixelMap.getPixelBytesNumber();
      if (bytes <= 0 || bytes > MAX_ICON_BYTES) {
        await pixelMap.release();
        return undefined;
      }
      return pixelMap;
    } catch (_) {
      Logger.warn('IncomingNotificationFeature: avatar unavailable');
      return undefined;
    }
  }
}
