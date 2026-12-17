// 与安卓版 legado 书源 JSON 字段对齐的数据模型
// 参照 legado 3.x BookSource / Book / BookChapter 精简

// 规则组统一用 Record<string,string>（与 legado JSON 的 ruleXxx 对象字段一一对应）
export type RuleGroup = Record<string, string>;

export interface BookSource {
  bookSourceUrl: string;
  bookSourceName: string;
  bookSourceGroup?: string;
  bookSourceType?: number;
  bookSourceComment?: string;
  searchUrl?: string;
  exploreUrl?: string;
  header?: string;
  enabled?: boolean;
  enabledExplore?: boolean;
  enabledCookieJar?: boolean;
  customOrder?: number;
  weight?: number;
  respondTime?: number;
  lastUpdateTime?: number;
  ruleSearch: RuleGroup;
  ruleBookInfo: RuleGroup;
  ruleToc: RuleGroup;
  ruleContent: RuleGroup;
  ruleExplore: RuleGroup;
}

// 搜索结果条目
export interface SearchBook {
  name: string;
  author: string;
  intro: string;
  kind: string;
  lastChapter: string;
  coverUrl: string;
  bookUrl: string;
  tocUrl: string;
  updateTime: string;
  sourceUrl: string;
  sourceName: string;
  numResults: number;
}

// 书籍（书架/详情）
export interface Book {
  bookUrl: string;
  name: string;
  author: string;
  intro: string;
  kind: string;
  coverUrl: string;
  tocUrl: string;
  sourceUrl: string;
  sourceName: string;
  lastChapter: string;
  updateTime: string;
  canReName: string;
  durChapterIndex: number;
  durChapterPos: number;
  durChapterTitle: string;
  durAllPage: number;
  inShelf: number;
  addTime: number;
  lastReadTime: number;
  wordCount: string;
  preInsertDurIndex: number;
  readTab: number;
}

// 目录条目
export interface BookChapter {
  bookUrl: string;
  index: number;
  title: string;
  url: string;
  isCached: boolean;
}

// 发现页榜单
export interface ExploreTab {
  title: string;
  url: string;
}

// 阅读偏好
export interface ReadSettings {
  fontSize: number;
  lineHeight: number;
  night: boolean;
}

// HTTP 响应封装
export interface HttpResp {
  ok: boolean;
  status: number;
  body: string;
  finalUrl: string;
  error: string;
}

export function emptySearchBook(): SearchBook {
  const b: SearchBook = {
    name: '', author: '', intro: '', kind: '', lastChapter: '',
    coverUrl: '', bookUrl: '', tocUrl: '', updateTime: '',
    sourceUrl: '', sourceName: '', numResults: 0
  };
  return b;
}

export function emptyBook(): Book {
  const b: Book = {
    bookUrl: '', name: '', author: '', intro: '', kind: '', coverUrl: '',
    tocUrl: '', sourceUrl: '', sourceName: '', lastChapter: '', updateTime: '',
    canReName: '', durChapterIndex: 0, durChapterPos: 0, durChapterTitle: '',
    durAllPage: 0, inShelf: 0, addTime: 0, lastReadTime: 0, wordCount: '',
    preInsertDurIndex: -1, readTab: 0
  };
  return b;
}
