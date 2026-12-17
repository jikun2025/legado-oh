// 页面间路由参数（对象字面量必须显式类型，ArkTS 约束）

import { router } from '@kit.ArkUI';

export class BookRouteParams {
  bookUrl: string = '';
  tocUrl: string = '';
  sourceUrl: string = '';
  name: string = '';
  author: string = '';
  intro: string = '';
  kind: string = '';
  coverUrl: string = '';
  lastChapter: string = '';
  updateTime: string = '';
  startIndex: number = -1; // 阅读页：-1=续读
}

export function pushBookDetail(p: BookRouteParams): void {
  router.pushUrl({ url: 'pages/BookDetailPage', params: p });
}

export function pushRead(p: BookRouteParams): void {
  router.pushUrl({ url: 'pages/ReadPage', params: p });
}

// 独立听书页（仿番茄小说）
export function pushTts(p: BookRouteParams): void {
  router.pushUrl({ url: 'pages/TtsPage', params: p });
}

// 发现二级页（书源分类/分栏 + 书籍列表）
export class DiscoverRouteParams {
  sourceUrl: string = '';
}

export function pushDiscoverSource(sourceUrl: string): void {
  const p = new DiscoverRouteParams();
  p.sourceUrl = sourceUrl;
  router.pushUrl({ url: 'pages/DiscoverSourcePage', params: p });
}

export function discoverParams(): DiscoverRouteParams {
  const p = new DiscoverRouteParams();
  const raw = router.getParams();
  if (raw === undefined || raw === null) {
    return p;
  }
  const rec = raw as Record<string, string | number>;
  const v = rec['sourceUrl'];
  p.sourceUrl = typeof v === 'string' ? v : '';
  return p;
}

// 注意：router.pushUrl 的 params 到目标页后是普通对象拷贝，
// 对类做 instanceof 判定会失败 → 必须按字段逐项提取（ArkTS 常见坑）
export function routeParams(): BookRouteParams {
  const p = new BookRouteParams();
  const raw = router.getParams();
  if (raw === undefined || raw === null) {
    return p;
  }
  const rec = raw as Record<string, string | number>;
  const s = (key: string): string => {
    const v = rec[key];
    return typeof v === 'string' ? v : '';
  };
  p.bookUrl = s('bookUrl');
  p.tocUrl = s('tocUrl');
  p.sourceUrl = s('sourceUrl');
  p.name = s('name');
  p.author = s('author');
  p.intro = s('intro');
  p.kind = s('kind');
  p.coverUrl = s('coverUrl');
  p.lastChapter = s('lastChapter');
  p.updateTime = s('updateTime');
  const idx = rec['startIndex'];
  p.startIndex = typeof idx === 'number' ? idx : -1;
  return p;
}
