import { AVCastPicker } from '@kit.AVSessionKit';

/** 让系统枚举视频通话可用的输出设备，并按实际选中路由更新默认图标。 */
@Component
export struct VideoAudioRoutePicker {
  /** 单聊和多人页面沿用各自的操作标识。 */
  identifier: string = 'call.speaker';
  /** 原生多人操作区收起时缩小按钮，单位为 vp。 */
  @Prop dimension: number = 60;

  build() {
    AVCastPicker({ sessionType: 'video_call', normalColor: Color.White })
      .width(this.dimension).height(this.dimension).id(this.identifier)
  }
}
