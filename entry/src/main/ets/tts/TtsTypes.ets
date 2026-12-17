// TTS 公共类型与文本处理：系统引擎（CoreSpeechKit）与本地引擎（sherpa-onnx）共用。
// 断句 / 读音替换都在应用层完成（引擎不负责），因此可在「朗读设置」里随时调整。

export interface TtsCallbacks {
  onSentenceStart: (index: number) => void;
  onSentenceDone: (index: number) => void;
  onChapterDone: () => void;
  onError: (msg: string) => void;
}

// 断句选项
export interface SplitOpts {
  marks: string;   // 视为句末的标点集合（出现在串里即切）
  minLen: number;  // 最短成句字数：未达标时不切，与后文合并
  maxLen: number;  // 单句最长字数：超长强制切分
}

export const DEFAULT_SPLIT: SplitOpts = {
  marks: '。！？!?；;',
  minLen: 12,
  maxLen: 200
};

// 读音纠正规则：朗读前把 from 替换成 to（to 一般填同音字/改写词，供引擎正确取音）
export interface ReadRule {
  from: string;
  to: string;
}

// 按配置把章节文本切成适合 TTS 的句子（换行始终视为段落边界）
export function splitSentences(text: string, o: SplitOpts = DEFAULT_SPLIT): string[] {
  const marks = o.marks.length > 0 ? o.marks : DEFAULT_SPLIT.marks;
  const minLen = o.minLen > 0 ? o.minLen : 1;
  const maxLen = o.maxLen >= minLen ? o.maxLen : 200;
  const paras = text.split(/\r?\n/).filter((s: string): boolean => s.trim().length > 0);
  const out: string[] = [];
  for (const para of paras) {
    const t = para.trim();
    let cur = '';
    for (const ch of t) {
      cur += ch;
      if (marks.indexOf(ch) >= 0 && cur.length >= minLen) {
        out.push(cur);
        cur = '';
      } else if (cur.length >= maxLen) {
        out.push(cur);
        cur = '';
      }
    }
    if (cur.trim().length > 0) {
      out.push(cur);
    }
  }
  return out;
}

// 应用读音纠正规则（按顺序逐条替换；用 split/join 避免正则转义问题）
export function applyRules(text: string, rules: ReadRule[]): string {
  let t = text;
  for (const r of rules) {
    if (r.from.length === 0 || r.from === r.to) {
      continue;
    }
    t = t.split(r.from).join(r.to);
  }
  return t;
}
