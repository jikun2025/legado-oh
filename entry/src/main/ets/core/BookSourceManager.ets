// 书源管理与抓取管线：书源 JSON 解析（安卓 legado 格式）、搜索/发现/详情/目录/正文
// 全部走 RuleEngine（选择器 DSL）+ HttpEngine；无 JS 引擎，@js: 规则自动跳过

import { hilog } from '@kit.PerformanceAnalysisKit';
import { HtmlParser } from './HtmlNode';
import { analyzeElements, analyzeOn, analyzeValue, analyzeContent, htmlToPlainText, Vars } from './RuleEngine';
import { fetchPage } from './HttpEngine';
import { BookSource, SearchBook, Book, BookChapter, ExploreTab, emptySearchBook, emptyBook } from '../model/Models';
import { isBlank } from '../utils/JsCompat';
import { resolveUrl, buildSearchPlanList, splitUrlOptions, applyTemplateText, stripLeadingTemplateBlock, RequestPlan } from '../utils/UrlUtils';
import { tryParseJson, analyzeJsonElements, analyzeJsonValue } from './JsonRules';

// —— 书源 JSON 解析（容错：兼容数组/单对象、字段缺失） ——
export function parseBookSources(json: string): BookSource[] {
  const out: BookSource[] = [];
  const raw = JSON.parse(json) as Object; // 抛出则由调用方 catch
  const list: Object[] = Array.isArray(raw) ? (raw as Object[]) : [raw];
  for (const item of list) {
    const bs = normalizeSource(item as Record<string, Object>);
    if (bs) {
      out.push(bs);
    }
  }
  return out;
}

function strField(o: Record<string, Object>, key: string): string {
  const v = o[key];
  if (v === undefined || v === null) {
    return '';
  }
  return String(v);
}

function ruleField(o: Object | undefined, key: string): string {
  if (o === undefined || o === null) {
    return '';
  }
  const rec = o as Record<string, Object>;
  const v = rec[key];
  if (v === undefined || v === null) {
    return '';
  }
  return String(v);
}

function boolField(o: Record<string, Object>, key: string, def: boolean): boolean {
  const v = o[key];
  if (v === undefined || v === null) {
    return def;
  }
  const s = String(v).toLowerCase();
  if (s === 'false' || s === '0') {
    return false;
  }
  if (s === 'true' || s === '1') {
    return true;
  }
  return def;
}

function normalizeSource(o: Record<string, Object>): BookSource | null {
  let url = strField(o, 'bookSourceUrl');
  if (isBlank(url)) {
    return null;
  }
  if (!/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(url)) {
    url = 'https://' + url; // legado 容忍缺协议的书源 URL
  }
  const enabled = boolField(o, 'enabled', true);
  const enabledExplore = boolField(o, 'enabledExplore', true);
  const bs: BookSource = {
    bookSourceUrl: url,
    bookSourceName: strField(o, 'bookSourceName') || url,
    bookSourceGroup: strField(o, 'bookSourceGroup'),
    bookSourceType: Number(o['bookSourceType'] ?? 0),
    bookSourceComment: strField(o, 'bookSourceComment'),
    searchUrl: strField(o, 'searchUrl'),
    exploreUrl: strField(o, 'exploreUrl'),
    header: strField(o, 'header'),
    enabled,
    enabledExplore,
    enabledCookieJar: o['enabledCookieJar'] !== false,
    customOrder: Number(o['customOrder'] ?? 0),
    weight: Number(o['weight'] ?? 0),
    lastUpdateTime: Number(o['lastUpdateTime'] ?? 0),
    ruleSearch: normalizeRule(o['ruleSearch'] as Record<string, Object>, ['bookList', 'name', 'author', 'intro', 'kind', 'lastChapter', 'updateTime', 'bookUrl', 'coverUrl', 'checkKeyWord']),
    ruleBookInfo: normalizeRule(o['ruleBookInfo'] as Record<string, Object>, ['name', 'author', 'intro', 'kind', 'lastChapter', 'updateTime', 'coverUrl', 'tocUrl', 'wordCount', 'init']),
    ruleToc: normalizeRule(o['ruleToc'] as Record<string, Object>, ['chapterList', 'chapterName', 'chapterUrl', 'updateTime', 'nextTocUrl']),
    ruleContent: normalizeRule(o['ruleContent'] as Record<string, Object>, ['content', 'nextContentUrl', 'sourceRegex', 'replaceRegex']),
    ruleExplore: normalizeRule(o['ruleExplore'] as Record<string, Object>, ['bookList', 'name', 'author', 'intro', 'kind', 'lastChapter', 'updateTime', 'bookUrl', 'coverUrl'])
  };
  return bs;
}

// 通用规则对象转换（全部按字符串字段）
function normalizeRule(o: Record<string, Object> | undefined, keys: string[]): Record<string, string> {
  const out: Record<string, string> = {};
  if (o === undefined || o === null) {
    return out;
  }
  for (const k of keys) {
    out[k] = ruleField(o, k);
  }
  return out;
}

// exploreUrl：JSON 数组 [{"title":..,"url":..}] 或 "标题::URL\n" 文本
// legado 语义：无 :: 的纯文字行是分组标题（如「排行」「❀男频专区❀」），不作为 tab；
// 无 :: 但本身像 URL 的行才作为单一发现页。
function looksLikeTabUrl(s: string): boolean {
  const u = s.trim();
  if (u.length === 0) {
    return false;
  }
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(u) || u.startsWith('/') || u.startsWith('{{')) {
    return true;
  }
  // 含路径特征（? . / = 任一）才可能是 URL；「排行」「===」之类排除
  return /[?/.=]/.test(u) && !/^[=\-*#+~|^ ]+$/.test(u);
}

export function parseExploreTabs(exploreUrl: string): ExploreTab[] {
  const tabs: ExploreTab[] = [];
  if (isBlank(exploreUrl)) {
    return tabs;
  }
  const t = exploreUrl.trim();
  if (t.startsWith('[')) {
    try {
      const arr = JSON.parse(t) as Record<string, Object>[];
      for (const it of arr) {
        const u = String(it['url'] ?? '').trim();
        if (u.length === 0) {
          continue; // 分组标题条目（url 为空）
        }
        tabs.push({ title: String(it['title'] ?? ''), url: u });
      }
      return tabs;
    } catch (e) {
      // fallthrough 到文本格式
    }
  }
  for (const line of t.split(/\r?\n/)) {
    if (line.trim().length === 0) {
      continue;
    }
    const sep = line.indexOf('::');
    if (sep > 0) {
      const u = line.substring(sep + 2).trim();
      if (u.length > 0) {
        tabs.push({ title: line.substring(0, sep).trim(), url: u });
      }
    } else if (looksLikeTabUrl(line)) {
      tabs.push({ title: '发现', url: line.trim() });
    }
    // 否则：分组标题行，跳过
  }
  return tabs;
}

// —— JSON 响应列表（追光阅读/疯读小说/猫耳听书等接口型书源）——
// 条目字段用 JsonRules 求值；{$.x}/{{$.x}} 插值在条目上取不到时回退根对象（疯读 chapterUrl 的 bookId 挂根上）
function extractBooksJson(src: BookSource, jsonRoot: Object, pageUrl: string, listRule: string,
  ruleSet: Record<string, string>): SearchBook[] {
  const items = analyzeJsonElements(jsonRoot, listRule);
  const books: SearchBook[] = [];
  for (const item of items) {
    const b = emptySearchBook();
    b.name = cleanText(analyzeJsonValue(item, ruleSet['name'] ?? '', jsonRoot));
    if (isBlank(b.name)) {
      continue;
    }
    b.author = cleanText(analyzeJsonValue(item, ruleSet['author'] ?? '', jsonRoot));
    b.intro = cleanText(analyzeJsonValue(item, ruleSet['intro'] ?? '', jsonRoot));
    b.kind = cleanText(analyzeJsonValue(item, ruleSet['kind'] ?? '', jsonRoot));
    b.lastChapter = cleanText(analyzeJsonValue(item, ruleSet['lastChapter'] ?? '', jsonRoot));
    b.updateTime = cleanText(analyzeJsonValue(item, ruleSet['updateTime'] ?? '', jsonRoot));
    const coverRaw = analyzeJsonValue(item, ruleSet['coverUrl'] ?? '', jsonRoot);
    b.coverUrl = isBlank(coverRaw) ? '' : resolveUrl(pageUrl, coverRaw);
    // bookUrl 值可能带 legado `,{...}` options 尾巴（如猫耳 ,{"webView":true}）——剥离
    const urlRaw = splitUrlOptions(analyzeJsonValue(item, ruleSet['bookUrl'] ?? '', jsonRoot)).url;
    b.bookUrl = resolveUrl(pageUrl, urlRaw);
    if (isBlank(b.bookUrl)) {
      continue;
    }
    b.tocUrl = b.bookUrl;
    b.sourceUrl = src.bookSourceUrl;
    b.sourceName = src.bookSourceName;
    b.numResults = items.length;
    books.push(b);
  }
  return books;
}

// —— 通用列表 → SearchBook[]（发现/搜索共用） ——
// 响应体是 JSON（追光/疯读/猫耳等接口站）走 JsonRules；否则走 HTML/CSS。
// 每个条目一个 Vars 变量池：name 规则里的 @put:{u:"..."} 先求值存变量，
// bookUrl 等 @get:{u} 再从池中取；因此先求 name（含 put），再求其余字段。
function extractBooks(src: BookSource, html: string, pageUrl: string, listRule: string,
  ruleSet: Record<string, string>): SearchBook[] {
  const jsonRoot = tryParseJson(html);
  if (jsonRoot !== null) {
    return extractBooksJson(src, jsonRoot, pageUrl, listRule, ruleSet);
  }
  const root = HtmlParser.parse(html);
  const items = analyzeElements(root, listRule);
  const books: SearchBook[] = [];
  for (const item of items) {
    const b = emptySearchBook();
    const vars = new Vars();
    b.name = cleanText(analyzeOn(item, ruleSet['name'] ?? '', vars));
    if (isBlank(b.name)) {
      continue;
    }
    b.author = cleanText(analyzeOn(item, ruleSet['author'] ?? '', vars));
    b.intro = cleanText(analyzeOn(item, ruleSet['intro'] ?? '', vars));
    b.kind = cleanText(analyzeOn(item, ruleSet['kind'] ?? '', vars));
    b.lastChapter = cleanText(analyzeOn(item, ruleSet['lastChapter'] ?? '', vars));
    b.updateTime = cleanText(analyzeOn(item, ruleSet['updateTime'] ?? '', vars));
    b.coverUrl = resolveUrl(pageUrl, analyzeOn(item, ruleSet['coverUrl'] ?? '', vars));
    b.bookUrl = resolveUrl(pageUrl, analyzeOn(item, ruleSet['bookUrl'] ?? '', vars));
    if (isBlank(b.bookUrl)) {
      continue;
    }
    b.tocUrl = b.bookUrl;
    b.sourceUrl = src.bookSourceUrl;
    b.sourceName = src.bookSourceName;
    b.numResults = items.length;
    books.push(b);
  }
  return books;
}

function cleanText(s: string): string {
  return s.replace(/\s+/g, ' ').trim();
}

// 书源 header 与 options.headers 合并（options 优先）
function mergeHeaderJson(srcHeader: string, optionHeaderJson: string): string {
  if (isBlank(optionHeaderJson)) {
    return srcHeader;
  }
  if (isBlank(srcHeader)) {
    return optionHeaderJson;
  }
  try {
    const a = JSON.parse(srcHeader) as Record<string, Object>;
    const b = JSON.parse(optionHeaderJson) as Record<string, Object>;
    const merged: Record<string, string> = {};
    Object.keys(a).forEach((k: string) => {
      merged[k] = String(a[k]);
    });
    Object.keys(b).forEach((k: string) => {
      merged[k] = String(b[k]);
    });
    return JSON.stringify(merged);
  } catch (e) {
    return optionHeaderJson;
  }
}

// —— 搜索 ——
// 支持 legado `URL,{options}` 语法（POST body/headers/method）；
// searchUrl 无 key 占位时按 legado 常见参数名（key/searchKey/keyword/q/wd/s…）依次回退重试，
// 与安卓 legado 行为对齐：命中即停；全部失败时返回最后一个错误。
export async function searchBook(src: BookSource, key: string, page: number): Promise<SearchBook[]> {
  const plans = buildSearchPlanList(src.searchUrl ?? '', src.bookSourceUrl, key, page);
  if (plans.length === 0) {
    throw new Error('书源缺少 searchUrl');
  }
  const rs = src.ruleSearch as Record<string, string>;
  let lastErr = '搜索失败';
  for (const plan of plans) {
    const resp = await fetchPage({
      url: plan.url,
      headerJson: mergeHeaderJson(src.header ?? '', plan.optionHeaderJson),
      method: plan.method.length > 0 ? plan.method : 'GET',
      body: plan.body.length > 0 ? plan.body : undefined,
      cookieJar: src.enabledCookieJar
    });
    if (!resp.ok) {
      lastErr = '搜索失败: ' + resp.error;
      if (plans.length === 1) {
        throw new Error(lastErr);
      }
      continue; // 换下一个参数名
    }
    const books = extractBooks(src, resp.body, plan.url, rs['bookList'] ?? '', rs);
    if (books.length > 0) {
      return books;
    }
    lastErr = '搜索无结果（规则不匹配或参数名不对）: HTTP ' + resp.status;
  }
  throw new Error(lastErr);
}

// —— 书源连通性诊断（书源管理页「测试」按钮）——
export interface SourceTestResult {
  ok: boolean;
  message: string;
}

// 规则串里是否含真 JS（legado 的 @js: / <js> / java:），鸿蒙版引擎不支持
// 注意：@put/@get 已由 Vars 变量池支持，不再计为不支持
function detectJsRules(src: BookSource): string {
  const blob = JSON.stringify(src);
  const hits: string[] = [];
  if (blob.indexOf('@js:') >= 0 || blob.indexOf('<js>') >= 0) {
    hits.push('@js:');
  }
  if (blob.indexOf('@java:') >= 0 || blob.indexOf('java.') >= 0) {
    hits.push('@java:');
  }
  return hits.join(' / ');
}

export async function testBookSource(src: BookSource): Promise<SourceTestResult> {
  const js = detectJsRules(src);
  // 1) 首页连通性
  const home = await fetchPage({ url: src.bookSourceUrl, headerJson: src.header, cookieJar: src.enabledCookieJar });
  if (!home.ok) {
    return { ok: false, message: '首页请求失败 HTTP ' + home.status + ' ' + home.error };
  }
  // 2) 发现页（如有）
  const tabs = parseExploreTabs(src.exploreUrl ?? '');
  if (tabs.length > 0 && !isBlank(tabs[0].url)) {
    try {
      const books = await exploreBookPage(src, tabs[0].url, 1);
      if (books.length === 0) {
        return withJsNote(src, js, '发现页可访问但解析为 0 本（ruleExplore 可能不匹配）');
      }
      return withJsNote(src, js, '发现页正常，解析到 ' + books.length + ' 本');
    } catch (e) {
      return withJsNote(src, js, '发现页失败: ' + (e instanceof Error ? e.message : String(e)));
    }
  }
  // 3) 搜索连通性（无发现页时用测试关键词）
  try {
    const books = await searchBook(src, '凡人', 1);
    if (books.length === 0) {
      return withJsNote(src, js, '搜索可访问但解析为 0 本（ruleSearch 可能不匹配）');
    }
    return withJsNote(src, js, '搜索正常，解析到 ' + books.length + ' 本');
  } catch (e) {
    return withJsNote(src, js, '搜索失败: ' + (e instanceof Error ? e.message : String(e)));
  }
}

function withJsNote(src: BookSource, js: string, base: string): SourceTestResult {
  if (js.length > 0) {
    return { ok: false, message: base + '。注意：该书源使用了鸿蒙版不支持的规则 ' + js + '，很可能无法正常工作' };
  }
  return { ok: base.indexOf('失败') < 0 && base.indexOf('不匹配') < 0, message: base };
}

// —— 多源并发搜索（全部启用书源） ——
export interface SearchGroup {
  src: BookSource;
  ok: boolean;
  books: SearchBook[];
  error: string;
  ms: number;
}

export async function searchOne(src: BookSource, key: string, page: number): Promise<SearchGroup> {
  const t0 = Date.now();
  const g: SearchGroup = { src, ok: false, books: [], error: '', ms: 0 };
  try {
    g.books = await searchBook(src, key, page);
    g.ok = true;
  } catch (e) {
    g.error = e instanceof Error ? e.message : String(e);
  }
  g.ms = Date.now() - t0;
  return g;
}

// 多源并发搜索：并发上限版。上百个源同时发请求时，响应体+DOM 同时驻留内存
// 会把 ArkTS 共享堆打爆（0.2.1 换源/搜索 OOM 闪退），故限流跑任务池。
export async function searchPool(
  srcs: BookSource[], key: string, page: number,
  onResult: (g: SearchGroup, idx: number) => void, limit: number = 6
): Promise<void> {
  let next = 0;
  const runOne = async (): Promise<void> => {
    while (true) {
      const i = next;
      next++;
      if (i >= srcs.length) {
        return;
      }
      const g = await searchOne(srcs[i], key, page);
      onResult(g, i);
    }
  };
  const workers: Promise<void>[] = [];
  const n = limit < srcs.length ? limit : srcs.length;
  for (let w = 0; w < n; w++) {
    workers.push(runOne());
  }
  await Promise.all(workers);
}

// —— 发现页榜单（分页版）——
// 先拆 legado `URL,{options}`（POST body/headers/method），再处理页码：
// URL/body 含 {page}/{{page}}/{{page±N}}/{{'x'+page}} → 表达式求值；page>1 且无占位符 → 追加 page=
export async function exploreBookPage(src: BookSource, tabUrl: string, page: number): Promise<SearchBook[]> {
  const sp = splitUrlOptions(tabUrl);
  const rawUrl = stripLeadingTemplateBlock(sp.url);
  const hasPage = rawUrl.indexOf('{page}') >= 0 || rawUrl.indexOf('{{page') >= 0;
  let url = applyTemplateText(rawUrl, '', page, true);
  // 相对/协议相对 exploreUrl 基于 bookSourceUrl 补全（与 legado 行为对齐）
  if (!/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(url)) {
    url = resolveUrl(src.bookSourceUrl, url);
  }
  if (!hasPage && page > 1) {
    url += url.indexOf('?') >= 0 ? ('&page=' + page) : ('?page=' + page);
  }
  let body = '';
  if (sp.opts.body.length > 0) {
    body = applyTemplateText(sp.opts.body, '', page, false);
  }
  const resp = await fetchPage({
    url,
    headerJson: mergeHeaderJson(src.header ?? '', sp.opts.headerJson),
    method: sp.opts.method.length > 0 ? sp.opts.method : 'GET',
    body: body.length > 0 ? body : undefined,
    cookieJar: src.enabledCookieJar
  });
  if (!resp.ok) {
    throw new Error('发现页失败: ' + resp.error);
  }
  const re2 = src.ruleExplore as Record<string, string>;
  const rules: Record<string, string> = {};
  const keys: string[] = ['bookList', 'name', 'author', 'intro', 'kind', 'lastChapter', 'updateTime', 'bookUrl', 'coverUrl'];
  for (const k of keys) {
    rules[k] = re2[k] ?? '';
  }
  return extractBooks(src, resp.body, url, rules['bookList'] ?? '', rules);
}

// —— 发现页榜单 ——
export async function exploreBook(src: BookSource, tabUrl: string): Promise<SearchBook[]> {
  return exploreBookPage(src, tabUrl, 1);
}

function trimOrigin(url: string): string {
  const m = /^https?:\/\/[^/]+/.exec(url);
  return m ? m[0] : url;
}

// —— 详情页（meta 或选择器均可，v6 用 og: meta） ——
export async function bookInfo(src: BookSource, bookUrl: string, seed?: SearchBook): Promise<Book> {
  const b = emptyBook();
  b.bookUrl = bookUrl;
  b.sourceUrl = src.bookSourceUrl;
  b.sourceName = src.bookSourceName;
  if (seed) {
    b.name = seed.name;
    b.author = seed.author;
    b.intro = seed.intro;
    b.kind = seed.kind;
    b.coverUrl = seed.coverUrl;
    b.lastChapter = seed.lastChapter;
    b.updateTime = seed.updateTime;
  }
  const resp = await fetchPage({ url: bookUrl, headerJson: src.header, cookieJar: src.enabledCookieJar });
  if (!resp.ok) {
    if (seed && !isBlank(seed.name)) {
      b.tocUrl = bookUrl;
      return b;
    }
    throw new Error('详情失败: ' + resp.error);
  }
  const jsonRoot = tryParseJson(resp.body);
  if (jsonRoot !== null) {
    // JSON 详情（疯读/追光：bookInfo 规则常只有 lastChapter，其余靠搜索 seed 带回）
    const ri0 = src.ruleBookInfo as Record<string, string>;
    const last0 = cleanText(analyzeJsonValue(jsonRoot, ri0['lastChapter'] ?? ''));
    if (!isBlank(last0)) {
      b.lastChapter = last0;
    }
    const cover0 = analyzeJsonValue(jsonRoot, ri0['coverUrl'] ?? '');
    if (!isBlank(cover0)) {
      b.coverUrl = resolveUrl(bookUrl, cover0);
    }
    const tocRule0 = applyBaseUrlRule(ri0['tocUrl'] ?? '', bookUrl);
    const toc0 = splitUrlOptions(analyzeJsonValue(jsonRoot, tocRule0)).url;
    b.tocUrl = isBlank(toc0) ? bookUrl : resolveUrl(bookUrl, toc0);
    if (isBlank(b.name)) {
      const nm = cleanText(analyzeJsonValue(jsonRoot, ri0['name'] ?? ''));
      if (!isBlank(nm)) {
        b.name = nm;
      }
    }
    return b;
  }
  const root = HtmlParser.parse(resp.body);
  const ri = src.ruleBookInfo as Record<string, string>;
  const vars = new Vars();
  // init 规则：先执行 @put:{n:"...",a:"..."} 把详情页字段存进变量池
  const initRule = ri['init'] ?? '';
  if (!isBlank(initRule)) {
    analyzeValue([root], initRule, vars);
  }
  const name = cleanText(analyzeValue([root], ri['name'] ?? '', vars));
  if (!isBlank(name)) {
    b.name = name;
  }
  const author = cleanText(analyzeValue([root], ri['author'] ?? '', vars));
  if (!isBlank(author)) {
    b.author = author;
  }
  const intro = cleanText(analyzeValue([root], ri['intro'] ?? '', vars));
  if (!isBlank(intro)) {
    b.intro = intro;
  }
  const kind = cleanText(analyzeValue([root], ri['kind'] ?? '', vars));
  if (!isBlank(kind)) {
    b.kind = kind;
  }
  const last = cleanText(analyzeValue([root], ri['lastChapter'] ?? '', vars));
  if (!isBlank(last)) {
    b.lastChapter = last;
  }
  const upd = cleanText(analyzeValue([root], ri['updateTime'] ?? '', vars));
  if (!isBlank(upd)) {
    b.updateTime = upd;
  }
  const cover = analyzeValue([root], ri['coverUrl'] ?? '', vars);
  if (!isBlank(cover)) {
    b.coverUrl = resolveUrl(bookUrl, cover);
  }
  const toc = analyzeValue([root], applyBaseUrlRule(ri['tocUrl'] ?? '', bookUrl), vars);
  b.tocUrl = isBlank(toc) ? bookUrl : resolveUrl(bookUrl, toc);
  return b;
}

// legado {{baseUrl.match(/re/)[n]}} 最小子集（猫耳 tocUrl 用它拼 API 地址）
function applyBaseUrlRule(rule: string, baseUrl: string): string {
  return rule.replace(/\{\{baseUrl\.match\(\/(.+?)\/[a-z]*\)\[(\d+)\]\}\}/g,
    (m: string, p1: string, p2: string): string => {
      try {
        const mm = new RegExp(p1).exec(baseUrl);
        return mm ? (mm[Number(p2)] ?? '') : '';
      } catch (e) {
        return '';
      }
    });
}

// —— 目录 ——
export async function bookToc(src: BookSource, tocUrl: string): Promise<BookChapter[]> {
  const resp = await fetchPage({ url: tocUrl, headerJson: src.header, cookieJar: src.enabledCookieJar });
  if (!resp.ok) {
    throw new Error('目录失败: ' + resp.error);
  }
  const rt = src.ruleToc as Record<string, string>;
  const jsonRoot = tryParseJson(resp.body);
  if (jsonRoot !== null) {
    // JSON 目录（追光/疯读/猫耳：章节条目是对象数组，chapterUrl 用 {$.x} 插值拼 API）
    const items = analyzeJsonElements(jsonRoot, rt['chapterList'] ?? '');
    const chapters: BookChapter[] = [];
    for (const item of items) {
      const title = cleanText(analyzeJsonValue(item, rt['chapterName'] ?? '', jsonRoot));
      const urlRaw = splitUrlOptions(analyzeJsonValue(item, rt['chapterUrl'] ?? '', jsonRoot)).url;
      const url = resolveUrl(tocUrl, urlRaw);
      if (isBlank(url) || isBlank(title)) {
        continue;
      }
      chapters.push({ bookUrl: '', index: chapters.length, title, url, isCached: false });
    }
    return chapters;
  }
  const root = HtmlParser.parse(resp.body);
  const items = analyzeElements(root, rt['chapterList'] ?? '');
  hilog.info(0x0000, 'legado-oh', '[toc] url=%{public}s items=%{public}d', tocUrl, items.length);
  const chapters: BookChapter[] = [];
  for (const item of items) {
    let title = cleanText(analyzeOn(item, rt['chapterName'] ?? ''));
    if (isBlank(title)) {
      title = cleanText(item.textContent());
    }
    const urlRaw = analyzeOn(item, (rt['chapterUrl'] ?? '').length > 0 ? rt['chapterUrl'] : '@href');
    if (isBlank(urlRaw)) {
      continue; // 条目拿不到链接：若回退成目录页 URL，正文必然解析为空
    }
    const url = resolveUrl(tocUrl, urlRaw);
    if (isBlank(url) || isBlank(title)) {
      continue;
    }
    chapters.push({ bookUrl: '', index: chapters.length, title, url, isCached: false });
  }
  return chapters;
}

// —— 正文 ——
class ContentPage {
  text: string = '';   // 规则取值 + HTML 净化后的文本
  body: string = '';   // 原始响应体（提取 nextContentUrl 用）
}

export async function bookContent(src: BookSource, chapterUrl: string): Promise<string> {
  const rc = src.ruleContent;
  const contentRule = rc['content'] ?? '';
  const first = await fetchContentPage(src, chapterUrl, contentRule);
  let full = first.text;
  // nextContentUrl: 正文分页续接（legado：下一页链接与本章拼接）
  const nextRule = rc['nextContentUrl'] ?? '';
  if (!isBlank(nextRule)) {
    const visited: Set<string> = new Set();
    visited.add(chapterUrl);
    let lastUrl = chapterUrl;
    let prevBody = first.body;
    let pageCount = 0;
    while (pageCount < 5) {
      const nextRaw = pickNextContentUrl(prevBody, nextRule);
      if (isBlank(nextRaw)) {
        break;
      }
      const nextUrl = resolveUrl(lastUrl, nextRaw);
      if (visited.has(nextUrl) || nextUrl === lastUrl) {
        break;
      }
      visited.add(nextUrl);
      const piece = await fetchContentPage(src, nextUrl, contentRule);
      const pieceTrim = piece.text.trim();
      if (pieceTrim.length === 0 || full.indexOf(pieceTrim.slice(0, 120)) >= 0) {
        break; // 空页或内容重复（翻页到了下一章）→ 停止
      }
      full += '\n' + pieceTrim;
      lastUrl = nextUrl;
      prevBody = piece.body;
      pageCount++;
    }
  }
  full = postProcessContent(full, rc);
  if (full.trim().length === 0) {
    throw new Error('正文解析为空（规则可能不匹配）');
  }
  return full;
}

// 抓一页正文：抓取 → 解析 → 按规则取值 → HTML 结果转纯文本（不解 sourceRegex/replaceRegex）
async function fetchContentPage(src: BookSource, url: string, contentRule: string): Promise<ContentPage> {
  hilog.info(0x0000, 'legado-oh', '[content] url=%{public}s rule=%{public}s', url, contentRule);
  const resp = await fetchPage({ url: url, headerJson: src.header, cookieJar: src.enabledCookieJar });
  if (!resp.ok) {
    throw new Error('正文失败: ' + resp.error);
  }
  const page = new ContentPage();
  page.body = resp.body;
  const jsonRoot = tryParseJson(resp.body);
  if (jsonRoot !== null) {
    // JSON 正文（追光/疯读：$..chapterContent；猫耳：音频 url）
    page.text = analyzeJsonValue(jsonRoot, contentRule);
    return page;
  }
  const root = HtmlParser.parse(resp.body);
  let text = '';
  if (isBlank(contentRule)) {
    const body = root.childByTag('body') ?? root;
    text = body.textContent();
  } else {
    // 多元素正文：每个元素一行
    text = analyzeContent(root, contentRule);
  }
  // @html/@textNodes 等可能返回含标签/实体的内容 → 转纯文本（legado 显示前同样净化）
  if (looksLikeHtml(text)) {
    text = htmlToPlainText(text);
  }
  hilog.info(0x0000, 'legado-oh', '[content] bodyLen=%{public}d textLen=%{public}d head=%{public}s',
    resp.body.length, text.length, resp.body.substring(0, 160).replace(/[\r\n]/g, ' '));
  page.text = text;
  return page;
}

// 取 nextContentUrl 规则值（对整页文档求值）
function pickNextContentUrl(body: string, nextRule: string): string {
  const jsonRoot = tryParseJson(body);
  if (jsonRoot !== null) {
    return analyzeJsonValue(jsonRoot, nextRule);
  }
  const root = HtmlParser.parse(body);
  return analyzeValue([root], nextRule);
}

function looksLikeHtml(s: string): boolean {
  return /<[a-zA-Z\/!][^>]*>/.test(s);
}

function postProcessContent(text: string, rc: Record<string, string>): string {
  let t = text;
  // sourceRegex: 从原文提取
  const sr = rc['sourceRegex'] ?? '';
  if (!isBlank(sr)) {
    const re = new RegExp(sr, 's');
    const m = re.exec(t);
    if (m) {
      t = m.length > 1 ? m[1] : m[0];
    }
  }
  // replaceRegex: "删除正则###替换正则##替换串"（简化为 ## A@@B 链）
  const rr = rc['replaceRegex'] ?? '';
  if (!isBlank(rr)) {
    for (const expr of rr.split('##')) {
      if (expr.length === 0) {
        continue;
      }
      const idx = expr.indexOf('@@');
      const pattern = idx >= 0 ? expr.substring(0, idx) : expr;
      const repl = idx >= 0 ? expr.substring(idx + 2) : '';
      try {
        t = t.replace(new RegExp(pattern, 'g'), repl);
      } catch (e) {
        // 非法正则跳过
      }
    }
  }
  // 规范空行：每段之间空一行
  t = t.split(/\r?\n/).map((s: string): string => s.replace(/\s+$/, ''))
    .filter((s: string, i: number, arr: string[]): boolean => s.trim().length > 0 || (i > 0 && arr[i - 1].trim().length > 0))
    .join('\n');
  return t.trim();
}
