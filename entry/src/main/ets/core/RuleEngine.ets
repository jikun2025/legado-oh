// Legado 规则 DSL 引擎（ArkTS 无 Rhino，@js: 明确降级不支持）
// 支持子集（与实测可用的 v6 书源对齐）：
//   选择器(.cls / [attr*=v] / p.0 索引 / 后代空格) + @text @html @textNodes @href @content @任意属性
//   ##pattern##replacement 链式替换（含 $1 引用、A@@B 形式）
//   || 回退、&& 全部拼接、%% 随机取一
//   {{key}} {{page}} 模板（searchUrl / exploreUrl）
//   @css: 前缀与 +@css: 前缀；:eq(n) / :nth-of-type(n) 伪类
//   链式元素选择器：选择器@元素名@子选择器@text（如 .other@object@a:nth-of-type(1)@text）
//   @put:{name:"rule",...} 求值存变量 / @get:{name} 取变量（条目级变量池 Vars）

import { HNode } from './HtmlNode';
import { CssSelector } from './CssSelector';
import { isBlank, regexReplaceRefs, decodeEntities } from '../utils/JsCompat';

// 内置取值后缀
const BUILTIN_VALUE: Set<string> = new Set([
  'text', 'html', 'innerhtml', 'outerhtml', 'textnodes', 'href', 'src', 'content', 'owntext', 'textNodes'
]);

// 条目级变量池（@put/@get）
export class Vars {
  private m: Map<string, string> = new Map();

  put(name: string, value: string): void {
    this.m.set(name, value);
  }

  get(name: string): string {
    const v = this.m.get(name);
    return v === undefined ? '' : v;
  }
}

// 剥离规则前缀：+ / @css: / +@css:
export function stripRulePrefix(rule: string): string {
  let r = rule.trim();
  let changed = true;
  while (changed) {
    changed = false;
    if (r.startsWith('+')) {
      r = r.substring(1).trim();
      changed = true;
    } else if (r.startsWith('@css:')) {
      r = r.substring(5).trim();
      changed = true;
    }
  }
  return r;
}

// —— @put / @get 拆分 ——
class PutGet {
  hasPut = false;
  putInner = '';   // @put:{...} 内部
  hasGet = false;
  getInner = '';   // @get:{...} 内部
  rest = '';       // 去掉 @put/@get 后的剩余规则（可能含选择器 + ## 链）
}

// 从规则中拆出 @put:{...} 与 @get:{...}（选择器/## 链保留在 rest 中）
export function splitPutGet(rule: string): PutGet {
  const r = new PutGet();
  let work = rule;
  let pi = findAtToken(work, 'put');
  if (pi >= 0) {
    const brace = pi + 5; // '@put:' 长度
    if (work.charAt(brace) === '{') {
      const close = matchBrace(work, brace);
      r.hasPut = true;
      r.putInner = work.substring(brace + 1, close);
      work = work.substring(0, pi) + work.substring(close + 1);
    }
  }
  let gi = findAtToken(work, 'get');
  if (gi >= 0) {
    const brace = gi + 5; // '@get:' 长度
    if (work.charAt(brace) === '{') {
      const close = matchBrace(work, brace);
      r.hasGet = true;
      r.getInner = work.substring(brace + 1, close);
      work = work.substring(0, gi) + work.substring(close + 1);
    }
  }
  r.rest = work;
  return r;
}

// 从 start 处 '{' 找到配对 '}' 的下标；无配对返回末位
function matchBrace(s: string, start: number): number {
  let depth = 0;
  for (let i = start; i < s.length; i++) {
    const ch = s.charAt(i);
    if (ch === '{') {
      depth++;
    } else if (ch === '}') {
      depth--;
      if (depth === 0) {
        return i;
      }
    }
  }
  return s.length - 1;
}

// @put 内部形如  n:"rule", a:"rule2"  → 解析为 name→rule 对（逗号只在引号外分隔）
export class PutPair {
  name: string;
  rule: string;

  constructor(name: string, rule: string) {
    this.name = name;
    this.rule = rule;
  }
}

export function parsePutPairs(inner: string): PutPair[] {
  const out: PutPair[] = [];
  // 按引号外的逗号切分
  const segs: string[] = [];
  let cur = '';
  let inQuote = '';
  for (let i = 0; i < inner.length; i++) {
    const ch = inner.charAt(i);
    if (inQuote.length > 0) {
      cur += ch;
      if (ch === inQuote) {
        inQuote = '';
      }
      continue;
    }
    if (ch === '"' || ch === "'") {
      inQuote = ch;
      cur += ch;
      continue;
    }
    if (ch === ',') {
      segs.push(cur);
      cur = '';
      continue;
    }
    cur += ch;
  }
  if (cur.trim().length > 0) {
    segs.push(cur);
  }
  for (const seg of segs) {
    const s = seg.trim();
    if (s.length === 0) {
      continue;
    }
    const colon = s.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    const name = s.substring(0, colon).trim();
    let rule = s.substring(colon + 1).trim();
    // 去掉包裹引号
    if (rule.length >= 2 && (rule.charAt(0) === '"' || rule.charAt(0) === "'") && rule.charAt(rule.length - 1) === rule.charAt(0)) {
      rule = rule.substring(1, rule.length - 1);
    }
    out.push(new PutPair(name, rule));
  }
  return out;
}

// 查找 `@token:` 出现位置（忽略 [] 内部），返回 '@' 的下标；找不到返回 -1
function findAtToken(rule: string, token: string): number {
  const needle = '@' + token + ':';
  const low = rule.toLowerCase();
  let inBracket = 0;
  for (let i = 0; i + needle.length <= rule.length; i++) {
    const ch = rule.charAt(i);
    if (ch === '[') {
      inBracket++;
    } else if (ch === ']') {
      if (inBracket > 0) {
        inBracket--;
      }
    }
    if (inBracket === 0 && low.startsWith(needle, i)) {
      return i;
    }
  }
  return -1;
}

function getAttrOf(n: HNode, key: string): string {
  const k = key.toLowerCase();
  if (k === 'text') {
    return decodeEntities(n.textContent().trim());
  }
  if (k === 'owntext') {
    return decodeEntities(n.textNodes().join('').trim());
  }
  if (k === 'html' || k === 'innerhtml') {
    return n.innerHtml();
  }
  if (k === 'outerhtml') {
    return n.outerHtml();
  }
  if (k === 'textnodes') {
    return decodeEntities(n.textNodes().join('\n').trim());
  }
  return n.attr(k);
}

// 从规则文本中拆出元素选择器与元素索引（如 p.0）
// legado: 选择器后 .数字 表示第 N 个元素（可为负）
class SelIdx {
  sel: string = '';
  idx: number = -999;
}

function splitElementIndex(sel: string): SelIdx {
  const r = new SelIdx();
  const s = sel.trim();
  // 尾部 .N → 元素索引（可为负）；:eq(n)/:nth-of-type(n) 由 CssSelector 伪类处理
  const m = /^(.*)\.(-?\d+)$/.exec(s);
  if (m) {
    r.sel = m[1].trim();
    r.idx = parseInt(m[2]);
  } else {
    r.sel = s;
  }
  return r;
}

class SplitRule {
  selector: string = '';
  suffixes: string[] = [];
}

// 解析单段规则（不含 || && %% 顶层分隔）：选择器 + @后缀链
export function splitRuleOnAt(rule: string): SplitRule {
  // 以 @ 分隔，第一个 @ 前是选择器；规则以 @ 开头（如 @href）→ 选择器为空（自身）
  const parts: string[] = [];
  let cur = '';
  let inBracket = 0;
  for (let i = 0; i < rule.length; i++) {
    const ch = rule.charAt(i);
    if (ch === '[') {
      inBracket++;
    } else if (ch === ']') {
      if (inBracket > 0) {
        inBracket--;
      }
    }
    if (ch === '@' && inBracket === 0) {
      parts.push(cur);
      cur = '';
    } else {
      cur += ch;
    }
  }
  parts.push(cur);
  const r = new SplitRule();
  r.selector = parts.length > 0 ? parts[0] : '';
  r.suffixes = parts.slice(1);
  return r;
}

// 元素自身无 href 时，取第一个后代 <a> 的 href（legado 在章节条目为 li/span 时的常见预期）
function firstDescendantHref(n: HNode): string {
  for (const c of n.children) {
    if (c.tag === 'a') {
      const h = c.attr('href');
      if (h.trim().length > 0) {
        return h;
      }
    }
    const d = firstDescendantHref(c);
    if (d.length > 0) {
      return d;
    }
  }
  return '';
}

// 对节点集合应用一段“选择器@后缀”规则，得到字符串数组
// legado 语义：@ 分隔的 token 链；非内置取值后缀（如 object / a / p.cls）作为下一层选择器继续选元素，
// 内置后缀（text/href/src/content...）取属性值转为字符串。如 .other@object@a:nth-of-type(1)@text
// legado 还允许裸内置方法名（href / text / textNodes 不带 @）：作为取值后缀而非 CSS 标签选择器
export function applyElementRule(nodes: HNode[], rule: string): string[] {
  const sp = splitRuleOnAt(stripRulePrefix(rule));
  const selRaw = sp.selector;
  const suffixes = sp.suffixes;
  let current: HNode[] = nodes;
  let bareBuiltinSel = '';

  // 选择器（可能带 .index）；裸内置方法名在选择器位 → 转为取值后缀（选择器视为空）
  if (!isBlank(selRaw)) {
    const selLower = selRaw.trim().toLowerCase();
    if (BUILTIN_VALUE.has(selLower)) {
      bareBuiltinSel = selLower;
      suffixes.unshift(selRaw.trim());
    } else {
      current = selectWithIndex(current, selRaw);
    }
  }

  let strs: string[] = [];
  let valueMode = false;
  for (let i = 0; i < suffixes.length; i++) {
    const key = suffixes[i].trim();
    const lower = key.toLowerCase();
    if (!valueMode && !BUILTIN_VALUE.has(lower)) {
      // 元素链：作为选择器继续向下选
      current = selectWithIndex(current, key);
      continue;
    }
    if (!valueMode) {
      const out: string[] = [];
      for (const n of current) {
        let v = getAttrOf(n, lower);
        // 裸 href（chapterUrl:"href"）且条目自身无 href → 回退后代 <a>
        if (bareBuiltinSel === 'href' && isBlank(v)) {
          v = firstDescendantHref(n);
        }
        out.push(v);
      }
      strs = out;
      valueMode = true;
      continue;
    }
    // 值模式下的后续后缀：近似处理（常见 @text 去标签）
    if (lower === 'text' || lower === 'html') {
      strs = strs.map((s: string): string => stripTags(s).trim());
    }
    // 其他后缀（@js: 等）不支持 → 保持原值
  }

  if (!valueMode) {
    // 无取值后缀：每个元素默认 text
    const out: string[] = [];
    for (const n of current) {
      out.push(n.textContent().trim());
    }
    return out;
  }
  return strs;
}

// 在一组节点内按选择器（可带 .index / :eq(n) / !排除 / text.关键字）选取子元素，合集返回
function selectWithIndex(nodes: HNode[], selRaw: string): HNode[] {
  const selTrim = selRaw.trim();
  const si = splitElementIndex(selTrim);
  const exclusions = splitExclusions(si.sel);
  // legado Default 语法：text.关键字 → 选择文本包含关键字的元素（如 text.下一页）
  const textSel = /^text\.(.+)$/i.exec(exclusions.sel);
  const next: HNode[] = [];
  for (const n of nodes) {
    let found: HNode[];
    if (textSel) {
      found = selectByText(n, textSel[1].trim());
    } else {
      found = new CssSelector(exclusions.sel).select(n);
    }
    if (exclusions.idx.length > 0) {
      found = excludePositions(found, exclusions.idx);
    }
    if (si.idx === -999) {
      for (const f of found) {
        next.push(f);
      }
    } else {
      let pick = si.idx;
      if (pick < 0) {
        pick = found.length + pick;
      }
      if (pick >= 0 && pick < found.length) {
        next.push(found[pick]);
      }
    }
  }
  return next;
}

// 拆出旧式排除语法 选择器!0 / !0:2 / !-1（排除第 N 个匹配，负数倒数）
class ExclSplit {
  sel: string = '';
  idx: number[] = [];
}

function splitExclusions(sel: string): ExclSplit {
  const r = new ExclSplit();
  const bang = sel.indexOf('!');
  if (bang < 0 || bang === 0) {
    r.sel = sel;
    return r;
  }
  const head = sel.substring(0, bang);
  const tail = sel.substring(bang + 1);
  const nums: number[] = [];
  for (const part of tail.split(':')) {
    const v = parseInt(part);
    if (!isNaN(v)) {
      nums.push(v);
    } else if (part.length > 0) {
      // ! 后面不是纯数字 → 不是排除语法，原样当选择器
      r.sel = sel;
      return r;
    }
  }
  r.sel = head;
  r.idx = nums;
  return r;
}

function excludePositions(list: HNode[], exclusions: number[]): HNode[] {
  const drop: Set<HNode> = new Set();
  for (const e of exclusions) {
    let pos = e;
    if (pos < 0) {
      pos = list.length + pos;
    }
    if (pos >= 0 && pos < list.length) {
      drop.add(list[pos]);
    }
  }
  return list.filter((n: HNode): boolean => !drop.has(n));
}

// text.关键字：后代中「自身文本」包含关键字的元素；无 ownText 命中时回退 textContent 包含
function selectByText(root: HNode, keyword: string): HNode[] {
  if (keyword.length === 0) {
    return [];
  }
  const all: HNode[] = [];
  collectDescendants(root, all);
  const own: HNode[] = [];
  const full: HNode[] = [];
  for (const n of all) {
    const ownText = n.textNodes().join('');
    if (ownText.length > 0 && ownText.indexOf(keyword) >= 0) {
      own.push(n);
    } else if (n.textContent().indexOf(keyword) >= 0) {
      full.push(n);
    }
  }
  return own.length > 0 ? own : full;
}

export function stripTags(html: string): string {
  return html.replace(/<[^>]*>/g, '');
}

// @html 类正文清洗：去 script/style → <br>/<p> 等保留换行语义 → 剥其余标签 → 解实体 → 规整空白
// （legado 的 @html 返回原始 HTML，显示前应转纯文本；115/174 书源正文规则以 @html 结尾）
export function htmlToPlainText(html: string): string {
  let s = html;
  s = s.replace(/<(script|style)[^>]*>[\s\S]*?<\/\1\s*>/gi, '');
  s = s.replace(/<(script|style)[^>]*\/>/gi, '');
  s = s.replace(/<br\s*\/?>/gi, '\n');
  s = s.replace(/<\/?(p|div|li|h[1-6]|tr|td|blockquote|section|article|ul|ol)\b[^>]*>/gi, '\n');
  s = stripTags(s);
  s = decodeEntities(s);
  s = s.replace(/\r\n/g, '\n');
  s = s.replace(/[ \t\u00a0]{2,}/g, ' ');
  s = s.replace(/\n{3,}/g, '\n\n');
  return s.trim();
}

// 拆分基础规则与 ## 替换链
class BaseChain {
  base: string = '';
  chain: string[] = [];
}

export function splitReplaceChain(rule: string): BaseChain {
  const segs = rule.split('##');
  const r = new BaseChain();
  r.base = segs[0].trim();
  r.chain = segs.slice(1);
  return r;
}

// 应用 ## 替换链（每段可 A@@B 或 纯A(删除)；替换串支持 $1）
export function applyReplaceChain(value: string, chain: string[]): string {
  let v = value;
  for (const expr of chain) {
    if (expr.length === 0) {
      continue;
    }
    v = regexReplaceRefs(v, expr);
  }
  return v;
}

// 对元素集合应用一段规则（无 ## 链），返回全部元素值的数组
function segmentValues(base: HNode[], seg: string): string[] {
  const vals = applyElementRule(base, seg);
  return vals;
}

// 单条候选规则（可能含 &&，返回连接后的字符串；不含 || %% ##）
function singleRuleValue(base: HNode[], rule: string): string {
  const andParts = rule.split('&&');
  if (andParts.length === 1) {
    const vals = segmentValues(base, andParts[0]);
    return vals.length > 0 ? vals[0] : '';
  }
  const joined: string[] = [];
  for (const p of andParts) {
    const vals = segmentValues(base, p.trim());
    for (const v of vals) {
      joined.push(v);
    }
  }
  return joined.join('\n');
}

// 分析取值：处理 %% 随机、|| 回退、## 替换链（不含 @put/@get 的核心路径）
function analyzeCore(base: HNode[], rule: string): string {
  if (isBlank(rule)) {
    return '';
  }
  const bc = splitReplaceChain(rule);
  // %% 随机取一
  let work = bc.base;
  if (work.indexOf('%%') >= 0) {
    const opts = work.split('%%');
    work = opts[Math.floor(Math.random() * opts.length)];
  }
  // || 回退
  const alts = work.split('||');
  let value = '';
  for (const alt of alts) {
    const v = singleRuleValue(base, alt.trim());
    if (!isBlank(v)) {
      value = v;
      break;
    }
  }
  return applyReplaceChain(value, bc.chain);
}

// 完整取值：先执行 @put:{name:"rule",...} 存变量，再 @get:{name} 取变量；vars 省略时忽略 put/get
export function analyzeValue(base: HNode[], rule: string, vars?: Vars): string {
  if (isBlank(rule)) {
    return '';
  }
  const bc = splitReplaceChain(rule);
  const pg = splitPutGet(bc.base);
  if (vars !== undefined && pg.hasPut) {
    for (const pair of parsePutPairs(pg.putInner)) {
      const v = analyzeValue(base, pair.rule, undefined);
      vars.put(pair.name, v);
    }
  }
  let value = '';
  if (vars !== undefined && pg.hasGet) {
    for (const n of pg.getInner.split(',')) {
      const v = vars.get(n.trim());
      if (!isBlank(v)) {
        value = v;
        break;
      }
    }
  }
  if (!isBlank(pg.rest)) {
    const core = analyzeCore(base, pg.rest);
    if (isBlank(value)) {
      value = core;
    }
  }
  return applyReplaceChain(value, bc.chain);
}

// —— xpath 子集：//tag[n]/tag/m[n]（n 为同类兄弟 1 基位置）——
class XStep {
  tag: string = '';
  idx: number = -999;   // [n]
  rec: boolean = false; // 首段 // 递归找后代
}

// 解析 xpath 链；含不支持谓词（@ 属性谓词等）返回 null
function parseXpathSteps(rule: string): XStep[] | null {
  const r = rule.trim();
  if (!r.startsWith('//') && !r.startsWith('/')) {
    return null;
  }
  const steps: XStep[] = [];
  const segs = r.split('/');
  for (let i = 0; i < segs.length; i++) {
    const seg = segs[i];
    if (seg.length === 0) {
      if (i === 1 && r.startsWith('//')) {
        continue; // 首段 //
      }
      continue;
    }
    const m = /^([a-zA-Z*][a-zA-Z0-9-]*)(\[(\d+)\])?$/.exec(seg);
    if (!m) {
      return null; // 谓词不支持
    }
    const st = new XStep();
    st.tag = m[1].toLowerCase();
    st.idx = m[3] !== undefined ? parseInt(m[3]) : -999;
    st.rec = (r.startsWith('//') && steps.length === 0); // 首段 // → 递归后代
    steps.push(st);
  }
  return steps.length > 0 ? steps : null;
}

// 同类同名兄弟中的 1 基位置（0 基）；无 parent 记 0
function siblingPos(n: HNode): number {
  const p = n.parent;
  if (p === null) {
    return 0;
  }
  let c = 0;
  for (const ch of p.children) {
    if (ch.tag === n.tag) {
      if (ch === n) {
        return c;
      }
      c++;
    }
  }
  return -1;
}

function matchXTag(n: HNode, tag: string): boolean {
  return tag === '*' || n.tag === tag;
}

function xpathSelect(start: HNode[], rule: string): HNode[] {
  const steps = parseXpathSteps(rule);
  if (steps === null) {
    return [];
  }
  let current: HNode[] = start;
  for (let s = 0; s < steps.length; s++) {
    const st = steps[s];
    const next: HNode[] = [];
    const seen: Set<HNode> = new Set();
    for (const n of current) {
      if (s === 0 && st.rec) {
        const desc: HNode[] = [];
        collectDescendants(n, desc);
        for (const d of desc) {
          if (matchXTag(d, st.tag) && (st.idx === -999 || siblingPos(d) + 1 === st.idx)) {
            if (!seen.has(d)) { seen.add(d); next.push(d); }
          }
        }
      } else {
        for (const ch of n.children) {
          if (matchXTag(ch, st.tag) && (st.idx === -999 || siblingPos(ch) + 1 === st.idx)) {
            if (!seen.has(ch)) { seen.add(ch); next.push(ch); }
          }
        }
      }
    }
    current = next;
    if (current.length === 0) {
      return [];
    }
  }
  return current;
}

function collectDescendants(n: HNode, out: HNode[]): void {
  for (const c of n.children) {
    if (c.tag !== '') {
      out.push(c);
      collectDescendants(c, out);
    }
  }
}

// 沿 @-链逐段选元素：selector@seg1@seg2... 每段都是子选择器（legado 语义）
function chainSelectElements(start: HNode[], seg: string): HNode[] {
  const sp = splitRuleOnAt(stripRulePrefix(seg));
  let current: HNode[] = start;
  if (!isBlank(sp.selector)) {
    const sel = sp.selector.trim();
    if (sel.startsWith('/')) {
      current = xpathSelect(current, sel);
    } else {
      current = selectWithIndex(current, sp.selector);
    }
  }
  for (let i = 0; i < sp.suffixes.length; i++) {
    const sub = sp.suffixes[i].trim();
    if (sub.length === 0) {
      continue;
    }
    // 列表规则里的取值后缀（text/href 等）无意义；若出现则视为选择器（多为空结果）
    current = selectWithIndex(current, sub);
    if (current.length === 0) {
      return [];
    }
  }
  return current;
}

// 列表规则：选择器（支持 @-链、|| 回退、%% 随机、## 无关） → 元素数组（用于 bookList / chapterList）
export function analyzeElements(root: HNode, rule: string): HNode[] {
  if (isBlank(rule)) {
    return [root];
  }
  const bc = splitReplaceChain(rule);
  let work = bc.base;
  if (work.indexOf('%%') >= 0) {
    const opts = work.split('%%');
    work = opts[Math.floor(Math.random() * opts.length)];
  }
  const alts = work.split('||');
  for (const alt of alts) {
    const nodes = chainSelectElements([root], alt.trim());
    if (nodes.length > 0) {
      return nodes;
    }
  }
  return [];
}

// 单元素上分析一条规则（如 search 里对每个条目元素；vars 为该条目的变量池）
export function analyzeOn(el: HNode, rule: string, vars?: Vars): string {
  return analyzeValue([el], rule, vars);
}

// 多值分析：列表规则命中的每个元素各取一个值，用换行连接（正文 .content p@text 用）
export function analyzeValues(base: HNode[], rule: string): string[] {
  if (isBlank(rule)) {
    return [];
  }
  const bc2 = splitReplaceChain(rule);
  let work2 = bc2.base;
  if (work2.indexOf('%%') >= 0) {
    const opts = work2.split('%%');
    work2 = opts[Math.floor(Math.random() * opts.length)];
  }
  const alts = work2.split('||');
  for (const alt of alts) {
    const trimmed = alt.trim();
    const andParts = trimmed.split('&&');
    let vals: string[] = [];
    if (andParts.length === 1) {
      vals = segmentValues(base, andParts[0]);
    } else {
      for (const p of andParts) {
        const vv = segmentValues(base, p.trim());
        for (const v of vv) {
          vals.push(v);
        }
      }
    }
    const kept = vals.filter((v: string): boolean => !isBlank(v));
    if (kept.length > 0) {
      return kept.map((v: string): string => applyReplaceChain(v, bc2.chain));
    }
  }
  return [];
}

// 正文便捷：根节点上多值连接
export function analyzeContent(root: HNode, rule: string): string {
  const vals = analyzeValues([root], rule);
  return vals.join('\n');
}
