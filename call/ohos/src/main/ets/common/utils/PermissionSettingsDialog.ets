import { common } from '@kit.AbilityKit';
import { ComponentContent, window } from '@kit.ArkUI';
import { TUICallKitLocalize } from '../Localized';

/** 由当前通话窗口提供已本地化的文案，并接收用户选择。 */
interface PermissionDialogContent {
  title: string;
  message: string;
  cancel: string;
  confirm: string;
  /** 关闭当前弹窗，确认操作在窗口退出后执行。 */
  finish: (confirmed: boolean) => void;
}

/** 按设计稿的布局绘制原生弹窗，使用系统语义颜色适配通话窗口的深浅主题。 */
@Builder
function buildPermissionDialog(props: PermissionDialogContent) {
  Column() {
    Column({ space: 20 }) {
      Text(props.title)
        .fontSize(16)
        .fontWeight(600)
        .textAlign(TextAlign.Center)
        .fontColor($r('sys.color.ohos_id_color_text_primary'))
      Text(props.message)
        .fontSize(14)
        .lineHeight(21)
        .textAlign(TextAlign.Center)
        .fontColor($r('sys.color.ohos_id_color_text_primary'))
    }
    .padding({ left: 24, right: 24, top: 24, bottom: 24 })
    Row({ space: 10 }) {
      Button(props.cancel)
        .id('call.permission.cancel')
        .layoutWeight(1)
        .height(42)
        .fontSize(16)
        .borderRadius(40)
        .fontColor($r('sys.color.ohos_id_color_text_primary'))
        .backgroundColor($r('sys.color.ohos_id_color_component_normal'))
        .onClick(() => props.finish(false))
      Button(props.confirm)
        .id('call.permission.confirm')
        .layoutWeight(1)
        .height(42)
        .fontSize(16)
        .borderRadius(40)
        .fontColor($r('sys.color.ohos_id_color_text_primary_contrary'))
        .backgroundColor($r('sys.color.ohos_id_color_emphasize'))
        .onClick(() => props.finish(true))
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 16 })
  }
  .width(300)
  .constraintSize({ maxWidth: '100%' })
  .borderRadius(32)
  .clip(true)
  .backgroundColor($r('sys.color.ohos_id_color_dialog_bg'))
}

/** 依附当前通话窗口，取消或窗口离场均不打开系统设置。 */
export async function confirmPermissionSettings(
  context: common.UIAbilityContext,
  camera: boolean,
): Promise<boolean> {
  const ui = (await window.getLastWindow(context)).getUIContext();
  const prompt = ui.getPromptAction();
  const prefix = camera ? 'TUICallKit.FailedToGetCameraPermission' :
    'TUICallKit.FailedToGetMicrophonePermission';
  return new Promise<boolean>((resolve, reject) => {
    // 确认结果只读取一次，阻止关闭动画期间重复提交。
    let closing = false;
    let confirmed = false;
    const props: PermissionDialogContent = {
      title: TUICallKitLocalize(prefix + '.Title'),
      message: TUICallKitLocalize(prefix + '.Tips'),
      cancel: TUICallKitLocalize(prefix + '.Later'),
      confirm: TUICallKitLocalize(prefix + '.Enable'),
      finish: (value: boolean): void => {
        if (closing) return;
        closing = true;
        confirmed = value;
        prompt.closeCustomDialog(content).catch(reject);
      },
    };
    const content = new ComponentContent(ui, wrapBuilder(buildPermissionDialog), props);
    prompt.openCustomDialog(content, {
      autoCancel: false,
      maskColor: '#66000000',
      onDidDisappear: (): void => {
        content.dispose();
        resolve(confirmed);
      },
    }).catch((error: Error): void => {
      content.dispose();
      reject(error);
    });
  });
}
