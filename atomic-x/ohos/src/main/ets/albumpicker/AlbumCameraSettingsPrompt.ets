import { ComponentContent, UIContext } from '@kit.ArkUI';

/** 应用主题来自 Flutter，点击后关闭当前原生权限弹窗。 */
interface AlbumCameraPromptContent {
  values: Map<string, string>;
  dismiss: (confirmed: boolean) => void;
}

/** 原生相册仍可见，设置引导沿用应用弹窗的圆角和双按钮布局。 */
@Builder
function buildAlbumCameraPrompt(props: AlbumCameraPromptContent) {
  Column() {
    Column({ space: 20 }) {
      Text(props.values.get('title')!)
        .fontSize(16)
        .fontWeight(600)
        .fontColor(props.values.get('foreground')!)
        .textAlign(TextAlign.Center)
      Text(props.values.get('message')!)
        .fontSize(14)
        .lineHeight(21)
        .fontColor(props.values.get('foreground')!)
        .textAlign(TextAlign.Center)
    }
    .padding({ left: 24, right: 24, top: 24, bottom: 24 })
    Row({ space: 10 }) {
      Button(props.values.get('cancel')!)
        .id('album_picker.permission.cancel')
        .layoutWeight(1)
        .height(42)
        .fontSize(16)
        .fontColor(props.values.get('secondaryText')!)
        .backgroundColor(props.values.get('secondary')!)
        .onClick(() => props.dismiss(false))
      Button(props.values.get('confirm')!)
        .id('album_picker.permission.confirm')
        .layoutWeight(1)
        .height(42)
        .fontSize(16)
        .fontColor(props.values.get('primaryText')!)
        .backgroundColor(props.values.get('primary')!)
        .onClick(() => props.dismiss(true))
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 16 })
  }
  .width(300)
  .constraintSize({ maxWidth: '100%' })
  .borderRadius(32)
  .clip(true)
  .backgroundColor(props.values.get('surface')!)
}

/** 仅在用户确认且弹窗关闭后允许相册打开系统设置。 */
export function openAlbumCameraSettingsPrompt(
  context: UIContext,
  values: Map<string, string>,
): Promise<boolean> {
  const prompt = context.getPromptAction();
  return new Promise<boolean>((resolve, reject) => {
    let closing = false;
    let confirmed = false;
    const props: AlbumCameraPromptContent = {
      values,
      dismiss: (value: boolean): void => {
        if (closing) return;
        closing = true;
        confirmed = value;
        prompt.closeCustomDialog(content).catch(reject);
      },
    };
    const content = new ComponentContent(context, wrapBuilder(buildAlbumCameraPrompt), props);
    prompt.openCustomDialog(content, {
      autoCancel: false,
      maskColor: values.get('scrim')!,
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
