import { abilityAccessCtrl, common, bundleManager, Permissions } from '@kit.AbilityKit';
import { CallMediaType } from '@tencentcloud/atomicxcore';
import { Logger } from './Logger';
import { confirmPermissionSettings } from './PermissionSettingsDialog';

const CAMERA_PERM: Permissions = 'ohos.permission.CAMERA';
const MIC_PERM: Permissions = 'ohos.permission.MICROPHONE';

/** 校验通话媒体权限并引导系统设置，通话信令由接听和结束入口负责。 */
export class Permission {
  /** 语音要求麦克风，视频还要求摄像头，未授权时保持来电。 */
  static async hasPermission(
    context: common.UIAbilityContext,
    mediaType: CallMediaType,
  ): Promise<boolean> {
    return Permission.authorize(context, mediaType === CallMediaType.video
      ? [MIC_PERM, CAMERA_PERM]
      : [MIC_PERM]);
  }

  /** 通话中单独开启摄像头时沿用同一权限流程。 */
  static async requestCameraInCall(context: common.UIAbilityContext): Promise<boolean> {
    return Permission.authorize(context, [CAMERA_PERM]);
  }

  /** 等待页只读取当前授权；系统权限请求由发起或接听动作触发。 */
  static async canUseWaitingDevice(camera: boolean): Promise<boolean> {
    const bundleInfo = await bundleManager.getBundleInfoForSelf(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
    );
    const status = await abilityAccessCtrl.createAtManager().checkAccessToken(
      bundleInfo.appInfo.accessTokenId, camera ? CAMERA_PERM : MIC_PERM,
    );
    return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  }

  /** 系统确认本轮没有弹窗时才引导用户去设置。 */
  private static async authorize(
    context: common.UIAbilityContext,
    required: Permissions[],
  ): Promise<boolean> {
    const atManager = abilityAccessCtrl.createAtManager();
    try {
      const bundleInfo = await bundleManager.getBundleInfoForSelf(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
      );
      const tokenId = bundleInfo.appInfo.accessTokenId;
      const missing: Permissions[] = [];
      for (const p of required) {
        const status = await atManager.checkAccessToken(tokenId, p);
        if (status !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) missing.push(p);
      }
      if (missing.length === 0) return true;
      const result = await atManager.requestPermissionsFromUser(context, missing);
      if (result.authResults.length !== missing.length) return false;
      const firstDenied = result.authResults.findIndex((status: number): boolean => status !== 0);
      if (firstDenied === -1) return true;
      // 若系统刚询问过任一权限，避免连续叠加应用提示。下次点击再继续核对。
      const shown = result.dialogShownResults;
      if (shown?.length === missing.length && shown.every((value: boolean): boolean => !value)) {
        if (await confirmPermissionSettings(context, missing[firstDenied] === CAMERA_PERM)) {
          await Permission.openAppSettings(context);
        }
      }
      return false;
    } catch (e) {
      Logger.error('Permission: media authorization failed', e);
      return false;
    }
  }

  /** 打开本应用的系统权限页；跳转失败时仍由用户决定是否重试接听。 */
  private static async openAppSettings(context: common.UIAbilityContext): Promise<void> {
    try {
      await context.startAbility({
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'application_info_entry',
        parameters: {
          pushParams: context.abilityInfo.bundleName,
        },
      });
    } catch (e) {
      Logger.warn('Permission: open settings failed', e);
    }
  }
}
