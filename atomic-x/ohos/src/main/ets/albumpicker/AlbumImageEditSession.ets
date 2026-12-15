import { AlbumImageEditGeometry as Geometry, CropHandle } from './AlbumImageEditGeometry';
import { EditorCrop, EditorPoint, EditorStroke, EditorText } from './AlbumImageRenderer';

const FULL_FRAME: EditorCrop = { x: 0, y: 0, width: 1, height: 1 };
/// 给裁剪把手预留可点击区域，避开系统屏幕边缘的返回手势。
const CROP_INSET = 24;

interface EditSnapshot {
  crop: EditorCrop;
  turns: number;
  strokes: EditorStroke[];
  texts: EditorText[];
}

interface CropDrag {
  start: EditorPoint;
  frame: EditorCrop;
  view: EditorCrop;
  handle: CropHandle;
}

interface PinchStart {
  center: EditorPoint;
  distance: number;
  frame: EditorCrop;
  view: EditorCrop;
}

interface TextDrag {
  index: number;
  start: EditorPoint;
  preview?: EditorText;
}

export interface EditorTextPlacement {
  /// 进入输入前的原图中心和字号比例，软键盘改变画布尺寸时仍沿用这组值。
  center: EditorPoint;
  turns: number;
  fontScale: number;
}

/// 管理裁剪、笔迹及文字图层的手势和撤销记录，保存前始终保留源图片。
export class AlbumImageEditSession {
  /// 已应用的编辑，一次确认或完整手势最多产生一条撤销记录。
  current: EditSnapshot = { crop: FULL_FRAME, turns: 0, strokes: [], texts: [] };
  /// 编辑中的笔迹，触摸抬起才成为可撤销的一笔。
  draftStroke?: EditorStroke;
  /// 进入裁剪时从已应用值开始，取消不会影响笔迹与撤销历史。
  draftCrop?: EditorCrop;
  /// 当前裁剪草稿的顺时针旋转次数，应用后才写入历史。
  draftTurns: number = 0;

  /// 历史快照只保存已完成的操作，未修改的笔迹和文字图层在快照间共享。
  private undo: EditSnapshot[] = [];
  /// 撤销后的操作在新的修改提交前仍可重做。
  private redo: EditSnapshot[] = [];
  /// 连续擦除使用单独的预览集合，抬起时才记为一次操作。
  private erasing?: EditorStroke[];
  /// 持续拖动保持手势开始时选中的裁剪边角。
  private drag?: CropDrag;
  /// 双指缩放以首次测得的中心和间距为基准。
  private pinch?: PinchStart;
  /// 拖动时只更新预览，抬起后记录一次移动。
  private textDrag?: TextDrag;
  /// 记录照片在画布中的平移和缩放，仅当前工具使用。
  private zoomedView?: EditorCrop;
  private photoWidth: number = 1;
  private photoHeight: number = 1;
  private bounds: EditorCrop = FULL_FRAME;

  resize(width: number, height: number, photoWidth: number, photoHeight: number): void {
    this.bounds = { x: 0, y: 0, width, height };
    this.photoWidth = photoWidth;
    this.photoHeight = photoHeight;
    this.zoomedView = undefined;
  }

  turns(): number {
    return this.draftCrop === undefined ? this.current.turns : this.draftTurns;
  }

  view(): EditorCrop {
    return this.zoomedView ?? this.fittedView();
  }

  /// 裁剪时显示整张照片，绘图时以已应用的裁剪范围填充画布。
  private fittedView(): EditorCrop {
    const rotated = this.turns() % 2 !== 0;
    const inset = this.draftCrop === undefined ? 0 : CROP_INSET;
    const fitted = Geometry.fit(Math.max(1, this.bounds.width - 2 * inset),
      Math.max(1, this.bounds.height - 2 * inset), rotated ? this.photoHeight : this.photoWidth,
      rotated ? this.photoWidth : this.photoHeight, this.draftCrop === undefined ? this.current.crop : FULL_FRAME);
    return { x: fitted.x + inset, y: fitted.y + inset, width: fitted.width, height: fitted.height };
  }

  visibleFrame(): EditorCrop {
    return this.draftCrop === undefined ? Geometry.project(this.fittedView(), this.current.crop) : this.bounds;
  }

  strokes(): EditorStroke[] {
    return this.erasing ?? this.current.strokes;
  }

  /// 编辑画布显示正在移动的文字，导出继续读取已确认快照。
  texts(): EditorText[] {
    const drag = this.textDrag;
    if (drag?.preview === undefined) {
      return this.current.texts;
    }
    const texts = [...this.current.texts];
    texts[drag.index] = drag.preview;
    return texts;
  }

  /// 以当前取景范围为准记录新文字位置和字号，忽略随后软键盘造成的缩放。
  textPlacement(): EditorTextPlacement {
    const frame = this.visibleFrame();
    const view = this.view();
    const center = this.sourcePoint(view, { x: frame.x + frame.width / 2, y: frame.y + frame.height / 2 });
    return { center, turns: this.current.turns, fontScale: Math.min(0.18, 22 / Math.min(view.width, view.height)) };
  }

  /// 输入确认后提交新增或重编。空白输入和完全相同的重编不进入历史。
  confirmText(value: string, color: string, background: boolean, index: number,
    placement: EditorTextPlacement = this.textPlacement()): void {
    const text = value.trim();
    if (text.length === 0) {
      return;
    }
    const previous = this.current.texts[index];
    if (previous?.text === text && previous.color === color && previous.background === background) {
      return;
    }
    // 重编复用原来的位置、方向和字号，只替换输入面板能修改的属性。
    const layer: EditorText = {
      text, color, background,
      center: previous?.center ?? placement.center,
      turns: previous?.turns ?? placement.turns,
      fontScale: previous?.fontScale ?? placement.fontScale,
    };
    const texts = [...this.current.texts];
    if (previous === undefined) {
      texts.push(layer);
    } else {
      texts[index] = layer;
    }
    this.commitTexts(texts);
  }

  /// 删除已有文字并留下可撤销记录。
  deleteText(index: number): void {
    if (this.current.texts[index] !== undefined) {
      this.commitTexts(this.current.texts.filter((_, i) => i !== index));
    }
  }

  /// 仅在图片可见范围内寻找文字，返回对应的原图坐标。
  textPoint(point: EditorPoint): EditorPoint | undefined {
    return this.contains(this.visibleFrame(), point) ? this.sourcePoint(this.view(), point) : undefined;
  }

  /// 在文字上按下后接管单指手势，短按打开编辑，拖动保留原来的抓取偏移。
  beginTextDrag(index: number, point: EditorPoint): void {
    this.textDrag = { index, start: point };
  }

  /// 超过触碰容差才开始移动。进入拖动后按原图坐标计算偏移，边缘限制文字中心。
  moveText(point: EditorPoint): boolean {
    const drag = this.textDrag;
    if (drag === undefined) {
      return false;
    }
    if (drag.preview === undefined && Math.hypot(point.x - drag.start.x, point.y - drag.start.y) < 5) {
      return true;
    }
    const original = this.current.texts[drag.index];
    const view = this.view();
    const start = this.sourcePoint(view, drag.start);
    const end = this.sourcePoint(view, point);
    const crop = Geometry.sourceCrop(this.current.crop, this.current.turns);
    drag.preview = {
      text: original.text, color: original.color, background: original.background,
      turns: original.turns, fontScale: original.fontScale,
      center: {
        x: Geometry.clamp(original.center.x + end.x - start.x, crop.x, crop.x + crop.width),
        y: Geometry.clamp(original.center.y + end.y - start.y, crop.y, crop.y + crop.height),
      },
    };
    return true;
  }

  /// 单击返回待重编图层，移动只在坐标确有变化时入栈，取消丢弃草稿。
  endTextDrag(cancelled: boolean): number {
    const drag = this.textDrag;
    this.textDrag = undefined;
    if (cancelled || drag === undefined) {
      return -1;
    }
    if (drag.preview === undefined) {
      return drag.index;
    }
    const previous = this.current.texts[drag.index];
    if (previous.center.x !== drag.preview.center.x || previous.center.y !== drag.preview.center.y) {
      const texts = [...this.current.texts];
      texts[drag.index] = drag.preview;
      this.commitTexts(texts);
    }
    return -1;
  }

  canUndo(): boolean {
    return this.undo.length > 0;
  }

  canRedo(): boolean {
    return this.redo.length > 0;
  }

  undoEdit(): void {
    const snapshot = this.undo.pop();
    if (snapshot !== undefined) {
      this.redo.push(this.current);
      this.current = snapshot;
      this.zoomedView = undefined;
    }
  }

  redoEdit(): void {
    const snapshot = this.redo.pop();
    if (snapshot !== undefined) {
      this.undo.push(this.current);
      this.current = snapshot;
      this.zoomedView = undefined;
    }
  }

  beginCrop(): void {
    this.draftCrop = this.current.crop;
    this.draftTurns = this.current.turns;
    this.zoomedView = undefined;
  }

  rotateCrop(): void {
    if (this.draftCrop !== undefined) {
      this.draftCrop = Geometry.rotate(this.draftCrop);
      this.draftTurns = (this.draftTurns + 1) % 4;
      this.zoomedView = undefined;
    }
  }

  endCrop(apply: boolean): void {
    const crop = this.draftCrop;
    const previous = this.current.crop;
    // 比较实际范围，直接应用未调整的裁剪框不会产生撤销记录。
    if (apply && crop !== undefined && (this.draftTurns !== this.current.turns ||
      Math.hypot(crop.x - previous.x, crop.y - previous.y, crop.width - previous.width,
        crop.height - previous.height) > 0.00001)) {
      this.commit({ crop, turns: this.draftTurns, strokes: this.current.strokes, texts: this.current.texts });
    }
    this.draftCrop = undefined;
    this.zoomedView = undefined;
  }

  /// 手势起点决定裁剪边角、图片平移或涂鸦，连续移动沿用该选择。
  touchDown(point: EditorPoint, drawing: boolean, eraser: boolean, color: string): void {
    this.pinch = undefined;
    const view = this.view();
    if (this.draftCrop !== undefined) {
      const frame = Geometry.project(view, this.draftCrop);
      const handle = Geometry.handle(frame, point);
      this.drag = { start: point, frame, view, handle };
      return;
    }

    if (!drawing || !this.contains(this.visibleFrame(), point)) {
      return;
    }
    const source = this.sourcePoint(view, point);
    if (eraser) {
      this.erasing = this.current.strokes;
      this.erase(source, view);
    } else {
      this.draftStroke = { points: [source], color, width: 5 / Math.min(view.width, view.height) };
    }
  }

  /// 在同一次手势内更新裁剪草稿或笔迹，原图坐标在画布缩放后仍保持连续。
  touchMove(point: EditorPoint): void {
    if (this.pinch !== undefined) {
      return;
    }
    const drag = this.drag;
    if (drag !== undefined) {
      const delta: EditorPoint = { x: point.x - drag.start.x, y: point.y - drag.start.y };
      if (drag.handle.x === 0 && drag.handle.y === 0) {
        this.transformView(drag.view, drag.frame, drag.view.x + delta.x, drag.view.y + delta.y, 1);
      } else {
        const resized = Geometry.resize(drag.frame, drag.handle, delta, drag.view,
          this.bounds.width, this.bounds.height);
        this.draftCrop = Geometry.unproject(drag.view, resized);
      }
    } else if (this.draftStroke !== undefined || this.erasing !== undefined) {
      const view = this.view();
      const source = this.sourcePoint(view, point);
      if (this.draftStroke !== undefined) {
        this.draftStroke.points.push(source);
      } else {
        this.erase(source, view);
      }
    }
  }

  /// 抬起时合并一次连续擦除，系统取消手势时丢弃尚未提交的笔迹。
  touchEnd(cancelled: boolean): void {
    if (!cancelled) {
      if (this.draftStroke !== undefined) {
        this.commitStrokes([...this.current.strokes, this.draftStroke]);
      } else if (this.erasing !== undefined && this.erasing.length !== this.current.strokes.length) {
        this.commitStrokes(this.erasing);
      }
    }
    this.draftStroke = undefined;
    this.erasing = undefined;
    this.drag = undefined;
    this.pinch = undefined;
  }

  /// 双指缩放以指尖中心为锚点，裁剪框在屏幕上保持固定。
  zoom(first: EditorPoint, second: EditorPoint): void {
    const center: EditorPoint = { x: (first.x + second.x) / 2, y: (first.y + second.y) / 2 };
    const distance = Math.hypot(first.x - second.x, first.y - second.y);
    if (this.pinch === undefined) {
      // 第二根手指落下可能意味着缩放，撤回第一根手指误画的起笔。
      this.touchEnd(true);
      const view = this.view();
      const clip = this.draftCrop !== undefined ? Geometry.project(view, this.draftCrop) : this.visibleFrame();
      this.pinch = { center, distance: Math.max(1, distance), frame: clip, view };
      return;
    }
    const start = this.pinch;
    const min = Math.max(start.frame.width / start.view.width, start.frame.height / start.view.height);
    const max = Math.max(min, this.fittedView().width * 8 / start.view.width);
    const scale = Geometry.clamp(distance / start.distance, min, max);
    this.transformView(start.view, start.frame, center.x - (start.center.x - start.view.x) * scale,
      center.y - (start.center.y - start.view.y) * scale, scale);
  }

  /// 确保移动和缩放后的照片覆盖裁剪框，裁剪结果不会引入图片外的透明边。
  private transformView(view: EditorCrop, frame: EditorCrop, x: number, y: number, scale: number): void {
    const width = view.width * scale;
    const height = view.height * scale;
    const zoomed: EditorCrop = {
      x: Geometry.clamp(x, frame.x + frame.width - width, frame.x),
      y: Geometry.clamp(y, frame.y + frame.height - height, frame.y),
      width,
      height,
    };
    this.zoomedView = zoomed;
    if (this.draftCrop !== undefined) {
      this.draftCrop = Geometry.unproject(zoomed, frame);
    }
  }

  private contains(bounds: EditorCrop, point: EditorPoint): boolean {
    return point.x >= bounds.x && point.x <= bounds.x + bounds.width &&
      point.y >= bounds.y && point.y <= bounds.y + bounds.height;
  }

  private sourcePoint(view: EditorCrop, point: EditorPoint): EditorPoint {
    const crop = this.current.crop;
    const x = Geometry.clamp((point.x - view.x) / view.width, crop.x, crop.x + crop.width);
    const y = Geometry.clamp((point.y - view.y) / view.height, crop.y, crop.y + crop.height);
    return Geometry.sourcePoint(x, y, this.turns());
  }

  private erase(point: EditorPoint, view: EditorCrop): void {
    const rotated = this.turns() % 2 !== 0;
    const width = rotated ? view.height : view.width;
    const height = rotated ? view.width : view.height;
    this.erasing = this.erasing?.filter((stroke: EditorStroke) => !Geometry.hits(stroke, point, width, height));
  }

  /// 笔迹只替换涂鸦层，裁剪与文字沿用当前快照。
  private commitStrokes(strokes: EditorStroke[]): void {
    this.commit({ crop: this.current.crop, turns: this.current.turns, strokes, texts: this.current.texts });
  }

  /// 文字只替换文字层，裁剪与笔迹沿用当前快照。
  private commitTexts(texts: EditorText[]): void {
    this.commit({ crop: this.current.crop, turns: this.current.turns, strokes: this.current.strokes, texts });
  }

  /// 提交新操作后清空重做分支，历史条目共享未修改的图层。
  private commit(snapshot: EditSnapshot): void {
    this.undo.push(this.current);
    this.redo = [];
    this.current = snapshot;
  }
}
