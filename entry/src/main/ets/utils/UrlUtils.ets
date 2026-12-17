// URL 处理：模板 {{key}} {{page}}、相对链接解析（含协议相对 //host/path）、
// legado 扩展语法 `URL,{"method":"POST","body":"...","headers":{...}}` 拆分

import { isBlank } from './JsCompat';

// —— legado options 语法拆分 ——
// searchUrl / exploreUrl 可写为  https://host/search,{"method":"POST","body":"searchkey={{key}}","headers":{"Referer":"..."}}
export interface UrlOptions {
  method: string;      // '' = 未指定（GET）；POST / PUT ...
  body: string;        // 原始模板（未填充 {{key}}/{{page}}）
  headerJson: string;  // options.headers 的 JSON 字符串（'' 表示无）
}

export interface SplitUrlResult {
  url: string;
  opts: UrlOptions;
}

export function splitUrlOptions(rawIn: string): SplitUrlResult {
  const raw = rawIn.trim();
  const emptyOpts: UrlOptions = { method: '', body: '', headerJson: '' };
  let i = raw.indexOf(',{');
  while (i >= 0) {
    const tail = raw.substring(i + 1);
    if (tail.endsWith('}')) {
      try {
        const o = JSON.parse(tail) as Record<string, Object>;
        const urlPart = raw.substring(0, i).trim();
        // URL 部分必须有协议头或相对路径，避免把 URL 内偶然出现的 ",{" 误拆
        if (urlPart.length > 0 && (/[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(urlPart) || urlPart.startsWith('/'))) {
          const opts: UrlOptions = {
            method: o['method'] !== undefined && o['method'] !== null ? String(o['method']).toUpperCase() : '',
            body: o['body'] !== undefined && o['body'] !== null ? String(o['body']) : '',
            headerJson: o['headers'] !== undefined && o['headers'] !== null ? JSON.stringify(o['headers']) : ''
          };
          const res: SplitUrlResult = { url: urlPart, opts };
          return res;
        }
      } catch (e) {
        // 不是合法 JSON options，继续找下一个 ",{"
      }
    }
    i = raw.indexOf(',{', i + 1);
  }
  const res: SplitUrlResult = { url: raw, opts: emptyOpts };
  return res;
}

// 模板填充：encodeKey=true 时 key 做 URL 编码（用于 URL）；false 时原样填充（用于 body，与 legado 一致）
export function applyTemplateText(tpl: string, key: string, page: number, encodeKey: boolean): string {
  const kv = encodeKey ? encodeURIComponent(key) : key;
  let u = tpl;
  u = u.split('{{key}}').join(kv);
  u = u.split('{{query}}').join(kv);
  u = u.split('{key}').join(kv);
  u = u.split('{{page}}').join(String(page));
  // legado 默认页码占位：{page}
  u = u.split('{page}').join(String(page));
  // 剩余的 {{page±N}} / {{'x'+page+'.html'}} 表达式求值
  return evalPageExprs(u, page);
}

// {{expr}} 页码表达式求值：page-1 / page+1 / 'index_'+page+'.html'
function evalPageExprs(s: string, page: number): string {
  if (s.indexOf('{{') < 0) {
    return s;
  }
  let out = '';
  let i = 0;
  while (i < s.length) {
    const open = s.indexOf('{{', i);
    if (open < 0) {
      out += s.substring(i);
      break;
    }
    const close = s.indexOf('}}', open + 2);
    if (close < 0) {
      out += s.substring(i);
      break;
    }
    out += s.substring(i, open);
    const expr = s.substring(open + 2, close).trim();
    const val = evalBracedExpr(expr, page);
    out += val !== null ? val : s.substring(open, close + 2);
    i = close + 2;
  }
  return out;
}

// 单个 {{}} 表达式求值（只支持页码算术与字符串拼接）；无法求值返回 null
function evalBracedExpr(expr: string, page: number): string | null {
  if (expr.length === 0) {
    return null;
  }
  // page ± N
  const arith = /^page\s*([+-])\s*(\d+)$/.exec(expr);
  if (arith) {
    const n = parseInt(arith[2]);
    return String(arith[1] === '-' ? page - n : page + n);
  }
  if (expr === 'page') {
    return String(page);
  }
  // 字符串拼接：'a'+page+'b'
  if (expr.indexOf('+') >= 0) {
    const toks = expr.split('+');
    let out = '';
    for (let t of toks) {
      t = t.trim();
      if (t === 'page') {
        out += String(page);
      } else if ((t.charAt(0) === "'" && t.charAt(t.length - 1) === "'") || (t.charAt(0) === '"' && t.charAt(t.length - 1) === '"')) {
        out += t.substring(1, t.length - 1);
      } else if (/^-?\d+$/.test(t)) {
        out += t;
      } else {
        return null; // 含未知标识符，不求值
      }
    }
    return out;
  }
  return null;
}

// 剥离开头的 legado 动态模板块 {{...}}（如 {{cookie.removeCookie(source.getKey())}}）。
// 返回剩余部分（已 trim）；无块时返回原串。
export function stripLeadingTemplateBlock(s: string): string {
  const t = s.trim();
  if (!t.startsWith('{{')) {
    return t;
  }
  const close = t.indexOf('}}');
  if (close < 0) {
    return t;
  }
  return t.substring(close + 2).trim();
}

export function applyTemplate(tpl: string, key: string, page: number): string {
  return applyTemplateText(tpl, key, page, true);
}

// 从绝对 URL 取 origin（scheme://host[:port]）
// 先剥离 fragment/query：书源 bookSourceUrl 常以裸 '#' 结尾（如 https://book.sfacg.com#），
// 若不剥离，'[^/]+' 会把 '#' 吃进 origin，导致 resolveUrl 拼出 'https://book.sfacg.com#/List/...'
// 这种 fragment 居中的坏 URL（安轻小说 0 本的根因）。
export function originOf(url: string): string {
  const clean = url.split('#')[0].split('?')[0];
  const m = /^([a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^/]+)/.exec(clean);
  return m ? m[1] : '';
}

// 把相对/协议相对链接解析为绝对 URL；已是绝对则原样返回
export function resolveUrl(baseUrl: string, link: string): string {
  const l = link.trim();
  if (isBlank(l)) {
    return baseUrl;
  }
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(l)) {
    return l; // http:// https://
  }
  if (l.startsWith('//')) {
    const scheme = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\//.exec(baseUrl);
    return (scheme ? scheme[1] : 'https') + ':' + l;
  }
  const origin = originOf(baseUrl);
  if (isBlank(origin)) {
    return l;
  }
  if (l.startsWith('/')) {
    return origin + l;
  }
  if (l.startsWith('?') || l.startsWith('#')) {
    const noHash = baseUrl.split('#')[0];
    return noHash + l;
  }
  // 相对路径
  const noHash = baseUrl.split('#')[0].split('?')[0];
  const dirEnd = noHash.lastIndexOf('/');
  let dir = dirEnd >= origin.length ? noHash.substring(0, dirEnd + 1) : origin + '/';
  // 处理 ./ ../
  let path = dir + l;
  const segs = path.split('/');
  const stack: string[] = [];
  for (const s of segs) {
    if (s === '.') {
      continue;
    }
    if (s === '..') {
      if (stack.length > 1) {
        stack.pop();
      }
      continue;
    }
    stack.push(s);
  }
  return stack.join('/');
}

// searchUrl 形态判定：含 {{key}} → 模板；以 ?/= 或含 {key} → 追加参数
export function buildSearchUrl(searchUrl: string, baseUrl: string, key: string, page: number): string {
  if (isBlank(searchUrl)) {
    return baseUrl;
  }
  let u = searchUrl;
  if (u.indexOf('{{key}}') < 0 && u.indexOf('{{query}}') < 0 && u.indexOf('{key}') < 0) {
    // legado: 无 key 占位时把 searchUrl 作为 path 追加 ?key=
    u = u + (u.indexOf('?') >= 0 ? '&' : '?') + 'key={{key}}';
  }
  u = applyTemplate(u, key, page);
  if (u.startsWith('/')) {
    return originOf(baseUrl) + u;
  }
  return u;
}

// legado 无占位时默认追加 ?key=，但不少站点的检索参数名不是 key。
// 这里按 legado 常见约定给出候选参数名，搜索失败时可依次回退重试。
export const SEARCH_PARAM_CANDIDATES: string[] = ['key', 'searchKey', 'keyword', 'q', 'wd', 's', 'searchkey'];

// 一次搜索请求的完整计划（URL 已填模板 + options 拆分结果）
export interface RequestPlan {
  url: string;
  method: string;           // '' = GET
  body: string;             // 已填模板的请求体（'' 表示无）
  optionHeaderJson: string; // options.headers（'' 表示无）
}

// 生成搜索请求计划列表：
// - searchUrl 带 options（POST body 里带 key）或自带 key 占位 → 单计划（不做参数名回退）
// - 否则按候选参数名生成多个 GET 计划，供调用方依次回退重试
export function buildSearchPlanList(searchUrl: string, baseUrl: string, key: string, page: number): RequestPlan[] {
  if (isBlank(searchUrl)) {
    return [];
  }
  const sp = splitUrlOptions(searchUrl);
  // 剥离开头动态模板块（如 {{cookie.removeCookie(source.getKey())}}）→ 相对路径按 origin 解析
  const urlTpl = stripLeadingTemplateBlock(sp.url);
  const bodyTpl = sp.opts.body;
  const hasPlaceholder = urlTpl.indexOf('{{key}}') >= 0 || urlTpl.indexOf('{{query}}') >= 0
    || urlTpl.indexOf('{key}') >= 0
    || bodyTpl.indexOf('{{key}}') >= 0 || bodyTpl.indexOf('{{query}}') >= 0 || bodyTpl.indexOf('{key}') >= 0;
  const hasOptions = sp.opts.method.length > 0 || bodyTpl.length > 0 || sp.opts.headerJson.length > 0;
  const out: RequestPlan[] = [];
  if (hasPlaceholder || hasOptions) {
    let u = applyTemplateText(urlTpl, key, page, true);
    if (u.startsWith('/')) {
      u = originOf(baseUrl) + u;
    }
    const body = bodyTpl.length > 0 ? applyTemplateText(bodyTpl, key, page, false) : '';
    const plan: RequestPlan = {
      url: u,
      method: sp.opts.method,
      body,
      optionHeaderJson: sp.opts.headerJson
    };
    out.push(plan);
    return out;
  }
  const seen: string[] = [];
  for (const p of SEARCH_PARAM_CANDIDATES) {
    let u = urlTpl + (urlTpl.indexOf('?') >= 0 ? '&' : '?') + p + '={{key}}';
    u = applyTemplateText(u, key, page, true);
    if (u.startsWith('/')) {
      u = originOf(baseUrl) + u;
    }
    if (seen.indexOf(u) < 0) {
      seen.push(u);
      const plan: RequestPlan = { url: u, method: '', body: '', optionHeaderJson: '' };
      out.push(plan);
    }
  }
  return out;
}
