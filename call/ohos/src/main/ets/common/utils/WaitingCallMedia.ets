import { appManager, common } from '@kit.AbilityKit';
import { CallMediaType, DeviceStatus, DeviceStore } from '@tencentcloud/atomicxcore';
import { Logger } from './Logger';
import { Permission } from './Permission';

/** 只在前台等待页启动已有授权的本机设备，通话接听和会控由各自入口处理。 */
export async function prepareWaitingCallMedia(context: common.UIAbilityContext, media: CallMediaType,
  isFront: boolean, isCurrent: () => boolean, isIdle: () => boolean): Promise<boolean> {
  const foreground = async (): Promise<boolean> => {
    const processes = await context.getApplicationContext().getRunningProcessInformation();
    return processes.some(process => process.state === appManager.ProcessState.STATE_FOREGROUND ||
      process.state === appManager.ProcessState.STATE_ACTIVE);
  };
  try {
    if (!isCurrent() || !await foreground() || !isCurrent()) return false;
    const devices = DeviceStore.shared();
    if (media === CallMediaType.audio && devices.state.cameraStatus === DeviceStatus.on) {
      devices.closeLocalCamera();
    }
    // 每个设备单独检查权限，拒绝摄像头不会阻止已授权的麦克风。
    const prepare = async (camera: boolean): Promise<void> => {
      if (!await Permission.canUseWaitingDevice(camera) || !isCurrent() ||
        !await foreground() || !isCurrent()) return;
      if ((camera ? devices.state.cameraStatus : devices.state.microphoneStatus) === DeviceStatus.on) return;
      try {
        if (camera) await devices.openLocalCamera(isFront);
        else await devices.openLocalMicrophone();
        // 如果 SDK 在邀请结束后才完成开启，只在本机已空闲时清理旧采集。
        if (isIdle()) {
          if (camera) devices.closeLocalCamera();
          else devices.closeLocalMicrophone();
        }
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
