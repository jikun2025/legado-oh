// OPDS 1.x（Atom）书库接入
// ------------------------------------------------------------------
// 支持：书库管理（多书库/HTTP Basic 认证）、目录导航（subsection）、
//       条目解析（封面 / 作者 / 摘要 / acquisition 下载链接）、OpenSearch 检索、
//       下载 TXT / EPUB 并解析成章节（入库后可离线阅读）。
// 不支持：OPDS 2.0 (JSON)、加密 EPUB(DRM)、PDF/MOBI/AZW3。

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { zlib } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { getAbilityContext, prefGetString, prefSet } from './AppContext';
import { BookChapter } from '../model/Models';
import { writeChapter } from './CacheStore';

export const OPDS_PREF_KEY: string = 'opds_catalogs';
export const OPDS_SOURCE_URL: string = 'opds-local';
export const OPDS_SOURCE_NAME: string = 'OPDS 书库';

export class OpdsCatalog {
  id: string = '';
  title: string = '';
  url: string = '';
  user: string = '';
  pass: string = '';
}

export class OpdsLink {
  rel: string = '';
  href: string = '';
  type: string = '';
  title: string = '';
}

export class OpdsEntry {
  title: string = '';
  author: string = '';
  summary: string = '';
  cover: string = '';
  updated: string = '';
  navUrl: string = '';        // 分类/子目录（atom feed）
  acqUrl: string = '';        // 下载链接
  acqType: string = '';       // MIME
  acqSize: string = '';
}

export class OpdsFeed {
  title: string = '';
  entries: OpdsEntry[] = [];
  nextUrl: string = '';
  searchUrl: string = '';
  isNavigation: boolean = false;
  error: string = '';
}

// ---------- 书库配置持久化 ----------
export async function loadOpdsCatalogs(): Promise<OpdsCatalog[]> {
  const raw = await prefGetString(OPDS_PREF_KEY, '');
  if (raw.length === 0) {
    return [];
  }
  try {
    return JSON.parse(raw) as OpdsCatalog[];
  } catch (e) {
    return [];
  }
}

export async function saveOpdsCatalogs(list: OpdsCatalog[]): Promise<void> {
  await prefSet(OPDS_PREF_KEY, JSON.stringify(list));
}

// ---------- 基础工具 ----------
function b64(s: string): string {
  const bytes = new util.TextEncoder().encodeInto(s);
  return new util.Base64Helper().encodeToStringSync(bytes);
}

function authHeader(cat: OpdsCatalog): string {
  if (cat.user.length === 0 && cat.pass.length === 0) {
    return '';
  }
  return JSON.stringify({ 'Authorization': 'Basic ' + b64(cat.user + ':' + cat.pass) });
}

// 相对路径 → 绝对路径（OPDS 里 href 常为相对）
export function resolveUrl(base: string, href: string): string {
  const h = href.trim();
  if (h.length === 0) {
    return '';
  }
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(h)) {
    return h;
  }
  const m = /^([a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^/]+)(\/[^?#]*)?/.exec(base);
  const origin = m ? m[1] : base;
  if (h.startsWith('//')) {
    const proto = /^([a-zA-Z]+:)/.exec(base);
    return (proto ? proto[1] : 'https:') + h;
  }
  if (h.startsWith('/')) {
    return origin + h;
  }
  const pathPart = base.split('#')[0].split('?')[0];
  const dir = pathPart.substring(0, pathPart.lastIndexOf('/') + 1);
  return dir + h;
}

function stripCdata(s: string): string {
  let out = s.trim();
  if (out.startsWith('<![CDATA[')) {
    out = out.substring(9);
  }
  if (out.endsWith(']]>')) {
    out = out.substring(0, out.length - 3);
  }
  return out.trim();
}

export function decodeEntities(s: string): string {
  let out = s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
    .replace(/&apos;/g, '\'').replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&');
  out = out.replace(/&#x([0-9a-fA-F]+);/g, (m: string, h: string) => {
    return String.fromCharCode(parseInt(h, 16));
  });
  out = out.replace(/&#(\d+);/g, (m: string, d: string) => {
    return String.fromCharCode(parseInt(d, 10));
  });
  return out;
}

function tagText(xml: string, tag: string): string {
  const open = xml.indexOf('<' + tag);
  if (open < 0) {
    return '';
  }
  const gt = xml.indexOf('>', open);
  if (gt < 0) {
    return '';
  }
  const close = xml.indexOf('</' + tag + '>', gt);
  if (close < 0) {
    return '';
  }
  return decodeEntities(stripCdata(xml.substring(gt + 1, close))).replace(/\s+/g, ' ').trim();
}

// 取第一个同名标签（含属性）的文本
function blockText(xml: string, tag: string): string {
  return tagText(xml, tag);
}

function attrOf(tagText2: string, name: string): string {
  const re = new RegExp('\\b' + name + '\\s*=\\s*"([^"]*)"', 'i');
  const m = re.exec(tagText2);
  return m ? decodeEntities(m[1]) : '';
}

// 解析 <link .../> 列表
export function parseLinks(xml: string): OpdsLink[] {
  const out: OpdsLink[] = [];
  const re = /<link\b[^>]*\/?>/gi;
  let m = re.exec(xml);
  while (m !== null) {
    const t = m[0];
    const l = new OpdsLink();
    l.rel = attrOf(t, 'rel');
    l.href = attrOf(t, 'href');
    l.type = attrOf(t, 'type');
    l.title = attrOf(t, 'title');
    out.push(l);
    m = re.exec(xml);
  }
  return out;
}

// ---------- Feed 解析 ----------
export function parseFeed(xml: string, feedUrl: string): OpdsFeed {
  const f = new OpdsFeed();
  const headEnd = xml.indexOf('<entry');
  const head = headEnd > 0 ? xml.substring(0, headEnd) : xml;
  f.title = blockText(head, 'title');
  if (f.title.length === 0) {
    f.title = blockText(xml, 'title');
  }
  for (const l of parseLinks(head)) {
    if (l.rel === 'next') {
      f.nextUrl = resolveUrl(feedUrl, l.href);
    } else if (l.rel === 'search') {
      f.searchUrl = resolveUrl(feedUrl, l.href);
    }
  }
  const re = /<entry\b[\s\S]*?<\/entry>/gi;
  let m = re.exec(xml);
  while (m !== null) {
    const raw = m[0];
    const e = new OpdsEntry();
    e.title = blockText(raw, 'title');
    e.author = blockText(raw, 'name');
    e.summary = blockText(raw, 'summary');
    if (e.summary.length === 0) {
      e.summary = blockText(raw, 'content');
    }
    // Gutenberg 等书库的 summary 里带 <div><p> 标签，读起来是源码，先转纯文本
    if (e.summary.indexOf('<') >= 0) {
      e.summary = htmlToText(e.summary);
    }
    e.updated = blockText(raw, 'updated');
    // 子目录：rel=subsection 或 type 含 atom+xml
    // 下载：rel 含 /acquisition
    let bestSize = 0;
    for (const l of parseLinks(raw)) {
      const type = l.type.toLowerCase();
      if (l.rel.indexOf('acquisition') >= 0 && l.href.length > 0) {
        const score = type.indexOf('epub') >= 0 ? 3 : (type.indexOf('text/plain') >= 0 ? 2 : 1);
        if (score > bestSize) {
          bestSize = score;
          e.acqUrl = resolveUrl(feedUrl, l.href);
          e.acqType = l.type;
        }
      } else if ((l.rel === 'subsection' || type.indexOf('atom+xml') >= 0) && l.href.length > 0) {
        e.navUrl = resolveUrl(feedUrl, l.href);
      } else if ((l.rel === 'http://opds-spec.org/image' || l.rel === 'http://opds-spec.org/image/thumbnail'
        || l.rel === 'x-stanza-cover-image' || l.rel === 'x-stanza-cover-image-thumbnail')
        && l.href.length > 0) {
        e.cover = resolveUrl(feedUrl, l.href);
      }
    }
    if (e.title.length > 0) {
      f.entries.push(e);
    }
    m = re.exec(xml);
  }
  f.isNavigation = f.entries.length > 0 && f.entries.every((x: OpdsEntry): boolean => x.acqUrl.length === 0);
  return f;
}

// ---------- 抓取 ----------
// feed 内存缓存：返回上级 / 重进书库 / 下一页预取都直接命中，秒开不重发请求。
// 键含书库 id（不同书库同 URL 认证头不同）；TTL 5 分钟；手动 ↻ 用 force 绕过。
class FeedCacheItem {
  feed: OpdsFeed;
  ts: number;
  constructor(feed: OpdsFeed, ts: number) {
    this.feed = feed;
    this.ts = ts;
  }
}
const feedCache: Map<string, FeedCacheItem> = new Map();
const FEED_TTL: number = 5 * 60 * 1000;
const FEED_CACHE_MAX: number = 60;

export function clearOpdsFeedCache(): void {
  feedCache.clear();
}

function trimFeedCache(): void {
  if (feedCache.size <= FEED_CACHE_MAX) {
    return;
  }
  // Map 迭代序 = 插入序：先淘汰最早插入的（用 forEach，ArkTS 对 keys() 迭代器支持保守）
  const over = feedCache.size - FEED_CACHE_MAX;
  const doomed: string[] = [];
  let n = 0;
  feedCache.forEach((_v: FeedCacheItem, k: string) => {
    if (n < over) {
      doomed.push(k);
      n++;
    }
  });
  for (const k of doomed) {
    feedCache.delete(k);
  }
}

export async function fetchFeed(cat: OpdsCatalog, url: string, force: boolean = false): Promise<OpdsFeed> {
  const u = url.trim().length > 0 ? url : cat.url;
  const key = cat.id + '@' + u;
  if (!force) {
    const hit = feedCache.get(key);
    if (hit !== undefined && Date.now() - hit.ts < FEED_TTL) {
      return hit.feed;
    }
  }
  const req = http.createHttp();
  try {
    const headers: Record<string, string> = {
      'User-Agent': 'legado-oh/0.1 (OPDS)',
      'Accept': 'application/atom+xml,application/xml;q=0.9,*/*;q=0.8'
    };
    if (cat.user.length > 0 || cat.pass.length > 0) {
      headers['Authorization'] = 'Basic ' + b64(cat.user + ':' + cat.pass);
    }
    const resp = await req.request(u, {
      method: http.RequestMethod.GET,
      header: headers,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000,
      readTimeout: 30000,
      // 开启 HTTP 缓存 + HTTP/2：服务端带 Cache-Control 时省一整轮 TLS+RTT；
      // h2 多路复用对海外站（Gutenberg/Archive）握手明显更快
      usingCache: true,
      usingProtocol: http.HttpProtocol.HTTP2
    });
    const f = new OpdsFeed();
    if (resp.responseCode < 200 || resp.responseCode >= 300) {
      f.error = 'HTTP ' + resp.responseCode;
      return f;
    }
    const body = typeof resp.result === 'string' ? resp.result : '';
    const parsed = parseFeed(body, u);
    if (parsed.entries.length === 0 && parsed.title.length === 0) {
      parsed.error = '不是有效的 OPDS(Atom) 目录：' + body.substring(0, 80);
      return parsed;
    }
    feedCache.set(key, new FeedCacheItem(parsed, Date.now()));
    trimFeedCache();
    return parsed;
  } catch (e) {
    const f = new OpdsFeed();
    f.error = e instanceof Error ? e.message : String(e);
    return f;
  } finally {
    req.destroy();
  }
}

// 后台预取下一页（结果直接进缓存；失败静默）
export function prefetchFeed(cat: OpdsCatalog, url: string): void {
  if (url.length === 0) {
    return;
  }
  void fetchFeed(cat, url);
}

// OpenSearch 模板替换：{searchTerms} / {searchTerms?}
export function searchUrlOf(cat: OpdsCatalog, feedSearchUrl: string, kw: string): string {
  const tpl = feedSearchUrl.length > 0 ? feedSearchUrl : cat.url;
  if (tpl.indexOf('{searchTerms') < 0) {
    return '';
  }
  const enc = encodeURIComponent(kw);
  return tpl.replace(/\{searchTerms\??\}/g, enc);
}

// ---------- 下载 ----------
function ensureDir(dir: string): void {
  if (!fs.accessSync(dir)) {
    fs.mkdirSync(dir, true);
  }
}

export async function downloadTo(cat: OpdsCatalog, url: string, dstPath: string): Promise<void> {
  const req = http.createHttp();
  try {
    const headers: Record<string, string> = { 'User-Agent': 'legado-oh/0.1 (OPDS)' };
    if (cat.user.length > 0 || cat.pass.length > 0) {
      headers['Authorization'] = 'Basic ' + b64(cat.user + ':' + cat.pass);
    }
    const resp = await req.request(url, {
      method: http.RequestMethod.GET,
      header: headers,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: 20000,
      readTimeout: 120000,
      usingCache: false
    });
    if (resp.responseCode < 200 || resp.responseCode >= 300) {
      throw new Error('下载失败 HTTP ' + resp.responseCode);
    }
    const buf = resp.result as ArrayBuffer;
    if (buf === undefined || buf.byteLength === 0) {
      throw new Error('下载内容为空');
    }
    const file = fs.openSync(dstPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, buf);
    fs.closeSync(file);
  } finally {
    req.destroy();
  }
}

// ---------- 正文解析 ----------
export class ParsedChapter {
  title: string = '';
  text: string = '';
}

export function htmlToText(html: string): string {
  let s = html.replace(/<\s*(script|style)[^>]*>[\s\S]*?<\s*\/\s*\1\s*>/gi, ' ');
  // 先用占位符记住「真正的段落边界」，再把源码里的换行折成空格，
  // 否则 Gutenberg 这类硬折行的 XHTML 会把每个显示行都变成一个段落
  const BR: string = '\u0001';
  s = s.replace(/<\s*br\s*\/?>/gi, BR);
  s = s.replace(/<\/\s*(p|div|h[1-6]|li|tr|blockquote|section)\s*>/gi, BR);
  s = s.replace(/<[^>]+>/g, '');
  s = decodeEntities(s);
  s = s.replace(/[\t\r\n\u00a0\u3000]+/g, ' ');
  s = s.replace(/ {2,}/g, ' ');
  const raw = s.split(BR);
  const lines: string[] = [];
  for (const seg of raw) {
    const t = seg.trim();
    if (t.length > 0) {
      lines.push(t);
    }
  }
  return lines.join('\n').trim();
}

// TXT 分章：常见「第X章/节/回」标题行
const TXT_TITLE_RE = /^\s*(第\s*[0-9０-９零一二三四五六七八九十百千万两]+\s*[章节回卷集部篇][^\n]{0,40}|Chapter\s+\d+[^\n]{0,40}|序章[^\n]{0,20}|楔子[^\n]{0,20})\s*$/;

export function splitTxtChapters(text: string, defTitle: string): ParsedChapter[] {
  const lines = text.split(/\r?\n/);
  const out: ParsedChapter[] = [];
  let curTitle = defTitle;
  let buf: string[] = [];
  const push = (): void => {
    const body = buf.join('\n').trim();
    if (body.length > 0) {
      const c = new ParsedChapter();
      c.title = curTitle;
      c.text = body;
      out.push(c);
    }
    buf = [];
  };
  for (const line of lines) {
    if (TXT_TITLE_RE.test(line) && line.trim().length <= 45) {
      push();
      curTitle = line.trim();
    } else {
      buf.push(line);
    }
  }
  push();
  if (out.length === 0) {
    const c = new ParsedChapter();
    c.title = defTitle;
    c.text = text.trim();
    out.push(c);
  }
  return out;
}

// 读文本：先 UTF-8，出现大量替换字符则按 GBK 重解（中文 TXT 常见）
export function readTextAuto(path: string): string {
  let bytes = new Uint8Array(0);
  try {
    const st = fs.statSync(path);
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(st.size);
    fs.readSync(file.fd, buf);
    fs.closeSync(file);
    bytes = new Uint8Array(buf);
  } catch (e) {
    return '';
  }
  let s = '';
  try {
    s = util.TextDecoder.create('utf-8').decodeToString(bytes);
  } catch (e2) {
    s = '';
  }
  const bad = (s.match(/\uFFFD/g) || []).length;
  if (s.length > 0 && bad * 200 < s.length) {
    return s;
  }
  try {
    return util.TextDecoder.create('gbk').decodeToString(bytes);
  } catch (e3) {
    return s;
  }
}

function readTextFile(path: string): string {
  let bytes = new Uint8Array(0);
  try {
    const st = fs.statSync(path);
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(st.size);
    fs.readSync(file.fd, buf);
    fs.closeSync(file);
    bytes = new Uint8Array(buf);
  } catch (e) {
    return '';
  }
  try {
    return util.TextDecoder.create('utf-8').decodeToString(bytes);
  } catch (e2) {
    try {
      return util.TextDecoder.create('gbk').decodeToString(bytes);
    } catch (e3) {
      return '';
    }
  }
}

// EPUB 解析：解压 → container.xml → .opf(spine) → 逐章 HTML 转文本
export async function parseEpub(zipPath: string, workDir: string, defTitle: string): Promise<ParsedChapter[]> {
  ensureDir(workDir);
  try {
    await zlib.decompressFile(zipPath, workDir);
  } catch (e) {
    throw new Error('EPUB 解压失败：' + (e instanceof Error ? e.message : String(e)));
  }
  let opfPath = '';
  const container = workDir + '/META-INF/container.xml';
  if (fs.accessSync(container)) {
    const xml = readTextFile(container);
    const m = /full-path\s*=\s*"([^"]+)"/i.exec(xml);
    if (m) {
      opfPath = workDir + '/' + m[1];
    }
  }
  if (opfPath.length === 0 || !fs.accessSync(opfPath)) {
    throw new Error('EPUB 结构异常：找不到 OPF');
  }
  const baseDir = opfPath.substring(0, opfPath.lastIndexOf('/'));
  const opf = readTextFile(opfPath);
  // manifest: id → href
  const items = new Map<string, string>();
  const reItem = /<item\b[^>]*>/gi;
  let m2 = reItem.exec(opf);
  while (m2 !== null) {
    const t = m2[0];
    const id = attrOf(t, 'id');
    const href = attrOf(t, 'href');
    const mt = attrOf(t, 'media-type');
    if (id.length > 0 && href.length > 0 && (mt.indexOf('html') >= 0 || mt.indexOf('xml') >= 0)) {
      items.set(id, href);
    }
    m2 = reItem.exec(opf);
  }
  // spine 顺序
  const order: string[] = [];
  const reRef = /<itemref\b[^>]*>/gi;
  let m3 = reRef.exec(opf);
  while (m3 !== null) {
    const idref = attrOf(m3[0], 'idref');
    const href = items.get(idref);
    if (href !== undefined && href.length > 0) {
      order.push(href);
    }
    m3 = reRef.exec(opf);
  }
  if (order.length === 0) {
    // 无 spine：退化为按 manifest 顺序
    items.forEach((v: string) => {
      order.push(v);
    });
  }
  const out: ParsedChapter[] = [];
  let n = 0;
  for (const href of order) {
    const p = baseDir + '/' + decodeURIComponent(href);
    if (!fs.accessSync(p)) {
      continue;
    }
    const html = readTextFile(p);
    const txt = htmlToText(html);
    if (txt.length < 20) {
      continue;
    }
    n++;
    const c = new ParsedChapter();
    // 标题优先取正文里的 h1~h3（EPUB 的 <title> 往往整本同名）
    const hM = /<h[1-3][^>]*>([\s\S]*?)<\/h[1-3]>/i.exec(html);
    let t = hM ? htmlToText(hM[1]) : '';
    if (t.length === 0) {
      const titleM = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
      t = titleM ? decodeEntities(titleM[1]).replace(/\s+/g, ' ').trim() : '';
    }
    if (t.length === 0) {
      t = '第' + n + '节';
    }
    c.title = t.length > 80 ? t.substring(0, 80) : t;
    c.text = txt;
    out.push(c);
  }
  if (out.length === 0) {
    throw new Error('EPUB 未解析出可读章节（可能是图片版或加密书）');
  }
  if (out.length > 0 && out[0].title === '第1节') {
    out[0].title = defTitle;
  }
  return out;
}

// ---------- 入库 ----------
function hashStr(s: string): string {
  let h = 5381;
  for (let i = 0; i < s.length; i++) {
    h = ((h << 5) + h + s.charCodeAt(i)) >>> 0;
  }
  return h.toString(16);
}

export function opdsBookUrl(acqUrl: string): string {
  return 'opds://' + hashStr(acqUrl);
}

// 章节写入本地缓存目录（与在线书同一套 filesDir/chapters/<hash>/<idx>.txt）
export function saveLocalChapters(bookUrl: string, chapters: ParsedChapter[]): BookChapter[] {
  const toc: BookChapter[] = [];
  for (let i = 0; i < chapters.length; i++) {
    writeChapter(bookUrl, i, chapters[i].text);
    toc.push({
      bookUrl,
      index: i,
      title: chapters[i].title,
      url: 'local://' + i,
      isCached: true
    });
  }
  return toc;
}

export function opdsTempDir(): string {
  const dir = getAbilityContext().filesDir + '/opds_tmp';
  ensureDir(dir);
  return dir;
}

export function cleanTemp(path: string): void {
  try {
    if (fs.accessSync(path)) {
      fs.unlinkSync(path);
    }
  } catch (e) {
    // ignore
  }
}

// 递归删目录（EPUB 解压出的临时目录）
export function removeTree(dir: string): void {
  try {
    if (dir.length === 0 || !fs.accessSync(dir)) {
      return;
    }
    for (const name of fs.listFileSync(dir)) {
      const p = dir + '/' + name;
      if (fs.statSync(p).isDirectory()) {
        removeTree(p);
      } else {
        fs.unlinkSync(p);
      }
    }
    fs.rmdirSync(dir);
  } catch (e) {
    // ignore
  }
}

export function extOf(url: string, mime: string): string {
  const u = url.split('?')[0];
  const dot = u.lastIndexOf('.');
  if (dot > 0 && u.length - dot <= 6) {
    return u.substring(dot + 1).toLowerCase();
  }
  if (mime.indexOf('epub') >= 0) {
    return 'epub';
  }
  if (mime.indexOf('text/plain') >= 0) {
    return 'txt';
  }
  return '';
}

export function isSupported(mime: string, ext: string): boolean {
  return ext === 'epub' || ext === 'txt' || mime.indexOf('epub') >= 0 || mime.indexOf('text/plain') >= 0;
}
