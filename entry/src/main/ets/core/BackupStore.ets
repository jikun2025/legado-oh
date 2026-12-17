// 备份还原：书源 + 书架书籍 + 目录 → JSON 文件（本地 / WebDAV）
// 备份格式：{ app, version, time, bookSources: BookSource[], books: Book[], toc: {bookUrl: BookChapter[]} }

import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Book, BookChapter, BookSource } from '../model/Models';
import { loadBookSources, upsertBookSource, loadShelf, upsertBook, saveToc, loadToc } from '../core/DbHelper';
import { parseBookSources } from '../core/BookSourceManager';
import { fetchPage } from '../core/HttpEngine';
import { getAbilityContext } from '../core/AppContext';

const BACKUP_APP_TAG = 'legado-oh';
const BACKUP_VERSION = 1;

let workDir = ''; // filesDir/backups —— 工作备份文件目录

export function initBackup(): void {
  const dir = getAbilityContext().filesDir + '/backups';
  if (!fs.accessSync(dir)) {
    fs.mkdirSync(dir, true);
  }
  workDir = dir;
}

function workFile(): string {
  return workDir + '/backup.json';
}

// ---- 导出 ----

export async function buildBackupJson(): Promise<string> {
  const sources = await loadBookSources(false);
  const books = await loadShelf();
  const toc: Record<string, BookChapter[]> = {};
  for (const b of books) {
    const list = await loadTocForBook(b.bookUrl);
    if (list.length > 0) {
      toc[b.bookUrl] = list;
    }
  }
  const wrap: Record<string, Object> = {};
  wrap['app'] = BACKUP_APP_TAG;
  wrap['version'] = BACKUP_VERSION;
  wrap['time'] = Date.now();
  wrap['bookSources'] = sources;
  wrap['books'] = books;
  wrap['toc'] = toc;
  return JSON.stringify(wrap);
}

// loadToc 在 DbHelper 已有，这里薄封装避免循环依赖
async function loadTocForBook(bookUrl: string): Promise<BookChapter[]> {
  return loadToc(bookUrl);
}

// 写入工作目录（应用沙箱），返回文件路径
export async function writeWorkBackup(): Promise<string> {
  if (workDir.length === 0) {
    initBackup();
  }
  const json = await buildBackupJson();
  const p = workFile();
  const file = fs.openSync(p, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, json);
  } finally {
    fs.closeSync(file);
  }
  return p;
}

export function readWorkBackupText(): string {
  if (workDir.length === 0) {
    initBackup();
  }
  const p = workFile();
  if (!fs.accessSync(p)) {
    return '';
  }
  return fs.readTextSync(p);
}

// ---- 导入 ----

function rs(rec: Record<string, Object>, key: string): string {
  const v = rec[key];
  if (typeof v === 'string') {
    return v;
  }
  if (typeof v === 'number') {
    return String(v);
  }
  return '';
}

function rn(rec: Record<string, Object>, key: string, def: number): number {
  const v = rec[key];
  return typeof v === 'number' ? v : def;
}

function normBook(rec: Record<string, Object>): Book {
  const b: Book = {
    bookUrl: rs(rec, 'bookUrl'),
    name: rs(rec, 'name'),
    author: rs(rec, 'author'),
    intro: rs(rec, 'intro'),
    kind: rs(rec, 'kind'),
    coverUrl: rs(rec, 'coverUrl'),
    tocUrl: rs(rec, 'tocUrl'),
    sourceUrl: rs(rec, 'sourceUrl'),
    sourceName: rs(rec, 'sourceName'),
    lastChapter: rs(rec, 'lastChapter'),
    updateTime: rs(rec, 'updateTime'),
    canReName: rs(rec, 'canReName'),
    durChapterIndex: rn(rec, 'durChapterIndex', 0),
    durChapterPos: rn(rec, 'durChapterPos', 0),
    durChapterTitle: rs(rec, 'durChapterTitle'),
    durAllPage: rn(rec, 'durAllPage', 0),
    inShelf: rn(rec, 'inShelf', 1),
    addTime: rn(rec, 'addTime', Date.now()),
    lastReadTime: rn(rec, 'lastReadTime', 0),
    wordCount: rs(rec, 'wordCount'),
    preInsertDurIndex: rn(rec, 'preInsertDurIndex', -1),
    readTab: rn(rec, 'readTab', 0)
  };
  return b;
}

export interface BackupResult {
  sources: number;
  books: number;
  tocBooks: number;
}

// 解析备份 JSON 文本 → 入库（书源逐条 upsert，书籍含进度，目录按书保存）
export async function applyBackupJson(text: string): Promise<BackupResult> {
  const raw = JSON.parse(text) as Record<string, Object>;
  const res: BackupResult = { sources: 0, books: 0, tocBooks: 0 };
  // 书源：复用 parseBookSources 完成字段归一化（把数组单独 stringify 再解析）
  const srcArr = raw['bookSources'];
  if (srcArr !== undefined && Array.isArray(srcArr)) {
    const list: BookSource[] = parseBookSources(JSON.stringify(srcArr));
    for (const s of list) {
      try {
        await upsertBookSource(s);
        res.sources++;
      } catch (e) {
        // 单条失败继续
      }
    }
  }
  // 书架书籍
  const bookArr = raw['books'];
  if (bookArr !== undefined && Array.isArray(bookArr)) {
    for (const item of (bookArr as Object[])) {
      const rec = item as Record<string, Object>;
      if (rs(rec, 'bookUrl').length === 0) {
        continue;
      }
      try {
        await upsertBook(normBook(rec));
        res.books++;
      } catch (e) {
        // 单条失败继续
      }
    }
  }
  // 目录
  const tocRec = raw['toc'];
  if (tocRec !== undefined) {
    const t = tocRec as Record<string, Object>;
    for (const bookUrl of Object.keys(t)) {
      const arr = t[bookUrl];
      if (!Array.isArray(arr)) {
        continue;
      }
      const chapters: BookChapter[] = [];
      for (const c of (arr as Object[])) {
        const rec = c as Record<string, Object>;
        const ch: BookChapter = {
          bookUrl: bookUrl,
          index: rn(rec, 'index', chapters.length),
          title: rs(rec, 'title'),
          url: rs(rec, 'url'),
          isCached: false
        };
        if (ch.url.length > 0) {
          chapters.push(ch);
        }
      }
      if (chapters.length > 0) {
        try {
          await saveToc(bookUrl, chapters);
          res.tocBooks++;
        } catch (e) {
          // 单本失败继续
        }
      }
    }
  }
  return res;
}

export function looksLikeBackupJson(text: string): boolean {
  return text.indexOf('"bookSources"') >= 0 && (text.indexOf('"app"') >= 0 || text.indexOf('"books"') >= 0);
}

// ---- WebDAV ----

function joinUrl(base: string, name: string): string {
  const b = base.trim();
  return b.endsWith('/') ? b + name : b + '/' + name;
}

async function basicAuth(user: string, pass: string): Promise<string> {
  const data = new util.TextEncoder().encodeInto(user + ':' + pass);
  const b64 = new util.Base64Helper().encodeToString(data);
  return 'Basic ' + b64;
}

export async function webdavUpload(url: string, user: string, pass: string, fileName: string): Promise<string> {
  const json = await buildBackupJson();
  const target = url.trim().indexOf('://') >= 0 ? url.trim() : joinUrl(url, fileName);
  const auth = await basicAuth(user, pass);
  const hdr: Record<string, string> = {};
  hdr['Authorization'] = auth;
  hdr['Content-Type'] = 'application/json';
  const resp = await fetchPage({
    url: target,
    method: 'PUT',
    body: json,
    headerJson: JSON.stringify(hdr),
    cookieJar: false
  });
  if (!resp.ok) {
    throw new Error('WebDAV 上传失败 HTTP ' + resp.status + ' ' + resp.error);
  }
  return target;
}

export async function webdavDownload(url: string, user: string, pass: string, fileName: string): Promise<string> {
  const target = url.trim().indexOf('://') >= 0 ? url.trim() : joinUrl(url, fileName);
  const auth = await basicAuth(user, pass);
  const hdr: Record<string, string> = {};
  hdr['Authorization'] = auth;
  const resp = await fetchPage({
    url: target,
    method: 'GET',
    headerJson: JSON.stringify(hdr),
    cookieJar: false
  });
  if (!resp.ok) {
    throw new Error('WebDAV 下载失败 HTTP ' + resp.status + ' ' + resp.error);
  }
  if (resp.body.length === 0) {
    throw new Error('WebDAV 文件为空');
  }
  return resp.body;
}
