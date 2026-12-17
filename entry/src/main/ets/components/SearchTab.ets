// 搜索页：输入关键词 → 所有启用书源并发搜索 → 按源分组展示（参照 legado 搜索）

import { promptAction, router } from '@kit.ArkUI';
import { SearchBook, BookSource } from '../model/Models';
import { loadBookSources } from '../core/DbHelper';
import { searchOne, searchPool, SearchGroup } from '../core/BookSourceManager';
import { Theme } from '../common/Constants';
import { BookItem } from './BookItem';

interface GroupUi {
  key: string;
  srcName: string;
  ok: boolean;
  loading: boolean;
  error: string;
  ms: number;
  books: SearchBook[];
  canNext: boolean;
}

@Component
export struct SearchTab {
  @State keyword: string = '';
  @State searching: boolean = false;
  @State groups: GroupUi[] = [];
  @State searched: boolean = false;
  @State srcCount: number = 0;
  @StorageProp('safeTopVp') safeTop: number = 0;

  aboutToAppear(): void {
    this.countSources();
  }

  async countSources(): Promise<void> {
    try {
      const list = await loadBookSources(true);
      this.srcCount = list.length;
    } catch (e) {
      this.srcCount = 0;
    }
  }

  private toGroup(g: SearchGroup, loading: boolean): GroupUi {
    return {
      key: g.src.bookSourceUrl,
      srcName: g.src.bookSourceName,
      ok: g.ok,
      loading: loading,
      error: g.error,
      ms: g.ms,
      books: g.books,
      canNext: g.ok && g.books.length >= 5
    };
  }

  async doSearch(): Promise<void> {
    const key = this.keyword.trim();
    if (key.length === 0) {
      promptAction.showToast({ message: '请输入搜索关键词' });
      return;
    }
    let srcs: BookSource[] = [];
    try {
      srcs = await loadBookSources(true);
    } catch (e) {
      promptAction.showToast({ message: '数据库未就绪' });
      return;
    }
    if (srcs.length === 0) {
      promptAction.showToast({ message: '没有可用书源，请先到「我的」导入' });
      return;
    }
    this.searching = true;
    this.searched = true;
    this.groups = srcs.map((s: BookSource): GroupUi => ({
      key: s.bookSourceUrl, srcName: s.bookSourceName, ok: false,
      loading: true, error: '', ms: 0, books: [], canNext: false
    }));
    // 限流并发发起全部源（上百源同时抓取会打爆内存导致 OOM 闪退），逐个回填
    await searchPool(srcs, key, 1, (g: SearchGroup, idx: number): void => {
      const arr = this.groups.slice();
      arr[idx] = this.toGroup(g, false);
      this.groups = arr;
    });
    this.searching = false;
  }

  async loadMore(src: BookSource, gi: number, page: number): Promise<void> {
    const g = await searchOne(src, this.keyword.trim(), page);
    const arr = this.groups.slice();
    const cur = arr[gi];
    const merged: SearchBook[] = cur.books.concat(g.books);
    arr[gi] = {
      key: cur.key, srcName: cur.srcName, ok: g.ok, loading: false,
      error: g.error, ms: g.ms, books: merged, canNext: g.ok && g.books.length >= 5
    };
    this.groups = arr;
  }

  build() {
    Column() {
      // 搜索框
      Row({ space: 8 }) {
        TextInput({ placeholder: '搜索书名/作者（' + this.srcCount + ' 个书源）', text: this.keyword })
          .layoutWeight(1)
          .height(40)
          .backgroundColor(Theme.LIGHT_CARD)
          .onChange((v: string) => {
            this.keyword = v;
          })
          .onSubmit(() => {
            this.doSearch();
          })
        Button(this.searching ? '搜索中' : '搜索')
          .height(40)
          .backgroundColor(Theme.ACCENT)
          .enabled(!this.searching)
          .onClick(() => {
            this.doSearch();
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 10 + this.safeTop, bottom: 8 })

      if (!this.searched) {
        Column({ space: 8 }) {
          Text('🔍').fontSize(40)
          Text('输入关键词，所有启用书源并发检索').fontSize(13).fontColor(Theme.LIGHT_SUB)
          Text('书源管理 → 「我的」-「书源管理」')
            .fontSize(12).fontColor(Theme.ACCENT)
            .onClick(() => {
              router.pushUrl({ url: 'pages/BookSourcePage' });
            })
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          ForEach(this.groups, (g: GroupUi, gi: number) => {
            ListItem() {
              Column({ space: 6 }) {
                Row({ space: 6 }) {
                  Text(g.srcName)
                    .fontSize(14).fontWeight(FontWeight.Medium)
                    .fontColor(Theme.LIGHT_TEXT)
                  if (g.loading) {
                    LoadingProgress().width(16).height(16)
                  } else if (g.ok) {
                    Text(g.books.length + ' 本 · ' + g.ms + 'ms')
                      .fontSize(11).fontColor(Theme.LIGHT_SUB)
                  } else {
                    Text('失败').fontSize(11).fontColor(Theme.DANGER)
                  }
                  Blank()
                  if (g.canNext && !g.loading) {
                    Text('下一页')
                      .fontSize(12).fontColor(Theme.ACCENT)
                      .onClick(() => {
                        this.pageNext(g.key, gi, Math.floor(g.books.length / 5) + 2);
                      })
                  }
                }
                .width('100%')
                if (!g.ok && !g.loading && g.error.length > 0) {
                  Text(g.error).fontSize(11).fontColor(Theme.DANGER).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                ForEach(g.books, (b: SearchBook) => {
                  BookItem({ book: b, showSource: false })
                }, (b: SearchBook) => b.bookUrl)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(10)
              .backgroundColor(Theme.LIGHT_CARD)
              .borderRadius(8)
            }
          }, (g: GroupUi) => g.key + '_' + g.books.length + '_' + g.loading)
        }
        .padding({ left: 12, right: 12, bottom: 12 })
        .layoutWeight(1)
      }
    }
    .width('100%').height('100%')
  }

  async pageNext(srcUrl: string, gi: number, page: number): Promise<void> {
    const srcs = await loadBookSources(true);
    let target: BookSource | null = null;
    for (const s of srcs) {
      if (s.bookSourceUrl === srcUrl) {
        target = s;
        break;
      }
    }
    if (target === null) {
      promptAction.showToast({ message: '书源不可用' });
      return;
    }
    const arr = this.groups.slice();
    const cur = arr[gi];
    arr[gi] = {
      key: cur.key, srcName: cur.srcName, ok: cur.ok, loading: true,
      error: '', ms: cur.ms, books: cur.books, canNext: false
    };
    this.groups = arr;
    await this.loadMore(target, gi, page);
  }
}
