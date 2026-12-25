/** 系统窗口的成员区域，坐标和边长均以对应画布尺寸的比例表示。 */
export interface CallPipRegion {
  /** 绑定的通话成员标识。 */
  id: string;
  /** 左边距占画布宽度的比例。 */
  x: number;
  /** 上边距占画布高度的比例。 */
  y: number;
  /** 宽高分别相对画布等比例缩放。 */
  scale: number;
}

/** 与 iOS 保持相同的顺序和九人上限，忽略空标识及重复的成员通知。 */
export function callPipRegions(ids: string[], self: string): CallPipRegion[] {
  const members = Array.from(new Set(ids.filter((id: string): boolean => id.length > 0)));
  if (self && !members.includes(self)) members.push(self);
  if (members.length === 2) {
    // 远端先铺满画布，本机最后绘制，避免被远端盖住。
    const remote = members[0] === self ? members[1] : members[0];
    return [
      { id: remote, x: 0, y: 0, scale: 1 },
      { id: self || members[1], x: 0.65, y: 0.05, scale: 1 / 3 },
    ];
  }
  const columns = members.length === 3 || members.length === 4 ? 2 : 3;
  return members.slice(0, 9).map((id: string, index: number): CallPipRegion => {
    // 三人时底排居中，单人及五人以上沿用九宫格。
    const centered = members.length === 3 && index === 2;
    return { id: id, x: centered ? 0.25 : (index % columns) / columns,
      y: Math.floor(index / columns) / columns, scale: 1 / columns };
  });
}
