// 发现二级页：单个书源的分类/分栏 Tabs + 分页书籍列表（参照 legado 安卓版）
// 入口：DiscoverTab 书源列表点击 → pushDiscoverSource(sourceUrl)
// 三级结构：书源列表(一级) → 本页面 Tabs 分栏(二级) → 书籍列表(三级，onReachEnd 加载更多)

import { promptAction, router } from '@kit.ArkUI';
import { BookSource, ExploreTab, SearchBook } from '../model/Models';
import { loadBookSources } from '../core/DbHelper';
import { parseExploreTabs, exploreBookPage } from '../core/BookSourceManager';
import { Theme } from '../common/Constants';
import { discoverParams } from '../common/Router';
import { BookItem } from '../components/BookItem';
import { ttsControl } from '../tts/TtsControl';

class TabState {
  books: SearchBook[] = [];
  nextPage: number = 1; // 下一次要拉取的页码
  loaded: boolean = false;
  hasMore: boolean = true;
  error: string = '';
}

@Entry
@Component
struct DiscoverSourcePage {
  @State ready: boolean = false;
  @State srcName: string = '';
  @State tabs: ExploreTab[] = [];
  @State curIdx: number = 0;
  @State books: SearchBook[] = [];
  @State loading: boolean = false;
  @State hasMore: boolean = true;
  @State errorMsg: string = '';
  private src: BookSource | null = null;
  private tabStates: TabState[] = [];
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  aboutToAppear(): void {
    ttsControl.autoFloatShow(); // 朗读中进入本页：自动弹出悬浮小窗
    this.init();
  }

  toast(msg: string): void {
    promptAction.showToast({ message: msg, duration: 3000 });
  }

  async init(): Promise<void> {
    const p = discoverParams();
    if (p.sourceUrl.length === 0) {
      this.toast('参数缺失');
      router.back();
      return;
    }
    try {
      const srcs = await loadBookSources(false);
      for (const s of srcs) {
        if (s.bookSourceUrl === p.sourceUrl) {
          this.src = s;
          break;
        }
      }
    } catch (e) {
      // 数据库未就绪等异常 → 视为不可用
    }
    if (this.src === null) {
      this.toast('书源不可用（可能已禁用或删除）');
      router.back();
      return;
    }
    this.srcName = this.src.bookSourceName;
    const tabs = parseExploreTabs(this.src.exploreUrl ?? '');
    this.tabs = tabs;
    const states: TabState[] = [];
    for (let i = 0; i < tabs.length; i++) {
      states.push(new TabState());
    }
    this.tabStates = states;
    this.ready = true;
    if (tabs.length > 0) {
      this.activateTab(0);
    }
  }

  // 切换/进入某个分栏：先同步该分栏已有数据，未加载过则拉第一页
  activateTab(i: number): void {
    this.curIdx = i;
    if (i < 0 || i >= this.tabStates.length) {
      return;
    }
    const ts = this.tabStates[i];
    this.books = ts.books.slice();
    this.hasMore = ts.hasMore;
    this.errorMsg = ts.error;
    if (!ts.loaded && !this.loading) {
      this.loadPage(i, false);
    }
  }

  // append=false 覆盖（第一页），append=true 追加（加载更多）
  async loadPage(i: number, append: boolean): Promise<void> {
    if (this.loading || this.src === null || i < 0 || i >= this.tabs.length) {
      return;
    }
    const ts = this.tabStates[i];
    const src = this.src;
    const tab = this.tabs[i];
    this.loading = true;
    if (i === this.curIdx) {
      this.errorMsg = '';
    }
    try {
      const list = await exploreBookPage(src, tab.url, ts.nextPage);
      if (append) {
        ts.books = ts.books.concat(list);
      } else {
        ts.books = list;
      }
      if (list.length === 0) {
        ts.hasMore = false;
      }
      ts.nextPage += 1;
      ts.loaded = true;
      ts.error = '';
    } catch (e) {
      ts.error = '加载失败：' + (e instanceof Error ? e.message : String(e));
    }
    this.loading = false;
    if (i === this.curIdx) {
      this.books = ts.books.slice();
      this.hasMore = ts.hasMore;
      this.errorMsg = ts.error;
    }
  }

  loadMore(): void {
    if (this.curIdx < this.tabStates.length && this.tabStates[this.curIdx].hasMore && !this.loading) {
      this.loadPage(this.curIdx, true);
    }
  }

  @Builder
  TabView(i: number) {
    Column() {
      if (this.books.length === 0 && this.loading) {
        Column() {
          LoadingProgress().width(40).height(40)
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.books.length === 0 && this.errorMsg.length > 0) {
        Column({ space: 10 }) {
          Text(this.errorMsg).fontSize(13).fontColor('#C62828').textAlign(TextAlign.Center)
          Button('重试').height(34).backgroundColor(Theme.ACCENT)
            .onClick(() => {
              this.loadPage(i, false);
            })
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
        .padding({ left: 24, right: 24 })
      } else {
        List({ space: 8 }) {
          ForEach(this.books, (b: SearchBook, idx: number) => {
            ListItem() {
              BookItem({ book: b, showSource: false })
            }
          }, (b: SearchBook, idx: number) => b.bookUrl + '#' + String(idx))

          // 底部状态行
          ListItem() {
            Row({ space: 8 }) {
              if (this.loading) {
                LoadingProgress().width(20).height(20)
                Text('加载中…').fontSize(12).fontColor(Theme.LIGHT_SUB)
              } else if (this.hasMore) {
                Text('上拉加载更多').fontSize(12).fontColor(Theme.LIGHT_SUB)
              } else {
                Text('— 已到底 —').fontSize(12).fontColor('#9E9E9E')
              }
            }
            .width('100%').height(44).justifyContent(FlexAlign.Center)
          }
        }
        .layoutWeight(1)
        .padding({ left: 12, right: 12, top: 8, bottom: 12 + this.safeBottom })
        .onReachEnd(() => {
          this.loadMore();
        })
      }

      if (this.books.length > 0 && this.errorMsg.length > 0) {
        Text(this.errorMsg).fontSize(12).fontColor('#C62828')
          .width('100%').padding({ left: 16, right: 16, bottom: 8 })
      }
    }
    .width('100%').height('100%')
  }

  build() {
    Column() {
      // 顶栏
      Row({ space: 8 }) {
        Text('‹')
          .fontSize(26).fontColor(Theme.LIGHT_TEXT)
          .padding({ left: 4, right: 4, top: 2 })
          .onClick(() => {
            router.back();
          })
        Text(this.srcName)
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(Theme.LIGHT_TEXT)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%').height(48 + this.safeTop).padding({ left: 12, right: 16, top: this.safeTop })

      if (!this.ready) {
        Column() {
          LoadingProgress().width(40).height(40)
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.tabs.length === 0) {
        Column({ space: 10 }) {
          Text('🗂').fontSize(44)
          Text('该书源未配置发现页规则').fontSize(15).fontColor(Theme.LIGHT_SUB)
          Text('legado 书源的 exploreUrl 字段为空或格式不支持').fontSize(12).fontColor('#9E9E9E')
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        Tabs({ barPosition: BarPosition.Start }) {
          ForEach(this.tabs, (t: ExploreTab, i: number) => {
            TabContent() {
              this.TabView(i)
            }
            .tabBar(t.title)
          }, (t: ExploreTab, i: number) => String(i) + '-' + t.title)
        }
        .barMode(BarMode.Scrollable)
        .barHeight(44)
        .layoutWeight(1)
        .onChange((index: number) => {
          this.activateTab(index);
        })
      }
    }
    .width('100%').height('100%')
    .backgroundColor(Theme.LIGHT_BG)
  }
}
