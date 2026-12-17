// 阅读设置 v2：一个 JSON blob 持久化到 PREF_READ_V2
// 兼容：首次无 blob 时从旧版 PREF_FONT_SIZE / PREF_LINE_HEIGHT / PREF_NIGHT 迁移

import { Consts, ReadBg } from '../common/Constants';
import { prefGetString, prefGetNumber, prefGetBool, prefSet } from './AppContext';

export class ReadSettingsV2 {
  fontSize: number = Consts.DEF_FONT_SIZE;
  lineHeight: number = Consts.DEF_LINE_HEIGHT;
  letterSpacing: number = 0;
  bgPreset: number = 0;       // ReadBg.PRESETS 下标
  bgColor: string = '';       // 非空(#RRGGBB) = 覆盖预设背景
  textColor: string = '';     // 非空 = 覆盖预设字色
  fontFamily: string = '';    // 空 = 系统默认；非空 = registerFont 注册的家庭名
  pageTurn: string = 'cover'; // cover | slide | fade | scroll
  marginTop: number = 34;      // 原 8 太贴顶（全屏阅读时首行几乎压到屏幕边缘），加高到 34
  marginBottom: number = 14;   // 原 30 底部留白过大，收紧为 14
  marginLeft: number = 20;
  marginRight: number = 20;
  hideStatusBar: boolean = false;
  showPage: boolean = true;
  showClock: boolean = true;
  // 排版扩展（对应界面面板顶部 chip：粗 / 缩进 / 段距）
  bold: boolean = false;       // 正文加粗
  indent: boolean = true;      // 段首缩进（两字）
  paraSpacing: number = 0.6;   // 段距（em，仅滚动模式按段生效）

  bg(): string {
    return this.bgColor.length > 0 ? this.bgColor : ReadBg.preset(this.bgPreset).bg;
  }

  text(): string {
    return this.textColor.length > 0 ? this.textColor : ReadBg.preset(this.bgPreset).text;
  }

  dark(): boolean {
    return isDarkHex(this.bg());
  }
}

// #RGB / #RRGGBB → 是否深色（相对亮度 < 0.5）
export function isDarkHex(hex: string): boolean {
  let h = hex.trim();
  if (h.startsWith('#')) {
    h = h.substring(1);
  }
  if (h.length === 3) {
    h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
  }
  if (h.length !== 6) {
    return false;
  }
  const r = parseInt(h.substring(0, 2), 16);
  const g = parseInt(h.substring(2, 4), 16);
  const b = parseInt(h.substring(4, 6), 16);
  if (isNaN(r) || isNaN(g) || isNaN(b)) {
    return false;
  }
  const lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
  return lum < 0.5;
}

function num(rec: Record<string, Object>, key: string, def: number): number {
  const v = rec[key];
  return typeof v === 'number' ? v : def;
}

function bool(rec: Record<string, Object>, key: string, def: boolean): boolean {
  const v = rec[key];
  return typeof v === 'boolean' ? v : def;
}

function str(rec: Record<string, Object>, key: string, def: string): string {
  const v = rec[key];
  return typeof v === 'string' ? v : def;
}

export async function loadReadSettingsV2(): Promise<ReadSettingsV2> {
  const s = new ReadSettingsV2();
  const blob = await prefGetString(Consts.PREF_READ_V2, '');
  if (blob.length > 0) {
    try {
      const rec = JSON.parse(blob) as Record<string, Object>;
      s.fontSize = num(rec, 'fontSize', s.fontSize);
      s.lineHeight = num(rec, 'lineHeight', s.lineHeight);
      s.letterSpacing = num(rec, 'letterSpacing', s.letterSpacing);
      s.bgPreset = num(rec, 'bgPreset', s.bgPreset);
      s.bgColor = str(rec, 'bgColor', '');
      s.textColor = str(rec, 'textColor', '');
      s.fontFamily = str(rec, 'fontFamily', '');
      s.pageTurn = str(rec, 'pageTurn', 'cover');
      s.marginTop = num(rec, 'marginTop', s.marginTop);
      if (s.marginTop === 8 || s.marginTop === 26) {
        s.marginTop = 34;   // 旧默认值迁移：顶部留白不足，首行贴屏幕边缘
      }
      s.marginBottom = num(rec, 'marginBottom', s.marginBottom);
      if (s.marginBottom === 30) {
        s.marginBottom = 14;   // 旧默认值迁移：收小底部留白
      }
      s.marginLeft = num(rec, 'marginLeft', s.marginLeft);
      s.marginRight = num(rec, 'marginRight', s.marginRight);
      s.hideStatusBar = bool(rec, 'hideStatusBar', false);
      s.showPage = bool(rec, 'showPage', true);
      s.showClock = bool(rec, 'showClock', true);
      s.bold = bool(rec, 'bold', false);
      s.indent = bool(rec, 'indent', true);
      s.paraSpacing = num(rec, 'paraSpacing', 0.6);
    } catch (e) {
      // 坏数据 → 用默认值
    }
    return s;
  }
  // 旧版迁移
  s.fontSize = await prefGetNumber(Consts.PREF_FONT_SIZE, s.fontSize);
  s.lineHeight = await prefGetNumber(Consts.PREF_LINE_HEIGHT, s.lineHeight);
  const night = await prefGetBool(Consts.PREF_NIGHT, false);
  if (night) {
    s.bgPreset = 3;   // 预设置换为「默认/微信读书/羊皮纸/夜间/典雅蓝」后，夜间位于下标 3
  }
  return s;
}

export async function saveReadSettingsV2(s: ReadSettingsV2): Promise<void> {
  await prefSet(Consts.PREF_READ_V2, JSON.stringify(s));
}
