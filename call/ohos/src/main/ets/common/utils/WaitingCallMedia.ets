import { appManager, common } from '@kit.AbilityKit';
import { CallMediaType, CallParticipantStatus, CallStore, DeviceStatus, DeviceStore } from '@tencentcloud/atomicxcore';
import { CallRoute, ViewState } from '../../state/ViewState';
import { Logger } from './Logger';
import { Permission } from './Permission';

/** 等待页的默认采集和手动开启都要求应用处于前台。 */
export async function isWaitingCallForeground(context: common.UIAbilityContext): Promise<boolean> {
  const processes = await context.getApplicationContext().getRunningProcessInformation();
  return processes.some(process => process.state === appManager.ProcessState.STATE_FOREGROUND ||
    process.state === appManager.ProcessState.STATE_ACTIVE);
}

/** 各端通话窗口共用的采集入口，挂断后才完成的开启操作必须立即回收。 */
export async function openCallDevice(camera: boolean): Promise<void> {
  if (ViewState().router === CallRoute.none) return;
  const devices = DeviceStore.shared();
  try {
    if (camera) await devices.openLocalCamera(ViewState().isFrontCamera);
    else await devices.openLocalMicrophone();
  } finally {
    // 本机退出时 SDK 可能还在等待挂断信令，下一通已使用设备则交给新场次管理。
    if (ViewState().router === CallRoute.none || CallStore.shared().state.selfInfo.status === CallParticipantStatus.none) {
      if (camera) devices.closeLocalCamera();
      else devices.closeLocalMicrophone();
    }
  }
}

/** 只在前台等待页启动已有授权的本机设备，通话接听和会控由各自入口处理。 */
export async function prepareWaitingCallMedia(context: common.UIAbilityContext, media: CallMediaType,
  isCurrent: () => boolean): Promise<boolean> {
  try {
    if (!isCurrent() || !await isWaitingCallForeground(context) || !isCurrent()) return false;
    const devices = DeviceStore.shared();
    if (media === CallMediaType.audio && devices.state.cameraStatus === DeviceStatus.on) {
      devices.closeLocalCamera();
    }
    // 每个设备单独检查权限，拒绝摄像头不会阻止已授权的麦克风。
    const prepare = async (camera: boolean): Promise<void> => {
      if (!await Permission.canUseWaitingDevice(camera) || !isCurrent() ||
        !await isWaitingCallForeground(context) || !isCurrent()) return;
      if ((camera ? devices.state.cameraStatus : devices.state.microphoneStatus) === DeviceStatus.on) return;
      try {
        await openCallDevice(camera);
      } catch (error) {
        Logger.warn('等待页开启本机设备失败', error);
      }
    };
    await Promise.all(media === CallMediaType.video ? [prepare(false), prepare(true)] : [prepare(false)]);
    return true;
  } catch (error) {
    Logger.warn('等待页准备本机设备失败', error);
    return false;
  }
}
