// JSON 响应规则引擎：legado JSONPath 子集
// 面向追光阅读/疯读小说/猫耳听书/SF轻小说等「书源规则直接对 JSON 接口取数」的站点。
// 支持：$.a.b / $..a（递归搜索）/ [*] / [n]（可为负）/ 裸字段名（相对当前条目）
//       {$.a.b} 与 {{$.a.b}} 字面插值（拼 URL）
//       || 回退、&& 拼接、## 替换链（复用 regexReplaceRefs）

import { regexReplaceRefs, isBlank } from '../utils/JsCompat';

// 响应体像 JSON 时解析（{ 或 [ 开头）；不是则返回 null
export function tryParseJson(body: string): Object | null {
  const t = body.trim();
  if (t.length === 0) {
    return null;
  }
  const c0 = t.charAt(0);
  if (c0 !== '{' && c0 !== '[') {
    return null;
  }
  try {
    return JSON.parse(t) as Object;
  } catch (e) {
    return null;
  }
}

function isRecord(o: Object): boolean {
  return o !== null && typeof o === 'object' && !Array.isArray(o);
}

// —— 路径段 ——
class PathSeg {
  key: string = '';            // 字段名
  recursive: boolean = false;  // .. 前缀（后代递归搜索）
  all: boolean = false;        // [*]
  index: number = -999;        // [n]；-999 = 无
}

// 解析 $.a.b / $..a[*] / result.x[-1] / bookTitle 为段序列
function parseJsonPath(path: string): PathSeg[] {
  const out: PathSeg[] = [];
  let s = path.trim();
  if (s.startsWith('$')) {
    s = s.substring(1);
  } else if (/^[a-zA-Z_]/.test(s)) {
    s = '.' + s; // 裸字段名
  }
  let recursive = false;
  let i = 0;
  while (i < s.length) {
    const ch = s.charAt(i);
    if (ch === '.') {
      if (s.charAt(i + 1) === '.') {
        recursive = true;
        i += 2;
      } else {
        i += 1;
      }
      let key = '';
      while (i < s.length && s.charAt(i) !== '.' && s.charAt(i) !== '[') {
        key += s.charAt(i);
        i++;
      }
      if (key.length > 0) {
        const seg = new PathSeg();
        seg.key = key;
        seg.recursive = recursive;
        recursive = false;
        while (i < s.length && s.charAt(i) === '[') {
          const close = s.indexOf(']', i);
          if (close < 0) {
            break;
          }
          const inner = s.substring(i + 1, close).trim();
          if (inner === '*') {
            seg.all = true;
          } else if (/^-?\d+$/.test(inner)) {
            seg.index = parseInt(inner);
          }
          i = close + 1;
        }
        out.push(seg);
      }
      continue;
    }
    i++;
  }
  return out;
}

function collectDirect(node: Object, key: string, out: Object[]): void {
  if (Array.isArray(node)) {
    for (const e of node as Object[]) {
      if (isRecord(e)) {
        const rec = e as Record<string, Object>;
        if (rec[key] !== undefined) {
          out.push(rec[key]);
        }
      }
    }
    return;
  }
  if (isRecord(node)) {
    const rec = node as Record<string, Object>;
    if (rec[key] !== undefined) {
      out.push(rec[key]);
    }
  }
}

function collectRecursive(node: Object, key: string, out: Object[]): void {
  if (Array.isArray(node)) {
    for (const e of node as Object[]) {
      collectRecursive(e, key, out);
    }
    return;
  }
  if (isRecord(node)) {
    const rec = node as Record<string, Object>;
    if (rec[key] !== undefined) {
      out.push(rec[key]);
    }
    for (const k of Object.keys(rec)) {
      collectRecursive(rec[k], key, out);
    }
  }
}

// 按路径求值：返回命中值集合（可能多个）
export function resolveJsonPath(root: Object, path: string): Object[] {
  const segs = parseJsonPath(path);
  let cur: Object[] = [root];
  for (const seg of segs) {
    const got: Object[] = [];
    for (const node of cur) {
      if (seg.recursive) {
        collectRecursive(node, seg.key, got);
      } else {
        collectDirect(node, seg.key, got);
      }
    }
    if (seg.all || seg.index !== -999) {
      const expanded: Object[] = [];
      for (const node of got) {
        if (Array.isArray(node)) {
          const arr = node as Object[];
          if (seg.all) {
            for (const e of arr) {
              expanded.push(e);
            }
          } else {
            let idx = seg.index;
            if (idx < 0) {
              idx = arr.length + idx;
            }
            if (idx >= 0 && idx < arr.length) {
              expanded.push(arr[idx]);
            }
          }
        } else if (seg.all) {
          expanded.push(node);
        } else {
          expanded.push(node);
        }
      }
      cur = expanded;
    } else {
      cur = got;
    }
    if (cur.length === 0) {
      return [];
    }
  }
  return cur;
}
// —— 字面插值：把规则里的 {$.x.y} / {{$.x.y}} 用当前条目上下文替换 ——
// 猫耳/疯读/追光的 bookUrl、chapterUrl 是「字面量 + 插值」混合串。
// fallback：条目上下文取不到时用根对象再取一次（疯读 chapterUrl 里的 {{$.bookId}} 挂在根上）。
export function interpolateJson(node: Object | null, tpl: string, fallback?: Object | null): string {
  let out = '';
  let i = 0;
  while (i < tpl.length) {
    if (tpl.startsWith('{{', i)) {
      const close = tpl.indexOf('}}', i + 2);
      if (close < 0) {
        out += tpl.substring(i);
        break;
      }
      const expr = tpl.substring(i + 2, close).trim();
      if (expr.startsWith('$')) {
        out += pickValue(node, fallback, expr);
      } else {
        out += tpl.substring(i, close + 2);
      }
      i = close + 2;
      continue;
    }
    if (tpl.charAt(i) === '{') {
      const close = tpl.indexOf('}', i + 1);
      const inner = close > i + 1 ? tpl.substring(i + 1, close) : '';
      if (close > 0 && inner.startsWith('$')) {
        out += pickValue(node, fallback, inner);
        i = close + 1;
        continue;
      }
    }
    out += tpl.charAt(i);
    i++;
  }
  return out;
}

function pickValue(node: Object | null, fallback: Object | null | undefined, expr: string): string {
  if (node !== null) {
    const vals = resolveJsonPath(node, expr);
    if (vals.length > 0) {
      return stringify(vals[0]);
    }
  }
  if (fallback !== undefined && fallback !== null) {
    const vals2 = resolveJsonPath(fallback, expr);
    if (vals2.length > 0) {
      return stringify(vals2[0]);
    }
  }
  return '';
}

function stringify(v: Object): string {
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'number' || typeof v === 'boolean') {
    return String(v);
  }
  try {
    return JSON.stringify(v);
  } catch (e) {
    return '';
  }
}

// —— 列表规则：JSON 上按 bookList/chapterList 选出条目数组 ——
export function analyzeJsonElements(root: Object, rule: string): Object[] {
  if (isBlank(rule)) {
    return [root];
  }
  // 去掉首段 $. 前缀链：结果节点若是数组，展开
  const got = resolveJsonPath(root, rule.split('||')[0].trim());
  const out: Object[] = [];
  for (const g of got) {
    if (Array.isArray(g)) {
      for (const e of g as Object[]) {
        out.push(e);
      }
    } else {
      out.push(g);
    }
  }
  return out;
}

// 拆分基础规则与 ## 替换链（同 RuleEngine.splitReplaceChain）
function splitJsonReplaceChain(rule: string): string[] {
  const segs = rule.split('##');
  return segs;
}

// 求值命中值展开：数组的原始元素逐个展开（正文段落数组按行拼接）
function pushHitValues(vals: Object[], joined: string[]): void {
  for (const v of vals) {
    if (Array.isArray(v)) {
      for (const e of v as Object[]) {
        if (typeof e === 'string' || typeof e === 'number' || typeof e === 'boolean') {
          joined.push(String(e));
        } else {
          joined.push(stringify(e));
        }
      }
    } else {
      joined.push(stringify(v));
    }
  }
}

// 对单个 JSON 条目节点求一条规则值（含 || 回退 / && 拼接 / ## 链 / 字面插值）
// fallback：条目上取不到的 {$.x} 插值改从根对象取
export function analyzeJsonValue(node: Object, rule: string, fallback?: Object | null): string {
  if (isBlank(rule)) {
    return '';
  }
  const chain = splitJsonReplaceChain(rule);
  const base = chain[0].trim();
  let value = '';
  // || 回退
  const alts = base.split('||');
  for (const altRaw of alts) {
    const alt = altRaw.trim();
    if (alt.length === 0) {
      continue;
    }
    // && 拼接
    const andParts = alt.split('&&');
    const joined: string[] = [];
    for (const p of andParts) {
      const pv = p.trim();
      if (pv.length === 0) {
        continue;
      }
      if (pv.startsWith('$') || /^[a-zA-Z_][a-zA-Z0-9_.]*$/.test(pv)) {
        // 路径或裸字段名：先在条目上取，取不到回退根对象
        let vals = resolveJsonPath(node, pv);
        if (vals.length === 0 && fallback !== undefined && fallback !== null) {
          vals = resolveJsonPath(fallback, pv);
        }
        pushHitValues(vals, joined);
      } else {
        // 字面量（可能含 {$.x} 插值）
        joined.push(interpolateJson(node, pv, fallback));
      }
    }
    const v = joined.join('\n');
    if (!isBlank(v)) {
      value = v;
      break;
    }
  }
  for (const expr of chain.slice(1)) {
    if (expr.length === 0) {
      continue;
    }
    value = regexReplaceRefs(value, expr);
  }
  return value;
}

