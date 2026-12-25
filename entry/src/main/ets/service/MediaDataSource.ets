/**
 * 媒体分组与瀑布流布局计算。
 * 按年-月分组，并按列宽计算每张媒体的展示高度，供 WaterFlow 使用。
 */

import { MediaItem, mediaDate } from '../model/MediaItem';
import { Formatters } from '../common/Formatters';

/** 年-月分组 */
export interface MediaMonthGroup {
  key: string;
  year: number;
  month: number;
  label: string;
  items: MediaItem[];
}

/** 单个瀑布流单元 */
export interface MediaLayoutCell {
  item: MediaItem;
  cellHeight: number;
}

/** 分组布局结果 */
export interface MediaSectionLayout {
  cells: MediaLayoutCell[];
  height: number;
}

/** 创建空分组（组件默认值） */
export function createEmptyMediaMonth(): MediaMonthGroup {
  return { key: '', year: 1970, month: 1, label: '', items: [] };
}

/** 月份显示名 */
function monthLabel(year: number, month: number): string {
  return Formatters.month(year, month - 1);
}

/** 按年-月分组，输入需已按时间降序 */
export function groupMediaByMonth(items: MediaItem[]): MediaMonthGroup[] {
  const sections: MediaMonthGroup[] = [];
  let current: MediaMonthGroup | null = null;
  for (let index = 0; index < items.length; index++) {
    const item: MediaItem = items[index];
    const date = new Date(mediaDate(item) > 0 ? mediaDate(item) : 0);
    const year: number = date.getFullYear();
    const month: number = date.getMonth() + 1;
    const key: string = `${year}-${month}`;
    if (current === null || current.key !== key) {
      current = {
        key: key,
        year: year,
        month: month,
        label: monthLabel(year, month),
        items: []
      };
      sections.push(current);
    }
    current.items.push(item);
  }
  return sections;
}

/**
 * 计算某个分组的瀑布流单元高度。
 * 采用最短列算法，与 WaterFlow 的排列方式保持一致。
 */
export function layoutMediaCells(items: MediaItem[], contentWidth: number,
  columns: number, gap: number, square: boolean = false): MediaLayoutCell[] {
  return layoutMediaSection(items, contentWidth, columns, gap, square).cells;
}

/** 计算分组瀑布流单元与总高度；square 为 true 时固定方格 */
export function layoutMediaSection(items: MediaItem[], contentWidth: number,
  columns: number, gap: number, square: boolean = false): MediaSectionLayout {
  const safeColumns: number = columns > 0 ? columns : 1;
  const width: number = contentWidth > 0 ? contentWidth : 320;
  const itemWidth: number = Math.max(1, (width - gap * (safeColumns - 1)) / safeColumns);
  const heights: number[] = [];
  for (let index = 0; index < safeColumns; index++) {
    heights.push(0);
  }
  const cells: MediaLayoutCell[] = [];
  for (let index = 0; index < items.length; index++) {
    const item: MediaItem = items[index];
    let ratio: number = 1;
    if (!square && item.width > 0 && item.height > 0) {
      ratio = item.height / item.width;
    }
    if (!Number.isFinite(ratio) || ratio <= 0.2) {
      ratio = 1;
    }
    // 限制极端长图，避免单个格子占满整屏
    if (ratio > 2.4) {
      ratio = 2.4;
    }
    if (ratio < 0.45) {
      ratio = 0.45;
    }
    const cellHeight: number = itemWidth * ratio;
    let shortest: number = 0;
    for (let column = 1; column < heights.length; column++) {
      if (heights[column] < heights[shortest]) {
        shortest = column;
      }
    }
    heights[shortest] = heights[shortest] + cellHeight + gap;
    cells.push({ item: item, cellHeight: cellHeight });
  }
  let tallest: number = 0;
  for (let index = 0; index < heights.length; index++) {
    if (heights[index] > tallest) {
      tallest = heights[index];
    }
  }
  return {
    cells: cells,
    height: cells.length > 0 ? Math.max(1, tallest - gap) : 1
  };
}

/** 分组瀑布流数据源 */
export class MediaSectionSource implements IDataSource {
  private cells: MediaLayoutCell[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.cells.length;
  }

  getData(index: number): MediaLayoutCell {
    return this.cells[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const position: number = this.listeners.indexOf(listener);
    if (position >= 0) {
      this.listeners.splice(position, 1);
    }
  }

  setCells(cells: MediaLayoutCell[]): void {
    this.cells = cells;
    for (let index = 0; index < this.listeners.length; index++) {
      this.listeners[index].onDataReloaded();
    }
  }
}

/** 扁平媒体条目数据源（相册选择器等） */
export class MediaItemSource implements IDataSource {
  private items: MediaItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): MediaItem {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const position: number = this.listeners.indexOf(listener);
    if (position >= 0) {
      this.listeners.splice(position, 1);
    }
  }

  setItems(items: MediaItem[]): void {
    this.items = items;
    for (let index = 0; index < this.listeners.length; index++) {
      this.listeners[index].onDataReloaded();
    }
  }

  /** 增量追加到末尾并通知新增索引（分页加载用） */
  appendItems(items: MediaItem[]): void {
    if (items.length === 0) {
      return;
    }
    const start: number = this.items.length;
    for (let index = 0; index < items.length; index++) {
      this.items.push(items[index]);
    }
    for (let listener = 0; listener < this.listeners.length; listener++) {
      const target: DataChangeListener = this.listeners[listener];
      for (let index = 0; index < items.length; index++) {
        target.onDataAdd(start + index);
      }
    }
  }
}
