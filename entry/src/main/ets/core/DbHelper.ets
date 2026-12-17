// SQLite 存储：书源 / 书架 / 目录 / 阅读进度（relationalStore）
// 章节正文走文件缓存（见 CacheStore），DB 只存元数据

import { relationalStore } from '@kit.ArkData';
import { Context } from '@kit.AbilityKit';
import { Consts } from '../common/Constants';
import { BookSource, Book, BookChapter, emptyBook } from '../model/Models';

let store: relationalStore.RdbStore | null = null;

const SQL_BOOK_SOURCE = `CREATE TABLE IF NOT EXISTS book_source (
  book_source_url TEXT PRIMARY KEY,
  book_source_name TEXT, book_source_group TEXT, book_source_comment TEXT,
  search_url TEXT, explore_url TEXT, header TEXT,
  enabled INTEGER DEFAULT 1, enabled_explore INTEGER DEFAULT 1,
  custom_order INTEGER DEFAULT 0, last_update_time INTEGER DEFAULT 0,
  json TEXT
)`;

const SQL_BOOK = `CREATE TABLE IF NOT EXISTS book (
  book_url TEXT PRIMARY KEY,
  name TEXT, author TEXT, intro TEXT, kind TEXT, cover_url TEXT, toc_url TEXT,
  source_url TEXT, source_name TEXT, last_chapter TEXT, update_time TEXT,
  dur_chapter_index INTEGER DEFAULT 0, dur_chapter_pos INTEGER DEFAULT 0,
  dur_chapter_title TEXT DEFAULT '',
  in_shelf INTEGER DEFAULT 0, add_time INTEGER DEFAULT 0, last_read_time INTEGER DEFAULT 0
)`;

const SQL_CHAPTER = `CREATE TABLE IF NOT EXISTS book_chapter (
  book_url TEXT, idx INTEGER, title TEXT, url TEXT,
  PRIMARY KEY (book_url, idx)
)`;

export async function initDb(context: Context): Promise<void> {
  if (store !== null) {
    return;
  }
  const config: relationalStore.StoreConfig = {
    name: Consts.DB_NAME,
    securityLevel: relationalStore.SecurityLevel.S1
  };
  store = await relationalStore.getRdbStore(context, config);
  await store.executeSql(SQL_BOOK_SOURCE);
  await store.executeSql(SQL_BOOK);
  await store.executeSql(SQL_CHAPTER);
}

function getStore(): relationalStore.RdbStore {
  if (store === null) {
    throw new Error('数据库未初始化');
  }
  return store;
}

// —— 书源 ——
export async function upsertBookSource(src: BookSource): Promise<void> {
  const value: relationalStore.ValuesBucket = {
    'book_source_url': src.bookSourceUrl,
    'book_source_name': src.bookSourceName,
    'book_source_group': src.bookSourceGroup ?? '',
    'book_source_comment': src.bookSourceComment ?? '',
    'search_url': src.searchUrl ?? '',
    'explore_url': src.exploreUrl ?? '',
    'header': src.header ?? '',
    'enabled': src.enabled ? 1 : 0,
    'enabled_explore': src.enabledExplore ? 1 : 0,
    'custom_order': src.customOrder ?? 0,
    'last_update_time': src.lastUpdateTime ?? 0,
    'json': JSON.stringify(src)
  };
  await getStore().insert('book_source', value, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
}

export async function deleteBookSource(url: string): Promise<void> {
  const predicates = new relationalStore.RdbPredicates('book_source');
  predicates.equalTo('book_source_url', url);
  await getStore().delete(predicates);
}

export async function setSourceEnabled(url: string, enabled: boolean): Promise<void> {
  await getStore().executeSql('UPDATE book_source SET enabled = ? WHERE book_source_url = ?',
    [enabled ? 1 : 0, url]);
}

export async function countBookSources(): Promise<number> {
  const rs = await getStore().querySql('SELECT COUNT(*) FROM book_source');
  let n = 0;
  if (rs.goToFirstRow()) {
    n = rs.getLong(0);
  }
  rs.close();
  return n;
}

function parseSourceJson(json: string): BookSource | null {
  try {
    return JSON.parse(json) as BookSource;
  } catch (e) {
    return null;
  }
}

export async function loadBookSources(onlyEnabled: boolean): Promise<BookSource[]> {
  const sql = onlyEnabled
    ? 'SELECT json FROM book_source WHERE enabled = 1 ORDER BY custom_order, book_source_name'
    : 'SELECT json FROM book_source ORDER BY custom_order, book_source_name';
  const rs = await getStore().querySql(sql);
  const out: BookSource[] = [];
  while (rs.goToNextRow()) {
    const bs = parseSourceJson(rs.getString(0));
    if (bs) {
      out.push(bs);
    }
  }
  rs.close();
  return out;
}

// —— 书架 ——
function bookBucket(b: Book): relationalStore.ValuesBucket {
  return {
    'book_url': b.bookUrl,
    'name': b.name,
    'author': b.author,
    'intro': b.intro,
    'kind': b.kind,
    'cover_url': b.coverUrl,
    'toc_url': b.tocUrl,
    'source_url': b.sourceUrl,
    'source_name': b.sourceName,
    'last_chapter': b.lastChapter,
    'update_time': b.updateTime,
    'dur_chapter_index': b.durChapterIndex,
    'dur_chapter_pos': b.durChapterPos,
    'dur_chapter_title': b.durChapterTitle,
    'in_shelf': b.inShelf,
    'add_time': b.addTime,
    'last_read_time': b.lastReadTime
  };
}

export async function upsertBook(b: Book): Promise<void> {
  await getStore().insert('book', bookBucket(b), relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
}

function rowToBook(rs: relationalStore.ResultSet): Book {
  const b = emptyBook();
  b.bookUrl = rs.getString(rs.getColumnIndex('book_url'));
  b.name = rs.getString(rs.getColumnIndex('name'));
  b.author = rs.getString(rs.getColumnIndex('author'));
  b.intro = rs.getString(rs.getColumnIndex('intro'));
  b.kind = rs.getString(rs.getColumnIndex('kind'));
  b.coverUrl = rs.getString(rs.getColumnIndex('cover_url'));
  b.tocUrl = rs.getString(rs.getColumnIndex('toc_url'));
  b.sourceUrl = rs.getString(rs.getColumnIndex('source_url'));
  b.sourceName = rs.getString(rs.getColumnIndex('source_name'));
  b.lastChapter = rs.getString(rs.getColumnIndex('last_chapter'));
  b.updateTime = rs.getString(rs.getColumnIndex('update_time'));
  b.durChapterIndex = rs.getLong(rs.getColumnIndex('dur_chapter_index'));
  b.durChapterPos = rs.getLong(rs.getColumnIndex('dur_chapter_pos'));
  b.durChapterTitle = rs.getString(rs.getColumnIndex('dur_chapter_title'));
  b.inShelf = rs.getLong(rs.getColumnIndex('in_shelf'));
  b.addTime = rs.getLong(rs.getColumnIndex('add_time'));
  b.lastReadTime = rs.getLong(rs.getColumnIndex('last_read_time'));
  return b;
}

export async function getBook(bookUrl: string): Promise<Book | null> {
  const predicates = new relationalStore.RdbPredicates('book');
  predicates.equalTo('book_url', bookUrl);
  const rs = await getStore().query(predicates);
  let b: Book | null = null;
  if (rs.goToFirstRow()) {
    b = rowToBook(rs);
  }
  rs.close();
  return b;
}

export async function loadShelf(): Promise<Book[]> {
  const rs = await getStore().querySql(
    'SELECT * FROM book WHERE in_shelf = 1 ORDER BY last_read_time DESC');
  const out: Book[] = [];
  while (rs.goToNextRow()) {
    out.push(rowToBook(rs));
  }
  rs.close();
  return out;
}

export async function removeFromShelf(bookUrl: string): Promise<void> {
  await getStore().executeSql('UPDATE book SET in_shelf = 0 WHERE book_url = ?', [bookUrl]);
}

export async function saveProgress(bookUrl: string, idx: number, pos: number, title: string): Promise<void> {
  await getStore().executeSql(
    'UPDATE book SET dur_chapter_index = ?, dur_chapter_pos = ?, dur_chapter_title = ?, last_read_time = ? WHERE book_url = ?',
    [idx, pos, title, Date.now(), bookUrl]);
}

// —— 目录 ——
export async function saveToc(bookUrl: string, chapters: BookChapter[]): Promise<void> {
  await getStore().executeSql('DELETE FROM book_chapter WHERE book_url = ?', [bookUrl]);
  for (const c of chapters) {
    const value: relationalStore.ValuesBucket = {
      'book_url': bookUrl, 'idx': c.index, 'title': c.title, 'url': c.url
    };
    await getStore().insert('book_chapter', value, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }
}

// 旧引擎坏目录指纹：所有章节 URL 完全相同（裸 href 解析失败回退目录页的历史缓存）
// 命中则视为无效，调用方应重新解析并覆盖缓存
export function tocLooksBroken(chapters: BookChapter[]): boolean {
  if (chapters.length < 2) {
    return false;
  }
  const first = chapters[0].url;
  for (const c of chapters) {
    if (c.url !== first) {
      return false;
    }
  }
  return true;
}

export async function loadToc(bookUrl: string): Promise<BookChapter[]> {
  const rs = await getStore().querySql(
    'SELECT idx, title, url FROM book_chapter WHERE book_url = ? ORDER BY idx', [bookUrl]);
  const out: BookChapter[] = [];
  while (rs.goToNextRow()) {
    out.push({
      bookUrl, index: rs.getLong(0), title: rs.getString(1), url: rs.getString(2), isCached: false
    });
  }
  rs.close();
  return out;
}
