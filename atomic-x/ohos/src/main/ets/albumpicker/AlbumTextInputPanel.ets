import { AlbumImageRenderer } from './AlbumImageRenderer';

export interface AlbumEditorSwatch {
  label: string;
  value: string;
}

/// 暂存文字、选色和底色，只有用户确认才交付图层编辑。
@Component
export struct AlbumTextInputPanel {
  /// 色板由图片预览提供，顺序和颜色与选中标记共用同一数据。
  @Prop colors: AlbumEditorSwatch[] = [];
  /// 新文字传入空文案和红色，重编时由原图层提供实际属性。
  @Prop initialText: string = '';
  @Prop initialColor: string = '';
  @Prop initialBackground: boolean = false;
  @Prop editing: boolean = false;

  /// 取消和删除分别保留或移除预览中的原文字图层。
  onCancel: () => void = () => {};
  onDelete: () => void = () => {};
  /// 将草稿提交给编辑会话，避免每次输入都新增撤销记录。
  onConfirm: (text: string, color: string, background: boolean) => void = () => {};

  @State private text: string = '';
  /// 切换底色时保持当前选中的色块。
  @State private color: string = '';
  @State private hasBackground: boolean = false;
  private controller: TextAreaController = new TextAreaController();
  private readonly inputId: string = 'atomic.album.editor.text.input';

  aboutToAppear(): void {
    this.text = this.initialText;
    this.color = this.initialColor;
    this.hasBackground = this.initialBackground;
  }

  @Builder
  private titleBar() {
    Row() {
      Button('取消').id('atomic.album.editor.text.cancel')
        .backgroundColor(Color.Transparent).onClick(() => this.onCancel())
      Blank()
      if (this.editing) {
        Button('删除').id('atomic.album.editor.text.delete')
          .backgroundColor(Color.Transparent).onClick(() => this.onDelete())
      }
      Button('完成').id('atomic.album.editor.text.done')
        .enabled(this.text.trim().length > 0)
        .backgroundColor('#0370ED')
        .onClick(() => this.onConfirm(this.text, this.color, this.hasBackground))
    }.height(48).width('100%').padding({ left: 12, right: 12 })
  }

  @Builder
  private palette() {
    Row({ space: 8 }) {
      Button('底色').id('atomic.album.editor.text.background')
        .accessibilitySelected(this.hasBackground)
        .backgroundColor(this.hasBackground ? '#0370ED' : '#303133')
        .onClick(() => { this.hasBackground = !this.hasBackground; })
      Scroll() {
        Row({ space: 12 }) {
          ForEach(this.colors, (swatch: AlbumEditorSwatch) => {
            Button()
              .id(`atomic.album.editor.text.color.${swatch.value.slice(1).toLowerCase()}`)
              .type(ButtonType.Circle).width(30).height(30)
              .backgroundColor(swatch.value)
              .border({ width: swatch.value === this.color ? 3 : 1, color: '#FFFFFFBB' })
              .accessibilityText(swatch.label)
              .accessibilitySelected(swatch.value === this.color)
              .onClick(() => { this.color = swatch.value; })
          }, (swatch: AlbumEditorSwatch) => swatch.value)
        }.padding({ left: 2, right: 4 })
      }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).layoutWeight(1)
    }.height(48).width('100%').padding({ left: 12, right: 12 })
  }

  build() {
    Column() {
      // 顶栏保留确认、取消及重编时的删除，输入区随键盘压缩。
      this.titleBar()
      Column() {
        TextArea({ text: this.text, placeholder: '输入文字', controller: this.controller })
          .id(this.inputId)
          .width('88%')
          .constraintSize({ maxHeight: '90%' })
          .fontSize(22).textAlign(TextAlign.Center)
          .fontColor(AlbumImageRenderer.textForeground(this.color, this.hasBackground))
          .placeholderColor(this.hasBackground ? AlbumImageRenderer.textForeground(this.color, true) : '#AAAAAA')
          .backgroundColor(this.hasBackground ? this.color : Color.Transparent)
          .caretColor('#1479FB')
          .enableKeyboardOnFocus(true)
          .defaultFocus(true)
          .maxLength(500)
          .onAppear(() => {
            // 等输入节点进入树后请求焦点，确保空输入立即显示系统光标。
            this.getUIContext().getFocusController().requestFocus(this.inputId);
            this.controller.caretPosition(this.text.length);
          })
          .onChange((value: string) => { this.text = value; })
      }.justifyContent(FlexAlign.Center).width('100%').layoutWeight(1)
      // 色板留在软键盘上方，切换颜色仍由同一个输入框持有草稿与选区。
      this.palette()
    }.width('100%').height('100%').backgroundColor('#EB161616')
  }
}
