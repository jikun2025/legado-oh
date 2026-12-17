// 发现页一级：书源列表（参照 legado 安卓版：书源列表 → 书源分类/分栏 → 书籍列表）
// 点击书源进入二级页 DiscoverSourcePage（榜单 Tabs + 分页书籍列表）
// 支持按名称/分组/URL 搜索过滤，与书源置顶（置顶优先排序，持久化到 preferences）

import { BookSource } from '../model/Models';
import { loadBookSources } from '../core/DbHelper';
import { parseExploreTabs } from '../core/BookSourceManager';
import { Theme } from '../common/Constants';
import { pushDiscoverSource } from '../common/Router';
import { prefGetString, prefSet } from '../core/AppContext';

interface SourceUi {
  url: string;
  name: string;
  group: string;
  tabCount: number; // 可发现的分栏数
  pinned: boolean;
}

const PREF_PINNED = '***';

@Component
export struct DiscoverTab {
  @State sources: SourceUi[] = [];
  @State display: SourceUi[] = [];
  @State keyword: string = '';
  @State loading: boolean = true;
  @StorageProp('dbReady') @Watch('onReady') dbReady: boolean = false;
  @StorageProp('safeTopVp') safeTop: number = 0;
  pinnedSet: Set<string> = new Set();

  aboutToAppear(): void {
    this.reload();
  }

  onReady(): void {
    this.reload();
  }

  async loadPinned(): Promise<void> {
    try {
      const raw = await prefGetString(PREF_PINNED, '');
      this.pinnedSet = new Set<string>(raw.length > 0 ? (JSON.parse(raw) as string[]) : []);
    } catch (e) {
      this.pinnedSet = new Set<string>();
    }
  }

  async reload(): Promise<void> {
    if (!this.dbReady) {
      return;
    }
    this.loading = true;
    try {
      await this.loadPinned();
      const srcs = await loadBookSources(true);
      const list: SourceUi[] = [];
      for (const s of srcs) {
        const tabs = parseExploreTabs(s.exploreUrl ?? '');
        list.push({
          url: s.bookSourceUrl,
          name: s.bookSourceName,
          group: (s.bookSourceGroup ?? '').length > 0 ? (s.bookSourceGroup ?? '') : '未分组',
          tabCount: tabs.length,
          pinned: this.pinnedSet.has(s.bookSourceUrl)
        });
      }
      this.sources = list;
      this.applyFilter();
    } catch (e) {
      // 加载失败不打扰（列表保持）
    }
    this.loading = false;
  }

  applyFilter(): void {
    const kw = this.keyword.trim().toLowerCase();
    let list = this.sources;
    if (kw.length > 0) {
      list = list.filter((s: SourceUi) =>
        s.name.toLowerCase().includes(kw) || s.group.toLowerCase().includes(kw) || s.url.toLowerCase().includes(kw));
    }
    // 置顶优先，其余保持原顺序
    this.display = list.slice().sort((a: SourceUi, b: SourceUi) => (a.pinned === b.pinned ? 0 : (a.pinned ? -1 : 1)));
  }

  async togglePin(url: string): Promise<void> {
    if (this.pinnedSet.has(url)) {
      this.pinnedSet.delete(url);
    } else {
      this.pinnedSet.add(url);
    }
    await prefSet(PREF_PINNED, JSON.stringify(Array.from(this.pinnedSet)));
    // @State 只观测第一层：重建数组触发刷新
    const upd: SourceUi[] = [];
    for (const s of this.sources) {
      upd.push({ url: s.url, name: s.name, group: s.group, tabCount: s.tabCount, pinned: this.pinnedSet.has(s.url) });
    }
    this.sources = upd;
    this.applyFilter();
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Text('发现').fontSize(20).fontWeight(FontWeight.Bold).fontColor(Theme.LIGHT_TEXT)
        Blank()
        if (this.keyword.trim().length > 0) {
          Text('筛选出 ' + this.display.length + ' / ' + this.sources.length + ' 个书源')
            .fontSize(12).fontColor(Theme.LIGHT_SUB)
        } else {
          Text('共 ' + this.sources.length + ' 个书源').fontSize(12).fontColor(Theme.LIGHT_SUB)
        }
      }
      .width('100%').height(48 + this.safeTop).padding({ left: 16, right: 16, top: this.safeTop })

      if (!this.loading && this.sources.length > 0) {
        Search({ placeholder: '搜索书源名称 / 分组 / URL', value: this.keyword })
          .height(40)
          .margin({ left: 12, right: 12, bottom: 6 })
          .onChange((v: string) => {
            this.keyword = v;
            this.applyFilter();
          })
      }

      if (this.loading) {
        Column() {
          LoadingProgress().width(40).height(40)
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.sources.length === 0) {
        Column({ space: 10 }) {
          Text('🧭').fontSize(44)
          Text('没有已启用的书源').fontSize(15).fontColor(Theme.LIGHT_SUB)
          Text('先到「我的-书源管理」导入 legado 书源 JSON').fontSize(12).fontColor('#9E9E9E')
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.display.length === 0) {
        Column({ space: 8 }) {
          Text('没有匹配的书源').fontSize(15).fontColor(Theme.LIGHT_SUB)
          Text('试试更短的关键词，或清空搜索框').fontSize(12).fontColor('#9E9E9E')
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List({ space: 8 }) {
          ForEach(this.display, (s: SourceUi) => {
            ListItem() {
              Row({ space: 10 }) {
                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    if (s.pinned) {
                      Text('置顶')
                        .fontSize(10).fontColor(Color.White)
                        .backgroundColor(Theme.ACCENT).borderRadius(4)
                        .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                    }
                    Text(s.name)
                      .fontSize(15).fontColor(Theme.LIGHT_TEXT)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                  }
                  .width('100%')
                  Row({ space: 8 }) {
                    Text(s.group).fontSize(11).fontColor(Theme.LIGHT_SUB)
                    Text(s.tabCount > 0 ? (s.tabCount + ' 个分类') : '不支持发现')
                      .fontSize(11)
                      .fontColor(s.tabCount > 0 ? Theme.ACCENT : '#9E9E9E')
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Text(s.pinned ? '取消置顶' : '置顶')
                  .fontSize(11)
                  .fontColor(s.pinned ? Theme.LIGHT_SUB : Theme.ACCENT)
                  .border({ width: 1, color: s.pinned ? '#C5C5C5' : Theme.ACCENT, radius: 10 })
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .onClick(() => {
                    this.togglePin(s.url);
                  })
                Text('›').fontSize(18).fontColor(Theme.LIGHT_SUB)
              }
              .width('100%').padding(12)
              .backgroundColor(Theme.LIGHT_CARD).borderRadius(8)
              .onClick(() => {
                pushDiscoverSource(s.url);
              })
            }
          }, (s: SourceUi) => s.url + (s.pinned ? '_p' : ''))
        }
        .padding({ left: 12, right: 12, bottom: 12 })
        .layoutWeight(1)
      }
    }
    .width('100%').height('100%')
    .backgroundColor(Theme.LIGHT_BG)
  }
}
