// 阅读页 v3（同步高保真原型 legado-reader-full.html）：
// - 边距：正文底部留白 + 页脚避让手势条安全区（不再贴屏幕边框）
// - 翻页：覆盖 cover / 滑动 slide / 仿真 sim(3D 翻转) / 滚动 scroll / 无动画 none
//   修复旧版「页末文字被页脚截断 / 正文大面积留白 / 页脚随动画漂移」问题：
//   动画覆盖层与正文区完全对齐（同样的顶部 44 + 底部页脚安全区），整屏纸面只渲染一份
// - 朗读栏：改为阅读页内嵌的精美控制面板（封面 / 书名章节 / 进度 / 五大控件 /
//   定时·倍速·音色·悬浮窗 / 定时滑块），与独立听书页 TtsPage 视觉一致；
//   面板状态全部来自 ttsControl + AppStorage（本页不直接碰 globalTts）
// - 阅读设置 v2（PREF_READ_V2）沿用；分页按物理行切分

import { promptAction, router, window, font } from '@kit.ArkUI';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { Book, BookChapter, BookSource } from '../model/Models';
import { loadBookSources, getBook, upsertBook, loadToc, tocLooksBroken, saveProgress, saveToc } from '../core/DbHelper';
import { bookToc, searchBook } from '../core/BookSourceManager';
import {
  getChapterContent, prefetchChapters, countCached, cacheBookRange,
  cachePause, cacheResume, cacheCancel, clearBookCache
} from '../core/CacheStore';
import { Consts, Theme, ReadBg, BgPreset } from '../common/Constants';
import { BookRouteParams, routeParams, pushTts } from '../common/Router';
import { getAbilityContext, prefGetString, prefSet } from '../core/AppContext';
import { enterReadingImmersive, leaveReadingImmersive, setOnInsetsChanged, getMainWindow } from '../core/WindowUtil';
import { ReadSettingsV2, loadReadSettingsV2, saveReadSettingsV2 } from '../core/ReadSettings';
import {
  ttsControl, TTS_ACTIVE, TTS_PLAYING, TTS_BOOK, TTS_CHAPTER, TTS_IDX, TTS_TOTAL,
  TTS_SENT, TTS_SENT_TOTAL, TTS_SPEED, TTS_ENGINE, TTS_PERSON, TTS_TIMER, TTS_MODELS,
  TTS_PITCH, TTS_PAUSE, TTS_RULES
} from '../tts/TtsControl';
import { OPDS_SOURCE_URL, OPDS_SOURCE_NAME } from '../core/Opds';
import { ChipV } from '../components/ChipV';

const TOPBAR_H: number = 44;               // 菜单态顶栏高度（全屏阅读时隐藏）
const INFO_H: number = 40;                 // 菜单态章节信息行高度
const FOOTER_H: number = 20;               // 页脚行高
const SAFE_GAP: number = 6;                // 页脚与安全区之间的额外留白（原 12，底部留白过大）

// 换源候选（一个书源命中一条）
class SrcCandidate {
  sourceName: string = '';
  sourceUrl: string = '';
  bookUrl: string = '';
  tocUrl: string = '';
  name: string = '';
  author: string = '';
  lastChapter: string = '';
  current: boolean = false;
}

// 书签（全局存一份，按 bookUrl 归属，便于「我的 → 书签」汇总）
class BookMark {
  bookUrl: string = '';
  bookName: string = '';
  chapterIndex: number = 0;
  chapterTitle: string = '';
  pageIndex: number = 0;
  text: string = '';
  time: number = 0;
}

const BM_KEY: string = 'all_bookmarks';

// 目录懒加载数据源：List 里用 ForEach 会一次性创建全部 ListItem，
// 500+ 章的目录会把 SharedHeap 撑爆（实测 OOM），改 LazyForEach 只创建可见项
class ChapterDataSource implements IDataSource {
  private items: BookChapter[] = [];
  private listeners: DataChangeListener[] = [];

  set(list: BookChapter[]): void {
    this.items = list;
    for (const l of this.listeners) {
      l.onDataReloaded();
    }
  }

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): BookChapter {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i = this.listeners.indexOf(listener);
    if (i >= 0) {
      this.listeners.splice(i, 1);
    }
  }
}

// 替换规则
class ReplaceRule {
  name: string = '';
  from: string = '';
  to: string = '';
}

@Entry
@Component
struct ReadPage {
  @State p: BookRouteParams = new BookRouteParams();
  @State src: BookSource | null = null;
  @State chapters: BookChapter[] = [];
  @State idx: number = 0;
  @State content: string = '';
  @State loading: boolean = true;
  @State error: string = '';
  @State menuVisible: boolean = false;
  // ===== 阅读设置 v2 =====
  @State st: ReadSettingsV2 = new ReadSettingsV2();
  @State fontFamilies: string[] = [];
  @State bgInput: string = '';
  @State textInput: string = '';
  // 界面面板：子行显隐（字体 / 边距 / 信息）与自定义颜色输入
  @State showFontRow: boolean = false;
  @State showMarginRow: boolean = false;
  @State showInfoRow: boolean = false;
  @State customOpen: boolean = false;
  // ===== 分页渲染 =====
  @State paras: string[] = [];
  @State linesAll: string[] = [];
  @State pageStarts: number[] = [0];
  @State pageIdx: number = 0;
  @State curSlice: string[] = [];
  @State sliceBase: number = 0;
  // ===== 翻页动画（覆盖层）=====
  // 统一模型：over 层永远是「最终要盖在屏幕上的那一页」，动画结束时它停在位移 0 的终态，
  // 因此抹掉 over 层不会有位置跳变（旧版残留 baseTx / .animation() 补间 → 回弹）
  @State animating: boolean = false;
  @State overSlice: string[] = [];
  @State overTx: number = 0;          // cover / slide：覆盖层横向位移
  @State overOp: number = 1;          // 透明度（纸背淡出）
  @State overRot: number = 0;         // sim：绕纸边旋转角度
  @State overBack: boolean = false;   // sim：当前渲染的是纸背（镜像+灰化）
  @State simCenterX: string = '0%';   // sim：旋转轴（下一页绕左边，上一页绕右边）
  @State baseTx: number = 0;          // slide：底层旧页滑出位移（挂基础层属性动画，见 baseAnim）
  // ===== 翻页动画 2.0：分段时长/曲线 + 动态阴影 + 底层压暗 =====
  @State animDur: number = 320;       // 覆盖层当前段属性动画时长（每段开始时更新）
  @State animCurve: Curve = Curve.EaseOut;  // 覆盖层当前段动画曲线
  @State ovShadowR: number = 0;       // 覆盖层阴影半径（随页翻起渐深、落下渐浅）
  @State ovShOx: number = 0;          // 覆盖层阴影偏移（贴前缘侧）
  @State dimOp: number = 0;           // 底层黑色压暗蒙层透明度（被页盖住的明暗过渡）
  @State baseAnimDur: number = 0;     // 基础层属性动画时长（0+EaseOut ≈ 瞬时；slide 段设为同步时长）
  @State baseAnimCurve: Curve = Curve.EaseOut;
  // ===== 滚动模式 =====
  @State scrollPct: number = 0;
  // ===== 安全区 =====
  @State safeBottom: number = 0;
  // ===== 朗读栏（内嵌控制面板）=====
  @State audioVisible: boolean = false;
  @State audioSub: string = '';        // '' | 'timer' | 'speed' | 'voice'
  @State ttsStarting: boolean = false;
  @StorageLink(TTS_ACTIVE) ttsActive: boolean = false;
  @StorageLink(TTS_PLAYING) ttsPlaying: boolean = false;
  @StorageLink(TTS_BOOK) ttsBook: string = '';
  @StorageLink(TTS_CHAPTER) ttsChapter: string = '';
  @StorageLink(TTS_IDX) ttsIdx: number = 0;
  @StorageLink(TTS_TOTAL) ttsTotal: number = 0;
  @StorageLink(TTS_SENT) ttsSent: number = 0;
  @StorageLink(TTS_SENT_TOTAL) ttsSentTotal: number = 0;
  @StorageLink(TTS_SPEED) ttsSpeed: number = 1.0;
  @StorageLink(TTS_ENGINE) ttsEngine: string = 'system';
  @StorageLink(TTS_PERSON) ttsPerson: number = 0;
  @StorageLink(TTS_PITCH) ttsPitch: number = 1.0;
  @StorageLink(TTS_PAUSE) ttsPause: number = 60;
  @StorageProp(TTS_RULES) ttsRulesCnt: number = 0;
  @StorageProp(TTS_MODELS) ttsModelsTxt: string = '无';
  @StorageLink(TTS_TIMER) ttsTimer: string = '未设置';
  // ===== 菜单态浮层 / 功能弹层 =====
  @State safeTop: number = 0;
  @State moreVisible: boolean = false;
  @State tocVisible: boolean = false;
  @State tocTab: string = 'toc';          // toc | mark
  // 换源
  @State sourceVisible: boolean = false;
  @State sourceList: SrcCandidate[] = [];
  @State sourceLoading: boolean = false;
  @State sourceMsg: string = '';
  // 离线缓存
  @State cacheVisible: boolean = false;
  @State cacheFrom: string = '';
  @State cacheTo: string = '';
  @State cacheMsg: string = '';
  @State cacheDone: number = 0;
  @State cacheTotal: number = 0;
  @State cacheRunning: boolean = false;
  @State cachePaused: boolean = false;
  @State cachedCount: number = 0;
  // 书签
  @State bookmarks: BookMark[] = [];
  @State replaceCount: number = 0;
  @State keepScreen: boolean = false;
  @State copyOption: CopyOptions = CopyOptions.None;
  private reloading: boolean = false;
  // 时钟
  @State clock: string = '';

  private scroller: Scroller = new Scroller();
  private chapterDs: ChapterDataSource = new ChapterDataSource();
  private viewW: number = 0;
  private viewH: number = 0;
  private pendingLastPage: boolean = false;
  private turnTarget: number = 0;
  private clockTimer: number = -1;

  aboutToAppear(): void {
    this.p = routeParams();
    this.clock = this.nowClock();
    this.clockTimer = setInterval(() => {
      this.clock = this.nowClock();
    }, 30000);
    // v4 窗口策略：全屏切换由 onPageShow/onPageHide 驱动（见下方），
    // aboutToAppear 只注册 avoidAreaChange 回调 + 预读一次安全区。
    setOnInsetsChanged(() => {
      this.computeSafe();
    });
    this.computeSafe();
    this.loadSettings();
    this.init();
  }

  aboutToDisappear(): void {
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.saveNow();
    setOnInsetsChanged(null);
  }

  onPageShow(): void {
    // v4 窗口策略：阅读页可见才切全屏（正文真全屏、占用状态栏区域）。
    // push 到其它界面时 onPageHide 已恢复非沉浸式，返回本页再切回。
    enterReadingImmersive();
    // 从设置页/听书页返回：按当前设置重新应用系统栏
    this.applySystemBar(this.st.hideStatusBar);
    // 阅读页自带听书面板：进入时收起悬浮小窗
    ttsControl.autoFloatHide();
    // 切全屏是异步生效，avoidAreaChange 也会触发 computeSafe；
    // 这里补一次延时兜底，确保分页按最新安全区重算
    setTimeout(() => {
      this.computeSafe();
    }, 120);
  }

  onPageHide(): void {
    // v4：离开阅读页（push 子页 / 退后台）立即恢复非沉浸式 + 还回状态栏，
    // 彻底杜绝「朗读中跳转到其它界面后内容顶进状态栏」。
    leaveReadingImmersive();
    this.saveNow();
  }

  nowClock(): string {
    const d = new Date();
    const hh = d.getHours();
    const mm = d.getMinutes();
    return (hh < 10 ? '0' + hh : String(hh)) + ':' + (mm < 10 ? '0' + String(mm) : String(mm));
  }

  // 有效顶部边距 = 用户设置边距 + 状态栏安全区（隐藏状态栏时安全区为 0）
  effTop(): number {
    return this.st.marginTop + this.safeTop;
  }

  // 底部/手势条安全区（沉浸式下内容不再让出整条空白带，仅页脚避让手势条）
  // v4：优先用 WindowUtil 缓存的主窗口——TTS 悬浮子窗存在时 getLastWindow
  // 会命中子窗，读到的是悬浮窗的（零）avoid area，分页会按错误安全区重算。
  computeSafe(): void {
    const cached = getMainWindow();
    if (cached !== null) {
      this.readAvoidArea(cached);
      return;
    }
    window.getLastWindow(getContext(this)).then((w: window.Window) => {
      this.readAvoidArea(w);
    }).catch(() => {
      this.safeBottom = 0;
    });
  }

  private readAvoidArea(w: window.Window): void {
    try {
      const a = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      this.safeBottom = px2vp(a.bottomRect.height);
      this.safeTop = px2vp(a.topRect.height);
    } catch (e) {
      this.safeBottom = 0;
    }
    if (this.paras.length > 0) {
      this.buildPages(false);
    }
  }

  async loadSettings(): Promise<void> {
    this.st = await loadReadSettingsV2();
    this.bgInput = this.st.bgColor;
    this.textInput = this.st.textColor;
    this.registerLocalFonts();
    this.applySystemBar(this.st.hideStatusBar);
    this.loadRules('replace_rules').then((rs: ReplaceRule[]) => {
      this.replaceCount = rs.length;
    });
    this.loadBookmarks();
    this.applyOtherOptions();
  }

  // 其他设置里的开关落到运行时
  async applyOtherOptions(): Promise<void> {
    const keep = await prefGetString('opt_keepScreen', '0');
    this.keepScreen = keep === '1';
    const lp = await prefGetString('opt_longPress', '0');
    this.copyOption = lp === '1' ? CopyOptions.LocalDevice : CopyOptions.None;
    try {
      const mw = getMainWindow();
      if (mw !== null) {
        mw.setWindowKeepScreenOn(this.keepScreen);
      } else {
        window.getLastWindow(getContext(this)).then((w: window.Window) => {
          w.setWindowKeepScreenOn(this.keepScreen);
        });
      }
    } catch (e) {
      // 忽略
    }
  }

  persistSettings(): void {
    saveReadSettingsV2(this.st);
  }

  // 重新赋值 @State 对象 → 强制整树刷新。
  // 用于「只改样式、不触发重新分页」的设置（加粗 / 段距 / 背景色），
  // 否则 @State 只观测第一层属性，嵌套字段变化不会重绘。
  restate(): void {
    const n = new ReadSettingsV2();
    n.fontSize = this.st.fontSize;
    n.lineHeight = this.st.lineHeight;
    n.letterSpacing = this.st.letterSpacing;
    n.bgPreset = this.st.bgPreset;
    n.bgColor = this.st.bgColor;
    n.textColor = this.st.textColor;
    n.fontFamily = this.st.fontFamily;
    n.pageTurn = this.st.pageTurn;
    n.marginTop = this.st.marginTop;
    n.marginBottom = this.st.marginBottom;
    n.marginLeft = this.st.marginLeft;
    n.marginRight = this.st.marginRight;
    n.hideStatusBar = this.st.hideStatusBar;
    n.showPage = this.st.showPage;
    n.showClock = this.st.showClock;
    n.bold = this.st.bold;
    n.indent = this.st.indent;
    n.paraSpacing = this.st.paraSpacing;
    this.st = n;
  }

  applySystemBar(hideStatus: boolean): void {
    // v4：优先主窗口引用（悬浮子窗存在时 getLastWindow 会命中子窗）
    const apply = (w: window.Window): void => {
      try {
        w.setWindowSystemBarEnable(hideStatus ? ['navigation'] : ['status', 'navigation']);
        w.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          navigationBarColor: '#00000000',
          statusBarContentColor: this.st.dark() ? '#FFFFFF' : '#000000'
        });
      } catch (e) {
        // ignore
      }
    };
    const cached = getMainWindow();
    if (cached !== null) {
      apply(cached);
      return;
    }
    window.getLastWindow(getContext(this)).then((w: window.Window) => {
      apply(w);
    }).catch(() => {
    });
  }

  fontsDir(): string {
    const dir = getAbilityContext().filesDir + '/' + Consts.FONT_DIR;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      // ignore
    }
    return dir;
  }

  registerLocalFonts(): void {
    const fams: string[] = [];
    try {
      const dir = this.fontsDir();
      const names = fs.listFileSync(dir);
      for (const n of names) {
        const dot = n.lastIndexOf('.');
        if (dot <= 0) {
          continue;
        }
        const ext = n.substring(dot + 1).toLowerCase();
        if (ext !== 'ttf' && ext !== 'otf') {
          continue;
        }
        const fam = n.substring(0, dot);
        try {
          font.registerFont({ familyName: fam, familySrc: 'file://' + dir + '/' + n });
        } catch (e) {
          // 注册失败跳过
        }
        fams.push(fam);
      }
    } catch (e) {
      // 目录不可用
    }
    this.fontFamilies = fams;
  }

  async importFont(): Promise<void> {
    try {
      const ctx = getAbilityContext();
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['.ttf', '.otf'];
      const uris = await docPicker.select(opts);
      if (!uris || uris.length === 0) {
        return;
      }
      const uri = uris[0];
      const dot = uri.lastIndexOf('.');
      if (dot < 0) {
        return;
      }
      const ext = uri.substring(dot).toLowerCase();
      if (ext !== '.ttf' && ext !== '.otf') {
        promptAction.showToast({ message: '仅支持 .ttf / .otf 字体文件' });
        return;
      }
      const name = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
      const dstPath = this.fontsDir() + '/' + name;
      const srcFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      fs.copyFileSync(srcFile.fd, dstPath);
      fs.closeSync(srcFile);
      this.registerLocalFonts();
      const fam = name.substring(0, name.lastIndexOf('.'));
      this.st.fontFamily = fam;
      this.persistSettings();
      promptAction.showToast({ message: '字体已导入：' + fam + '（若不生效，多为字体内部族名与文件名不一致）' });
    } catch (e) {
      promptAction.showToast({ message: '字体导入失败：' + (e instanceof Error ? e.message : String(e)) });
    }
  }

  selectFont(fam: string): void {
    this.st.fontFamily = fam;
    this.persistSettings();
  }

  validHex(h: string): boolean {
    const s = h.trim();
    return /^#[0-9a-fA-F]{3}$/.test(s) || /^#[0-9a-fA-F]{6}$/.test(s);
  }

  applyCustomColors(): void {
    const b = this.bgInput.trim();
    const t = this.textInput.trim();
    if (b.length === 0) {
      this.st.bgColor = '';
    } else if (this.validHex(b)) {
      this.st.bgColor = b;
    } else {
      promptAction.showToast({ message: '背景色需为 #RGB 或 #RRGGBB' });
      return;
    }
    if (t.length === 0) {
      this.st.textColor = '';
    } else if (this.validHex(t)) {
      this.st.textColor = t;
    } else {
      promptAction.showToast({ message: '字体颜色需为 #RGB 或 #RRGGBB' });
      return;
    }
    this.persistSettings();
    this.applySystemBar(this.st.hideStatusBar);
    this.restate();
  }

  // 本地书（OPDS 下载 / 导入）判定：不走书源，正文全部来自本地章节缓存
  isLocalBook(): boolean {
    return this.p.sourceUrl === OPDS_SOURCE_URL || this.p.bookUrl.startsWith('opds://');
  }

  // 本地书的“伪书源”：只需非 null，规则不参与抓取
  localSource(): BookSource {
    const s: BookSource = {
      bookSourceUrl: OPDS_SOURCE_URL,
      bookSourceName: OPDS_SOURCE_NAME,
      ruleSearch: {}, ruleBookInfo: {}, ruleToc: {}, ruleContent: {}, ruleExplore: {}
    };
    return s;
  }

  async init(): Promise<void> {
    if (this.isLocalBook()) {
      this.src = this.localSource();
      const localToc = await loadToc(this.p.bookUrl);
      if (localToc.length === 0) {
        this.error = '本地书籍缺少目录（可能在「我的 → 清空正文缓存」时被清理），请到 OPDS 书库重新下载';
        this.loading = false;
        return;
      }
      this.setChapters(localToc);
      let s0 = this.p.startIndex;
      if (s0 < 0) {
        const lb = await getBook(this.p.bookUrl);
        s0 = lb !== null ? lb.durChapterIndex : 0;
      }
      this.idx = Math.min(Math.max(s0, 0), localToc.length - 1);
      await this.loadChapter(this.idx);
      return;
    }
    try {
      const srcs = await loadBookSources(false);
      for (const s of srcs) {
        if (s.bookSourceUrl === this.p.sourceUrl) {
          this.src = s;
          break;
        }
      }
      if (this.src === null && srcs.length > 0) {
        this.src = srcs[0];
      }
    } catch (e) {
      this.error = '数据库错误';
      this.loading = false;
      return;
    }
    if (this.src === null) {
      this.error = '书源不可用';
      this.loading = false;
      return;
    }
    let toc = await loadToc(this.p.bookUrl);
    // 缓存为空或旧引擎坏目录（全部章节 URL 相同）→ 重解析覆盖
    if (toc.length === 0 || tocLooksBroken(toc)) {
      try {
        toc = await bookToc(this.src, this.p.tocUrl.length > 0 ? this.p.tocUrl : this.p.bookUrl);
        for (const c of toc) {
          c.bookUrl = this.p.bookUrl;
        }
        if (toc.length > 0) {
          await saveToc(this.p.bookUrl, toc);
        }
      } catch (e) {
        this.error = '目录加载失败: ' + (e instanceof Error ? e.message : String(e));
        this.loading = false;
        return;
      }
    }
    this.setChapters(toc);
    if (toc.length === 0) {
      this.error = '目录为空（该书源目录规则可能不匹配）';
      this.loading = false;
      return;
    }
    let start = this.p.startIndex;
    if (start < 0) {
      const b = await getBook(this.p.bookUrl);
      start = b !== null ? b.durChapterIndex : 0;
    }
    this.idx = Math.min(Math.max(start, 0), toc.length - 1);
    await this.loadChapter(this.idx);
  }

  async loadChapter(i: number): Promise<void> {
    if (this.src === null || i < 0 || i >= this.chapters.length) {
      return;
    }
    this.loading = true;
    this.error = '';
    try {
      const text = await getChapterContent(this.src, this.p.bookUrl, this.chapters[i].url, i);
      this.content = text;
      this.paras = text.split(/\r?\n/).filter((s: string): boolean => s.trim().length > 0);
      this.buildPages(this.pendingLastPage);
      this.pendingLastPage = false;
      if (this.st.pageTurn === 'scroll') {
        this.scroller.scrollTo({ xOffset: 0, yOffset: 0 });
      }
      const b = await getBook(this.p.bookUrl);
      if (b !== null) {
        b.durChapterIndex = i;
        b.durChapterTitle = this.chapters[i].title;
        b.lastReadTime = Date.now();
        if (b.inShelf === 0) {
          b.lastReadTime = Date.now();
        }
        await upsertBook(b);
      }
      if (!this.isLocalBook()) {
        const urls: string[] = this.chapters.map((c: BookChapter): string => c.url);
        prefetchChapters(this.src, this.p.bookUrl, urls, i + 1, 5);
      }
    } catch (e) {
      this.error = e instanceof Error ? e.message : String(e);
    }
    this.loading = false;
  }

  // ================= 分页（按物理行切分）=================
  // 单字显示宽度估算：中文/全角 = 1em；拉丁字母按和谐字宽折算（否则英文书每行只挤下十来个字符）。
  // 系数略取保守值（宁可每行少排一点），估算偏小时 Text 会把该行自动折成两行，
  // 实际行数 > maxLines，末行被容器 clip 裁掉（「最下面一行字消失」的来源之一）。
  private charWidth(ch: string): number {
    const code = ch.charCodeAt(0);
    const fs2 = this.st.fontSize + this.st.letterSpacing;
    if (code === 32) {
      return this.st.fontSize * 0.34 + this.st.letterSpacing;
    }
    if (code < 128) {
      if (ch >= '0' && ch <= '9') {
        return this.st.fontSize * 0.60 + this.st.letterSpacing;
      }
      if (ch >= 'A' && ch <= 'Z') {
        return this.st.fontSize * 0.68 + this.st.letterSpacing;
      }
      if (ch >= 'a' && ch <= 'z') {
        return this.st.fontSize * 0.58 + this.st.letterSpacing;
      }
      return this.st.fontSize * 0.48 + this.st.letterSpacing;
    }
    return fs2;
  }

  // 按实际排版宽度逐字累计断行（原来按「字数」切分，中文正常、英文每行只剩半行且单词被劈开）
  splitLines(): string[] {
    const out: string[] = [];
    if (this.viewW <= 60 || this.viewH <= 60) {
      return out;
    }
    const innerW = this.viewW - this.st.marginLeft - this.st.marginRight;
    const pad = this.st.indent ? '\u3000\u3000' : '';
    const padW = this.st.indent ? 2 * (this.st.fontSize + this.st.letterSpacing) : 0;
    for (const p of this.paras) {
      let rest = p;
      let first = true;
      while (rest.length > 0) {
        const cap = first ? innerW - padW : innerW;
        let w = 0;
        let i = 0;
        while (i < rest.length) {
          const cw = this.charWidth(rest.charAt(i));
          if (w + cw > cap && i > 0) {
            break;
          }
          w += cw;
          i++;
        }
        let cut = i > 0 ? i : 1;
        // 中文标点不能出现在行首（避头尾）：把标点收回上一行末尾
        const NO_HEAD: string = '，。、；：？！）】》」』”’…%';
        while (cut < rest.length && NO_HEAD.indexOf(rest.charAt(cut)) >= 0) {
          cut++;
        }
        // 拉丁文本：回退到最近的空格，避免单词被劈成两半
        if (cut < rest.length && rest.charCodeAt(cut) < 128) {
          const sp = rest.lastIndexOf(' ', cut);
          if (sp > Math.max(2, cut - 16)) {
            cut = sp + 1;
          }
        }
        const piece = rest.substring(0, cut);
        rest = rest.substring(cut).replace(/^[ \t]+/, '');
        const line = (first ? pad : '') + (rest.length > 0 ? piece.replace(/[ \t]+$/, '') : piece);
        if (line.trim().length > 0) {
          out.push(line);
        }
        first = false;
      }
    }
    return out;
  }

  // 每页可容纳行数：全屏阅读不含顶栏（顶栏为菜单态浮层），只扣页脚 + 手势条 + 上下边距
  maxLinesPerPage(): number {
    const lineH = this.st.fontSize * this.st.lineHeight;
    // ArkUI Text 的实际行框高不会低于字体自然行高（HarmonyOS Sans ≈ 1.41em，粗体略大）。
    // 若按「设置行高」排行数，行距 <1.4 时整段 Text 会超出可视高度，底部行被 clip(true) 裁掉
    // （即「最下面一行字消失」）。按 max(设置行高, 自然行高) 校准：宁可少排半行也不裁字。
    const naturalH = this.st.fontSize * (this.st.bold ? 1.48 : 1.42);
    const effLineH = Math.max(lineH, naturalH);
    const reserved = FOOTER_H + this.safeBottom + SAFE_GAP;
    const avail = this.viewH - reserved - this.effTop() - this.st.marginBottom;
    return Math.max(1, Math.floor(avail / effLineH));
  }

  buildPages(toLast: boolean): void {
    const starts: number[] = [0];
    if (this.st.pageTurn === 'scroll') {
      this.linesAll = [];
      this.pageStarts = starts;
      this.pageIdx = 0;
      this.refreshSlice();
      return;
    }
    this.linesAll = this.splitLines();
    const maxLines = this.maxLinesPerPage();
    for (let i = maxLines; i < this.linesAll.length; i += maxLines) {
      starts.push(i);
    }
    this.pageStarts = starts;
    if (toLast && starts.length > 1) {
      this.pageIdx = starts.length - 1;
    } else if (this.pageIdx >= starts.length) {
      this.pageIdx = starts.length - 1;
    }
    if (this.pageIdx < 0) {
      this.pageIdx = 0;
    }
    this.refreshSlice();
  }

  refreshSlice(): void {
    const s = this.pageStarts[this.pageIdx] ?? 0;
    const e = this.pageIdx + 1 < this.pageStarts.length ? this.pageStarts[this.pageIdx + 1] : this.linesAll.length;
    this.curSlice = this.linesAll.slice(s, e);
    this.sliceBase = s;
  }

  // ================= 翻页 =================
  pageTotal(): number {
    return this.pageStarts.length;
  }

  turnNext(): void {
    if (this.animating || this.st.pageTurn === 'scroll' || this.paras.length === 0) {
      return;
    }
    if (this.pageIdx + 1 < this.pageStarts.length) {
      this.animateTo(this.pageIdx + 1, false);
      return;
    }
    if (this.idx + 1 < this.chapters.length) {
      this.pendingLastPage = false;
      this.gotoChapter(this.idx + 1);
    } else {
      promptAction.showToast({ message: '已是本书最后一页' });
    }
  }

  turnPrev(): void {
    if (this.animating || this.st.pageTurn === 'scroll' || this.paras.length === 0) {
      return;
    }
    if (this.pageIdx > 0) {
      this.animateTo(this.pageIdx - 1, true);
      return;
    }
    if (this.idx > 0) {
      this.pendingLastPage = true;
      this.gotoChapter(this.idx - 1);
    }
  }

  // 翻页动画 v2（参照华为阅读 / 微信读书 / 掌阅）：
  // 旧版问题：①sim 后半程（90°→178°）纸背投影落在可视区外，约 230ms 空转、页面像中途消失；
  // ②cover/slide 时长短（210ms）、无前缘阴影与被页压暗，观感生硬；③slide 底层无补间（瞬时跳）。
  // v2：统一 ~300ms 级减速缓动；cover/slide 增加覆盖层前缘阴影 + 底层压暗蒙层；
  //     sim 只保留可见的前半程 0°→90°（EaseIn 260ms）+ 纸背 ±90°→±179° 缓落（EaseOut 300ms），
  //     阴影随翻起渐深、贴落渐收。
  // 机制不变：①覆盖层用「属性动画」（animateTo 对刚挂载的覆盖层无效）；②覆盖层终态停在位移 0，
  // 收尾同帧清层 → 无跳变、无回弹；动画参数（animDur/animCurve）比状态改动早一拍提交。
  animateTo(target: number, goingPrev: boolean): void {
    const kind = this.st.pageTurn;
    const s = this.pageStarts[target] ?? 0;
    const e = target + 1 < this.pageStarts.length ? this.pageStarts[target + 1] : this.linesAll.length;
    const next = this.linesAll.slice(s, e);
    const w = this.viewW > 0 ? this.viewW : 360;

    if (kind === 'none') {
      this.pageIdx = target;
      this.refreshSlice();
      return;
    }

    this.turnTarget = target;
    this.animating = true;

    if (kind === 'sim') {
      // 仿真（两段缓动）：0°→±90° EaseIn 加速翻起（260ms），±90° 换纸背后
      // ±90°→±179° EaseOut 减速贴落（300ms）；阴影随页翻起渐深、贴落渐收；
      // 底层（新页）起始蒙一层旧页投影（dimOp 0.28），随翻过渐亮到 0。
      // 注意：animateTo 对「刚挂载」的覆盖层无效（实测覆盖层静止不动），必须走属性动画
      this.overSlice = this.curSlice.slice();
      this.overBack = false;
      this.overRot = 0;
      this.overOp = 1;
      this.overTx = 0;
      this.baseTx = 0;
      this.simCenterX = goingPrev ? '100%' : '0%';
      this.ovShadowR = 0;
      this.ovShOx = 0;
      this.dimOp = 0.28;
      this.animDur = 0;
      this.animCurve = Curve.EaseInOut;
      this.pageIdx = target;
      this.refreshSlice();
      // 先单独提交动画参数（下一拍再改动 rotate/shadow，确保本段时长曲线已生效）
      setTimeout(() => {
        this.animDur = 260;
        this.animCurve = Curve.EaseIn;
      }, 16);
      setTimeout(() => {
        this.overRot = goingPrev ? 90 : -90;
        this.ovShadowR = 26;
        this.ovShOx = goingPrev ? -14 : 14;
      }, 20);
      setTimeout(() => {
        this.animDur = 300;
        this.animCurve = Curve.EaseOut;
      }, 276);
      setTimeout(() => {
        this.overBack = true;
        this.overRot = goingPrev ? 179 : -179;
        this.ovShadowR = 4;
        this.ovShOx = goingPrev ? -2 : 2;
        this.dimOp = 0;
      }, 280);
      setTimeout(() => {
        this.finishTurn();
      }, 610);
      return;
    }

    // 覆盖 / 滑动：底层保持旧页，覆盖层放新页，从侧边进入并停在 0
    this.overSlice = next;
    this.overOp = 1;
    this.overRot = 0;
    this.overBack = false;
    this.baseTx = 0;
    this.baseAnimDur = 0;
    this.animDur = 0;
    this.animCurve = Curve.EaseInOut;
    this.ovShadowR = 0;
    this.ovShOx = 0;
    this.dimOp = 0;
    this.overTx = goingPrev ? -w : w;
    setTimeout(() => {
      this.animDur = 340;
      this.animCurve = Curve.EaseOut;
      this.ovShadowR = 16;
      this.ovShOx = goingPrev ? 6 : -6;
      this.baseAnimDur = kind === 'slide' ? 340 : 0;
    }, 16);
    setTimeout(() => {
      this.overTx = 0;
      if (kind === 'cover') {
        this.dimOp = 0.32;
      }
      if (kind === 'slide') {
        // 滑动：底层旧页与覆盖层同窗同步滑出（base 层挂 .animation 联动）
        this.baseTx = goingPrev ? w : -w;
      }
    }, 20);
    setTimeout(() => {
      this.finishTurn();
    }, 400);
  }

  // 收尾：覆盖层已处于终态（位移 0），同帧切换底层内容不会产生视觉跳变。
  // 先把动画时长归 0，再复位位移 → 复位不被补间（否则新页会从侧边「滑入」）。
  finishTurn(): void {
    if (this.st.pageTurn === 'slide' || this.st.pageTurn === 'cover') {
      this.pageIdx = this.turnTarget;
      this.refreshSlice();
    }
    this.animDur = 0;
    this.animCurve = Curve.EaseInOut;
    this.baseAnimDur = 0;
    this.overSlice = [];
    this.overTx = 0;
    this.overRot = 0;
    this.overBack = false;
    this.overOp = 1;
    this.baseTx = 0;
    this.ovShadowR = 0;
    this.ovShOx = 0;
    this.dimOp = 0;
    this.animating = false;
  }

  // 点按区域：左 1/3 上一页，右 1/3 下一页，中间呼出菜单
  onTapArea(x: number): void {
    const w = this.viewW > 0 ? this.viewW : 360;
    if (this.st.pageTurn !== 'scroll' && x >= w / 3 && x <= w * 2 / 3) {
      // 中间：切换菜单（打开菜单时收起朗读面板，避免层级遮挡）
      this.audioVisible = false;
      this.audioSub = '';
      this.menuVisible = !this.menuVisible;
      return;
    }
    if (this.st.pageTurn === 'scroll') {
      this.audioVisible = false;
      this.audioSub = '';
      this.menuVisible = !this.menuVisible;
      return;
    }
    if (x < w / 3) {
      this.turnPrev();
    } else {
      this.turnNext();
    }
  }

  async gotoChapter(i: number): Promise<void> {
    if (i < 0 || i >= this.chapters.length) {
      return;
    }
    if (!this.pendingLastPage) {
      this.pageIdx = 0;
    }
    this.idx = i;
    await this.loadChapter(i);
  }

  saveNow(): void {
    saveProgress(this.p.bookUrl, this.idx, 0,
      this.idx < this.chapters.length ? this.chapters[this.idx].title : '')
      .then(() => {
        AppStorage.setOrCreate('shelfRefresh', Date.now());
      });
  }

  setFontSize(v: number): void {
    const c = Math.min(Math.max(Math.round(v), 12), 40);
    if (c === Math.round(this.st.fontSize)) {
      return;   // 滑杆拖动时避免同值反复重新分页
    }
    this.st.fontSize = c;
    this.persistSettings();
    this.buildPages(false);
  }

  setLineHeight(v: number): void {
    const c = Math.round(Math.min(Math.max(v, 1.0), 2.6) * 10) / 10;
    if (Math.abs(c - this.st.lineHeight) < 0.05) {
      return;
    }
    this.st.lineHeight = c;
    this.persistSettings();
    this.buildPages(false);
  }

  setLetterSpacing(v: number): void {
    const c = Math.min(Math.max(Math.round(v), 0), 10);
    if (c === this.st.letterSpacing) {
      return;
    }
    this.st.letterSpacing = c;
    this.persistSettings();
    this.buildPages(false);
  }

  // 左右边距同步（界面面板「边距」滑杆），只重建一次分页
  setSideMargin(v: number): void {
    const c = Math.min(Math.max(Math.round(v), 0), 40);
    if (c === Math.round(this.st.marginLeft) && c === Math.round(this.st.marginRight)) {
      return;
    }
    this.st.marginLeft = c;
    this.st.marginRight = c;
    this.persistSettings();
    this.buildPages(false);
  }

  setMargin(which: string, v: number): void {
    const c = Math.min(Math.max(v, 0), 60);
    if (which === 'top') {
      this.st.marginTop = c;
    } else if (which === 'bottom') {
      this.st.marginBottom = c;
    } else if (which === 'left') {
      this.st.marginLeft = c;
    } else {
      this.st.marginRight = c;
    }
    this.persistSettings();
    this.buildPages(false);
  }

  setPageTurn(v: string): void {
    this.st.pageTurn = v;
    this.persistSettings();
    this.pageIdx = 0;
    this.buildPages(false);
    if (v === 'scroll') {
      this.scroller.scrollTo({ xOffset: 0, yOffset: 0 });
    }
  }

  // 界面面板：加粗（只影响字形，不重新分页）
  toggleBold(): void {
    this.st.bold = !this.st.bold;
    this.persistSettings();
    this.restate();
  }

  // 界面面板：段首缩进（影响切行，需重新分页）
  toggleIndent(): void {
    this.st.indent = !this.st.indent;
    this.persistSettings();
    this.buildPages(false);
  }

  setParaSpacing(v: number): void {
    this.st.paraSpacing = Math.min(Math.max(v, 0), 1.5);
    this.persistSettings();
    this.restate();
  }

  // 界面面板：颜色圆点（默认 / 微信读书 / 羊皮纸 / 夜间 / 典雅蓝）
  applyPreset(i: number): void {
    this.st.bgPreset = i;
    this.st.bgColor = '';
    this.st.textColor = '';
    this.bgInput = '';
    this.textInput = '';
    this.customOpen = false;
    this.persistSettings();
    this.applySystemBar(this.st.hideStatusBar);
    this.restate();
    this.buildPages(false);
  }

  setHideStatusBar(v: boolean): void {
    this.st.hideStatusBar = v;
    this.persistSettings();
    this.applySystemBar(v);
  }

  fontFamilyName(): string {
    return this.st.fontFamily.length > 0 ? this.st.fontFamily : 'sans-serif';
  }

  footerText(): string {
    const parts: string[] = [];
    if (this.st.showClock) {
      parts.push(this.clock);
    }
    if (this.st.showPage) {
      if (this.st.pageTurn === 'scroll') {
        parts.push((this.idx + 1) + '/' + this.chapters.length + ' 章');
      } else {
        parts.push((this.pageIdx + 1) + '/' + this.pageTotal() + ' 页 · ' +
          (this.idx + 1) + '/' + this.chapters.length + ' 章');
      }
    }
    return parts.join('   ');
  }

  // ================= 阅读页功能：目录 / 换源 / 缓存 / 更多 / 书签 =================
  curBookName(): string {
    return this.p.name.length > 0 ? this.p.name : '阅读';
  }

  closeAllPanels(): void {
    this.tocVisible = false;
    this.sourceVisible = false;
    this.cacheVisible = false;
    this.moreVisible = false;
    this.audioVisible = false;
    this.audioSub = '';
  }

  // ---- 书签（按书持久化到偏好，键由 bookUrl 哈希得到）----
  bookKey(): string {
    let h = 0;
    const u = this.p.bookUrl;
    for (let i = 0; i < u.length; i++) {
      h = (h * 31 + u.charCodeAt(i)) % 1000000007;
    }
    return 'bm_' + h;
  }

  async allBookmarks(): Promise<BookMark[]> {
    const raw = await prefGetString(BM_KEY, '');
    if (raw.length === 0) {
      return [];
    }
    try {
      return JSON.parse(raw) as BookMark[];
    } catch (e) {
      return [];
    }
  }

  async loadBookmarks(): Promise<void> {
    const all = await this.allBookmarks();
    const mine: BookMark[] = [];
    for (const b of all) {
      if (b.bookUrl === this.p.bookUrl) {
        mine.push(b);
      }
    }
    this.bookmarks = mine;
  }

  async addBookmark(): Promise<void> {
    const bm = new BookMark();
    bm.bookUrl = this.p.bookUrl;
    bm.bookName = this.curBookName();
    bm.chapterIndex = this.idx;
    bm.chapterTitle = this.idx < this.chapters.length ? this.chapters[this.idx].title : '';
    bm.pageIndex = this.pageIdx;
    bm.text = this.curSlice.length > 0 ? this.curSlice[0].trim() : '';
    bm.time = Date.now();
    const all = await this.allBookmarks();
    const list: BookMark[] = [bm];
    for (const x of all) {
      if (x.bookUrl === bm.bookUrl && x.chapterIndex === bm.chapterIndex && x.pageIndex === bm.pageIndex) {
        continue;   // 同页去重
      }
      list.push(x);
    }
    await prefSet(BM_KEY, JSON.stringify(list));
    await this.loadBookmarks();
    this.moreVisible = false;
    promptAction.showToast({ message: '已添加书签' });
  }

  async removeBookmark(at: number): Promise<void> {
    const target = this.bookmarks[at];
    if (target === undefined) {
      return;
    }
    const all = await this.allBookmarks();
    const list: BookMark[] = [];
    for (const x of all) {
      if (x.bookUrl === target.bookUrl && x.chapterIndex === target.chapterIndex &&
        x.pageIndex === target.pageIndex && x.time === target.time) {
        continue;
      }
      list.push(x);
    }
    await prefSet(BM_KEY, JSON.stringify(list));
    await this.loadBookmarks();
  }

  async goBookmark(bm: BookMark): Promise<void> {
    this.tocVisible = false;
    this.pageIdx = 0;
    await this.gotoChapter(bm.chapterIndex);
    this.pageIdx = Math.min(bm.pageIndex, Math.max(0, this.pageStarts.length - 1));
    this.refreshSlice();
  }

  turnLabel(): string {
    const m = this.st.pageTurn;
    if (m === 'cover') {
      return '覆盖';
    }
    if (m === 'slide') {
      return '滑动';
    }
    if (m === 'sim') {
      return '仿真';
    }
    if (m === 'scroll') {
      return '滚动';
    }
    return '无动画';
  }

  setChapters(list: BookChapter[]): void {
    this.chapters = list;
    this.chapterDs.set(list);
  }

  async jumpChapter(i: number): Promise<void> {
    this.tocVisible = false;
    this.pageIdx = 0;
    await this.gotoChapter(i);
  }

  // ---- 目录 ----
  openToc(): void {
    this.closeAllPanels();
    this.menuVisible = false;
    this.tocTab = 'toc';
    this.loadBookmarks();
    this.tocVisible = true;
  }

  // 重新拉取目录，尽量保持当前章节位置
  async reloadToc(): Promise<void> {
    if (this.isLocalBook()) {
      promptAction.showToast({ message: '本地书籍目录随文件确定，如需更新请到 OPDS 书库重新下载' });
      return;
    }
    if (this.src === null || this.reloading) {
      return;   // 防重入：重复点击会叠加解析大目录 → 内存暴涨
    }
    this.reloading = true;
    this.menuVisible = false;
    promptAction.showToast({ message: '正在更新目录…' });
    try {
      const tocUrl = this.p.tocUrl.length > 0 ? this.p.tocUrl : this.p.bookUrl;
      const toc = await bookToc(this.src, tocUrl);
      if (toc.length === 0) {
        promptAction.showToast({ message: '目录为空，可能被书源限制' });
        return;
      }
      for (const c of toc) {
        c.bookUrl = this.p.bookUrl;
      }
      const curTitle = this.idx < this.chapters.length ? this.chapters[this.idx].title : '';
      this.setChapters(toc);
      await saveToc(this.p.bookUrl, toc);
      let ni = this.idx;
      for (let k = 0; k < toc.length; k++) {
        if (toc[k].title === curTitle) {
          ni = k;
          break;
        }
      }
      if (ni >= toc.length) {
        ni = toc.length - 1;
      }
      this.idx = ni;
      await this.loadChapter(ni);
      promptAction.showToast({ message: '目录已更新，共 ' + toc.length + ' 章' });
    } catch (e) {
      promptAction.showToast({ message: '更新失败：' + (e instanceof Error ? e.message : String(e)) });
    }
    this.reloading = false;
  }

  // ---- 换源 ----
  async openSourcePanel(): Promise<void> {
    if (this.isLocalBook()) {
      promptAction.showToast({ message: '本地书籍（OPDS 下载）不参与换源' });
      return;
    }
    this.closeAllPanels();
    this.menuVisible = false;
    this.sourceVisible = true;
    this.sourceLoading = true;
    this.sourceMsg = '';
    const list: SrcCandidate[] = [];
    const cur = new SrcCandidate();
    cur.sourceName = this.src !== null ? this.src.bookSourceName : '当前来源';
    cur.sourceUrl = this.p.sourceUrl;
    cur.name = this.curBookName();
    cur.author = this.p.author;
    cur.lastChapter = this.chapters.length > 0 ? this.chapters[this.chapters.length - 1].title : '';
    cur.current = true;
    list.push(cur);
    this.sourceList = list;

    const name = this.curBookName();
    try {
      const srcs = await loadBookSources(true);
      let tried = 0;
      for (const sc of srcs) {
        if (sc.bookSourceUrl === this.p.sourceUrl) {
          continue;
        }
        let su: string = '';
        if (sc.searchUrl !== undefined) {
          su = sc.searchUrl;
        }
        if (su.length === 0) {
          continue;
        }
        if (tried >= 8) {
          this.sourceMsg = '已检索 8 个书源（上限）';
          break;
        }
        tried++;
        this.sourceMsg = '正在检索 ' + sc.bookSourceName + '…';
        try {
          const rs = await searchBook(sc, name, 1);
          for (const b of rs) {
            if (b.name === name) {
              const c = new SrcCandidate();
              c.sourceName = sc.bookSourceName;
              c.sourceUrl = sc.bookSourceUrl;
              c.bookUrl = b.bookUrl;
              c.tocUrl = b.tocUrl;
              c.name = b.name;
              c.author = b.author;
              c.lastChapter = b.lastChapter;
              const cur2: SrcCandidate[] = [];
              for (const x of this.sourceList) {
                cur2.push(x);
              }
              cur2.push(c);
              this.sourceList = cur2;
              break;
            }
          }
        } catch (e) {
          // 单个书源失败不影响其它
        }
      }
      this.sourceMsg = this.sourceList.length > 1 ? '' : '其它书源未找到同名书籍';
    } catch (e) {
      this.sourceMsg = '书源列表读取失败';
    }
    this.sourceLoading = false;
  }

  async switchSource(c: SrcCandidate): Promise<void> {
    if (c.current) {
      this.sourceVisible = false;
      return;
    }
    this.sourceLoading = true;
    this.sourceMsg = '正在加载新目录…';
    try {
      let target: BookSource | null = null;
      const srcs = await loadBookSources(true);
      for (const s of srcs) {
        if (s.bookSourceUrl === c.sourceUrl) {
          target = s;
          break;
        }
      }
      if (target === null) {
        this.sourceMsg = '书源已失效';
        this.sourceLoading = false;
        return;
      }
      const tocUrl = c.tocUrl.length > 0 ? c.tocUrl : c.bookUrl;
      const toc = await bookToc(target, tocUrl);
      if (toc.length === 0) {
        this.sourceMsg = '该来源目录为空，换源失败';
        this.sourceLoading = false;
        return;
      }
      for (const ch of toc) {
        ch.bookUrl = c.bookUrl;
      }
      const curTitle = this.idx < this.chapters.length ? this.chapters[this.idx].title : '';
      let ni = 0;
      for (let k = 0; k < toc.length; k++) {
        if (toc[k].title === curTitle) {
          ni = k;
          break;
        }
      }
      const oldBook = await getBook(this.p.bookUrl);
      this.src = target;
      this.p.bookUrl = c.bookUrl;
      this.p.tocUrl = tocUrl;
      this.p.sourceUrl = c.sourceUrl;
      this.p.name = c.name.length > 0 ? c.name : this.p.name;
      this.setChapters(toc);
      await saveToc(c.bookUrl, toc);
      if (oldBook !== null) {
        oldBook.bookUrl = c.bookUrl;
        oldBook.tocUrl = tocUrl;
        oldBook.sourceUrl = c.sourceUrl;
        oldBook.sourceName = c.sourceName;
        oldBook.durChapterIndex = ni;
        oldBook.durChapterTitle = toc[ni].title;
        await upsertBook(oldBook);
      }
      this.idx = ni;
      this.pageIdx = 0;
      this.sourceVisible = false;
      await this.loadChapter(ni);
      promptAction.showToast({ message: '已换源：' + c.sourceName });
    } catch (e) {
      this.sourceMsg = '换源失败：' + (e instanceof Error ? e.message : String(e));
    }
    this.sourceLoading = false;
  }

  // ---- 离线缓存 ----
  openCachePanel(): void {
    this.closeAllPanels();
    this.menuVisible = false;
    if (this.chapters.length === 0) {
      promptAction.showToast({ message: '目录尚未加载' });
      return;
    }
    if (this.isLocalBook()) {
      promptAction.showToast({
        message: '本地书籍已全部离线：共 ' + this.chapters.length + ' 章，无需再缓存',
        duration: 3000
      });
      return;
    }
    this.cacheFrom = String(this.idx + 1);
    this.cacheTo = String(this.chapters.length);
    this.cacheMsg = '';
    this.cachedCount = countCached(this.p.bookUrl);
    this.cacheRunning = false;
    this.cachePaused = false;
    this.cacheVisible = true;
  }

  async startCache(): Promise<void> {
    if (this.src === null || this.cacheRunning) {
      return;
    }
    let from = parseInt(this.cacheFrom);
    let to = parseInt(this.cacheTo);
    if (isNaN(from) || from < 1) {
      from = 1;
    }
    if (isNaN(to) || to > this.chapters.length) {
      to = this.chapters.length;
    }
    if (to < from) {
      promptAction.showToast({ message: '章节范围不合法' });
      return;
    }
    this.cacheRunning = true;
    this.cachePaused = false;
    this.cacheDone = 0;
    this.cacheTotal = to - from + 1;
    this.cacheMsg = '准备中…';
    const urls: string[] = this.chapters.map((c: BookChapter): string => c.url);
    const code = await cacheBookRange(this.src, this.p.bookUrl, urls, from - 1, to - 1,
      (done: number, total: number) => {
        this.cacheDone = done;
        this.cacheTotal = total;
        this.cacheMsg = '已缓存 ' + done + '/' + total;
      });
    this.cacheRunning = false;
    this.cachePaused = false;
    this.cachedCount = countCached(this.p.bookUrl);
    this.cacheMsg = code === 1 ? '已停止' : '缓存完成（本次 ' + this.cacheDone + ' 章）';
    promptAction.showToast({ message: this.cacheMsg });
  }

  togglePauseCache(): void {
    if (!this.cacheRunning) {
      return;
    }
    if (this.cachePaused) {
      cacheResume();
      this.cachePaused = false;
      this.cacheMsg = '继续缓存…';
    } else {
      cachePause();
      this.cachePaused = true;
      this.cacheMsg = '已暂停';
    }
  }

  stopCache(): void {
    if (this.cacheRunning) {
      cacheCancel();
      this.cacheMsg = '正在停止…';
    }
  }

  clearThisBookCache(): void {
    clearBookCache(this.p.bookUrl);
    this.cachedCount = 0;
    this.cacheMsg = '已清空本书缓存';
    promptAction.showToast({ message: '已清空本书缓存' });
  }

  // ---- 更多菜单动作 ----
  // 正文后处理：全部走同一入口，改完统一重新分页
  rebuildContent(): void {
    this.buildPages(false);
    this.moreVisible = false;
  }

  // 移除重复标题：若首段与章节名相同则去掉
  removeDupTitle(): void {
    if (this.paras.length === 0) {
      return;
    }
    const title = this.idx < this.chapters.length ? this.chapters[this.idx].title : '';
    const ps: string[] = [];
    for (let i = 0; i < this.paras.length; i++) {
      if (i === 0 && this.paras[i].trim() === title.trim()) {
        continue;
      }
      ps.push(this.paras[i]);
    }
    if (ps.length === this.paras.length) {
      promptAction.showToast({ message: '首段不是重复标题，无需处理' });
      return;
    }
    this.paras = ps;
    this.pageIdx = 0;
    this.rebuildContent();
    promptAction.showToast({ message: '已移除重复标题' });
  }

  // 重新分段：把过长段落按中文句末标点再次切分
  resegment(): void {
    const ps: string[] = [];
    for (const p of this.paras) {
      if (p.length <= 90) {
        ps.push(p);
        continue;
      }
      let buf = '';
      for (let i = 0; i < p.length; i++) {
        buf += p.charAt(i);
        const ch = p.charAt(i);
        if ((ch === '。' || ch === '！' || ch === '？' || ch === '”') && buf.length >= 40) {
          ps.push(buf);
          buf = '';
        }
      }
      if (buf.length > 0) {
        ps.push(buf);
      }
    }
    this.paras = ps;
    this.pageIdx = 0;
    this.rebuildContent();
    promptAction.showToast({ message: '已重新分段，共 ' + ps.length + ' 段' });
  }

  // 反转内容（调试排版用）
  reverseContent(): void {
    const ps: string[] = [];
    for (let i = this.paras.length - 1; i >= 0; i--) {
      ps.push(this.paras[i]);
    }
    this.paras = ps;
    this.pageIdx = 0;
    this.rebuildContent();
    promptAction.showToast({ message: '内容已反转' });
  }

  // 替换净化：应用「替换规则」里的正则
  applyReplaceRules(): void {
    this.loadRules('replace_rules').then((rules: ReplaceRule[]) => {
      if (rules.length === 0) {
        promptAction.showToast({ message: '还没有替换规则，可在「我的 → 替换」添加' });
        return;
      }
      let text = this.paras.join('\n');
      let hit = 0;
      for (const r of rules) {
        if (r.from.length === 0) {
          continue;
        }
        try {
          const re = new RegExp(r.from, 'g');
          const before = text.length;
          text = text.replace(re, r.to);
          if (text.length !== before) {
            hit++;
          }
        } catch (e) {
          // 非法正则跳过
        }
      }
      if (hit === 0) {
        promptAction.showToast({ message: '规则已执行，但当前章节无命中' });
        return;
      }
      this.paras = text.split(/\r?\n/).filter((s: string): boolean => s.trim().length > 0);
      this.pageIdx = 0;
      this.rebuildContent();
      promptAction.showToast({ message: '已应用 ' + hit + ' 条替换规则' });
    });
  }

  // 简/繁（词典规则）转换：按 dict_rules 做字词映射，实时作用到当前正文
  applyDict(): void {
    this.loadRules('dict_rules').then((rules: ReplaceRule[]) => {
      if (rules.length === 0) {
        promptAction.showToast({ message: '还没有词典规则，可在「我的 → 词典规则」添加' });
        return;
      }
      let text = this.paras.join('\n');
      let hit = 0;
      for (const r of rules) {
        if (r.from.length === 0) {
          continue;
        }
        const parts = text.split(r.from);
        const n = parts.length - 1;
        if (n > 0) {
          hit += n;
          text = parts.join(r.to);
        }
      }
      if (hit === 0) {
        promptAction.showToast({ message: '当前章节没有可转换的字词（共 ' + rules.length + ' 条规则）' });
        return;
      }
      this.paras = text.split(/\r?\n/).filter((x: string): boolean => x.trim().length > 0);
      this.pageIdx = 0;
      this.buildPages(false);
      promptAction.showToast({ message: '已按词典转换 ' + hit + ' 处' });
    });
  }

  async loadRules(key: string): Promise<ReplaceRule[]> {
    const raw = await prefGetString(key, '');
    if (raw.length === 0) {
      return [];
    }
    try {
      return JSON.parse(raw) as ReplaceRule[];
    } catch (e) {
      return [];
    }
  }

  // ================= 朗读栏 =================
  async openAudio(): Promise<void> {
    this.audioVisible = true;
    this.audioSub = '';
    this.menuVisible = false;
    if (this.ttsActive) {
      return;
    }
    if (this.ttsStarting) {
      return;
    }
    this.ttsStarting = true;
    try {
      const q = new BookRouteParams();
      q.bookUrl = this.p.bookUrl;
      q.tocUrl = this.p.tocUrl;
      q.sourceUrl = this.p.sourceUrl;
      q.name = this.p.name;
      q.author = this.p.author;
      q.coverUrl = this.p.coverUrl;
      q.startIndex = this.idx;
      await ttsControl.startSession(q, true);
    } catch (e) {
      promptAction.showToast({ message: '听书启动失败：' + (e instanceof Error ? e.message : String(e)) });
    }
    this.ttsStarting = false;
  }

  audioTitle(): string {
    return this.ttsBook.length > 0 ? this.ttsBook : this.p.name;
  }

  audioChapter(): string {
    if (this.ttsChapter.length > 0) {
      return this.ttsChapter;
    }
    return this.idx < this.chapters.length ? this.chapters[this.idx].title : '';
  }

  audioPct(): number {
    if (this.ttsSentTotal <= 0) {
      return 2;
    }
    const v = ((this.ttsSent + 1) / this.ttsSentTotal) * 100;
    return Math.min(100, Math.max(2, v));
  }

  // 面板重建 key：把相关状态拼进 key，状态一变就重建整块（ArkUI 的 @Builder 值传递不会刷新选中态）
  speedPanelKey(): string {
    // 语速已改为滑杆 + ChipV（@Prop 自动刷新），key 不能再含 ttsSpeed：
    // 否则拖动滑杆每一档都会重建面板（滑杆被销毁重挂，手势中断）。
    return 'sp';
  }

  voicePanelKey(): string {
    return 'vc_' + this.ttsEngine + '_' + this.ttsPerson + '_' + this.ttsModelsTxt;
  }

  timerPanelKey(): string {
    return 'tm_' + this.ttsTimer;
  }

  toolRowKey(): string {
    // 不含 ttsSpeed/ttsPitch：倍速图标改为直接绑定状态的内联 Text（见下），
    // 滑杆拖动时整行不再重建。
    return 'tl_' + this.ttsTimer + '_' + this.audioSub + '_' + this.ttsEngine;
  }

  audioSpeedLabel(): string {
    return this.ttsSpeed.toFixed(2).replace(/0+$/, '').replace(/\.$/, '') + '×';
  }

  audioPersonLabel(): string {
    if (this.ttsEngine === 'sherpa') {
      return '本地引擎';
    }
    const names: string[] = ['默认女声', '男声', '温柔女声'];
    const i = Math.min(Math.max(this.ttsPerson, 0), names.length - 1);
    return names[i];
  }

  openFullTts(): void {
    this.saveNow();
    const q = new BookRouteParams();
    q.bookUrl = this.p.bookUrl;
    q.tocUrl = this.p.tocUrl;
    q.sourceUrl = this.p.sourceUrl;
    q.name = this.p.name;
    q.coverUrl = this.p.coverUrl;
    q.startIndex = this.ttsActive ? this.ttsIdx : this.idx;
    pushTts(q);
  }

  // 矢量三角形图标（朗读栏控制键）
  @Builder
  TriRight(size: number, color: string) {
    Polygon({ width: size, height: size })
      .points([[0, 0], [size, size / 2], [0, size]])
      .fill(color)
  }

  @Builder
  TriLeft(size: number, color: string) {
    Polygon({ width: size, height: size })
      .points([[size, 0], [0, size / 2], [size, size]])
      .fill(color)
  }

  // ================= 朗读控制面板 =================
  @Builder
  AudioTool(icon: string, label: string, on: boolean, dy: number, cb: () => void) {
    Column({ space: 4 }) {
      // 固定 24vp 图标带并垂直居中：各字形（◷/速度数字/♫/▤）高度不一，
      // 不包一层固定高度就会出现「倍速」与其他图标不齐平。
      // dy 为逐字形视觉配平偏移：数字（0.8×）无降部、行框内偏上约 4vp，需下沉；
      // 实测像素中心 ◷/♫/▤ ≈ 2113-2115px，数字 ≈ 2105px（1vp≈2.5px）。
      Row() {
        Text(icon)
          .fontSize(label === '倍速' ? 16 : 19)
          .fontWeight(label === '倍速' ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(on ? Theme.ACCENT : '#616161')
          .offset({ y: dy })
      }
      .height(24)
      .width('100%')
      .justifyContent(FlexAlign.Center)
      Text(label).fontSize(10).fontColor(on ? Theme.ACCENT : '#9E9E9E')
    }
    .layoutWeight(1)
    .onClick(() => {
      cb();
    })
  }

  @Builder
  AudioPanel() {
    Column() {
      // 顶部拖拽条
      Row() {
        Divider().width(38).strokeWidth(4).color('#D5D5D5')
      }
      .width('100%').height(14).justifyContent(FlexAlign.Center)

      // 状态行
      Row({ space: 6 }) {
        Circle().width(8).height(8).fill(Theme.DANGER)
        Text(this.ttsPlaying ? '正在朗读' : (this.ttsActive ? '已暂停' : '朗读准备中'))
          .fontSize(12).fontColor(Theme.DANGER).fontWeight(FontWeight.Medium)
        Blank()
        Text('全屏').fontSize(12).fontColor(Theme.ACCENT)
          .onClick(() => {
            this.openFullTts();
          })
        Text('收起').fontSize(12).fontColor('#9E9E9E').margin({ left: 12 })
          .onClick(() => {
            this.audioVisible = false;
            this.audioSub = '';
          })
      }
      .width('100%').padding({ left: 16, right: 16, bottom: 6 })

      // 封面 + 书名/章节
      Row({ space: 12 }) {
        if (this.p.coverUrl.length > 0) {
          Image(this.p.coverUrl)
            .width(56).height(76).objectFit(ImageFit.Cover).borderRadius(5)
            .shadow({ radius: 8, color: 'rgba(0,0,0,0.24)', offsetY: 2 })
        } else {
          Column() {
            Text(this.audioTitle().length > 0 ? this.audioTitle().substring(0, 1) : '书')
              .fontSize(24).fontColor('#FFFFFF')
          }
          .width(56).height(76).justifyContent(FlexAlign.Center)
          .backgroundColor('#B39D8F').borderRadius(5)
          .shadow({ radius: 8, color: 'rgba(0,0,0,0.24)', offsetY: 2 })
        }
        Column({ space: 6 }) {
          Text(this.audioTitle())
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor('#212121')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.audioChapter())
            .fontSize(12).fontColor('#757575')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('TTS · ' + this.audioSpeedLabel() + ' · ' + this.audioPersonLabel())
            .fontSize(10).fontColor(Theme.DANGER)
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .backgroundColor('#FDECEC').borderRadius(3)
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start)
      }
      .width('100%').padding({ left: 16, right: 16, top: 4, bottom: 2 })

      // 进度（句进度）
      Column({ space: 4 }) {
        Stack({ alignContent: Alignment.Start }) {
          Row().width('100%').height(5).borderRadius(3).backgroundColor('#DCDCDC')
          Row().width(this.audioPct() + '%').height(5).borderRadius(3).backgroundColor(Theme.DANGER)
        }
        .width('100%').height(5)
        Row() {
          Text('第 ' + (this.ttsSent + 1) + ' 句').fontSize(11).fontColor('#9E9E9E')
          Blank()
          Text('共 ' + this.ttsSentTotal + ' 句').fontSize(11).fontColor('#9E9E9E')
        }
        .width('100%')
      }
      .width('100%').padding({ left: 16, right: 16, top: 12 })

      // 五大控件（矢量图标：避免 ⏮/⏭/▶ 等字符被渲染成彩色 Emoji）
      Row() {
        Column({ space: 4 }) {
          Row({ space: 2 }) {
            Rect().width(2.5).height(14).radius(1).fill('#424242')
            this.TriLeft(11, '#424242')
          }
          .height(16)
          Text('上一章').fontSize(10).fontColor('#9E9E9E')
        }.layoutWeight(1).onClick(() => {
          ttsControl.gotoChapter(this.ttsIdx - 1, this.ttsPlaying);
        })
        Column({ space: 4 }) {
          Row() {
            this.TriLeft(14, '#424242')
          }
          .height(16)
          Text('上一句').fontSize(10).fontColor('#9E9E9E')
        }.layoutWeight(1).onClick(() => {
          ttsControl.jumpSentence(-1);
        })
        Stack() {
          if (this.ttsPlaying) {
            Row({ space: 5 }) {
              Rect().width(5).height(20).radius(1.5).fill('#FFFFFF')
              Rect().width(5).height(20).radius(1.5).fill('#FFFFFF')
            }
          } else {
            // 视觉居中补偿：右指向三角形质心在包围盒中线偏左约 size/6，
            // padding 左移让包围盒右移 3vp，质心恰好落回圆心
            Row() {
              this.TriRight(20, '#FFFFFF')
            }
            .padding({ left: 6 })
          }
        }
        .width(58).height(58).borderRadius(29).backgroundColor(Theme.DANGER)
        .shadow({ radius: 12, color: 'rgba(229,57,53,0.42)', offsetY: 3 })
        .onClick(() => {
          ttsControl.togglePlay();
        })
        Column({ space: 4 }) {
          Row() {
            this.TriRight(14, '#424242')
          }
          .height(16)
          Text('下一句').fontSize(10).fontColor('#9E9E9E')
        }.layoutWeight(1).onClick(() => {
          ttsControl.jumpSentence(1);
        })
        Column({ space: 4 }) {
          Row({ space: 2 }) {
            this.TriRight(11, '#424242')
            Rect().width(2.5).height(14).radius(1).fill('#424242')
          }
          .height(16)
          Text('下一章').fontSize(10).fontColor('#9E9E9E')
        }.layoutWeight(1).onClick(() => {
          ttsControl.gotoChapter(this.ttsIdx + 1, this.ttsPlaying);
        })
      }
      .width('100%').padding({ left: 8, right: 8, top: 12, bottom: 8 })

      // 工具行：定时 / 倍速 / 音色 / 悬浮窗
      // 整行按状态 key 重建：@Builder 的参数是按值传的，不重建则「倍速」等标签会停在旧值
      ForEach([this.toolRowKey()], (tk: string) => {
      Row() {
        this.AudioTool('◷', '定时', this.audioSub === 'timer' || this.ttsTimer !== '未设置', 0, () => {
          this.audioSub = this.audioSub === 'timer' ? '' : 'timer';
        })
        // 倍速：内联（不走 AudioTool @Builder），Text 直接绑定 ttsSpeed 实时刷新
        Column({ space: 4 }) {
          Row() {
            Text(this.audioSpeedLabel())
              .fontSize(16).fontWeight(FontWeight.Bold)
              .fontColor(this.audioSub === 'speed' ? Theme.ACCENT : '#616161')
              .offset({ y: 2.8 })
          }
          .height(24).width('100%').justifyContent(FlexAlign.Center)
          Text('倍速').fontSize(10).fontColor(this.audioSub === 'speed' ? Theme.ACCENT : '#9E9E9E')
        }
        .layoutWeight(1)
        .onClick(() => {
          this.audioSub = this.audioSub === 'speed' ? '' : 'speed';
        })
        this.AudioTool('♫', '发音人', this.audioSub === 'voice', -0.5, () => {
          this.audioSub = this.audioSub === 'voice' ? '' : 'voice';
        })
        this.AudioTool('▤', '悬浮窗', false, 0, () => {
          ttsControl.showFloatWindow();
        })
      }
      .width('100%').padding({ left: 8, right: 8, top: 4, bottom: 6 })
      }, (tk: string) => tk)

      // 子面板：定时 / 倍速 / 音色
      if (this.audioSub === 'timer') {
        ForEach([this.timerPanelKey()], (tk: string) => {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            this.MiniChip('15 分钟', this.ttsTimer === '15 分钟', () => ttsControl.setTimerMin(15))
            this.MiniChip('30 分钟', this.ttsTimer === '30 分钟', () => ttsControl.setTimerMin(30))
            this.MiniChip('60 分钟', this.ttsTimer === '60 分钟', () => ttsControl.setTimerMin(60))
          }.width('100%')
          Row({ space: 8 }) {
            this.MiniChip('本章结束', this.ttsTimer === '本章结束', () => ttsControl.setTimerChapterEnd())
            this.MiniChip('取消定时', this.ttsTimer === '未设置', () => ttsControl.clearTimer())
            Text('当前：' + this.ttsTimer).fontSize(11).fontColor('#9E9E9E').layoutWeight(1)
          }.width('100%')
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 10 })
        }, (tk: string) => tk)
      }
      if (this.audioSub === 'speed') {
        ForEach([this.speedPanelKey()], (pk: string) => {
        Column({ space: 8 }) {
          // 语速滑杆：0.5–2.0，步进 0.05（滑杆值按 ×20 取整避免浮点步进问题）。
          // 拖动中只实时同步引擎与回显（setSpeedLive 不写持久化），抬手/点击时 setSpeed 落盘。
          Row({ space: 7 }) {
            Text('语速').fontSize(11).fontColor('#9E9E9E').width(34)
            Slider({
              value: Math.round(this.ttsSpeed * 20), min: 10, max: 40, step: 1,
              style: SliderStyle.OutSet
            })
              .layoutWeight(1)
              .trackThickness(2)
              .selectedColor('#E53935')
              .blockColor('#E53935')
              .trackColor('#DCD2BE')
              .onChange((v: number, mode: SliderChangeMode) => {
                const sp = Math.round(v) / 20;
                if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                  ttsControl.setSpeedLive(sp);
                } else {
                  ttsControl.setSpeed(sp);
                }
              })
            Text(this.audioSpeedLabel())
              .fontSize(11).fontColor('#E53935').width(40).textAlign(TextAlign.Center)
          }
          .width('100%').height(30)
          // 快捷档位：点击直接跳到常用倍速（ChipV 是 @Prop 组件，选中态随 ttsSpeed 自动刷新）
          Row({ space: 8 }) {
            ChipV({ label: '0.8×', on: Math.abs(this.ttsSpeed - 0.8) < 0.01, onTap: () => {
              ttsControl.setSpeed(0.8);
            } })
            ChipV({ label: '1.0×', on: Math.abs(this.ttsSpeed - 1.0) < 0.01, onTap: () => {
              ttsControl.setSpeed(1.0);
            } })
            ChipV({ label: '1.25×', on: Math.abs(this.ttsSpeed - 1.25) < 0.01, onTap: () => {
              ttsControl.setSpeed(1.25);
            } })
            ChipV({ label: '1.5×', on: Math.abs(this.ttsSpeed - 1.5) < 0.01, onTap: () => {
              ttsControl.setSpeed(1.5);
            } })
            ChipV({ label: '2.0×', on: Math.abs(this.ttsSpeed - 2.0) < 0.01, onTap: () => {
              ttsControl.setSpeed(2.0);
            } })
            Blank()
          }.width('100%')
          // 音调（系统引擎原生 pitch；本地引擎为重采样变调，净语速不变）
          Row({ space: 8 }) {
            Text('音调').fontSize(11).fontColor('#9E9E9E')
            ChipV({ label: '低', on: this.ttsPitch < 0.98, hue: '#795548', onTap: () => {
              ttsControl.setPitch(0.9);
            } })
            ChipV({ label: '原始', on: Math.abs(this.ttsPitch - 1.0) < 0.02, hue: '#795548', onTap: () => {
              ttsControl.setPitch(1.0);
            } })
            ChipV({ label: '高', on: this.ttsPitch > 1.02, hue: '#795548', onTap: () => {
              ttsControl.setPitch(1.1);
            } })
            Blank()
            Text('更多 ›')
              .fontSize(10).fontColor('#8D6E63')
              .onClick(() => {
                router.pushUrl({ url: 'pages/TtsAdvPage' });
              })
          }.width('100%')
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 10 })
        }, (pk: string) => pk)
      }
      if (this.audioSub === 'voice') {
        ForEach([this.voicePanelKey()], (vk: string) => {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            this.MiniChip('系统引擎', this.ttsEngine === 'system', () => ttsControl.setEngine('system'))
            this.MiniChip('本地引擎', this.ttsEngine === 'sherpa', () => ttsControl.setEngine('sherpa'))
            Blank()
            Text('管理语音包 ›')
              .fontSize(10).fontColor('#8D6E63')
              .onClick(() => {
                router.pushUrl({ url: 'pages/VoicePage' });
              })
          }.width('100%')
          if (this.ttsEngine === 'sherpa') {
            Text('已装语音包：' + this.ttsModelsTxt + '（本地合成，不联网）')
              .fontSize(10).fontColor('#9E9E9E').width('100%')
            Text('音色由所选语音包决定；多说话人包请到语音包页切换说话人')
              .fontSize(10).fontColor('#BDBDBD').width('100%')
          } else {
            Text('系统引擎使用手机自带音色；本地引擎需先在「语音包」安装模型，可完全离线自定义音色')
              .fontSize(10).fontColor('#9E9E9E').width('100%')
            Row({ space: 8 }) {
              this.MiniChip('默认女声', this.ttsPerson === 0, () => ttsControl.setPerson(0))
              this.MiniChip('男声', this.ttsPerson === 1, () => ttsControl.setPerson(1))
              this.MiniChip('温柔女声', this.ttsPerson === 2, () => ttsControl.setPerson(2))
            }.width('100%')
          }
          Row({ space: 6 }) {
            Text('断句 · 多音字 · 停顿').fontSize(10).fontColor('#9E9E9E')
            if (this.ttsRulesCnt > 0) {
              Text('· 读音规则 ' + this.ttsRulesCnt + ' 条').fontSize(10).fontColor('#8D6E63')
            }
            Blank()
            Text('朗读设置 ›')
              .fontSize(10).fontColor('#8D6E63')
              .onClick(() => {
                router.pushUrl({ url: 'pages/TtsAdvPage' });
              })
          }.width('100%')
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 10 })
        }, (vk: string) => vk)
      }

      // 面板到此结束：朗读栏不再带「目录 / 主菜单 / 暂停 / 设置」四宫格导航
      // （操作全部收在上方的五大控件与工具行里，避免与阅读页底部导航重复）
    }
    .width('100%')
    .backgroundColor('#FAFAFA')
    .borderRadius({ topLeft: 14, topRight: 14 })
    .shadow({ radius: 14, color: 'rgba(0,0,0,0.16)', offsetY: -3 })
    .padding({ bottom: this.safeBottom > 0 ? this.safeBottom : 8 })
  }

  @Builder
  MiniChip(text: string, on: boolean, cb: () => void) {
    Text(text)
      .fontSize(12)
      .fontColor(on ? '#FFFFFF' : '#424242')
      .backgroundColor(on ? Theme.DANGER : '#F0F0F0')
      .borderRadius(14)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .onClick(() => {
        cb();
      })
  }

  build() {
    Stack() {
      // ===== 正文层：全屏阅读（顶栏 / 章节信息行默认隐藏，点屏幕中央才与界面面板一起弹出）=====
      Column() {
        if (this.loading) {
          Column() {
            LoadingProgress().width(40).height(40)
          }
          .layoutWeight(1).justifyContent(FlexAlign.Center)
        } else if (this.error.length > 0) {
          Column({ space: 10 }) {
            Text(this.error).fontSize(14).fontColor(Theme.DANGER)
            Button('重试').height(34).backgroundColor(Theme.ACCENT)
              .onClick(() => {
                this.loadChapter(this.idx);
              })
          }
          .layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          // ---- 正文区（滚动 / 分页共享容器，动画层固定在此区域内）----
          Stack() {
            if (this.st.pageTurn === 'scroll') {
              Scroll(this.scroller) {
                Column() {
                  ForEach(this.paras, (t: string, pi: number) => {
                    Text(t)
                      .fontSize(this.st.fontSize)
                      .lineHeight(this.st.fontSize * this.st.lineHeight)
                      .letterSpacing(this.st.letterSpacing)
                      .fontFamily(this.fontFamilyName())
                      .fontColor(this.st.text())
                      .fontWeight(this.st.bold ? FontWeight.Bold : FontWeight.Normal)
                      .textIndent(this.st.indent ? this.st.fontSize * 2 : 0)
                      .margin({ bottom: this.st.paraSpacing * this.st.fontSize })
                      .width('100%')
                  }, (t: string, pi: number) => 'sc_' + this.idx + '_' + pi + '_' + t.length)
                }
                .width('100%')
                .padding({
                  left: this.st.marginLeft, right: this.st.marginRight,
                  top: this.effTop(), bottom: this.st.marginBottom
                })
              }
              .width('100%').height('100%')
              .scrollBar(BarState.Off)
              .onReachEnd(() => {
                if (this.idx + 1 < this.chapters.length) {
                  this.gotoChapter(this.idx + 1);
                }
              })
              .onClick(() => {
                this.closeAllPanels();
                this.menuVisible = !this.menuVisible;
              })
            } else {
              // base 页（直接绑定 curSlice，避免 @Builder 值参不刷新导致串页）
              Column() {
                Text(this.curSlice.join('\n'))
                  .fontSize(this.st.fontSize)
                  .lineHeight(this.st.fontSize * this.st.lineHeight)
                  .letterSpacing(this.st.letterSpacing)
                  .fontFamily(this.fontFamilyName())
                  .fontColor(this.st.text())
                  .fontWeight(this.st.bold ? FontWeight.Bold : FontWeight.Normal)
                  .width('100%')
                  .textAlign(TextAlign.Start)
                  .copyOption(this.copyOption)
              }
              .width('100%')
              .padding({
                left: this.st.marginLeft, right: this.st.marginRight,
                top: this.effTop(), bottom: this.st.marginBottom
              })
              .alignItems(HorizontalAlign.Start)
              .height('100%')
              .justifyContent(FlexAlign.Start)
              .translate({ x: this.baseTx })
              // slide 时底层与覆盖层同窗补间；其余时候 baseAnimDur=0（≈瞬时，避免收尾复位被补间）
              .animation({ duration: this.baseAnimDur, curve: this.baseAnimCurve })
              .gesture(
                TapGesture({ count: 1 })
                  .onAction((event: GestureEvent) => {
                    const f = event.fingerList;
                    const x = f.length > 0 ? f[0].globalX : this.viewW / 2;
                    this.onTapArea(x);
                  })
              )

              // 底层压暗蒙层：常驻挂载（条件渲染的挂/卸不走属性动画会突跳），
              // 压在底层之上、覆盖层之下——cover 覆盖页滑过时底层渐暗，
              // sim 翻起时新页从投影中渐亮；静止态 opacity=0 且透明穿透
              Stack()
                .width('100%')
                .height('100%')
                .backgroundColor('#000000')
                .opacity(this.dimOp)
                .animation({ duration: this.animDur, curve: this.animCurve })
                .hitTestBehavior(HitTestMode.Transparent)

              // 动画覆盖层：固定在正文区内（顶栏/页脚之外不可见）
              // sim：overRot 绕纸边旋转，overBack 为真时画纸背（纯纸色）
              if (this.animating && this.overSlice.length > 0) {
                Column() {
                  if (!this.overBack) {
                    Text(this.overSlice.join('\n'))
                      .fontSize(this.st.fontSize)
                      .lineHeight(this.st.fontSize * this.st.lineHeight)
                      .letterSpacing(this.st.letterSpacing)
                      .fontFamily(this.fontFamilyName())
                      .fontColor(this.st.text())
                      .fontWeight(this.st.bold ? FontWeight.Bold : FontWeight.Normal)
                      .width('100%')
                      .textAlign(TextAlign.Start)
                  }
                }
                .width('100%')
                .padding({
                  left: this.st.marginLeft, right: this.st.marginRight,
                  top: this.effTop(), bottom: this.st.marginBottom
                })
                .alignItems(HorizontalAlign.Start)
                .height('100%')
                .backgroundColor(this.st.bg())
                .translate({ x: this.overTx })
                .rotate({
                  x: 0, y: 1, z: 0, angle: this.overRot,
                  centerX: this.simCenterX, centerY: '50%', perspective: 1100
                })
                .opacity(this.overOp)
                .shadow({ radius: this.ovShadowR, color: 'rgba(0,0,0,0.30)', offsetX: this.ovShOx })
                .animation({ duration: this.animDur, curve: this.animCurve })
                .hitTestBehavior(HitTestMode.Block)
              }
            }
          }
          .layoutWeight(1)
          .clip(true)
        }

        // 页脚：时间 / 页码（按设置显隐），底部让出手势条安全区
        Row() {
          Text(this.footerText())
            .fontSize(11)
            .fontColor(this.st.dark() ? '#777777' : '#96928A')
        }
        .width('100%')
        .height(FOOTER_H)
        .justifyContent(FlexAlign.SpaceBetween)
        .padding({ left: this.st.marginLeft, right: this.st.marginRight })
        .margin({ bottom: this.safeBottom + SAFE_GAP })
      }
      .width('100%').height('100%')
      .onAreaChange((_old: Area, now: Area) => {
        const wv = Number(now.width);
        const hv = Number(now.height);
        if (wv > 0 && hv > 0 && (Math.abs(wv - this.viewW) > 1 || Math.abs(hv - this.viewH) > 1)) {
          this.viewW = wv;
          this.viewH = hv;
          if (this.paras.length > 0) {
            this.buildPages(false);
          }
        }
      })

      // ===== 菜单态：顶栏 + 章节信息行（浮层，与底部界面面板同时出现）=====
      if (this.menuVisible) {
        Column() {
          // 顶栏：返回 / 书名 / 换源 / 刷新 / 下载 / 更多
          Row({ space: 4 }) {
            Text('‹')
              .fontSize(26).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                router.back();
              })
            Text(this.curBookName())
              .fontSize(15).fontColor('#FFFFFF')
              .fontFamily(this.fontFamilyName())
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text('⇄')
              .fontSize(18).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                this.openSourcePanel();
              })
            Text('↻')
              .fontSize(17).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                this.reloadToc();
              })
            Text('⇩')
              .fontSize(17).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                this.openCachePanel();
              })
            Text('⋮')
              .fontSize(20).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                this.moreVisible = true;
                this.menuVisible = false;
              })
          }
          .width('100%')
          .height(TOPBAR_H)
          .padding({ left: 6, right: 6 })

          // 章节信息行：章节名 + 书源
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text(this.idx < this.chapters.length ? this.chapters[this.idx].title : '')
                .fontSize(12).fontColor('#F0E8E0').maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.p.bookUrl)
                .fontSize(9).fontColor('#C9B8AC').maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Text(this.src !== null ? this.src.bookSourceName : '未知来源')
              .fontSize(10).fontColor('#FFF3E0')
              .backgroundColor('rgba(255,255,255,0.16)')
              .borderRadius(10)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .maxLines(1)
              .onClick(() => {
                this.openSourcePanel();
              })
          }
          .width('100%')
          .height(INFO_H)
          .padding({ left: 12, right: 12, bottom: 4 })
        }
        .width('100%')
        .padding({ top: this.safeTop })
        .backgroundColor('#795548')
        .position({ x: 0, y: 0 })
        .zIndex(30)
        .onClick(() => {
          // 吞掉顶栏点击
        })
      }

      // ===== 界面设置面板（点屏幕中央 / 顶栏「设置」呼出）=====
      // 结构对齐高保真原型 legado-reader-full.html：
      // 顶部 chip 分类（粗/字体/缩进/简繁/边距/信息）→ 字号·字距·行距·段距 四滑杆
      // → 翻页方式 5 chip → 文字颜色和背景圆点（默认/微信读书/羊皮纸/夜间/典雅蓝/自定义）
      // 配色取自原型：面板底 #F7F2E8、chip 底 #FFF9EC 描边 #C9C0AE、选中红 #E53935
      if (this.menuVisible) {
        // Stack 底部对齐：面板增高（展开字体/边距/信息子行）时向上生长，不会被顶出屏幕
        Stack({ alignContent: Alignment.Bottom }) {
          Column()
            .width('100%').height('100%')
            .backgroundColor('rgba(0,0,0,0.4)')
            .onClick(() => {
              this.menuVisible = false;
            })

          Column() {
            // ① 顶部 chip 分类
            Scroll() {
              Row({ space: 6 }) {
                this.TopChip('粗', 'bold', () => {
                  this.toggleBold();
                })
                this.TopChip('字体', 'font', () => {
                  this.showFontRow = !this.showFontRow;
                })
                this.TopChip('缩进', 'indent', () => {
                  this.toggleIndent();
                })
                this.TopChip('简/繁', 't2s', () => {
                  this.applyDict();
                })
                this.TopChip('边距', 'margin', () => {
                  this.showMarginRow = !this.showMarginRow;
                })
                this.TopChip('信息', 'info', () => {
                  this.showInfoRow = !this.showInfoRow;
                })
              }
              .padding({ left: 10, right: 10, top: 8, bottom: 6 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')

            // ② 字号 / 字距 / 行距 / 段距
            Column({ space: 1 }) {
              // 字号 16–36
              Row({ space: 7 }) {
                Text('字号').fontSize(11).fontColor('#5D4B3C').width(34)
                this.PmBtn('−', () => {
                  this.setFontSize(this.st.fontSize - 1);
                })
                Slider({
                  value: Math.round(this.st.fontSize), min: 16, max: 36, step: 1,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .trackThickness(2)
                  .selectedColor('#E53935')
                  .blockColor('#E53935')
                  .trackColor('#DCD2BE')
                  .onChange((v: number) => {
                    this.setFontSize(Math.round(v));
                  })
                Text(Math.round(this.st.fontSize) + '')
                  .fontSize(11).fontColor('#5D4B3C').width(30).textAlign(TextAlign.Center)
                this.PmBtn('＋', () => {
                  this.setFontSize(this.st.fontSize + 1);
                })
              }
              .width('100%').height(30)

              // 字距 0–10
              Row({ space: 7 }) {
                Text('字距').fontSize(11).fontColor('#5D4B3C').width(34)
                this.PmBtn('−', () => {
                  this.setLetterSpacing(this.st.letterSpacing - 1);
                })
                Slider({
                  value: Math.round(this.st.letterSpacing), min: 0, max: 10, step: 1,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .trackThickness(2)
                  .selectedColor('#E53935')
                  .blockColor('#E53935')
                  .trackColor('#DCD2BE')
                  .onChange((v: number) => {
                    this.setLetterSpacing(Math.round(v));
                  })
                Text(this.st.letterSpacing.toFixed(1))
                  .fontSize(11).fontColor('#5D4B3C').width(30).textAlign(TextAlign.Center)
                this.PmBtn('＋', () => {
                  this.setLetterSpacing(this.st.letterSpacing + 1);
                })
              }
              .width('100%').height(30)

              // 行距 1.0–2.4（滑杆 0–14 → 行高倍数）
              Row({ space: 7 }) {
                Text('行距').fontSize(11).fontColor('#5D4B3C').width(34)
                this.PmBtn('−', () => {
                  this.setLineHeight(this.st.lineHeight - 0.1);
                })
                Slider({
                  value: Math.round((this.st.lineHeight - 1.0) * 10), min: 0, max: 14, step: 1,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .trackThickness(2)
                  .selectedColor('#E53935')
                  .blockColor('#E53935')
                  .trackColor('#DCD2BE')
                  .onChange((v: number) => {
                    this.setLineHeight(1.0 + Math.round(v) / 10);
                  })
                Text(this.st.lineHeight.toFixed(1))
                  .fontSize(11).fontColor('#5D4B3C').width(30).textAlign(TextAlign.Center)
                this.PmBtn('＋', () => {
                  this.setLineHeight(this.st.lineHeight + 0.1);
                })
              }
              .width('100%').height(30)

              // 段距 0.0–1.0 em（滚动模式按段生效）
              Row({ space: 7 }) {
                Text('段距').fontSize(11).fontColor('#5D4B3C').width(34)
                this.PmBtn('−', () => {
                  this.setParaSpacing(this.st.paraSpacing - 0.1);
                })
                Slider({
                  value: Math.round(this.st.paraSpacing * 20), min: 0, max: 30, step: 1,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .trackThickness(2)
                  .selectedColor('#E53935')
                  .blockColor('#E53935')
                  .trackColor('#DCD2BE')
                  .onChange((v: number) => {
                    this.setParaSpacing(Math.round(v) / 20);
                  })
                Text(this.st.paraSpacing.toFixed(1))
                  .fontSize(11).fontColor('#5D4B3C').width(30).textAlign(TextAlign.Center)
                this.PmBtn('＋', () => {
                  this.setParaSpacing(this.st.paraSpacing + 0.1);
                })
              }
              .width('100%').height(30)
            }
            .padding({ left: 12, right: 12, top: 2, bottom: 2 })

            // ③ 翻页方式：覆盖 / 滑动 / 仿真 / 滚动 / 无动画
            Row({ space: 5 }) {
              this.TurnChip('覆盖', 'cover')
              this.TurnChip('滑动', 'slide')
              this.TurnChip('仿真', 'sim')
              this.TurnChip('滚动', 'scroll')
              this.TurnChip('无动画', 'none')
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 6, bottom: 2 })

            // ④ 提示
            Text('文字颜色和背景（长按自定义） 共用布局')
              .fontSize(10).fontColor('#8A7A66').width('100%')
              .padding({ left: 12, right: 12, top: 6, bottom: 2 })

            // ⑤ 颜色圆点
            Scroll() {
              Row({ space: 8 }) {
                ForEach(ReadBg.PRESETS, (b: BgPreset, i: number) => {
                  Column({ space: 3 }) {
                    Circle()
                      .width(38).height(38)
                      .fill(b.bg)
                      .stroke(this.st.bgPreset === i && this.st.bgColor.length === 0 ? '#E53935' : '#C9C0AE')
                      .strokeWidth(this.st.bgPreset === i && this.st.bgColor.length === 0 ? 2 : 1)
                    Text(b.name).fontSize(9).fontColor('#5D4B3C').maxLines(1)
                  }
                  .width(48)
                  .onClick(() => {
                    this.applyPreset(i);
                  })
                }, (b: BgPreset, i: number) => 'sw_' + i)

                Column({ space: 3 }) {
                  Stack() {
                    Circle().width(38).height(38).fill('#FFFFFF')
                      .stroke(this.customOpen ? '#E53935' : '#9E9E9E')
                      .strokeWidth(this.customOpen ? 2 : 1)
                    Text('＋').fontSize(16).fontColor('#9E9E9E')
                  }
                  Text('自定义').fontSize(9).fontColor('#5D4B3C')
                }
                .width(48)
                .onClick(() => {
                  this.customOpen = !this.customOpen;
                  this.showFontRow = false;
                  this.showMarginRow = false;
                  this.showInfoRow = false;
                })
              }
              .padding({ left: 12, right: 12, top: 2, bottom: 6 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')

            // ⑤' 自定义背景 / 字色（点「＋自定义」展开）
            if (this.customOpen) {
              Row({ space: 6 }) {
                TextInput({ text: this.bgInput, placeholder: '背景 #RRGGBB' })
                  .height(30).fontSize(12).layoutWeight(1)
                  .backgroundColor('#FFF9EC')
                  .borderRadius(4)
                  .onChange((v: string) => {
                    this.bgInput = v;
                  })
                TextInput({ text: this.textInput, placeholder: '字色 #RRGGBB' })
                  .height(30).fontSize(12).layoutWeight(1)
                  .backgroundColor('#FFF9EC')
                  .borderRadius(4)
                  .onChange((v: string) => {
                    this.textInput = v;
                  })
                Text('应用')
                  .fontSize(12).fontColor('#FFFFFF')
                  .backgroundColor('#E53935')
                  .borderRadius(4)
                  .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                  .onClick(() => {
                    this.applyCustomColors();
                  })
              }
              .width('100%')
              .padding({ left: 12, right: 12, bottom: 6 })
            }

            // ⑥ 字体子行
            if (this.showFontRow) {
              Scroll() {
                Row({ space: 6 }) {
                  Text('系统')
                    .fontSize(11)
                    .fontColor(this.st.fontFamily.length === 0 ? '#E53935' : '#5D4B3C')
                    .backgroundColor(this.st.fontFamily.length === 0 ? '#FFF1EC' : '#FFF9EC')
                    .borderRadius(4).borderWidth(1)
                    .borderColor(this.st.fontFamily.length === 0 ? '#E53935' : '#C9C0AE')
                    .padding({ left: 9, right: 9, top: 5, bottom: 5 })
                    .onClick(() => {
                      this.selectFont('');
                    })
                  ForEach(this.fontFamilies, (f: string) => {
                    Text(f)
                      .fontSize(11)
                      .fontColor(this.st.fontFamily === f ? '#E53935' : '#5D4B3C')
                      .backgroundColor(this.st.fontFamily === f ? '#FFF1EC' : '#FFF9EC')
                      .borderRadius(4).borderWidth(1)
                      .borderColor(this.st.fontFamily === f ? '#E53935' : '#C9C0AE')
                      .padding({ left: 9, right: 9, top: 5, bottom: 5 })
                      .onClick(() => {
                        this.selectFont(f);
                      })
                  }, (f: string) => 'font_' + f)
                  Text('导入字体')
                    .fontSize(11).fontColor('#5D4B3C')
                    .backgroundColor('#FFF9EC')
                    .borderRadius(4).borderWidth(1).borderColor('#C9C0AE')
                    .padding({ left: 9, right: 9, top: 5, bottom: 5 })
                    .onClick(() => {
                      this.importFont();
                    })
                }
                .padding({ left: 12, right: 12, top: 2, bottom: 6 })
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
            }

            // ⑦ 边距子行（左右 0–40 / 上 0–60 / 下 0–60）
            if (this.showMarginRow) {
              Row({ space: 7 }) {
                Text('边距').fontSize(11).fontColor('#5D4B3C').width(34)
                this.PmBtn('−', () => {
                  this.setSideMargin(this.st.marginLeft - 2);
                })
                Slider({
                  value: Math.round(this.st.marginLeft), min: 0, max: 40, step: 2,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .trackThickness(2)
                  .selectedColor('#E53935')
                  .blockColor('#E53935')
                  .trackColor('#DCD2BE')
                  .onChange((v: number) => {
                    this.setSideMargin(Math.round(v));
                  })
                Text(Math.round(this.st.marginLeft) + '')
                  .fontSize(11).fontColor('#5D4B3C').width(30).textAlign(TextAlign.Center)
                this.PmBtn('＋', () => {
                  this.setSideMargin(this.st.marginLeft + 2);
                })
              }
              .width('100%').height(30)
              .padding({ left: 12, right: 12 })

              // 上边距（不含状态栏安全区，安全区自动叠加）
              Row({ space: 7 }) {
                Text('上边距').fontSize(11).fontColor('#5D4B3C').width(44)
                this.PmBtn('−', () => {
                  this.setMargin('top', this.st.marginTop - 2);
                })
                Slider({
                  value: Math.round(this.st.marginTop), min: 0, max: 60, step: 2,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .trackThickness(2)
                  .selectedColor('#E53935')
                  .blockColor('#E53935')
                  .trackColor('#DCD2BE')
                  .onChange((v: number) => {
                    this.setMargin('top', Math.round(v));
                  })
                Text(Math.round(this.st.marginTop) + '')
                  .fontSize(11).fontColor('#5D4B3C').width(30).textAlign(TextAlign.Center)
                this.PmBtn('＋', () => {
                  this.setMargin('top', this.st.marginTop + 2);
                })
              }
              .width('100%').height(30)
              .padding({ left: 12, right: 12 })

              // 下边距
              Row({ space: 7 }) {
                Text('下边距').fontSize(11).fontColor('#5D4B3C').width(44)
                this.PmBtn('−', () => {
                  this.setMargin('bottom', this.st.marginBottom - 2);
                })
                Slider({
                  value: Math.round(this.st.marginBottom), min: 0, max: 60, step: 2,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .trackThickness(2)
                  .selectedColor('#E53935')
                  .blockColor('#E53935')
                  .trackColor('#DCD2BE')
                  .onChange((v: number) => {
                    this.setMargin('bottom', Math.round(v));
                  })
                Text(Math.round(this.st.marginBottom) + '')
                  .fontSize(11).fontColor('#5D4B3C').width(30).textAlign(TextAlign.Center)
                this.PmBtn('＋', () => {
                  this.setMargin('bottom', this.st.marginBottom + 2);
                })
              }
              .width('100%').height(30)
              .padding({ left: 12, right: 12 })
            }

            // ⑧ 信息子行：章节字数 + 状态栏 / 页码 / 时间显隐
            if (this.showInfoRow) {
              Column({ space: 6 }) {
                Text('本章 ' + this.content.length + ' 字 · 共 ' + this.chapters.length + ' 章 · ' +
                  this.pageTotal() + ' 页 · 第 ' + (this.idx + 1) + ' 章')
                  .fontSize(10).fontColor('#8A7A66').width('100%')
                Row({ space: 10 }) {
                  Toggle({ type: ToggleType.Switch, isOn: !this.st.hideStatusBar })
                    .selectedColor('#E53935')
                    .onChange((v: boolean) => {
                      this.setHideStatusBar(!v);
                    })
                  Text('状态栏').fontSize(11).fontColor('#5D4B3C')
                  Toggle({ type: ToggleType.Switch, isOn: this.st.showPage })
                    .selectedColor('#E53935')
                    .onChange((v: boolean) => {
                      this.st.showPage = v;
                      this.persistSettings();
                      this.restate();
                    })
                  Text('页码').fontSize(11).fontColor('#5D4B3C')
                  Toggle({ type: ToggleType.Switch, isOn: this.st.showClock })
                    .selectedColor('#E53935')
                    .onChange((v: boolean) => {
                      this.st.showClock = v;
                      this.persistSettings();
                      this.restate();
                    })
                  Text('时间').fontSize(11).fontColor('#5D4B3C')
                }
                .width('100%')
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 2, bottom: 8 })
            }

            // ⑨ 底部导航：目录 / 朗读 / 界面 / 设置（与安卓版一致）
            Row() {
              this.BottomNav('☰', '目录', false, () => {
                this.openToc();
              })
              this.BottomNav('❐', '朗读', false, () => {
                this.menuVisible = false;
                this.openAudio();
              })
              this.BottomNav('◈', '界面', true, () => {
              })
              this.BottomNav('❖', '设置', false, () => {
                this.menuVisible = false;
                this.moreVisible = true;
              })
            }
            .width('100%')
            .height(50)
            .border({ width: { top: 0.5 }, color: '#E3D8C6' })
          }
          .width('100%')
          .backgroundColor('#F7F2E8')
          .borderRadius({ topLeft: 14, topRight: 14 })
          .padding({ bottom: 14 + this.safeBottom })
          .onClick(() => {
            // 吞掉面板内点击，避免冒泡到遮罩把面板关掉
          })
        }
        .width('100%').height('100%')
      }

      // ===== 朗读控制面板（内嵌底部弹层）=====
      if (this.audioVisible) {
        Column() {
          // 面板外区域：点一下收起（否则盖住正文却无法关闭）
          Column()
            .width('100%')
            .layoutWeight(1)
            .onClick(() => {
              this.audioVisible = false;
              this.audioSub = '';
            })
          this.AudioPanel()
        }
        .width('100%').height('100%')
        // Default：自身与子节点都响应，但阻止事件下传到正文手势层。
        // 不能用 Transparent（会同时触发「点中间弹菜单」），
        // 也不能用 Block（子节点不响应，面板按钮全失效）。
        .hitTestBehavior(HitTestMode.Default)
      }

      // ===== 目录页（全屏覆盖：目录 / 书签）=====
      if (this.tocVisible) {
        Column() {
          Row({ space: 6 }) {
            Text('‹')
              .fontSize(26).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                this.tocVisible = false;
              })
            Text(this.curBookName())
              .fontSize(15).fontColor('#FFFFFF')
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text('↻')
              .fontSize(17).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                this.tocVisible = false;
                this.reloadToc();
              })
          }
          .width('100%')
          .height(TOPBAR_H + this.safeTop)
          .padding({ left: 6, right: 6, top: this.safeTop })
          .backgroundColor('#795548')

          // tab：目录 / 书签
          Row() {
            Column({ space: 5 }) {
              Text('目录').fontSize(13)
                .fontColor(this.tocTab === 'toc' ? '#E53935' : '#6B6B6B')
                .fontWeight(this.tocTab === 'toc' ? FontWeight.Bold : FontWeight.Normal)
              Row()
                .width(28).height(2).borderRadius(1)
                .backgroundColor(this.tocTab === 'toc' ? '#E53935' : '#00000000')
            }
            .layoutWeight(1)
            .onClick(() => {
              this.tocTab = 'toc';
            })
            Column({ space: 5 }) {
              Text('书签 ' + this.bookmarks.length).fontSize(13)
                .fontColor(this.tocTab === 'mark' ? '#E53935' : '#6B6B6B')
                .fontWeight(this.tocTab === 'mark' ? FontWeight.Bold : FontWeight.Normal)
              Row()
                .width(28).height(2).borderRadius(1)
                .backgroundColor(this.tocTab === 'mark' ? '#E53935' : '#00000000')
            }
            .layoutWeight(1)
            .onClick(() => {
              this.tocTab = 'mark';
            })
          }
          .width('100%')
          .height(42)
          .backgroundColor('#F7F7F7')

          if (this.tocTab === 'toc') {
            List() {
              LazyForEach(this.chapterDs, (c: BookChapter, i: number) => {
                ListItem() {
                  Row({ space: 6 }) {
                    Text(String(i + 1))
                      .fontSize(11).fontColor(i === this.idx ? '#E53935' : '#B0B0B0')
                      .width(34).textAlign(TextAlign.End)
                    Text(c.title)
                      .fontSize(14)
                      .fontColor(i === this.idx ? '#E53935' : '#212121')
                      .fontWeight(i === this.idx ? FontWeight.Medium : FontWeight.Normal)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    if (i === this.idx) {
                      Text('当前')
                        .fontSize(9).fontColor('#FFFFFF')
                        .backgroundColor('#E53935')
                        .borderRadius(8)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    }
                  }
                  .width('100%')
                  .height(44)
                  .padding({ left: 8, right: 12 })
                }
                .onClick(() => {
                  this.jumpChapter(i);
                })
              }, (c: BookChapter, i: number) => 'tc_' + i + '_' + (c.url.length + c.title.length))
            }
            .width('100%')
            .layoutWeight(1)
            .divider({ strokeWidth: 0.5, color: '#EFEFEF' })
            .scrollBar(BarState.Off)
          } else {
            if (this.bookmarks.length === 0) {
              Column({ space: 8 }) {
                Text('还没有书签').fontSize(13).fontColor('#9E9E9E')
                Text('阅读时点「⋮ → 添加书签」').fontSize(11).fontColor('#BDBDBD')
              }
              .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
            } else {
              List() {
                ForEach(this.bookmarks, (bm: BookMark, i: number) => {
                  ListItem() {
                    Row({ space: 8 }) {
                      Column({ space: 4 }) {
                        Text(bm.chapterTitle)
                          .fontSize(13).fontColor('#212121').maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        Text(bm.text)
                          .fontSize(11).fontColor('#9E9E9E').maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                      .layoutWeight(1).alignItems(HorizontalAlign.Start)
                      Text('删除')
                        .fontSize(11).fontColor('#E53935')
                        .padding({ left: 8, right: 8, top: 6, bottom: 6 })
                        .onClick(() => {
                          this.removeBookmark(i);
                        })
                    }
                    .width('100%')
                    .padding({ left: 14, right: 10, top: 10, bottom: 10 })
                    .onClick(() => {
                      this.goBookmark(bm);
                    })
                  }
                }, (bm: BookMark, i: number) => 'bm_' + i + '_' + bm.time)
              }
              .width('100%').layoutWeight(1)
              .divider({ strokeWidth: 0.5, color: '#EFEFEF' })
              .scrollBar(BarState.Off)
            }
          }

          Row() {
            Text(this.idx < this.chapters.length ? this.chapters[this.idx].title : '')
              .fontSize(11).fontColor('#8A7A66')
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text((this.idx + 1) + '/' + this.chapters.length)
              .fontSize(11).fontColor('#8A7A66')
          }
          .width('100%')
          .height(30)
          .padding({ left: 12, right: 12 })
          .margin({ bottom: this.safeBottom + 2 })
          .border({ width: { top: 0.5 }, color: '#EFEFEF' })
        }
        .width('100%').height('100%')
        .backgroundColor('#FFFFFF')
        .zIndex(40)
      }

      // ===== 换源页（全屏覆盖）=====
      if (this.sourceVisible) {
        Column() {
          Row({ space: 6 }) {
            Text('‹')
              .fontSize(26).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                this.sourceVisible = false;
              })
            Column({ space: 1 }) {
              Text(this.curBookName())
                .fontSize(15).fontColor('#FFFFFF').maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.p.author.length > 0 ? this.p.author : '未知作者')
                .fontSize(10).fontColor('#E8DCD4')
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Text('↻')
              .fontSize(17).fontColor('#FFFFFF')
              .width(34).height(34).textAlign(TextAlign.Center)
              .onClick(() => {
                this.openSourcePanel();
              })
          }
          .width('100%')
          .height(TOPBAR_H + this.safeTop)
          .padding({ left: 6, right: 6, top: this.safeTop })
          .backgroundColor('#795548')

          if (this.sourceLoading) {
            Row({ space: 10 }) {
              LoadingProgress().width(18).height(18).color('#E53935')
              Text(this.sourceMsg.length > 0 ? this.sourceMsg : '正在检索其它书源…')
                .fontSize(12).fontColor('#6B6B6B')
            }
            .width('100%').height(44).padding({ left: 14 })
          } else if (this.sourceMsg.length > 0) {
            Text(this.sourceMsg)
              .fontSize(12).fontColor('#9E9E9E')
              .width('100%').padding({ left: 14, top: 10, bottom: 10 })
          }

          List() {
            ForEach(this.sourceList, (c: SrcCandidate, i: number) => {
              ListItem() {
                Row({ space: 8 }) {
                  Text(c.current ? '👍' : '◌')
                    .fontSize(13).width(18).textAlign(TextAlign.Center)
                    .fontColor(c.current ? '#E53935' : '#BDBDBD')
                  Column({ space: 3 }) {
                    Text(c.sourceName)
                      .fontSize(13)
                      .fontColor(c.current ? '#E53935' : '#212121')
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(c.lastChapter.length > 0 ? c.lastChapter : '无最新章节')
                      .fontSize(10).fontColor('#9E9E9E').maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  if (c.current) {
                    Text('✓').fontSize(15).fontColor('#E53935')
                  }
                }
                .width('100%')
                .padding({ left: 12, right: 14, top: 11, bottom: 11 })
              }
              .onClick(() => {
                this.switchSource(c);
              })
            }, (c: SrcCandidate, i: number) => 'src_' + i + '_' + c.sourceUrl)
          }
          .width('100%')
          .layoutWeight(1)
          .divider({ strokeWidth: 0.5, color: '#EFEFEF' })
          .scrollBar(BarState.Off)

          Row() {
            Text(this.src !== null ? this.src.bookSourceName : '')
              .fontSize(11).fontColor('#8A7A66').layoutWeight(1)
            Text('点击来源即切换').fontSize(11).fontColor('#BDBDBD')
          }
          .width('100%').height(30)
          .padding({ left: 12, right: 12 })
          .margin({ bottom: this.safeBottom + 2 })
          .border({ width: { top: 0.5 }, color: '#EFEFEF' })
        }
        .width('100%').height('100%')
        .backgroundColor('#FFFFFF')
        .zIndex(40)
      }

      // ===== 更多菜单（顶部弹出）=====
      if (this.moreVisible) {
        Stack({ alignContent: Alignment.TopEnd }) {
          Column()
            .width('100%').height('100%')
            .backgroundColor('rgba(0,0,0,0.35)')
            .onClick(() => {
              this.moreVisible = false;
            })

          Column() {
            this.MoreItem('添加书签', '', () => {
              this.addBookmark();
            })
            this.MoreItem('编辑内容', '', () => {
              this.moreVisible = false;
              promptAction.showToast({ message: '编辑内容需文本编辑器，当前版本用「替换净化」替代' });
            })
            this.MoreItem('翻页动画（本书）', this.turnLabel(), () => {
              this.moreVisible = false;
              this.menuVisible = true;
            })
            this.MoreItem('反转内容', '', () => {
              this.reverseContent();
            })
            this.MoreItem('替换净化', '', () => {
              this.applyReplaceRules();
            })
            this.MoreItem('移除重复标题', '', () => {
              this.removeDupTitle();
            })
            this.MoreItem('重新分段', '', () => {
              this.resegment();
            })
            this.MoreItem('更新目录', '', () => {
              this.moreVisible = false;
              this.reloadToc();
            })
            this.MoreItem('起效的替换', String(this.replaceCount) + ' 条', () => {
              this.moreVisible = false;
              promptAction.showToast({ message: '共 ' + this.replaceCount + ' 条替换规则，可在「我的 → 替换」管理' });
            })
            this.MoreItem('离线缓存', '', () => {
              this.moreVisible = false;
              this.openCachePanel();
            })
            this.MoreItem('帮助', '', () => {
              this.moreVisible = false;
              promptAction.showToast({ message: '点屏幕中央呼出菜单，点左右两侧翻页' });
            })
          }
          .width(186)
          .backgroundColor('#FFFFFF')
          .borderRadius(8)
          .shadow({ radius: 16, color: 'rgba(0,0,0,0.22)', offsetY: 4 })
          .margin({ top: this.safeTop + TOPBAR_H + 4, right: 8 })
          .onClick(() => {
            // 吞点击
          })
        }
        .width('100%').height('100%')
        .zIndex(50)
      }

      // ===== 离线缓存对话框 =====
      if (this.cacheVisible) {
        Stack() {
          Column()
            .width('100%').height('100%')
            .backgroundColor('rgba(0,0,0,0.45)')
            .onClick(() => {
              if (!this.cacheRunning) {
                this.cacheVisible = false;
              }
            })

          Column({ space: 14 }) {
            Text('离线缓存').fontSize(16).fontWeight(FontWeight.Medium).fontColor('#212121')
            Row({ space: 8 }) {
              Text('第').fontSize(13).fontColor('#424242')
              TextInput({ text: this.cacheFrom })
                .type(InputType.Number)
                .width(64).height(34).fontSize(13)
                .textAlign(TextAlign.Center)
                .backgroundColor('#F5F5F5').borderRadius(6)
                .onChange((v: string) => {
                  this.cacheFrom = v;
                })
              Text('至').fontSize(13).fontColor('#424242')
              TextInput({ text: this.cacheTo })
                .type(InputType.Number)
                .width(64).height(34).fontSize(13)
                .textAlign(TextAlign.Center)
                .backgroundColor('#F5F5F5').borderRadius(6)
                .onChange((v: string) => {
                  this.cacheTo = v;
                })
              Text('章').fontSize(13).fontColor('#424242')
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)

            Text('共 ' + this.chapters.length + ' 章 · 已缓存 ' + this.cachedCount + ' 章')
              .fontSize(11).fontColor('#9E9E9E')

            if (this.cacheMsg.length > 0) {
              Column({ space: 6 }) {
                Progress({
                  value: this.cacheDone, total: Math.max(1, this.cacheTotal),
                  type: ProgressType.Linear
                })
                  .width('100%').height(4).color('#E53935')
                Text(this.cacheMsg).fontSize(11).fontColor('#6B6B6B')
              }
              .width('100%')
            }

            Row({ space: 8 }) {
              Button('开始')
                .height(32).fontSize(12)
                .backgroundColor('#E53935').layoutWeight(1)
                .enabled(!this.cacheRunning)
                .onClick(() => {
                  this.startCache();
                })
              Button(this.cachePaused ? '继续' : '暂停')
                .height(32).fontSize(12)
                .backgroundColor('#F0F0F0').fontColor('#424242').layoutWeight(1)
                .enabled(this.cacheRunning)
                .onClick(() => {
                  this.togglePauseCache();
                })
              Button('停止')
                .height(32).fontSize(12)
                .backgroundColor('#F0F0F0').fontColor('#424242').layoutWeight(1)
                .enabled(this.cacheRunning)
                .onClick(() => {
                  this.stopCache();
                })
            }
            .width('100%')

            Row({ space: 8 }) {
              Button('清空本书缓存')
                .height(30).fontSize(11)
                .backgroundColor('#FFFFFF').fontColor('#E53935')
                .borderWidth(1).borderColor('#F0C0BE')
                .layoutWeight(1)
                .onClick(() => {
                  this.clearThisBookCache();
                })
              Button('关闭')
                .height(30).fontSize(11)
                .backgroundColor('#FFFFFF').fontColor('#6B6B6B')
                .borderWidth(1).borderColor('#E0E0E0')
                .layoutWeight(1)
                .enabled(!this.cacheRunning)
                .onClick(() => {
                  this.cacheVisible = false;
                })
            }
            .width('100%')
          }
          .width(300)
          .padding(18)
          .backgroundColor('#FFFFFF')
          .borderRadius(14)
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%').height('100%')
        .zIndex(60)
      }

    }
    .width('100%').height('100%')
    .backgroundColor(this.st.bg())
  }

  // ===== 界面面板小组件（与原型 chip / 加减圆钮一致）=====
  // chip 选中态必须在 builder 内部读状态：@Builder 的传值参数不会随状态刷新
  chipOn(kind: string): boolean {
    if (kind === 'bold') {
      return this.st.bold;
    }
    if (kind === 'indent') {
      return this.st.indent;
    }
    if (kind === 'font') {
      return this.showFontRow;
    }
    if (kind === 'margin') {
      return this.showMarginRow;
    }
    if (kind === 'info') {
      return this.showInfoRow;
    }
    return false;
  }

  @Builder
  TopChip(label: string, kind: string, cb: () => void) {
    Text(label)
      .fontSize(11)
      .fontColor(this.chipOn(kind) ? '#E53935' : '#5D4B3C')
      .backgroundColor(this.chipOn(kind) ? '#FFF1EC' : '#FFF9EC')
      .borderRadius(13)
      .borderWidth(1)
      .borderColor(this.chipOn(kind) ? '#E53935' : '#C9C0AE')
      .padding({ left: 9, right: 9, top: 5, bottom: 5 })
      .onClick(() => {
        cb();
      })
  }

  @Builder
  PmBtn(label: string, cb: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor('#5D4B3C')
      .width(22).height(22)
      .textAlign(TextAlign.Center)
      .borderRadius(11)
      .borderWidth(1)
      .borderColor('#C9C0AE')
      .backgroundColor('#FFF9EC')
      .onClick(() => {
        cb();
      })
  }

  @Builder
  MoreItem(label: string, tail: string, cb: () => void) {
    Row() {
      Text(label).fontSize(13).fontColor('#212121').layoutWeight(1)
      if (tail.length > 0) {
        Text(tail).fontSize(11).fontColor('#9E9E9E')
      }
    }
    .width('100%')
    .height(40)
    .padding({ left: 14, right: 14 })
    .onClick(() => {
      cb();
    })
  }

  @Builder
  BottomNav(icon: string, label: string, on: boolean, cb: () => void) {
    Column({ space: 2 }) {
      Text(icon).fontSize(16).fontColor(on ? '#E53935' : '#6D5B4C')
      Text(label).fontSize(10).fontColor(on ? '#E53935' : '#6D5B4C')
    }
    .layoutWeight(1)
    .onClick(() => {
      cb();
    })
  }

  @Builder
  TurnChip(label: string, mode: string) {
    Text(label)
      .fontSize(11)
      .fontColor(this.st.pageTurn === mode ? '#FFFFFF' : '#5D4B3C')
      .backgroundColor(this.st.pageTurn === mode ? '#E53935' : '#E8E0D0')
      .borderRadius(3)
      .padding({ left: 9, right: 9, top: 5, bottom: 5 })
      .layoutWeight(1)
      .textAlign(TextAlign.Center)
      .onClick(() => {
        this.setPageTurn(mode);
      })
  }
}
