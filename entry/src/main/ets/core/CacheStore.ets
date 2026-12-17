// 章节正文文件缓存：filesDir/chapters/<bookHash>/<idx>.txt
// 支持单章读写、整本缓存标记、预取下一批章节

import { fileIo as fs } from '@kit.CoreFileKit';
import { Context } from '@kit.AbilityKit';
import { Consts } from '../common/Constants';
import { BookSource } from '../model/Models';
import { bookContent } from './BookSourceManager';

let baseDir = '';

export function initCache(context: Context): void {
  baseDir = context.filesDir + '/' + Consts.CACHE_DIR;
  if (!fs.accessSync(baseDir)) {
    fs.mkdirSync(baseDir);
  }
}

// 简易 hash：bookUrl → 稳定目录名
function hashStr(s: string): string {
  let h = 5381;
  for (let i = 0; i < s.length; i++) {
    h = ((h << 5) + h + s.charCodeAt(i)) >>> 0;
  }
  return h.toString(16);
}

function bookDir(bookUrl: string): string {
  return baseDir + '/' + hashStr(bookUrl);
}

function chapterPath(bookUrl: string, idx: number): string {
  return bookDir(bookUrl) + '/' + idx + '.txt';
}

export function hasChapter(bookUrl: string, idx: number): boolean {
  if (baseDir.length === 0) {
    return false;
  }
  return fs.accessSync(chapterPath(bookUrl, idx));
}

export function readChapter(bookUrl: string, idx: number): string | null {
  const p = chapterPath(bookUrl, idx);
  if (!fs.accessSync(p)) {
    return null;
  }
  try {
    return fs.readTextSync(p);
  } catch (e) {
    return null;
  }
}

export function writeChapter(bookUrl: string, idx: number, content: string): void {
  const dir = bookDir(bookUrl);
  if (!fs.accessSync(dir)) {
    fs.mkdirSync(dir, true);
  }
  const file = fs.openSync(chapterPath(bookUrl, idx), fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, content);
  fs.closeSync(file);
}

// 取正文：优先缓存，未缓存则抓取 + 写缓存
export async function getChapterContent(src: BookSource, bookUrl: string, chapterUrl: string,
  idx: number): Promise<string> {
  const cached = readChapter(bookUrl, idx);
  if (cached !== null) {
    return cached;
  }
  const text = await bookContent(src, chapterUrl);
  try {
    writeChapter(bookUrl, idx, text);
  } catch (e) {
    // 缓存写失败不影响阅读
  }
  return text;
}

// 后台预取：从 startIdx 起预取 count 章（串行，失败即停）
export async function prefetchChapters(src: BookSource, bookUrl: string,
  urls: string[], startIdx: number, count: number): Promise<void> {
  for (let i = startIdx; i < Math.min(startIdx + count, urls.length); i++) {
    if (hasChapter(bookUrl, i)) {
      continue;
    }
    try {
      const text = await bookContent(src, urls[i]);
      writeChapter(bookUrl, i, text);
    } catch (e) {
      break;
    }
  }
}

// ---- 缓存任务控制（同一时间仅一个范围缓存任务）----
let ctlPaused = false;
let ctlCancelled = false;

export function cachePause(): void {
  ctlPaused = true;
}

export function cacheResume(): void {
  ctlPaused = false;
}

export function cacheCancel(): void {
  ctlCancelled = true;
  ctlPaused = false;
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

// 范围缓存：抓取 [from, to]（含）内缺失章节；支持暂停/继续、取消
// 返回 0 = 正常完成，1 = 被取消
export async function cacheBookRange(src: BookSource, bookUrl: string, urls: string[],
  from: number, to: number, onProgress: (done: number, total: number) => void): Promise<number> {
  ctlPaused = false;
  ctlCancelled = false;
  if (urls.length === 0) {
    return 0;
  }
  const lo = Math.max(0, Math.min(from, urls.length - 1));
  const hi = Math.min(Math.max(to, lo), urls.length - 1);
  const total = hi - lo + 1;
  for (let k = 0; k < total; k++) {
    if (ctlCancelled) {
      return 1;
    }
    // 暂停：每 300ms 轮询，直到继续或取消
    while (ctlPaused && !ctlCancelled) {
      await delay(300);
    }
    if (ctlCancelled) {
      return 1;
    }
    const i = lo + k;
    if (!hasChapter(bookUrl, i)) {
      try {
        const text = await bookContent(src, urls[i]);
        writeChapter(bookUrl, i, text);
      } catch (e) {
        // 单章失败继续下一章
      }
    }
    onProgress(k + 1, total);
  }
  return 0;
}

// 统计已缓存章节数
export function countCached(bookUrl: string): number {
  const dir = bookDir(bookUrl);
  if (baseDir.length === 0 || !fs.accessSync(dir)) {
    return 0;
  }
  return fs.listFileSync(dir).length;
}

// 清缓存
export function clearBookCache(bookUrl: string): void {
  const dir = bookDir(bookUrl);
  if (baseDir.length === 0 || !fs.accessSync(dir)) {
    return;
  }
  for (const name of fs.listFileSync(dir)) {
    fs.unlinkSync(dir + '/' + name);
  }
  fs.rmdirSync(dir);
}

// 删除 [from, to]（含）范围内已缓存的章节
export function clearRange(bookUrl: string, from: number, to: number): void {
  const dir = bookDir(bookUrl);
  if (baseDir.length === 0 || !fs.accessSync(dir)) {
    return;
  }
  const lo = Math.max(0, from);
  const hi = Math.max(lo, to);
  for (let i = lo; i <= hi; i++) {
    const p = dir + '/' + i + '.txt';
    if (fs.accessSync(p)) {
      fs.unlinkSync(p);
    }
  }
}

// 清空全部章节缓存（每本书一个子目录）
export function clearAllCache(): void {
  if (baseDir.length === 0 || !fs.accessSync(baseDir)) {
    return;
  }
  for (const name of fs.listFileSync(baseDir)) {
    const dir = baseDir + '/' + name;
    try {
      for (const f of fs.listFileSync(dir)) {
        fs.unlinkSync(dir + '/' + f);
      }
      fs.rmdirSync(dir);
    } catch (e) {
      // 单个目录清理失败不影响其余
    }
  }
}
