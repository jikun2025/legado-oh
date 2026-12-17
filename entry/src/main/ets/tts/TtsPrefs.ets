// 朗读高级设置（断句 / 读音纠正 / 音调 / 句间停顿）的单一数据源。
// 全部落在 preferences 里，两个引擎（系统 CoreSpeechKit、本地 sherpa-onnx）共用；
// UI（ReadPage 朗读面板、TtsAdvPage、TtsPage）只读写这里。

import { prefGetNumber, prefGetString, prefSet } from '../core/AppContext';
import { SplitOpts, DEFAULT_SPLIT, ReadRule, splitSentences, applyRules } from './TtsTypes';

const K_PITCH: string = 'tts_pitch';          // 音调因子 0.75 - 1.35（1.0 为原始）
const K_PAUSE: string = 'tts_pause_ms';       // 句间停顿毫秒 0 - 800
const K_MARKS: string = 'tts_split_marks';    // 句末标点集合
const K_MIN: string = 'tts_split_min';        // 最短成句字数
const K_MAX: string = 'tts_split_max';        // 单句最长字数
const K_RULES: string = 'tts_read_rules';     // JSON: [{from,to}]

export const PITCH_MIN: number = 0.75;
export const PITCH_MAX: number = 1.35;

export class TtsSettings {
  pitch: number = 1.0;
  pauseMs: number = 60;
  split: SplitOpts = { marks: DEFAULT_SPLIT.marks, minLen: DEFAULT_SPLIT.minLen, maxLen: DEFAULT_SPLIT.maxLen };
  rules: ReadRule[] = [];
  loaded: boolean = false;

  async load(): Promise<void> {
    try {
      const pitch = await prefGetNumber(K_PITCH, 1.0);
      this.pitch = clampPitch(pitch);
      const pause = await prefGetNumber(K_PAUSE, 60);
      this.pauseMs = Math.min(Math.max(Math.round(pause), 0), 800);
      const marks = await prefGetString(K_MARKS, DEFAULT_SPLIT.marks);
      const minLen = await prefGetNumber(K_MIN, DEFAULT_SPLIT.minLen);
      const maxLen = await prefGetNumber(K_MAX, DEFAULT_SPLIT.maxLen);
      this.split = {
        marks: marks.length > 0 ? marks : DEFAULT_SPLIT.marks,
        minLen: Math.min(Math.max(Math.round(minLen), 1), 80),
        maxLen: Math.min(Math.max(Math.round(maxLen), 40), 600)
      };
      const raw = await prefGetString(K_RULES, '[]');
      this.rules = parseRules(raw);
    } catch (e) {
      // 读偏好失败：保留默认值，不影响朗读
    }
    this.loaded = true;
  }

  // 朗读取文：先套读音纠正，再按断句设置切句
  splitForTts(text: string): string[] {
    return splitSentences(applyRules(text, this.rules), this.split);
  }

  async setPitch(v: number): Promise<void> {
    this.pitch = clampPitch(v);
    await prefSet(K_PITCH, this.pitch);
  }

  async setPauseMs(ms: number): Promise<void> {
    this.pauseMs = Math.min(Math.max(Math.round(ms), 0), 800);
    await prefSet(K_PAUSE, this.pauseMs);
  }

  async setMarks(marks: string): Promise<void> {
    this.split.marks = marks.length > 0 ? marks : DEFAULT_SPLIT.marks;
    await prefSet(K_MARKS, this.split.marks);
  }

  async setMinLen(n: number): Promise<void> {
    this.split.minLen = Math.min(Math.max(Math.round(n), 1), 80);
    await prefSet(K_MIN, this.split.minLen);
  }

  async setMaxLen(n: number): Promise<void> {
    this.split.maxLen = Math.min(Math.max(Math.round(n), 40), 600);
    await prefSet(K_MAX, this.split.maxLen);
  }

  async addRule(from: string, to: string): Promise<boolean> {
    const f = from.trim();
    if (f.length === 0) {
      return false;
    }
    for (const r of this.rules) {
      if (r.from === f) {
        r.to = to;
        await this.persistRules();
        return true;
      }
    }
    this.rules.push({ from: f, to: to });
    await this.persistRules();
    return true;
  }

  async removeRule(index: number): Promise<void> {
    if (index < 0 || index >= this.rules.length) {
      return;
    }
    this.rules.splice(index, 1);
    await this.persistRules();
  }

  async clearRules(): Promise<void> {
    this.rules = [];
    await this.persistRules();
  }

  // 批量导入文本：每行「原词=读法」或「原词 读法」
  async importRules(text: string): Promise<number> {
    const lines = text.split(/\r?\n/);
    let n = 0;
    for (const line of lines) {
      const s = line.trim();
      if (s.length === 0 || s.startsWith('#')) {
        continue;
      }
      let from = '';
      let to = '';
      const eq = s.indexOf('=');
      if (eq > 0) {
        from = s.substring(0, eq).trim();
        to = s.substring(eq + 1).trim();
      } else {
        const parts = s.split(/\s+/);
        if (parts.length >= 2) {
          from = parts[0];
          to = parts.slice(1).join('');
        }
      }
      if (from.length > 0) {
        this.rules.push({ from: from, to: to });
        n++;
      }
    }
    if (n > 0) {
      await this.persistRules();
    }
    return n;
  }

  rulesJson(): string {
    return JSON.stringify(this.rules);
  }

  private async persistRules(): Promise<void> {
    await prefSet(K_RULES, this.rulesJson());
  }
}

function clampPitch(v: number): number {
  const c = v > 0 ? v : 1.0;
  return Math.min(Math.max(Math.round(c * 100) / 100, PITCH_MIN), PITCH_MAX);
}

function parseRules(raw: string): ReadRule[] {
  const out: ReadRule[] = [];
  try {
    const arr = JSON.parse(raw) as ReadRule[];
    if (!Array.isArray(arr)) {
      return out;
    }
    for (let i = 0; i < arr.length; i++) {
      const it = arr[i];
      if (it === null || it === undefined) {
        continue;
      }
      const f = typeof it.from === 'string' ? it.from : '';
      const t = typeof it.to === 'string' ? it.to : '';
      if (f.length > 0) {
        out.push({ from: f, to: t });
      }
    }
  } catch (e) {
    // 损坏的 JSON：当作空规则
  }
  return out;
}

export const ttsSettings: TtsSettings = new TtsSettings();
