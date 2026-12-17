// 详情页：书籍信息 + 加书架/阅读 + 章节目录 + 整本缓存进度（参照 legado 详情页）

import { promptAction, router } from '@kit.ArkUI';
import { Book, BookChapter, BookSource, SearchBook, emptySearchBook } from '../model/Models';
import { loadBookSources, upsertBook, getBook, saveToc, loadToc, tocLooksBroken, removeFromShelf } from '../core/DbHelper';
import { bookInfo, bookToc, searchPool, SearchGroup } from '../core/BookSourceManager';
import { cacheBookRange, cachePause, cacheResume, cacheCancel, clearBookCache, clearRange, countCached } from '../core/CacheStore';
import { Theme } from '../common/Constants';
import { BookRouteParams, routeParams, pushRead } from '../common/Router';
import { ttsControl } from '../tts/TtsControl';

// 换源结果分组（按命中源分组展示候选书目）
interface ChangeGroup {
  srcUrl: string;
  srcName: string;
  books: SearchBook[];
}

@Entry
@Component
struct BookDetailPage {
  @State p: BookRouteParams = new BookRouteParams();
  @State book: Book | null = null;
  @State src: BookSource | null = null;
  @State chapters: BookChapter[] = [];
  @State tocLoading: boolean = false;
  @State tocError: string = '';
  @State inShelf: boolean = false;
  @State cacheMsg: string = '';
  @State caching: boolean = false;
  @State cacheDone: number = 0;
  @State cacheTotal: number = 0;
  @State introFull: boolean = false;
  @State cachedCount: number = 0; // build 里直接调同步 IO 不响应，改为 @State 驱动
  @State showCachePanel: boolean = false;
  @State cacheFrom: string = '1';
  @State cacheTo: string = '';
  @State cachePaused: boolean = false;
  // 换源：并发按书名+作者检索其它书源
  @State showChangePanel: boolean = false;
  @State changeSearching: boolean = false;
  @State changeGroups: ChangeGroup[] = [];
  @State changeTotal: number = 0;
  @State changedFrom: string = ''; // 换源前书源名（提示用）
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  // 范围输入解析结果：ok=false 时 msg 为错误提示
  parseRange(): number[] {
    // 返回 [ok, from, to]，ok: 1/0（ArkTS 不便返回混合元组）
    const a = parseInt(this.cacheFrom);
    const b = parseInt(this.cacheTo);
    if (isNaN(a) || isNaN(b)) {
      promptAction.showToast({ message: '章节范围需为数字' });
      return [0, 0, 0];
    }
    if (a < 1 || b < 1 || a > this.chapters.length || b > this.chapters.length) {
      promptAction.showToast({ message: '范围超出 1-' + this.chapters.length });
      return [0, 0, 0];
    }
    if (a > b) {
      promptAction.showToast({ message: '起始章不能大于结束章' });
      return [0, 0, 0];
    }
    return [1, a, b];
  }

  aboutToAppear(): void {
    this.p = routeParams();
    this.cachedCount = countCached(this.p.bookUrl);
    this.init();
  }

  onPageShow(): void {
    if (this.p.bookUrl.length > 0) {
      this.checkShelf();
      // 从阅读页返回时预取可能新增缓存章节
      this.cachedCount = countCached(this.p.bookUrl);
    }
    // 朗读进行中：详情页属于"其它界面"，自动弹出悬浮小窗
    ttsControl.autoFloatShow();
  }

  async findSource(): Promise<void> {
    try {
      const srcs = await loadBookSources(false);
      for (const s of srcs) {
        if (s.bookSourceUrl === this.p.sourceUrl) {
          this.src = s;
          return;
        }
      }
      // 书源 URL 匹配不到：取第一个启用
      for (const s of srcs) {
        if (s.enabled) {
          this.src = s;
          return;
        }
      }
    } catch (e) {
      // ignore
    }
  }

  async checkShelf(): Promise<void> {
    const b = await getBook(this.p.bookUrl);
    this.inShelf = b !== null && b.inShelf === 1;
  }

  async init(): Promise<void> {
    await this.findSource();
    const seed: SearchBook = emptySearchBook();
    seed.name = this.p.name;
    seed.author = this.p.author;
    seed.intro = this.p.intro;
    seed.kind = this.p.kind;
    seed.coverUrl = this.p.coverUrl;
    seed.lastChapter = this.p.lastChapter;
    seed.updateTime = this.p.updateTime;
    seed.bookUrl = this.p.bookUrl;
    seed.tocUrl = this.p.tocUrl;
    if (this.src === null) {
      this.tocError = '书源不可用（已禁用或被删除）';
      return;
    }
    // 先读缓存里的书（可能已在书架/读过）
    const cached = await getBook(this.p.bookUrl);
    if (cached !== null && cached.durChapterIndex >= 0) {
      this.book = cached;
      this.inShelf = cached.inShelf === 1;
    }
    try {
      const b = await bookInfo(this.src, this.p.bookUrl, seed);
      this.book = b;
      if (cached !== null) {
        b.durChapterIndex = cached.durChapterIndex;
        b.durChapterPos = cached.durChapterPos;
        b.durChapterTitle = cached.durChapterTitle;
        // 关键：保留书架状态与时间戳——否则重新抓取的默认 inShelf=0 会覆盖在架记录，
        // 打开一次详情页书就从书架消失
        b.inShelf = cached.inShelf;
        b.addTime = cached.addTime;
        b.lastReadTime = cached.lastReadTime;
      }
      await upsertBook(b);
    } catch (e) {
      if (this.book === null) {
        this.tocError = e instanceof Error ? e.message : String(e);
      }
    }
    await this.checkShelf();
    await this.loadChapters();
  }

  async loadChapters(force: boolean = false): Promise<void> {
    if (this.src === null) {
      return;
    }
    this.tocLoading = true;
    this.tocError = '';
    // 优先 DB 缓存的目录（force=手动「刷新目录」：绕过缓存强制重解析，覆盖旧坏数据）
    if (!force) {
      const cached = await loadToc(this.p.bookUrl);
      if (cached.length > 0 && !tocLooksBroken(cached)) {
        this.chapters = cached;
        this.tocLoading = false;
        return;
      }
    }
    try {
      // 目录链接优先级：bookInfo 解析出的 tocUrl（ruleBookInfo.tocUrl）> 路由参数 tocUrl > bookUrl
      // （列表页带的 tocUrl 往往就是 bookUrl，详情页 meta/链接里才有真实目录地址）
      let target = this.p.bookUrl;
      if (this.book !== null && this.book.tocUrl.length > 0) {
        target = this.book.tocUrl;
      } else if (this.p.tocUrl.length > 0) {
        target = this.p.tocUrl;
      }
      const list = await bookToc(this.src, target);
      for (const c of list) {
        c.bookUrl = this.p.bookUrl;
      }
      this.chapters = list;
      if (list.length > 0) {
        await saveToc(this.p.bookUrl, list);
      } else {
        this.tocError = '目录解析为空';
      }
    } catch (e) {
      this.tocError = e instanceof Error ? e.message : String(e);
    }
    this.tocLoading = false;
  }

  async toggleShelf(): Promise<void> {
    if (this.book === null) {
      return;
    }
    const b = this.book;
    b.inShelf = this.inShelf ? 0 : 1;
    if (b.inShelf === 1) {
      b.addTime = Date.now();
      b.lastReadTime = Date.now();
    }
    await upsertBook(b);
    this.inShelf = !this.inShelf;
    AppStorage.setOrCreate('shelfRefresh', Date.now()); // 通知书架/统计刷新
    promptAction.showToast({ message: this.inShelf ? '已加入书架' : '已移出书架' });
  }

  openRead(startIdx: number): void {
    const rp = new BookRouteParams();
    rp.bookUrl = this.p.bookUrl;
    rp.tocUrl = this.p.tocUrl;
    rp.sourceUrl = this.src !== null ? this.src.bookSourceUrl : this.p.sourceUrl;
    rp.name = this.p.name;
    rp.startIndex = startIdx;
    pushRead(rp);
  }

  openCachePanel(): void {
    if (this.chapters.length === 0) {
      promptAction.showToast({ message: '目录尚未加载' });
      return;
    }
    this.cacheTo = String(this.chapters.length);
    this.showCachePanel = true;
  }

  // 开始缓存（全书：from=1, to=章节总数；面板内按输入范围）
  async startCache(from: number, to: number): Promise<void> {
    if (this.src === null || this.chapters.length === 0 || this.caching) {
      return;
    }
    this.caching = true;
    this.cachePaused = false;
    this.cacheMsg = '';
    const urls: string[] = this.chapters.map((c: BookChapter): string => c.url);
    const code = await cacheBookRange(this.src, this.p.bookUrl, urls, from - 1, to - 1,
      (done: number, total: number) => {
        this.cacheDone = done;
        this.cacheTotal = total;
        this.cacheMsg = done + '/' + total;
      });
    this.caching = false;
    this.cachePaused = false;
    this.cachedCount = countCached(this.p.bookUrl);
    if (code === 1) {
      this.cacheMsg = '已停止';
      promptAction.showToast({ message: '缓存已停止' });
    } else {
      this.cacheMsg = '缓存完成';
      promptAction.showToast({ message: '缓存完成' });
    }
  }

  togglePauseCache(): void {
    if (!this.caching) {
      return;
    }
    if (this.cachePaused) {
      cacheResume();
      this.cachePaused = false;
    } else {
      cachePause();
      this.cachePaused = true;
    }
  }

  stopCache(): void {
    cacheCancel();
  }

  deleteCacheRange(from: number, to: number): void {
    clearRange(this.p.bookUrl, from - 1, to - 1);
    this.cachedCount = countCached(this.p.bookUrl);
    promptAction.showToast({ message: '已删除第 ' + from + '-' + to + ' 章缓存' });
  }

  deleteAllCache(): void {
    if (this.caching) {
      cacheCancel();
    }
    clearBookCache(this.p.bookUrl);
    this.cachedCount = 0;
    this.cacheMsg = '';
    promptAction.showToast({ message: '已清空本书缓存' });
  }

  // ================= 换源 =================
  openChangePanel(): void {
    this.showChangePanel = true;
    if (this.changeGroups.length === 0 && !this.changeSearching) {
      this.doChangeSearch();
    }
  }

  // 按书名在所有启用源并发检索；作者匹配的结果排前，最多展示 10 个命中源
  async doChangeSearch(): Promise<void> {
    if (this.changeSearching) {
      return;
    }
    this.changeSearching = true;
    this.changeGroups = [];
    this.changeTotal = 0;
    let srcs: BookSource[] = [];
    try {
      srcs = await loadBookSources(true);
    } catch (e) {
      this.changeSearching = false;
      promptAction.showToast({ message: '书源库不可用' });
      return;
    }
    const name = (this.book !== null && this.book.name.length > 0 ? this.book.name : this.p.name).trim();
    const author = (this.book !== null ? this.book.author : this.p.author).trim();
    const mySrc = this.p.sourceUrl;
    const others: BookSource[] = [];
    for (const s of srcs) {
      if (s.bookSourceUrl !== mySrc) {
        others.push(s);
      }
    }
    let doneCount = 0;
    let hitSrcCount = 0;
    // 限流并发（避免上百源同时抓页面打爆内存导致 OOM 闪退）
    await searchPool(others, name, 1, (g: SearchGroup): void => {
      doneCount++;
      this.changeTotal = doneCount;
      if (!g.ok || g.books.length === 0) {
        return;
      }
      const s = g.src;
      // 作者一致优先；无作者信息时取该源前 2 条候选
      let list: SearchBook[] = g.books;
      if (author.length > 0) {
        const exact: SearchBook[] = [];
        const fuzzy: SearchBook[] = [];
        for (const sb of list) {
          if (sb.author === author) {
            exact.push(sb);
          } else if (sb.author.length > 0 && (sb.author.includes(author) || author.includes(sb.author))) {
            fuzzy.push(sb);
          }
        }
        list = exact.concat(fuzzy);
        if (list.length === 0) {
          return; // 作者对不上：换源候选基本不可信，过滤掉
        }
      } else {
        list = list.slice(0, 2);
      }
      if (hitSrcCount >= 10) {
        return;
      }
      hitSrcCount++;
      const arr: ChangeGroup[] = this.changeGroups.slice();
      arr.push({ srcUrl: s.bookSourceUrl, srcName: s.bookSourceName, books: list.slice(0, 5) });
      this.changeGroups = arr;
    });
    this.changeSearching = false;
  }

  // 选择候选书：迁移阅读进度与书架标记到新 bookUrl，重载当前详情页
  async applyChange(sb: SearchBook): Promise<void> {
    if (sb.bookUrl === this.p.bookUrl) {
      this.showChangePanel = false;
      return;
    }
    const oldBook = await getBook(this.p.bookUrl);
    const oldSrcName = this.src !== null ? this.src.bookSourceName : this.p.sourceUrl;
    this.changedFrom = oldSrcName;
    // 旧条目移出书架（避免书架出现同名两本）
    if (oldBook !== null && oldBook.inShelf === 1) {
      await removeFromShelf(this.p.bookUrl);
    }
    // 切换路由参数 → 重载详情
    this.p.bookUrl = sb.bookUrl;
    this.p.tocUrl = sb.tocUrl.length > 0 ? sb.tocUrl : sb.bookUrl;
    this.p.sourceUrl = sb.sourceUrl;
    this.p.name = sb.name;
    this.p.author = sb.author;
    this.p.intro = sb.intro;
    this.p.kind = sb.kind;
    this.p.coverUrl = sb.coverUrl;
    this.p.lastChapter = sb.lastChapter;
    this.p.updateTime = sb.updateTime;
    this.book = null;
    this.chapters = [];
    this.tocError = '';
    this.cachedCount = countCached(this.p.bookUrl);
    this.showChangePanel = false;
    await this.init();
    // 迁移阅读进度（新源进度落后于旧源时用旧进度）
    if (oldBook !== null && oldBook.durChapterIndex > 0) {
      const nb = await getBook(this.p.bookUrl);
      if (nb !== null && oldBook.durChapterIndex > nb.durChapterIndex) {
        nb.durChapterIndex = oldBook.durChapterIndex;
        nb.durChapterPos = oldBook.durChapterPos;
        nb.durChapterTitle = oldBook.durChapterTitle;
        await upsertBook(nb);
        this.book = nb;
      }
    }
    // 旧书在书架 → 新书自动入架（换源不打断书架）
    if (oldBook !== null && oldBook.inShelf === 1) {
      const nb2 = await getBook(this.p.bookUrl);
      if (nb2 !== null && nb2.inShelf !== 1) {
        nb2.inShelf = 1;
        nb2.addTime = oldBook.addTime;
        await upsertBook(nb2);
      }
    }
    await this.checkShelf();
    AppStorage.setOrCreate('shelfRefresh', Date.now());
    promptAction.showToast({ message: '已从「' + this.changedFrom + '」换到「' +
      (this.src !== null ? this.src.bookSourceName : sb.sourceName) + '」', duration: 2600 });
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        // 顶栏
        Row({ space: 10 }) {
          Text('‹ 返回').fontSize(16).fontColor(Theme.ACCENT)
            .onClick(() => {
              router.back();
            })
          Text(this.p.name).fontSize(16).fontWeight(FontWeight.Medium)
            .fontColor(Theme.LIGHT_TEXT).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%').height(46 + this.safeTop).padding({ left: 14, right: 14, top: this.safeTop })

        // 书籍信息
        Row({ space: 12 }) {
          if ((this.book !== null && this.book.coverUrl.length > 0) || this.p.coverUrl.length > 0) {
            Image(this.book !== null && this.book.coverUrl.length > 0 ? this.book.coverUrl : this.p.coverUrl)
              .width(84).height(112).borderRadius(6).objectFit(ImageFit.Cover)
          } else {
            Column() {
              Text(this.p.name.substring(0, 6)).fontSize(14).fontColor(Color.White).maxLines(3)
            }
            .width(84).height(112).borderRadius(6).backgroundColor(Theme.ACCENT)
            .justifyContent(FlexAlign.Center).padding(6)
          }
          Column({ space: 5 }) {
            Text(this.book !== null ? this.book.name : this.p.name)
              .fontSize(18).fontWeight(FontWeight.Bold).fontColor(Theme.LIGHT_TEXT)
            Text(this.book !== null ? this.book.author : this.p.author)
              .fontSize(13).fontColor(Theme.LIGHT_SUB)
            if (this.book !== null && this.book.kind.length > 0) {
              Text(this.book.kind).fontSize(12).fontColor(Theme.LIGHT_SUB)
            }
            if (this.book !== null && this.book.updateTime.length > 0) {
              Text('更新：' + this.book.updateTime).fontSize(12).fontColor(Theme.LIGHT_SUB)
            }
            if (this.book !== null && this.book.lastChapter.length > 0) {
              Text('最新：' + this.book.lastChapter).fontSize(12).fontColor(Theme.LIGHT_SUB)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Start)
        }
        .width('100%').padding(14)

        // 简介（可展开）
        if (this.book !== null && this.book.intro.length > 0) {
          Column() {
            Text(this.book.intro)
              .fontSize(13).fontColor(Theme.LIGHT_SUB)
              .maxLines(this.introFull ? 100 : 3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .onClick(() => {
                this.introFull = !this.introFull;
              })
          }
          .width('100%').padding({ left: 14, right: 14, bottom: 8 })
        }

        // 操作按钮行：阅读为主 CTA，辅以换源/缓存/书架
        Row({ space: 8 }) {
          Button(this.book !== null && this.book.durChapterTitle.length > 0 ? '续读' : '开始阅读')
            .layoutWeight(2).height(40).fontSize(15)
            .backgroundColor(Theme.ACCENT)
            .borderRadius(20)
            .onClick(() => {
              this.openRead(-1);
            })
          Button('换源')
            .layoutWeight(1).height(40).fontSize(13)
            .backgroundColor('#EDE7DD').fontColor('#5D4037')
            .borderRadius(20)
            .onClick(() => {
              this.openChangePanel();
            })
          Button(this.caching ? ('缓存 ' + this.cacheDone) : ('缓存 ' + this.cachedCount))
            .layoutWeight(1).height(40).fontSize(13)
            .backgroundColor('#EDE7DD').fontColor('#5D4037')
            .borderRadius(20)
            .onClick(() => {
              this.openCachePanel();
            })
          Button(this.inShelf ? '✓ 在架' : '+ 书架')
            .layoutWeight(1).height(40).fontSize(13)
            .backgroundColor('#EDE7DD').fontColor(this.inShelf ? '#2E7D32' : '#5D4037')
            .borderRadius(20)
            .onClick(() => {
              this.toggleShelf();
            })
        }
        .width('100%').padding({ left: 14, right: 14, bottom: 10 })

        // 目录
        Row({ space: 8 }) {
          Text('目录').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
          if (this.chapters.length > 0) {
            Text('(' + this.chapters.length + '章)').fontSize(12).fontColor(Theme.LIGHT_SUB)
          }
          Blank()
          Text(this.tocLoading ? '加载中…' : '刷新目录')
            .fontSize(12).fontColor(Theme.ACCENT)
            .onClick(() => {
              this.loadChapters(true);
            })
        }
        .width('100%').padding({ left: 14, right: 14, top: 4, bottom: 6 })

        if (this.tocError.length > 0 && !this.tocLoading) {
          Text(this.tocError).fontSize(12).fontColor(Theme.DANGER).padding({ left: 14, right: 14 })
        }

        if (this.tocLoading) {
          Column() {
            LoadingProgress().width(36).height(36)
          }
          .layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(this.chapters, (c: BookChapter, idx: number) => {
              ListItem() {
                Row() {
                  Text(c.title)
                    .fontSize(14)
                    .fontColor(this.book !== null && this.book.durChapterIndex === idx ? Theme.ACCENT : Theme.LIGHT_TEXT)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                }
                .width('100%').padding({ left: 14, right: 14, top: 9, bottom: 9 })
                .onClick(() => {
                  this.openRead(idx);
                })
              }
            }, (c: BookChapter) => c.url + '_' + c.index)
          }
          .divider({ strokeWidth: 0.5, color: '#E5E5E5' })
          .padding({ bottom: this.safeBottom })
          .layoutWeight(1)
        }
      }
      .width('100%').height('100%')

      // 换源面板（底部弹层）——scrim 必须 justifyContent(End)，否则全屏 Column 内面板默认顶对齐，
      // 卡片会顶进状态栏与手机信息栏重叠
      if (this.showChangePanel) {
        Column() {
          Column() {
            this.ChangePanel()
          }
          .width('100%').backgroundColor(Color.White)
          .borderRadius({ topLeft: 14, topRight: 14 })
          .padding({ left: 16, right: 16, top: 14, bottom: 10 + this.safeBottom })
          .constraintSize({ maxHeight: '78%' })
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.End)
        .backgroundColor('#66000000')
        .onClick(() => {
          this.showChangePanel = false;
        })
      }

      // 缓存管理面板（底部弹层）
      if (this.showCachePanel) {
        Column() {
          Column({ space: 0 }) {
            this.CachePanel()
          }
          .width('100%').backgroundColor(Color.White)
          .borderRadius({ topLeft: 14, topRight: 14 })
          .padding({ left: 16, right: 16, top: 16, bottom: 16 + this.safeBottom })
          .constraintSize({ maxHeight: '78%' })
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.End)
        .backgroundColor('#66000000')
        .onClick(() => {
          if (!this.caching) {
            this.showCachePanel = false;
          }
        })
      }
    }
    .width('100%').height('100%').backgroundColor(Theme.LIGHT_BG)
  }

  @Builder
  CachePanel() {
    Row() {
      Text('缓存管理').fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
      Blank()
      Text('已缓存 ' + this.cachedCount + '/' + this.chapters.length + ' 章')
        .fontSize(12).fontColor(Theme.LIGHT_SUB)
    }
    .width('100%').margin({ bottom: 12 })

    // 范围输入
    Row({ space: 8 }) {
      Text('第').fontSize(13).fontColor(Theme.LIGHT_TEXT)
      TextInput({ text: this.cacheFrom })
        .type(InputType.Number).fontSize(13).height(34).width(70)
        .onChange((v: string) => {
          this.cacheFrom = v;
        })
      Text('章 至 第').fontSize(13).fontColor(Theme.LIGHT_TEXT)
      TextInput({ text: this.cacheTo })
        .type(InputType.Number).fontSize(13).height(34).width(70)
        .onChange((v: string) => {
          this.cacheTo = v;
        })
      Text('章').fontSize(13).fontColor(Theme.LIGHT_TEXT)
      Blank()
      Button('全书').height(32).fontSize(12).backgroundColor('#7A8FA6')
        .onClick(() => {
          this.cacheFrom = '1';
          this.cacheTo = String(this.chapters.length);
        })
    }
    .width('100%').margin({ bottom: 12 })

    // 操作按钮
    Row({ space: 8 }) {
      Button(this.caching && !this.cachePaused ? '缓存中…' : '开始缓存')
        .layoutWeight(1).height(38).fontSize(13)
        .backgroundColor(this.caching ? '#7A8FA6' : Theme.ACCENT)
        .enabled(!this.caching)
        .onClick(() => {
          const r = this.parseRange();
          if (r[0] === 1) {
            this.startCache(r[1], r[2]);
          }
        })
      Button(this.cachePaused ? '继续' : '暂停')
        .layoutWeight(1).height(38).fontSize(13)
        .backgroundColor(this.caching ? '#B7846A' : '#7A8FA6')
        .enabled(this.caching)
        .onClick(() => {
          this.togglePauseCache();
        })
      Button('停止')
        .layoutWeight(1).height(38).fontSize(13)
        .backgroundColor(this.caching ? Theme.DANGER : '#7A8FA6')
        .enabled(this.caching)
        .onClick(() => {
          this.stopCache();
        })
    }
    .width('100%').margin({ bottom: 12 })

    // 删除操作
    Row({ space: 8 }) {
      Button('删除该范围缓存')
        .layoutWeight(1).height(38).fontSize(13)
        .backgroundColor('#8A6D6D')
        .enabled(!this.caching)
        .onClick(() => {
          const r = this.parseRange();
          if (r[0] === 1) {
            this.deleteCacheRange(r[1], r[2]);
          }
        })
      Button('清空本书缓存')
        .layoutWeight(1).height(38).fontSize(13)
        .backgroundColor(Theme.DANGER)
        .onClick(() => {
          this.deleteAllCache();
        })
    }
    .width('100%').margin({ bottom: 12 })

    if (this.cacheMsg.length > 0) {
      Text(this.cacheMsg).fontSize(13).fontColor(Theme.ACCENT).width('100%')
    }

    Button('关闭')
      .width('100%').height(38).fontSize(13).backgroundColor('#7A8FA6')
      .margin({ top: 10 })
      .onClick(() => {
        if (!this.caching) {
          this.showCachePanel = false;
        } else {
          promptAction.showToast({ message: '缓存进行中，请先停止' });
        }
      })
  }

  @Builder
  ChangePanel() {
    Row() {
      Text('换源').fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
      Text('当前：' + (this.src !== null ? this.src.bookSourceName : '未知源'))
        .fontSize(11).fontColor(Theme.LIGHT_SUB).margin({ left: 8 })
      Blank()
      if (this.changeSearching) {
        Text('检索中 ' + this.changeTotal + '/…').fontSize(12).fontColor(Theme.LIGHT_SUB)
        LoadingProgress().width(16).height(16).margin({ left: 6 })
      } else if (this.changeGroups.length > 0) {
        Text(this.changeGroups.length + ' 个源有结果').fontSize(12).fontColor(Theme.LIGHT_SUB)
      }
      Text('⟳').fontSize(16).fontColor(Theme.ACCENT).margin({ left: 10 })
        .onClick(() => {
          this.doChangeSearch();
        })
    }
    .width('100%').margin({ bottom: 8 })

    Text('按书名并发检索其它书源，作者匹配排前；点选后阅读进度自动迁移')
      .fontSize(11).fontColor(Theme.LIGHT_SUB).width('100%').margin({ bottom: 6 })

    if (!this.changeSearching && this.changeGroups.length === 0) {
      Column({ space: 6 }) {
        Text('没有找到其它书源的同名书籍').fontSize(13).fontColor(Theme.LIGHT_SUB)
        Text('可能原因：其它源均无此书 / 反爬限流 / 作者名不一致')
          .fontSize(11).fontColor('#9E9E9E')
        Button('重试').height(32).fontSize(12).backgroundColor('#7A8FA6')
          .onClick(() => {
            this.doChangeSearch();
          })
      }
      .width('100%').padding(18).justifyContent(FlexAlign.Center)
    } else {
      List({ space: 6 }) {
        ForEach(this.changeGroups, (g: ChangeGroup) => {
          ListItem() {
            Column({ space: 4 }) {
              Text(g.srcName)
                .fontSize(12).fontWeight(FontWeight.Medium).fontColor(Theme.ACCENT)
                .width('100%')
              ForEach(g.books, (sb: SearchBook) => {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(sb.name).fontSize(13).fontColor(Theme.LIGHT_TEXT)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Row({ space: 8 }) {
                      Text(sb.author.length > 0 ? sb.author : '佚名')
                        .fontSize(11).fontColor(Theme.LIGHT_SUB)
                      if (sb.lastChapter.length > 0) {
                        Text('最新：' + sb.lastChapter)
                          .fontSize(10).fontColor('#9E9E9E')
                          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                    }
                    .width('100%')
                  }
                  .layoutWeight(1).alignItems(HorizontalAlign.Start)
                  Text('换到该源')
                    .fontSize(12).fontColor(Color.White)
                    .backgroundColor(Theme.ACCENT)
                    .borderRadius(12)
                    .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                }
                .width('100%').padding(8)
                .backgroundColor('#F5F1EA')
                .borderRadius(8)
                .onClick(() => {
                  this.applyChange(sb);
                })
              }, (sb: SearchBook) => sb.bookUrl)
            }
            .width('100%').alignItems(HorizontalAlign.Start)
          }
        }, (g: ChangeGroup) => g.srcUrl)
      }
      .height(360)
      .scrollBar(BarState.Auto)
    }

    Button('关闭')
      .width('100%').height(36).fontSize(13).backgroundColor('#7A8FA6')
      .margin({ top: 8 })
      .onClick(() => {
        this.showChangePanel = false;
      })
  }
}
