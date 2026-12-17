// 书架页：3 列网格 3:4 封面 + 阅读进度；空态引导去搜索/导入书源

import { promptAction, router } from '@kit.ArkUI';
import { Book } from '../model/Models';
import { loadShelf, removeFromShelf, countBookSources } from '../core/DbHelper';
import { Theme } from '../common/Constants';
import { BookRouteParams, pushBookDetail } from '../common/Router';
import { clearBookCache, countCached } from '../core/CacheStore';

@Component
export struct ShelfTab {
  @State books: Book[] = [];
  @State loading: boolean = true;
  @State srcCount: number = 0;
  @StorageProp('dbReady') @Watch('onDbReady') dbReady: boolean = false;
  @StorageLink('shelfRefresh') @Watch('onShelfTick') shelfTick: number = 0;
  // 沉浸式全屏：顶栏叠加状态栏高度避让
  @StorageProp('safeTopVp') safeTop: number = 0;

  onShelfTick(): void {
    this.reload();
  }

  aboutToAppear(): void {
    this.reload();
  }

  onDbReady(): void {
    this.reload();
  }

  onPageShow(): void {
    this.reload();
  }

  async reload(): Promise<void> {
    if (!this.dbReady) {
      return;
    }
    try {
      this.books = await loadShelf();
      this.srcCount = await countBookSources();
    } catch (e) {
      // ignore
    }
    this.loading = false;
  }

  private cachedCount(b: Book): number {
    // 目录计数而非按阅读位置扫描窗口，整本缓存徽标才是全量
    return countCached(b.bookUrl);
  }

  // 无封面占位图渐变池：按书名 hash 稳定取色（同书每次同色），模仿厂商阅读 App 的随机封面
  private coverPalette(b: Book): string[] {
    let h = 0;
    for (let i = 0; i < b.name.length; i++) {
      h = (h * 31 + b.name.charCodeAt(i)) >>> 0;
    }
    const PAL: string[][] = [
      ['#3E5C76', '#748CAB'], ['#8A4B3B', '#C97B5E'], ['#3F6B4A', '#78A06A'],
      ['#5B4A72', '#8D77A8'], ['#7A5C27', '#B08D4F'], ['#37606B', '#5E8C94']
    ];
    return PAL[h % PAL.length];
  }

  // 点书先进书籍详情页（可换源/看目录/缓存），详情页内点「阅读」再进正文
  private openBook(b: Book): void {
    const p = new BookRouteParams();
    p.bookUrl = b.bookUrl;
    p.tocUrl = b.tocUrl;
    p.sourceUrl = b.sourceUrl;
    p.name = b.name;
    p.author = b.author;
    p.intro = b.intro;
    p.kind = b.kind;
    p.coverUrl = b.coverUrl;
    p.lastChapter = b.lastChapter;
    p.updateTime = b.updateTime;
    pushBookDetail(p);
  }

  private longPressMenu(b: Book): void {
    promptAction.showActionMenu({
      title: b.name,
      buttons: [
        { text: '从书架移除', color: Theme.DANGER },
        { text: '清空本书缓存', color: Theme.LIGHT_TEXT }
      ]
    }).then(async (r: promptAction.ActionMenuSuccessResponse) => {
      if (r.index === 0) {
        await removeFromShelf(b.bookUrl);
        await this.reload();
        promptAction.showToast({ message: '已移出书架' });
      } else if (r.index === 1) {
        clearBookCache(b.bookUrl);
        promptAction.showToast({ message: '缓存已清空' });
        await this.reload();
      }
    }).catch(() => {
      // 取消
    });
  }

  build() {
    Column() {
      // 顶栏
      Row() {
        Text('书架').fontSize(20).fontWeight(FontWeight.Bold).fontColor(Theme.LIGHT_TEXT)
        Blank()
        Text('书源 ' + this.srcCount)
          .fontSize(12).fontColor(Theme.LIGHT_SUB)
          .onClick(() => {
            router.pushUrl({ url: 'pages/BookSourcePage' });
          })
      }
      .width('100%')
      .height(48 + this.safeTop)
      .padding({ left: 16, right: 16, top: this.safeTop })

      if (this.loading) {
        Column() {
          LoadingProgress().width(40).height(40)
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.books.length === 0) {
        Column({ space: 12 }) {
          Text('📖').fontSize(48)
          Text('书架是空的').fontSize(16).fontColor(Theme.LIGHT_SUB)
          Text('去「发现」逛榜单，或「搜索」书名').fontSize(13).fontColor('#9E9E9E')
          Button('去导入书源')
            .height(36).backgroundColor(Theme.ACCENT)
            .onClick(() => {
              router.pushUrl({ url: 'pages/BookSourcePage' });
            })
        }
        .layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        Grid() {
          ForEach(this.books, (b: Book) => {
            GridItem() {
              Column({ space: 6 }) {
                // 封面：3:4 比例（aspectRatio 随列宽自适应），圆角 8 + 柔和投影
                Stack({ alignContent: Alignment.Bottom }) {
                  if (b.coverUrl.length > 0) {
                    Image(b.coverUrl).width('100%').aspectRatio(0.75).borderRadius(8)
                      .objectFit(ImageFit.Cover)
                  } else {
                    // 无封面：渐变书封 + 书名，hash 稳定配色
                    Column({ space: 6 }) {
                      Text(b.name)
                        .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Color.White)
                        .maxLines(4).textOverflow({ overflow: TextOverflow.Ellipsis })
                        .textAlign(TextAlign.Center)
                      Text(b.author.length > 0 ? b.author : '佚名')
                        .fontSize(10).fontColor('rgba(255,255,255,0.72)')
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .width('100%').aspectRatio(0.75).borderRadius(8)
                    .linearGradient({
                      angle: 145,
                      colors: [[this.coverPalette(b)[0], 0.0], [this.coverPalette(b)[1], 1.0]]
                    })
                    .justifyContent(FlexAlign.Center).padding({ left: 10, right: 10 })
                  }
                  if (this.cachedCount(b) > 0) {
                    Text('缓存 ' + this.cachedCount(b) + ' 章')
                      .fontSize(9).fontColor(Color.White)
                      .backgroundColor('rgba(0,0,0,0.55)')
                      .borderRadius({ bottomLeft: 8, bottomRight: 8 })
                      .width('100%').textAlign(TextAlign.Center)
                      .padding(3)
                  }
                }
                .borderRadius(8)
                .shadow({ radius: 8, color: 'rgba(0,0,0,0.18)', offsetY: 3 })
                Text(b.name)
                  .fontSize(13).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
                  .lineHeight(17)
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(b.durChapterIndex > 0 && b.durChapterTitle.length > 0
                  ? '读到 ' + b.durChapterTitle : (b.author.length > 0 ? b.author : b.lastChapter))
                  .fontSize(10).fontColor(Theme.LIGHT_SUB)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .onClick(() => {
                this.openBook(b);
              })
              .gesture(LongPressGesture().onAction(() => {
                this.longPressMenu(b);
              }))
            }
          }, (b: Book) => b.bookUrl)
        }
        .columnsTemplate('1fr 1fr 1fr')
        .columnsGap(14)
        .rowsGap(18)
        .padding({ left: 18, right: 18, top: 10, bottom: 16 })
        .layoutWeight(1)
      }
    }
    .width('100%').height('100%')
  }
}
