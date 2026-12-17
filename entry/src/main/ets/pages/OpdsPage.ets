// OPDS 书库页
// ------------------------------------------------------------------
// 一级：书库列表（可添加/删除书库，支持 HTTP Basic 账号）
// 二级：目录导航（分类进下一层，可返回上级）、搜索、书籍条目
// 点书籍：下载（TXT/EPUB）→ 解析分章 → 入库 → 直接阅读 / 稍后阅读
// 下载后的书籍与在线书走同一套本地章节缓存，离线可读。

import { promptAction, router } from '@kit.ArkUI';
import { BookChapter, emptyBook } from '../model/Models';
import { upsertBook, saveToc, getBook } from '../core/DbHelper';
import { BookRouteParams, pushRead } from '../common/Router';
import { ttsControl } from '../tts/TtsControl';
import {
  OpdsCatalog, OpdsEntry, OpdsFeed, loadOpdsCatalogs, saveOpdsCatalogs, fetchFeed, prefetchFeed,
  searchUrlOf, downloadTo, parseEpub, splitTxtChapters, htmlToText, saveLocalChapters, opdsBookUrl,
  opdsTempDir, cleanTemp, removeTree, extOf, isSupported, readTextAuto, OPDS_SOURCE_URL,
  OPDS_SOURCE_NAME, ParsedChapter
} from '../core/Opds';

const BROWN: string = '#795548';
const RED: string = '#E53935';
const T1: string = '#212121';
const T3: string = '#9E9E9E';
const LINE: string = '#EEEEEE';

class Crumb {
  url: string = '';
  title: string = '';
}

@Entry
@Component
struct OpdsPage {
  @State catalogs: OpdsCatalog[] = [];
  @State cur: OpdsCatalog | null = null;
  @State feed: OpdsFeed = new OpdsFeed();
  @State crumbs: Crumb[] = [];
  @State keywords: string = '';
  @State loading: boolean = false;
  @State notice: string = '';
  @State busyMsg: string = '';
  // 新增书库弹层
  @State addVisible: boolean = false;
  @State inTitle: string = '';
  @State inUrl: string = '';
  @State inUser: string = '';
  @State inPass: string = '';
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  aboutToAppear(): void {
    ttsControl.autoFloatShow(); // 朗读中进入本页：自动弹出悬浮小窗
    this.reloadCatalogs();
  }

  async reloadCatalogs(): Promise<void> {
    this.catalogs = await loadOpdsCatalogs();
  }

  // ---------- 书库管理 ----------
  openCatalog(c: OpdsCatalog): void {
    this.cur = c;
    this.crumbs = [];
    this.loadFeed(c.url, c.title.length > 0 ? c.title : c.url, false);
  }

  async loadFeed(url: string, title: string, force: boolean): Promise<void> {
    const c = this.cur;
    if (c === null) {
      return;
    }
    this.loading = true;
    this.notice = '';
    const f = await fetchFeed(c, url, force);
    this.loading = false;
    if (f.error.length > 0) {
      this.notice = '打开失败：' + f.error;
      return;
    }
    this.feed = f;
    const cr = new Crumb();
    cr.url = url;
    cr.title = title;
    const list = this.crumbs.slice();
    // ↻ 刷新顶部同 URL：不重复压面包屑
    if (list.length === 0 || list[list.length - 1].url !== url) {
      list.push(cr);
    }
    this.crumbs = list;
    // 后台预取下一页：用户点「下一页」时直接命中缓存秒开
    prefetchFeed(c, f.nextUrl);
  }

  async goEntry(e: OpdsEntry): Promise<void> {
    // 有下载链接就当作「书」；纯导航（分类/子目录）才继续往下钻
    if (e.acqUrl.length > 0) {
      this.askBook(e);
    } else if (e.navUrl.length > 0) {
      await this.loadFeed(e.navUrl, e.title, false);
    }
  }

  goUp(): void {
    if (this.crumbs.length <= 1) {
      this.cur = null;
      this.feed = new OpdsFeed();
      this.crumbs = [];
      this.reloadCatalogs();
      return;
    }
    const list = this.crumbs.slice();
    list.pop();
    this.crumbs = list;
    const top = list[list.length - 1];
    this.loadFeed(top.url, top.title, false);
  }

  async doSearch(): Promise<void> {
    const kw = this.keywords.trim();
    if (kw.length === 0) {
      return;
    }
    const c = this.cur;
    if (c === null) {
      return;
    }
    const u = searchUrlOf(c, this.feed.searchUrl, kw);
    if (u.length === 0) {
      this.notice = '该书库未提供 OPDS 搜索模板（rel="search"）';
      return;
    }
    await this.loadFeed(u, '搜索：' + kw, false);
  }

  async addCatalog(): Promise<void> {
    const url = this.inUrl.trim();
    if (url.length === 0 || !/^https?:\/\//.test(url)) {
      promptAction.showToast({ message: '请填写 http(s):// 开头的 OPDS 地址' });
      return;
    }
    const c = new OpdsCatalog();
    c.title = this.inTitle.trim().length > 0 ? this.inTitle.trim() : url;
    c.url = url;
    c.user = this.inUser.trim();
    c.pass = this.inPass;
    c.id = 'opds_' + Date.now();
    const list = await loadOpdsCatalogs();
    list.push(c);
    await saveOpdsCatalogs(list);
    this.addVisible = false;
    this.inTitle = '';
    this.inUrl = '';
    this.inUser = '';
    this.inPass = '';
    await this.reloadCatalogs();
    // 顺手校验一次可达性
    const f = await fetchFeed(c, c.url);
    promptAction.showToast({
      message: f.error.length > 0 ? ('已保存，但打开失败：' + f.error) : ('已添加：' + f.title + '（' + f.entries.length + ' 项）'),
      duration: 3000
    });
  }

  // 常用公共 OPDS 书库：一键添加（可直接用来验证接入是否通）
  async quickAdd(title: string, url: string): Promise<void> {
    const list = await loadOpdsCatalogs();
    for (const x of list) {
      if (x.url === url) {
        promptAction.showToast({ message: '该书库已在列表中' });
        return;
      }
    }
    const c = new OpdsCatalog();
    c.title = title;
    c.url = url;
    c.id = 'opds_' + Date.now();
    list.push(c);
    await saveOpdsCatalogs(list);
    await this.reloadCatalogs();
    promptAction.showToast({ message: '已添加：' + title + '，点它开始浏览', duration: 2500 });
  }

  async removeCatalog(c: OpdsCatalog): Promise<void> {    const res = await promptAction.showDialog({
      title: '删除书库',
      message: '仅移除书库地址，已下载的书不会被删除。',
      buttons: [{ text: '取消', color: T3 }, { text: '删除', color: RED }]
    });
    if (res.index !== 1) {
      return;
    }
    const list = (await loadOpdsCatalogs()).filter((x: OpdsCatalog): boolean => x.id !== c.id);
    await saveOpdsCatalogs(list);
    await this.reloadCatalogs();
  }

  // ---------- 下载入库 ----------
  askBook(e: OpdsEntry): void {
    const ext = extOf(e.acqUrl, e.acqType);
    if (!isSupported(e.acqType, ext)) {
      promptAction.showToast({
        message: '暂不支持该格式（' + (e.acqType.length > 0 ? e.acqType : ext) + '），目前仅支持 TXT / EPUB',
        duration: 3000
      });
      return;
    }
    promptAction.showActionMenu({
      title: e.title,
      buttons: [
        { text: '下载并阅读', color: RED },
        { text: '下载加入书架', color: T1 }
      ]
    }).then((r: promptAction.ActionMenuSuccessResponse) => {
      this.download(e, r.index === 0);
    }).catch(() => {
    });
  }

  async download(e: OpdsEntry, readNow: boolean): Promise<void> {
    const c = this.cur;
    if (c === null) {
      return;
    }
    const ext = extOf(e.acqUrl, e.acqType);
    this.busyMsg = '正在下载：' + e.title;
    const tmpDir = opdsTempDir();
    const tmpFile = tmpDir + '/dl_' + Date.now() + '.' + (ext.length > 0 ? ext : 'bin');
    let workDir = '';
    try {
      await downloadTo(c, e.acqUrl, tmpFile);
      this.busyMsg = '正在解析：' + e.title;
      let chapters: ParsedChapter[] = [];
      if (ext === 'epub' || e.acqType.indexOf('epub') >= 0) {
        workDir = tmpDir + '/unzip_' + Date.now();
        chapters = await parseEpub(tmpFile, workDir, e.title);
      } else {
        // TXT：读文本（自动识别 UTF-8 / GBK）再按章节标题切分
        const text = readTextAuto(tmpFile);
        chapters = splitTxtChapters(htmlToText(text), e.title);
      }
      if (chapters.length === 0) {
        throw new Error('未解析出章节');
      }
      const bookUrl = opdsBookUrl(e.acqUrl);
      const toc: BookChapter[] = saveLocalChapters(bookUrl, chapters);
      const b = emptyBook();
      b.bookUrl = bookUrl;
      b.name = e.title.length > 0 ? e.title : '未命名';
      b.author = e.author;
      b.intro = e.summary;
      b.coverUrl = e.cover;
      b.tocUrl = e.acqUrl;
      b.sourceUrl = OPDS_SOURCE_URL;
      b.sourceName = c.title.length > 0 ? c.title : OPDS_SOURCE_NAME;
      b.lastChapter = toc.length > 0 ? toc[toc.length - 1].title : '';
      b.inShelf = 1;
      b.addTime = Date.now();
      b.lastReadTime = Date.now();
      b.durChapterIndex = 0;
      b.durChapterTitle = toc.length > 0 ? toc[0].title : '';
      const old = await getBook(bookUrl);
      if (old !== null && old.durChapterIndex > 0 && old.durChapterIndex < toc.length) {
        b.durChapterIndex = old.durChapterIndex;
        b.durChapterTitle = old.durChapterTitle;
      }
      await upsertBook(b);
      await saveToc(bookUrl, toc);
      this.busyMsg = '';
      cleanTemp(tmpFile);
      if (workDir.length > 0) {
        removeTree(workDir);
      }
      AppStorage.setOrCreate('shelfRefresh', Date.now());
      promptAction.showToast({ message: '已加入书架：' + b.name + '（' + toc.length + ' 章）', duration: 2500 });
      if (readNow) {
        const p = new BookRouteParams();
        p.bookUrl = bookUrl;
        p.tocUrl = e.acqUrl;
        p.sourceUrl = OPDS_SOURCE_URL;
        p.name = b.name;
        p.author = b.author;
        p.coverUrl = e.cover;
        p.startIndex = b.durChapterIndex;
        pushRead(p);
      }
    } catch (err) {
      this.busyMsg = '';
      cleanTemp(tmpFile);
      if (workDir.length > 0) {
        removeTree(workDir);
      }
      promptAction.showToast({ message: '下载/解析失败：' + (err instanceof Error ? err.message : String(err)), duration: 3500 });
    }
  }

  typeLabel(e: OpdsEntry): string {
    const ext = extOf(e.acqUrl, e.acqType);
    if (ext.length > 0) {
      return ext.toUpperCase();
    }
    if (e.navUrl.length > 0) {
      return '目录';
    }
    return '未知';
  }

  // ---------- UI ----------
  @Builder
  topBar() {
    Row({ space: 6 }) {
      Text('‹')
        .fontSize(26).fontColor('#FFFFFF')
        .width(34).height(34).textAlign(TextAlign.Center)
        .onClick(() => {
          if (this.cur !== null) {
            this.goUp();
          } else {
            router.back();
          }
        })
      Column({ space: 1 }) {
        Text(this.crumbs.length > 0 ? this.crumbs[this.crumbs.length - 1].title : 'OPDS 书库')
          .fontSize(16).fontColor('#FFFFFF').maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.crumbs.length > 1) {
          Text('第 ' + this.crumbs.length + ' 层 · 点‹返回上级')
            .fontSize(10).fontColor('#E8DCD4')
        } else if (this.cur !== null) {
          Text(this.cur.url).fontSize(10).fontColor('#E8DCD4').maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (this.cur === null) {
        Text('＋')
          .fontSize(22).fontColor('#FFFFFF')
          .width(38).height(34).textAlign(TextAlign.Center)
          .onClick(() => {
            this.addVisible = true;
          })
      } else {
        Text('↻')
          .fontSize(17).fontColor('#FFFFFF')
          .width(34).height(34).textAlign(TextAlign.Center)
          .onClick(() => {
            const top = this.crumbs[this.crumbs.length - 1];
            this.loadFeed(top.url, top.title, true);
          })
      }
    }
    .width('100%').height(52 + this.safeTop).padding({ left: 6, right: 6, top: this.safeTop })
    .backgroundColor(BROWN)
  }

  @Builder
  catalogRow(c: OpdsCatalog) {
    Row({ space: 10 }) {
      Text('▤').fontSize(18).fontColor(RED).width(26).textAlign(TextAlign.Center)
      Column({ space: 3 }) {
        Text(c.title.length > 0 ? c.title : c.url)
          .fontSize(15).fontColor(T1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(c.url).fontSize(11).fontColor(T3).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text('›').fontSize(18).fontColor('#BDBDBD')
    }
    .width('100%').padding({ left: 14, right: 14, top: 13, bottom: 13 })
    .backgroundColor('#FFFFFF')
    .border({ width: { bottom: 1 }, color: LINE })
    .onClick(() => {
      this.openCatalog(c);
    })
    .gesture(LongPressGesture().onAction(() => {
      this.removeCatalog(c);
    }))
  }

  @Builder
  entryRow(e: OpdsEntry) {
    Row({ space: 10 }) {
      if (e.cover.length > 0) {
        Image(e.cover).width(48).height(66).borderRadius(4).objectFit(ImageFit.Cover)
          .backgroundColor('#EFEFEF')
      } else if (e.navUrl.length > 0 && e.acqUrl.length === 0) {
        Column() {
          Text('▤').fontSize(20).fontColor('#8D6E63')
        }
        .width(48).height(66).borderRadius(4).backgroundColor('#F5F0EC')
        .justifyContent(FlexAlign.Center)
      } else {
        Column() {
          Text(e.title.length > 0 ? e.title.substring(0, 1) : '书')
            .fontSize(18).fontColor('#FFFFFF')
        }
        .width(48).height(66).borderRadius(4).backgroundColor('#B39D8F')
        .justifyContent(FlexAlign.Center)
      }
      Column({ space: 4 }) {
        Text(e.title)
          .fontSize(14).fontColor(T1).fontWeight(FontWeight.Medium)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (e.author.length > 0) {
          Text(e.author).fontSize(11).fontColor(T3).maxLines(1)
        }
        if (e.summary.length > 0) {
          Text(e.summary).fontSize(11).fontColor('#9E9E9E')
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        Text(this.typeLabel(e))
          .fontSize(9).fontColor(e.acqUrl.length > 0 ? '#2E7D32' : '#5C6BC0')
          .backgroundColor(e.acqUrl.length > 0 ? '#E8F5E9' : '#E8EAF6')
          .borderRadius(3)
          .padding({ left: 5, right: 5, top: 1, bottom: 1 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(e.navUrl.length > 0 ? '›' : '⇩').fontSize(16).fontColor('#BDBDBD')
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor('#FFFFFF')
    .border({ width: { bottom: 1 }, color: LINE })
    .onClick(() => {
      this.goEntry(e);
    })
  }

  @Builder
  addDialog() {
    Column() {
      Column({ space: 12 }) {
        Text('添加 OPDS 书库').fontSize(16).fontWeight(FontWeight.Medium).fontColor(T1)
        TextInput({ placeholder: '名称（可留空）', text: this.inTitle })
          .height(40).fontSize(14).backgroundColor('#F5F5F5')
          .onChange((v: string) => {
            this.inTitle = v;
          })
        TextInput({ placeholder: 'http(s)://example.com/opds', text: this.inUrl })
          .height(40).fontSize(14).backgroundColor('#F5F5F5')
          .onChange((v: string) => {
            this.inUrl = v;
          })
        TextInput({ placeholder: '用户名（可选）', text: this.inUser })
          .height(40).fontSize(14).backgroundColor('#F5F5F5')
          .onChange((v: string) => {
            this.inUser = v;
          })
        TextInput({ placeholder: '密码（可选）', text: this.inPass })
          .height(40).fontSize(14).backgroundColor('#F5F5F5').type(InputType.Password)
          .onChange((v: string) => {
            this.inPass = v;
          })
        Row({ space: 10 }) {
          Button('取消').height(36).layoutWeight(1)
            .backgroundColor('#EEEEEE').fontColor(T1).fontSize(14)
            .onClick(() => {
              this.addVisible = false;
            })
          Button('保存').height(36).layoutWeight(1)
            .backgroundColor(RED).fontSize(14)
            .onClick(() => {
              this.addCatalog();
            })
        }
        .width('100%')
      }
      .width('86%')
      .padding(18)
      .backgroundColor('#FFFFFF')
      .borderRadius(12)
    }
    .width('100%').height('100%')
    .backgroundColor('rgba(0,0,0,0.35)')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Stack() {
      Column() {
        this.topBar()

        if (this.cur === null) {
          // ===== 书库列表 =====
          if (this.catalogs.length === 0) {
            Column({ space: 10 }) {
              Text('▤').fontSize(44).fontColor('#D7CCC8')
              Text('还没有 OPDS 书库').fontSize(15).fontColor('#616161')
              Text('点右上角 ＋ 添加，例如 Calibre-Web / COPS 的 /opds 地址')
                .fontSize(11).fontColor('#9E9E9E').textAlign(TextAlign.Center)
                .padding({ left: 40, right: 40 })
              Button('添加书库').height(36).backgroundColor(RED).fontSize(14)
                .onClick(() => {
                  this.addVisible = true;
                })
              Text('或一键添加公共书库').fontSize(11).fontColor('#9E9E9E')
                .margin({ top: 6 })
              Row({ space: 8 }) {
                Text('Project Gutenberg')
                  .fontSize(11).fontColor('#5D4037')
                  .backgroundColor('#EFEBE9').borderRadius(12)
                  .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                  .onClick(() => {
                    this.quickAdd('Project Gutenberg', 'https://www.gutenberg.org/ebooks.opds/');
                  })
                Text('Internet Archive')
                  .fontSize(11).fontColor('#5D4037')
                  .backgroundColor('#EFEBE9').borderRadius(12)
                  .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                  .onClick(() => {
                    this.quickAdd('Internet Archive', 'https://archive.org/services/opds');
                  })
                Text('Feedbooks')
                  .fontSize(11).fontColor('#5D4037')
                  .backgroundColor('#EFEBE9').borderRadius(12)
                  .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                  .onClick(() => {
                    this.quickAdd('Feedbooks', 'https://www.feedbooks.com/catalog.atom');
                  })
              }
            }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
          } else {
            List() {
              ForEach(this.catalogs, (c: OpdsCatalog) => {
                ListItem() {
                  this.catalogRow(c)
                }
              }, (c: OpdsCatalog) => c.id)
            }
            .width('100%').layoutWeight(1)
            .padding({ bottom: this.safeBottom })
            .divider({ strokeWidth: 0 })
            .scrollBar(BarState.Off)
          }
          Text('长按书库可删除 · 支持 OPDS 1.x（Atom）')
            .fontSize(10).fontColor('#BDBDBD')
            .width('100%').textAlign(TextAlign.Center)
            .padding({ top: 8, bottom: 12 + this.safeBottom })
        } else {
          // ===== 目录 / 条目 =====
          Row({ space: 8 }) {
            TextInput({ placeholder: '在本书库内搜索…', text: this.keywords })
              .height(36).fontSize(13).layoutWeight(1)
              .backgroundColor('#F2F2F2')
              .onChange((v: string) => {
                this.keywords = v;
              })
              .onSubmit(() => {
                this.doSearch();
              })
            Text('搜索')
              .fontSize(13).fontColor(RED)
              .padding({ left: 10, right: 4, top: 8, bottom: 8 })
              .onClick(() => {
                this.doSearch();
              })
          }
          .width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .backgroundColor('#FAFAFA')

          if (this.loading) {
            Column() {
              LoadingProgress().width(40).height(40)
            }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
          } else if (this.notice.length > 0) {
            Column({ space: 10 }) {
              Text(this.notice).fontSize(12).fontColor('#C0392B').textAlign(TextAlign.Center)
                .padding({ left: 24, right: 24 })
              Button('重试').height(34).backgroundColor('#EEEEEE').fontColor(T1).fontSize(13)
                .onClick(() => {
                  const top = this.crumbs[this.crumbs.length - 1];
                  this.loadFeed(top.url, top.title, true);
                })
            }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
          } else if (this.feed.entries.length === 0) {
            Column({ space: 8 }) {
              Text('这个目录下没有条目').fontSize(13).fontColor('#9E9E9E')
            }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
          } else {
            List() {
              ForEach(this.feed.entries, (e: OpdsEntry, i: number) => {
                ListItem() {
                  this.entryRow(e)
                }
              }, (e: OpdsEntry, i: number) => 'e_' + i + '_' + e.title)
              if (this.feed.nextUrl.length > 0) {
                ListItem() {
                  Row() {
                    Text('下一页 ›').fontSize(13).fontColor(RED)
                  }
                  .width('100%').height(44).justifyContent(FlexAlign.Center)
                  .onClick(() => {
                    this.loadFeed(this.feed.nextUrl, '下一页', false);
                  })
                }
              }
            }
            .width('100%').layoutWeight(1)
            .padding({ bottom: this.safeBottom })
            .divider({ strokeWidth: 0 })
            .scrollBar(BarState.Off)
          }
        }
      }
      .width('100%').height('100%')
      .backgroundColor('#F5F5F5')

      // 下载 / 解析进度
      if (this.busyMsg.length > 0) {
        Column({ space: 10 }) {
          LoadingProgress().width(42).height(42).color('#FFFFFF')
          Text(this.busyMsg).fontSize(13).fontColor('#FFFFFF')
            .maxLines(2).textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
        }
        .width('100%').height('100%')
        .backgroundColor('rgba(0,0,0,0.45)')
        .justifyContent(FlexAlign.Center)
      }

      if (this.addVisible) {
        this.addDialog()
      }
    }
    .width('100%').height('100%')
  }
}
