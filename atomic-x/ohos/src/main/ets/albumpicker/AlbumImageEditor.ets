import { fileIo } from '@kit.CoreFileKit';
import { drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { AlbumImageEditCanvas } from './AlbumImageEditCanvas';
import { AlbumImageEditGeometry as Geometry } from './AlbumImageEditGeometry';
import { AlbumImageEditSession, EditorTextPlacement } from './AlbumImageEditSession';
import { AlbumImageRenderer, EditorPoint } from './AlbumImageRenderer';
import { AlbumEditorSwatch, AlbumTextInputPanel } from './AlbumTextInputPanel';

const RED_PEN: AlbumEditorSwatch = { label: '红色', value: '#F44336' };

const PEN_COLORS: AlbumEditorSwatch[] = [
  { label: '白色', value: '#FFFFFF' }, { label: '黑色', value: '#171717' },
  RED_PEN, { label: '橙色', value: '#FF9800' },
  { label: '黄色', value: '#FDD835' }, { label: '绿色', value: '#29BA68' },
  { label: '青色', value: '#2DD4CF' }, { label: '蓝色', value: '#287AF1' },
  { label: '紫色', value: '#864DE3' }, { label: '洋红', value: '#EA5DA8' },
  { label: '灰色', value: '#969696' },
];

// 独立图片预览将已有红色移到首位，发送相册仍沿用原有色序。
const PREVIEW_PEN_COLORS: AlbumEditorSwatch[] =
  [RED_PEN, ...PEN_COLORS.filter((swatch: AlbumEditorSwatch) => swatch !== RED_PEN)];

// 保留原始图标的透明度，将各库的单色图标统一染白以适配深色工具栏。
const TOOLBAR_ICON_FILTER = drawing.ColorFilter.createBlendModeColorFilter(
  { alpha: 255, red: 255, green: 255, blue: 255 }, drawing.BlendMode.SRC_IN);

@Extend(Button)
function albumEditorButton() {
  .type(ButtonType.Normal)
  .width(48)
  .height(48)
  .padding(0)
  .fontSize(15)
  .fontColor(Color.White)
  .backgroundColor(Color.Transparent)
}

/// 承载相册裁剪、涂鸦及独立预览中的文字编辑，确认只生成图片副本。
@Component
export struct AlbumImageEditor {
  /// 本次编辑的沙盒路径或已授权的图库 URI，挂载期间保持不变。
  @Prop sourcePath: string = '';
  /// 独立图片预览使用红色起笔，发送相册采用原有默认色。
  @Prop redBrushFirst: boolean = false;
  /// 文字工具只在独立图片预览开放，发送相册继续使用原工具栏。
  @Prop allowText: boolean = false;
  /// 关闭编辑页并返回相册预览。
  onCancel: () => void = () => {};
  /// 接收保存成功的沙盒 PNG 绝对路径。
  onSave: (path: string) => void = () => {};
  /// 编辑失败仍留在当前图像，提示由相册的公共浮层展示。
  onToast: (message: string) => void = () => {};

  /// 涂鸦工具选中时显示调色板，并将单指拖动交给画笔或橡皮擦。
  @State private drawing: boolean = false;
  /// 裁剪期间切换到独立的工具栏，应用后才将裁剪写入编辑历史。
  @State private cropping: boolean = false;
  /// 橡皮擦只影响涂鸦，选取新颜色时恢复画笔。
  @State private eraser: boolean = false;
  /// 同一次编辑保留最后选色，新编辑按入口重置。
  @State private penColor: string = PEN_COLORS[0].value;
  @State private canUndo: boolean = false;
  @State private canRedo: boolean = false;
  /// 解码完成前禁止触摸以及保存，加载失败仍可返回相册。
  @State private ready: boolean = false;
  @State private loadFailed: boolean = false;
  /// 导出期间保持位图可用，并屏蔽会改变当前快照的操作。
  @State private saving: boolean = false;
  /// 打开文字输入期间画布保留挂载，取消不会改动图层或撤销记录。
  @State private enteringText: boolean = false;
  /// -1 表示新增，其余为当前正编辑的文字图层位置。
  private textIndex: number = -1;
  /// 新输入开始时记录位置和字号，键盘弹出后保持这一组几何值。
  private textPlacement?: EditorTextPlacement;

  private session: AlbumImageEditSession = new AlbumImageEditSession();
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private bitmap?: image.PixelMap;
  private canvasReady: boolean = false;
  private stageWidth: number = 0;
  private stageHeight: number = 0;
  private imageWidth: number = 1;
  private imageHeight: number = 1;
  /// 退出后等待异步操作结束再回收位图和未交付副本。
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.penColor = this.brushPalette()[0].value;
    void this.load();
  }

  aboutToDisappear(): void {
    this.active = false;
    if (!this.saving) {
      this.releaseBitmap();
    }
  }

  private brushPalette(): AlbumEditorSwatch[] {
    return this.redBrushFirst ? PREVIEW_PEN_COLORS : PEN_COLORS;
  }

  /// 读取授权的图库文件或编辑稿，位图只在当前编辑页存活时使用。
  private async load(): Promise<void> {
    let bitmap: image.PixelMap | undefined;
    try {
      bitmap = await AlbumImageRenderer.load(this.sourcePath);
      const info = await bitmap.getImageInfo();
      if (!this.active) {
        await bitmap.release();
        return;
      }
      this.bitmap = bitmap;
      this.imageWidth = info.size.width;
      this.imageHeight = info.size.height;
      this.ready = true;
      this.updateCanvas();
    } catch (_) {
      await bitmap?.release().catch(() => {});
      if (this.active) {
        this.loadFailed = true;
      }
    }
  }

  private releaseBitmap(): void {
    void this.bitmap?.release().catch(() => {});
    this.bitmap = undefined;
  }

  /// 区域变化时重算居中缩放，保留使用原图比例坐标的裁剪、笔迹与文字。
  private updateCanvas(): void {
    if (this.stageWidth > 0 && this.stageHeight > 0) {
      this.session.resize(this.stageWidth, this.stageHeight, this.imageWidth, this.imageHeight);
      this.paint();
    }
  }

  private refreshHistory(): void {
    this.canUndo = this.session.canUndo();
    this.canRedo = this.session.canRedo();
    this.paint();
  }

  /// 单指按当前工具绘制、裁剪或移动文字，两指缩放前清除未提交手势。
  private touch(event: TouchEvent): void {
    if (!this.ready || this.saving || this.enteringText) {
      return;
    }
    if (event.touches.length > 1 && event.type !== TouchType.Up && event.type !== TouchType.Cancel) {
      this.session.endTextDrag(true);
      const first = event.touches[0];
      const second = event.touches[1];
      this.session.zoom({ x: first.x, y: first.y }, { x: second.x, y: second.y });
      this.paint();
      return;
    }

    const finger = event.changedTouches[0];
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      const cancelled = event.type === TouchType.Cancel;
      const textIndex = this.session.endTextDrag(cancelled);
      this.session.touchEnd(cancelled);
      if (textIndex >= 0) {
        this.openText(textIndex);
      }
      this.refreshHistory();
    } else if (finger !== undefined) {
      const point: EditorPoint = { x: finger.x, y: finger.y };
      if (event.type === TouchType.Down) {
        // 只有闲置工具状态才将文字收到的点按或拖动交给图层。
        const index = this.allowText && !this.drawing && !this.cropping ?
          AlbumImageEditCanvas.hitText(this.context, this.session, point) : -1;
        if (index >= 0) {
          this.session.beginTextDrag(index, point);
        } else {
          this.session.touchDown(point, this.drawing, this.eraser, this.penColor);
        }
      } else if (event.type === TouchType.Move) {
        if (!this.session.moveText(point)) {
          this.session.touchMove(point);
        }
      }
      this.paint();
    }
  }

  /// 新文字从红色开始，已有文字由输入面板读取已确认的图层属性。
  private openText(index: number): void {
    this.textIndex = index;
    this.textPlacement = index < 0 ? this.session.textPlacement() : undefined;
    this.drawing = false;
    this.enteringText = true;
  }

  @Builder
  private textPanel() {
    AlbumTextInputPanel({
      colors: PREVIEW_PEN_COLORS,
      initialText: this.session.current.texts[this.textIndex]?.text ?? '',
      initialColor: this.session.current.texts[this.textIndex]?.color ?? RED_PEN.value,
      initialBackground: this.session.current.texts[this.textIndex]?.background ?? false,
      editing: this.textIndex >= 0,
      onCancel: () => { this.enteringText = false; },
      onDelete: () => {
        this.session.deleteText(this.textIndex);
        this.enteringText = false;
        this.refreshHistory();
      },
      onConfirm: (value: string, color: string, background: boolean) => {
        this.session.confirmText(value, color, background, this.textIndex, this.textPlacement);
        this.enteringText = false;
        this.refreshHistory();
      },
    })
  }

  private paint(): void {
    const bitmap = this.bitmap;
    if (this.canvasReady && bitmap !== undefined && this.stageWidth > 0 && this.stageHeight > 0) {
      AlbumImageEditCanvas.paint(this.context, bitmap, this.session, this.stageWidth, this.stageHeight);
    }
  }

  /// 截取导出快照，只有写入成功才退出，失败时保留用户的操作。
  private async save(): Promise<void> {
    const bitmap = this.bitmap;
    const cacheDir = this.getUIContext().getHostContext()?.cacheDir;
    if (bitmap === undefined || cacheDir === undefined || this.saving) {
      return;
    }
    if (!this.session.canUndo()) {
      this.onCancel();
      return;
    }

    this.saving = true;
    const edit = this.session.current;
    let path: string;
    try {
      path = await AlbumImageRenderer.save(bitmap, Geometry.sourceCrop(edit.crop, edit.turns),
        edit.strokes, cacheDir, edit.turns, edit.texts);
    } catch (_) {
      if (this.active) {
        this.onToast('保存失败，请重试');
      }
      return;
    } finally {
      this.saving = false;
      if (!this.active) {
        this.releaseBitmap();
      }
    }
    // 页面可能被宿主提前关闭，此时编辑页仍负责未交付的副本。
    if (this.active) {
      this.onSave(path);
    } else {
      await fileIo.unlink(path).catch(() => {});
    }
  }

  @Builder
  private toolbarIcon(icon: Resource, mirrored: boolean = false) {
    Image(icon)
      .width(24)
      .height(24)
      .objectFit(ImageFit.Contain)
      .colorFilter(TOOLBAR_ICON_FILTER)
      .scale({ x: mirrored ? -1 : 1 })
      .accessibilityLevel('no')
  }

  @Builder
  private header() {
    Row() {
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_close'))
      }.albumEditorButton()
        .id('atomic.album.editor.cancel').accessibilityText('取消')
        .enabled(!this.saving).onClick(() => this.onCancel())
      Blank()
      // iOS AlbumPickerCore 1.0.8 的历史操作图标均朝左，重做沿用撤销资源并水平镜像。
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_edit_undo'))
      }.albumEditorButton()
        .id('atomic.album.editor.undo').accessibilityText('撤销')
        .opacity(this.canUndo && !this.saving ? 1 : 0.4)
        .enabled(this.canUndo && !this.saving)
        .onClick(() => {
          this.session.undoEdit();
          this.refreshHistory();
        })
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_edit_undo'), true)
      }.albumEditorButton()
        .id('atomic.album.editor.redo').accessibilityText('重做')
        .opacity(this.canRedo && !this.saving ? 1 : 0.4)
        .enabled(this.canRedo && !this.saving)
        .onClick(() => {
          this.session.redoEdit();
          this.refreshHistory();
        })
    }.width('100%').height(52)
  }

  @Builder
  private canvas() {
    Stack() {
      Canvas(this.context)
        .id('atomic.album.editor.canvas')
        .width('100%')
        .height('100%')
        .onReady(() => {
          this.canvasReady = true;
          this.paint();
        })
        .onAreaChange((_: Area, area: Area) => {
          this.stageWidth = Number(area.width);
          this.stageHeight = Number(area.height);
          this.updateCanvas();
        })
        .onTouch((event: TouchEvent) => this.touch(event))
      if (!this.ready) {
        Text(this.loadFailed ? '无法读取图片' : '正在读取图片…').fontColor(Color.White)
      }
    }.width('100%').layoutWeight(1)
  }

  @Builder
  private palette() {
    Row() {
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_edit_eraser'))
      }.albumEditorButton()
        .id('atomic.album.editor.eraser').accessibilityText('橡皮擦')
        .accessibilitySelected(this.eraser)
        .backgroundColor(this.eraser ? '#4079AEFF' : Color.Transparent)
        .enabled(!this.saving).onClick(() => { this.eraser = !this.eraser; })
      Scroll() {
        Row({ space: 12 }) {
          ForEach(this.brushPalette(), (swatch: AlbumEditorSwatch) => {
            Button()
              .id(`atomic.album.editor.color.${swatch.value.slice(1).toLowerCase()}`)
              .type(ButtonType.Circle)
              .width(30)
              .height(30)
              .backgroundColor(swatch.value)
              .border({ width: this.penColor === swatch.value && !this.eraser ? 3 : 1, color: '#FFFFFFBB' })
              .accessibilityText(swatch.label)
              .enabled(!this.saving)
              .onClick(() => {
                this.penColor = swatch.value;
                this.eraser = false;
              })
          }, (swatch: AlbumEditorSwatch) => swatch.value)
        }.padding({ left: 6, right: 12 })
      }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).layoutWeight(1)
    }.width('100%').height(48)
  }

  @Builder
  private editorActions() {
    Row() {
      // 编辑工具沿用 Android AlbumPickerCore 1.0.0.9 的同名 drawable。
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_edit_graffiti'))
      }.albumEditorButton()
        .id('atomic.album.editor.draw').accessibilityText('涂鸦')
        .accessibilitySelected(this.drawing)
        .backgroundColor(this.drawing ? '#4079AEFF' : Color.Transparent)
        .opacity(this.ready && !this.saving ? 1 : 0.4)
        .enabled(this.ready && !this.saving).onClick(() => { this.drawing = !this.drawing; })
      if (this.allowText) {
        Button('插入文本').albumEditorButton().width(76)
          .id('atomic.album.editor.insert_text')
          .enabled(this.ready && !this.saving)
          .onClick(() => this.openText(-1))
      }
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_edit_crop'))
      }.albumEditorButton()
        .id('atomic.album.editor.crop').accessibilityText('裁剪')
        .opacity(this.ready && !this.saving ? 1 : 0.4)
        .enabled(this.ready && !this.saving).onClick(() => {
          this.cropping = true;
          this.session.beginCrop();
          this.paint();
        })
      Blank()
      // 保存整张图片时保留文字，以便显示正在写入文件的状态。
      Button(this.saving ? '保存中…' : '完成')
        .id('atomic.album.editor.save')
        .type(ButtonType.Normal)
        .fontSize(15)
        .fontColor(Color.White)
        .backgroundColor('#0370ED')
        .borderRadius(6)
        .enabled(this.ready && !this.saving)
        .onClick(() => { void this.save(); })
    }.width('100%').height(56).padding({ left: 8, right: 12 })
  }

  @Builder
  private cropActions() {
    Row() {
      // 左侧退出本次裁剪，中间工具只修改待应用的取景结果。
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_close'))
      }.albumEditorButton()
        .id('atomic.album.editor.crop.cancel').accessibilityText('取消裁剪')
        .onClick(() => {
          this.session.endCrop(false);
          this.cropping = false;
          this.paint();
        })
      Blank()
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_edit_rotate'))
      }.albumEditorButton()
        .id('atomic.album.editor.crop.rotate').accessibilityText('旋转')
        .onClick(() => {
          this.session.rotateCrop();
          this.paint();
        })
      Button('重置').albumEditorButton().id('atomic.album.editor.crop.reset')
        .onClick(() => {
          this.session.beginCrop();
          this.paint();
        })
      Blank()
      // 对勾提交本次裁剪，保存文件仍由编辑页的完成按钮触发。
      Button() {
        this.toolbarIcon($r('app.media.album_picker_ic_done'))
      }.albumEditorButton()
        .id('atomic.album.editor.crop.apply').accessibilityText('应用裁剪')
        .onClick(() => {
          this.session.endCrop(true);
          this.cropping = false;
          this.refreshHistory();
        })
    }.width('100%').height(56).padding({ left: 8, right: 8 })
  }

  build() {
    Stack() {
      Column() {
        // 裁剪模式扩大取景空间，退出后恢复通用的撤销和重做栏。
        if (!this.cropping) {
          this.header()
        }
        this.canvas()
        // 涂鸦调色板随工具展开，裁剪使用单独的底部操作栏。
        if (this.cropping) {
          this.cropActions()
        } else {
          if (this.drawing) {
            this.palette()
          }
          this.editorActions()
        }
      }.width('100%').height('100%')
        .accessibilityLevel(this.enteringText ? 'no-hide-descendants' : 'auto')
      // 文字面板独占键盘与点击，下面的画布留作取景参照。
      if (this.enteringText) {
        this.textPanel()
      }
    }.width('100%').height('100%').backgroundColor('#161616')
  }
}
