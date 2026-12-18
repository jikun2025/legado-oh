// 独立听书全局协调器：跨页面共享播放状态（AppStorage），持有章节/目录加载、
// 定时（分钟/本章结束）、自动下一章、悬浮小窗（window 子窗口 TYPE_DIALOG）。
// TtsPage 与 TtsFloatPage 都只读写这个单例 + AppStorage，不再各自持有 TTS。

import { promptAction, window, display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { Book, BookChapter, BookSource } from '../model/Models';
import { loadBookSources, loadToc, tocLooksBroken, saveToc, getBook, upsertBook } from '../core/DbHelper';
import { bookToc } from '../core/BookSourceManager';
import { getChapterContent } from '../core/CacheStore';
import { globalTts } from './TtsEngine';
import { LocalVoice, scanVoices, activeVoiceId, setActiveSid } from './VoiceStore';
import { ttsSettings } from './TtsPrefs';
import { startListenKeepAlive, stopListenKeepAlive } from './TtsKeepAlive';
import { Consts } from '../common/Constants';
import { getAbilityContext, getWindowStage, prefGetNumber, prefGetBool, prefGetString, prefSet } from '../core/AppContext';
import { getMainWindow } from '../core/WindowUtil';
import { BookRouteParams } from '../common/Router';

// AppStorage 键（TtsPage / TtsFloatPage 用 @StorageLink / @StorageProp 订阅）
export const TTS_ACTIVE: string = 'ttsActive';        // 会话存在（播放或暂停）
export const TTS_PLAYING: string = 'ttsPlaying';      // 正在播放
export const TTS_BOOK: string = 'ttsBook';            // 书名
export const TTS_CHAPTER: string = 'ttsChapter';      // 当前章节标题
export const TTS_IDX: string = 'ttsIdx';              // 章节下标
export const TTS_TOTAL: string = 'ttsChTotal';        // 章节总数
export const TTS_SENT: string = 'ttsSent';            // 当前句下标
export const TTS_SENT_TOTAL: string = 'ttsSentTotal'; // 本章句总数
export const TTS_SPEED: string = 'ttsSpeedV';         // 倍速
export const TTS_ENGINE: string = 'ttsEngineV';       // 'system' | 'sherpa'
export const TTS_PERSON: string = 'ttsPersonV';       // 系统音色编号
export const TTS_TIMER: string = 'ttsTimerTxt';       // 定时显示文本
export const TTS_MODELS: string = 'ttsModelsTxt';     // 语音包检测文本
export const TTS_AUTO_NEXT: string = 'ttsAutoNext';   // 自动下一章开关
export const TTS_PITCH: string = 'ttsPitchV';         // 音调因子（1.0 原始）
export const TTS_PAUSE: string = 'ttsPauseV';         // 句间停顿（毫秒）
export const TTS_RULES: string = 'ttsRulesCnt';       // 读音纠正规则条数
export const TTS_FLOAT_COLLAPSED: string = 'ttsFloatCollapsed'; // 悬浮窗收缩为小圆徽

const AUTO_NEXT_KEY: string = 'tts_auto_next';
const FLOAT_WIN: string = 'tts_float';

// 定时模式：off / min（指定分钟到点停） / chapter（本章结束停）
type TimerMode = 'off' | 'min' | 'chapter';

export class TtsControl {
  // 会话（一次“听这本书”）
  private p: BookRouteParams = new BookRouteParams();
  private src: BookSource | null = null;
  private chapters: BookChapter[] = [];
  private idx: number = 0;
  private contentReady: boolean = false;
  private callbacksReady: boolean = false;
  // 定时
  private timerMode: TimerMode = 'off';
  private timerDeadline: number = 0; // 到点时间戳（min 模式）
  private timerTick: number = -1;
  // 引擎
  private engineKind: string = 'system';

  // ================= AppStorage 同步 =================
  private setK(k: string, v: string | number | boolean): void {
    AppStorage.setOrCreate(k, v);
  }

  private syncMeta(): void {
    this.setK(TTS_ACTIVE, true);
    this.setK(TTS_BOOK, this.p.name);
    this.setK(TTS_IDX, this.idx);
    this.setK(TTS_TOTAL, this.chapters.length);
    this.setK(TTS_CHAPTER, this.idx < this.chapters.length ? this.chapters[this.idx].title : '');
  }

  private syncPlay(): void {
    this.setK(TTS_PLAYING, globalTts.isPlaying());
    this.setK(TTS_SENT, globalTts.currentSentenceIndex());
    this.setK(TTS_SENT_TOTAL, globalTts.sentenceTotal());
  }

  // ================= 会话入口 =================

  // 从阅读页/详情页进入听书：加载目录→定位章节→加载正文→开始播放
  async startSession(p: BookRouteParams, autoPlay: boolean): Promise<void> {
    this.p = p;
    this.callbacksReady = false;
    this.floatDismissed = false; // 新会话：解除"用户已手动关闭悬浮窗"的记忆
    this.syncMeta();
    this.setK(TTS_PLAYING, false);
    this.setK(TTS_SENT, -1);
    this.setK(TTS_SENT_TOTAL, 0);
    // 书源（本地书 / OPDS 下载书不参与抓取，正文全部来自本地缓存）
    this.src = null;
    const local = p.sourceUrl === 'opds-local' || p.bookUrl.startsWith('opds://');
    if (local) {
      const ls: BookSource = {
        bookSourceUrl: 'opds-local',
        bookSourceName: 'OPDS 书库',
        ruleSearch: {}, ruleBookInfo: {}, ruleToc: {}, ruleContent: {}, ruleExplore: {}
      };
      this.src = ls;
    }
    const srcs = local ? [] : await loadBookSources(false);
    for (const s of srcs) {
      if (s.bookSourceUrl === p.sourceUrl) {
        this.src = s;
        break;
      }
    }
    if (this.src === null && srcs.length > 0) {
      this.src = srcs[0];
    }
    if (this.src === null) {
      throw new Error('书源不可用');
    }
    // 目录（缓存为空或旧引擎坏目录 → 重解析覆盖）
    let toc = await loadToc(p.bookUrl);
    if ((toc.length === 0 || tocLooksBroken(toc)) && !local) {
      toc = await bookToc(this.src, p.tocUrl.length > 0 ? p.tocUrl : p.bookUrl);
      for (const c of toc) {
        c.bookUrl = p.bookUrl;
      }
      if (toc.length > 0) {
        await saveToc(p.bookUrl, toc);
      }
    }
    this.chapters = toc;
    if (toc.length === 0) {
      throw new Error('目录为空');
    }
    // 起始章
    let start = p.startIndex;
    if (start < 0) {
      const b = await getBook(p.bookUrl);
      start = b !== null ? b.durChapterIndex : 0;
    }
    this.idx = Math.min(Math.max(start, 0), toc.length - 1);
    this.syncMeta();
    // 设置项加载（速度/音色/引擎/自动下一章）
    await this.loadTtsSettings();
    // 回调（只装一次注册在 globalTts 上）
    this.setupCallbacks();
    // 语音包检测（sherpa 引擎可用性）
    this.detectModels();
    await this.loadChapterContent(this.idx);
    if (autoPlay) {
      await this.playCurrent();
    }
  }

  private async loadChapterContent(i: number): Promise<void> {
    if (this.src === null || i < 0 || i >= this.chapters.length) {
      this.contentReady = false;
      return;
    }
    this.contentReady = false;
    const text = await getChapterContent(this.src, this.p.bookUrl, this.chapters[i].url, i);
    this.chapterText = text;
    this.contentReady = true;
    this.syncMeta();
    // 更新书籍进度（若在书架）
    try {
      const b = await getBook(this.p.bookUrl);
      if (b !== null) {
        b.durChapterIndex = i;
        b.durChapterTitle = this.chapters[i].title;
        b.lastReadTime = Date.now();
        await upsertBook(b);
      }
    } catch (e) {
      // 进度写库失败不影响播放
    }
  }

  private chapterText: string = '';

  // ================= TTS 回调 =================
  private setupCallbacks(): void {
    if (this.callbacksReady) {
      return;
    }
    this.callbacksReady = true;
    globalTts.setCallbacks({
      onSentenceStart: (i: number) => {
        this.setK(TTS_SENT, i);
        this.setK(TTS_SENT_TOTAL, globalTts.sentenceTotal());
      },
      onSentenceDone: (i: number) => {
        this.setK(TTS_SENT, i);
        this.checkChapterTimerStop();
      },
      onChapterDone: () => {
        this.onChapterDone();
      },
      onError: (msg: string) => {
        this.setK(TTS_PLAYING, false);
        promptAction.showToast({ message: msg, duration: 3500 });
      }
    });
  }

  private onChapterDone(): void {
    // 定时=本章结束 → 停
    if (this.timerMode === 'chapter') {
      this.stopTimer();
      this.stopSession();
      return;
    }
    const auto = this.getBoolK(TTS_AUTO_NEXT);
    if (auto && this.idx + 1 < this.chapters.length) {
      this.gotoChapter(this.idx + 1, true);
    } else {
      this.setK(TTS_PLAYING, false);
      promptAction.showToast({ message: auto ? '本书播完了' : '当前章节播完（自动续播已关）' });
    }
  }

  // 注意：未定义的键默认 true 仅适用于"默认开"的偏好（如 TTS_AUTO_NEXT）。
  // 会话状态（TTS_ACTIVE）必须用 isActiveKey() 严格判断，否则进程冷启动时会误判"正在听书"，
  // 导致悬浮窗幽灵弹出并抢占主窗口触摸焦点（表现为整个界面点不动）。
  private getBoolK(k: string): boolean {
    const v = AppStorage.get<boolean>(k);
    return v === undefined ? true : v;
  }

  private isActiveKey(): boolean {
    return AppStorage.get<boolean>(TTS_ACTIVE) === true;
  }

  // ================= 播放控制 =================

  // 播放当前章（引擎按 engineKind 分流；本地引擎缺语音包/加载失败时降级系统 TTS）
  async playCurrent(): Promise<void> {
    if (!this.contentReady) {
      await this.loadChapterContent(this.idx);
    }
    if (!this.contentReady) {
      promptAction.showToast({ message: '正文加载失败，无法播放' });
      return;
    }
    globalTts.setEngineKind(this.engineKind);
    try {
      await globalTts.playChapter(this.chapterText);
      this.setK(TTS_PLAYING, true);
      await startListenKeepAlive();
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      if (this.engineKind === 'sherpa') {
        // 本地引擎不可用（无语音包 / 模型损坏 / 原生库异常）→ 明确告知并回落
        promptAction.showToast({ message: msg + '；已临时改用系统 TTS', duration: 4000 });
        this.engineKind = 'system';
        this.setK(TTS_ENGINE, 'system');
        globalTts.setEngineKind('system');
        try {
          await globalTts.playChapter(this.chapterText);
          this.setK(TTS_PLAYING, true);
          await startListenKeepAlive();
        } catch (e2) {
          this.setK(TTS_PLAYING, false);
          promptAction.showToast({ message: e2 instanceof Error ? e2.message : String(e2), duration: 4000 });
        }
        return;
      }
      this.setK(TTS_PLAYING, false);
      promptAction.showToast({ message: msg, duration: 4000 });
    }
  }

  pausePlay(): void {
    globalTts.pause();
    this.setK(TTS_PLAYING, false);
  }

  async resumePlay(): Promise<void> {
    if (globalTts.sentenceTotal() > 0 && globalTts.currentSentenceIndex() < globalTts.sentenceTotal()) {
      globalTts.resume();
      this.setK(TTS_PLAYING, true);
      await startListenKeepAlive();
    } else {
      await this.playCurrent();
    }
  }

  async togglePlay(): Promise<void> {
    if (globalTts.isPlaying()) {
      this.pausePlay();
    } else {
      await this.resumePlay();
    }
  }

  // 上一句 / 下一句（章节内）
  jumpSentence(delta: number): void {
    const cur = globalTts.currentSentenceIndex();
    const total = globalTts.sentenceTotal();
    if (total === 0) {
      return;
    }
    const next = cur + delta;
    if (next < 0) {
      return;
    }
    if (next >= total) {
      this.gotoChapter(this.idx + 1, globalTts.isPlaying());
      return;
    }
    globalTts.jumpToSentence(next);
    this.setK(TTS_SENT, next);
    this.setK(TTS_PLAYING, true);
  }

  // 上/下一章：保持播放状态
  async gotoChapter(i: number, continuePlay: boolean): Promise<void> {
    if (i < 0 || i >= this.chapters.length) {
      return;
    }
    globalTts.pause();
    this.idx = i;
    this.syncMeta();
    await this.loadChapterContent(i);
    if (continuePlay) {
      await this.playCurrent();
    } else {
      this.setK(TTS_PLAYING, false);
    }
  }

  // ================= 定时 =================
  setTimerMin(min: number): void {
    this.timerMode = 'min';
    this.timerDeadline = Date.now() + min * 60000;
    this.setK(TTS_TIMER, min + ' 分钟');
    this.ensureTimerTick();
  }

  setTimerChapterEnd(): void {
    this.timerMode = 'chapter';
    this.setK(TTS_TIMER, '本章结束');
  }

  clearTimer(): void {
    this.stopTimer();
    this.setK(TTS_TIMER, '未设置');
  }

  private stopTimer(): void {
    this.timerMode = 'off';
    this.timerDeadline = 0;
    if (this.timerTick >= 0) {
      clearInterval(this.timerTick);
      this.timerTick = -1;
    }
  }

  private ensureTimerTick(): void {
    if (this.timerTick >= 0) {
      return;
    }
    this.timerTick = setInterval(() => {
      if (this.timerMode === 'min' && this.timerDeadline > 0 && Date.now() >= this.timerDeadline) {
        this.stopTimer();
        this.setK(TTS_TIMER, '未设置');
        this.pausePlay();
        promptAction.showToast({ message: '定时结束，已暂停播放' });
      }
    }, 10000);
  }

  private checkChapterTimerStop(): void {
    // min 模式在句间也检查（时间到即可停）
    if (this.timerMode === 'min' && this.timerDeadline > 0 && Date.now() >= this.timerDeadline) {
      this.stopTimer();
      this.setK(TTS_TIMER, '未设置');
      this.pausePlay();
    }
  }

  // ================= 设置项（速度/音色/引擎/自动下一章/语音包）=================
  private async loadTtsSettings(): Promise<void> {
    const sp = await prefGetNumber(Consts.PREF_TTS_SPEED, 1.0);
    globalTts.setSpeed(sp);
    this.setK(TTS_SPEED, sp);
    // 断句 / 读音 / 音调 / 停顿：应用层设置，两个引擎共用
    await ttsSettings.load();
    globalTts.setPitch(ttsSettings.pitch);
    globalTts.setPauseMs(ttsSettings.pauseMs);
    this.setK(TTS_PITCH, ttsSettings.pitch);
    this.setK(TTS_PAUSE, ttsSettings.pauseMs);
    this.setK(TTS_RULES, ttsSettings.rules.length);
    const person = await prefGetNumber(Consts.PREF_TTS_PERSON, 0);
    this.setK(TTS_PERSON, person);
    if (person !== globalTts.getPerson()) {
      try {
        await globalTts.setPerson(person);
      } catch (e) {
        // 引擎暂不可用（模拟器）→ 音色在下次建引擎时生效
      }
    }
    const eng = await prefGetString(Consts.PREF_TTS_ENGINE, 'system');
    this.engineKind = eng === 'sherpa' ? 'sherpa' : 'system';
    this.setK(TTS_ENGINE, this.engineKind);
    globalTts.setEngineKind(this.engineKind);
    try {
      this.voiceIdCache = await activeVoiceId();
    } catch (e) {
      this.voiceIdCache = '';
    }
    const auto = await prefGetBool(AUTO_NEXT_KEY, true);
    this.setK(TTS_AUTO_NEXT, auto);
    this.setK(TTS_TIMER, '未设置');
  }

  async setSpeed(v: number): Promise<void> {
    const c = Math.min(Math.max(v, 0.5), 2.0);
    globalTts.setSpeed(c);
    this.setK(TTS_SPEED, c);
    await prefSet(Consts.PREF_TTS_SPEED, c);
  }

  // 滑杆拖动中：实时同步引擎与回显，不写持久化（抬手时由 setSpeed 落盘）
  setSpeedLive(v: number): void {
    const c = Math.min(Math.max(v, 0.5), 2.0);
    globalTts.setSpeed(c);
    this.setK(TTS_SPEED, c);
  }

  // 音调：系统引擎原生 pitch；本地引擎用重采样变调（净语速不变）
  async setPitch(v: number): Promise<void> {
    await ttsSettings.setPitch(v);
    globalTts.setPitch(ttsSettings.pitch);
    this.setK(TTS_PITCH, ttsSettings.pitch);
  }

  // 句间停顿（毫秒）
  async setPauseMs(ms: number): Promise<void> {
    await ttsSettings.setPauseMs(ms);
    globalTts.setPauseMs(ttsSettings.pauseMs);
    this.setK(TTS_PAUSE, ttsSettings.pauseMs);
  }

  // 断句 / 读音规则改动后同步 UI 计数（规则对新开始朗读的章节生效）
  async refreshReadingRules(): Promise<void> {
    this.setK(TTS_RULES, ttsSettings.rules.length);
  }

  async setPerson(person: number): Promise<void> {
    this.setK(TTS_PERSON, person);
    await prefSet(Consts.PREF_TTS_PERSON, person);
    if (this.engineKind === 'sherpa') {
      // 本地引擎：person 即多说话人模型的 sid
      await setActiveSid(person);
      globalTts.localEngine().setSid(person);
      return;
    }
    try {
      await globalTts.setPerson(person);
    } catch (e) {
      // 模拟器无 TTS 引擎时：仅记录偏好，真机生效后播放自动用新音色
    }
  }

  async setEngine(kind: string): Promise<void> {
    const k = kind === 'sherpa' ? 'sherpa' : 'system';
    if (k === 'sherpa') {
      const v = this.activeVoice();
      if (v === null) {
        promptAction.showToast({ message: '请先安装离线语音包：我的 → 语音包（支持 .zip 导入或链接下载）', duration: 3500 });
        return;
      }
      if (v.broken.length > 0) {
        promptAction.showToast({ message: '语音包不可用：' + v.broken, duration: 3500 });
        return;
      }
      // 预加载模型，失败就不允许切换（避免播放时才炸）
      try {
        await globalTts.localEngine().ensureEngine();
        promptAction.showToast({
          message: '已切换到本地引擎：' + v.name + '（' + globalTts.localEngine().sampleRate() + ' Hz，加载 ' +
            globalTts.localEngine().loadMs + ' ms）',
          duration: 3000
        });
      } catch (e) {
        promptAction.showToast({ message: e instanceof Error ? e.message : String(e), duration: 4000 });
        return;
      }
    }
    this.engineKind = k;
    this.setK(TTS_ENGINE, k);
    globalTts.setEngineKind(k);
    await prefSet(Consts.PREF_TTS_ENGINE, k);
  }

  getEngine(): string {
    return this.engineKind;
  }

  // 从偏好同步引擎选择（页面级读取用；未开启听书会话时也准确）
  async syncEnginePref(): Promise<string> {
    const eng = await prefGetString(Consts.PREF_TTS_ENGINE, 'system');
    this.engineKind = eng === 'sherpa' ? 'sherpa' : 'system';
    this.setK(TTS_ENGINE, this.engineKind);
    globalTts.setEngineKind(this.engineKind);
    return this.engineKind;
  }

  // 当前生效语音包（无则 null）
  private activeVoice(): LocalVoice | null {    const all: LocalVoice[] = scanVoices();
    if (all.length === 0) {
      return null;
    }
    for (const v of all) {
      if (v.broken.length === 0 && v.id === this.voiceIdCache) {
        return v;
      }
    }
    for (const v of all) {
      if (v.broken.length === 0) {
        return v;
      }
    }
    return all[0];
  }

  private voiceIdCache: string = '';

  // 语音包管理页改动后同步（切包/删包）
  refreshVoiceCache(): void {
    this.detectModels();
  }

  async setAutoNext(v: boolean): Promise<void> {
    this.setK(TTS_AUTO_NEXT, v);
    await prefSet(AUTO_NEXT_KEY, v);
  }

  // 语音包目录 filesDir/tts_models ：列出含模型文件的子目录（sherpa-onnx 语音包）
  modelsDir(): string {
    const dir = getAbilityContext().filesDir + '/' + Consts.MODEL_DIR;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      // ignore
    }
    return dir;
  }

  detectModels(): void {
    const names: string[] = [];
    try {
      const all: LocalVoice[] = scanVoices();
      for (const v of all) {
        if (v.broken.length === 0) {
          names.push(v.name + ' · ' + v.sizeMb + 'MB');
        }
      }
      if (all.length > 0 && (this.voiceIdCache.length === 0 || this.activeVoice() === null)) {
        this.voiceIdCache = all[0].id;
      }
    } catch (e) {
      // 扫描失败：视为无语音包
    }
    this.setK(TTS_MODELS, names.length > 0 ? names.join('、') : '无');
  }

  // 导入语音包：选择 .onnx 模型文件 → 拷入 tts_models/<包名>/ 目录
  // （sherpa-onnx 语音包通常多文件：model.onnx / tokens.txt / lexicon 等，
  //   逐个选择会归到同一个 custom 目录；或整包已放入 tts_models/ 后点“重新检测”）
  async importVoicePack(): Promise<void> {
    try {
      const ctx = getAbilityContext();
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 8;
      const uris = await docPicker.select(opts);
      if (!uris || uris.length === 0) {
        return;
      }
      const pkgDir = this.modelsDir() + '/custom';
      try {
        if (!fs.accessSync(pkgDir)) {
          fs.mkdirSync(pkgDir, true);
        }
      } catch (e) {
        // ignore
      }
      let cnt = 0;
      for (const uri of uris) {
        const name = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
        try {
          const srcFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
          fs.copyFileSync(srcFile.fd, pkgDir + '/' + name);
          fs.closeSync(srcFile);
          cnt++;
        } catch (e) {
          // 单文件失败跳过
        }
      }
      this.detectModels();
      promptAction.showToast({ message: '已导入 ' + cnt + ' 个文件到 tts_models/custom（引擎就绪后可选用）' });
    } catch (e) {
      promptAction.showToast({ message: '语音包导入失败：' + (e instanceof Error ? e.message : String(e)) });
    }
  }

  // ================= 悬浮小窗（TYPE_DIALOG 子窗口）=================
  private floatWin: window.Window | null = null;
  private floatDensity: number = 3;
  private floatDismissed: boolean = false; // 用户手动 ✕ 掉悬浮窗 → 本次会话内不再自动弹

  // 自动悬浮（仿番茄）：离开听书页/阅读页回到其它界面时自动弹出；
  // 回到听书页/阅读页则自动收起。stopSession 或用户手动关闭后不再自动弹。
  autoFloatShow(): void {
    if (!this.sessionActive() || this.floatDismissed) {
      return;
    }
    void this.showFloatWindow();
  }

  autoFloatHide(): void {
    void this.hideFloatWindow();
  }

  // 悬浮窗上的 ✕：收起悬浮窗（朗读继续），本会话内不再自动弹出
  dismissFloat(): void {
    this.floatDismissed = true;
    void this.hideFloatWindow();
  }

  // 收缩/展开：窗口尺寸不变，仅重画异形遮罩（圆形 vs 横条）
  async setFloatCollapsed(collapsed: boolean): Promise<void> {
    this.setK(TTS_FLOAT_COLLAPSED, collapsed);
    await this.applyFloatMask();
  }

  private async applyFloatMask(): Promise<void> {
    const win = this.floatWin;
    if (win === null) {
      return;
    }
    try {
      const rect = win.getWindowProperties().windowRect;
      const mw = rect.width;
      const mh = rect.height;
      const d = this.floatDensity;
      // 防护：若取到的是主窗口尺寸（远大于悬浮窗 330x96vp），跳过遮罩，避免误伤主界面
      const expW = Math.round(330 * d);
      const expH = Math.round(96 * d);
      if (mw > expW + 100 || mh > expH + 500) {
        return;
      }
      const alpha = new Uint8Array(mw * mh); // 0 = 透明
      const cardPx = Math.round(84 * d);
      const collapsed = AppStorage.get<boolean>(TTS_FLOAT_COLLAPSED) === true;
      if (!collapsed) {
        // 展开态：卡片贴窗顶（0..84vp），底部 12vp 透明留白
        const y1 = Math.min(mh, cardPx);
        for (let y = 0; y < y1; y++) {
          const base = y * mw;
          for (let x = 0; x < mw; x++) {
            alpha[base + x] = 255;
          }
        }
      } else {
        // 小圆徽：56vp 直径，左边距 12vp，在窗口内垂直居中
        const r = Math.round(28 * d);
        const cx = Math.round((12 + 28) * d);
        const cy = Math.round(mh / 2);
        for (let y = cy - r; y <= cy + r; y++) {
          if (y < 0 || y >= mh) {
            continue;
          }
          const base = y * mw;
          const dy = y - cy;
          for (let x = cx - r; x <= cx + r; x++) {
            if (x < 0 || x >= mw) {
              continue;
            }
            const dx = x - cx;
            if (dx * dx + dy * dy <= r * r) {
              alpha[base + x] = 255;
            }
          }
        }
      }
      await win.setWindowMaskWithAlpha(alpha, mw, mh);
    } catch (e) {
      // 遮罩 API 不可用：整窗保持原样
    }
  }

  async showFloatWindow(): Promise<void> {
    if (!this.isActiveKey()) {
      promptAction.showToast({ message: '当前没有听书会话' });
      return;
    }
    if (this.floatWin !== null) {
      try {
        await this.floatWin.showWindow();
        return;
      } catch (e) {
        this.floatWin = null; // 窗口已失效 → 重建
      }
    }
    try {
      const ctx = getAbilityContext();
      // v4：优先主窗口引用——getLastWindow 在存在子窗口时会命中子窗，
      // 宿主矩形读到悬浮窗自身的尺寸，定位会算错
      const cachedHost = getMainWindow();
      const host = cachedHost !== null ? cachedHost : await window.getLastWindow(ctx);
      const hostRect = host.getWindowProperties().windowRect; // left/top/width/height (px)
      const wVp = 330;
      const hVp = 96;
      let density = 3;
      try {
        const d = display.getDefaultDisplaySync().densityPixels;
        if (d > 0) {
          density = d;
        }
      } catch (e) {
        // 取不到屏密度时用默认 3
      }
      this.floatDensity = density;
      // 非模态子窗口（isModal:false）：不像 TYPE_DIALOG 那样抢占应用级触摸焦点，
      // 主界面其余区域照常可点（此前 TYPE_DIALOG 曾致整窗无法点击）。
      // 注意：createSubWindow* 只在 WindowStage 上存在，故用 AppContext 里保存的 stage。
      const stage: window.WindowStage | null = getWindowStage();
      if (stage === null) {
        return;
      }
      let win: window.Window | null = null;
      try {
        const opts: window.SubWindowOptions = {
          title: FLOAT_WIN,
          decorEnabled: false,
          isModal: false
        };
        win = await stage.createSubWindowWithOptions(FLOAT_WIN, opts);
      } catch (e) {
        const sub: window.Window = await stage.createSubWindow(FLOAT_WIN);
        try {
          await sub.setWindowDecorVisible(false);
        } catch (e2) {
          // 旧版本不支持装饰隐藏
        }
        win = sub;
      }
      if (win === null) {
        return;
      }
      await win.setUIContent('pages/TtsFloatPage');
      const wPx = Math.round(wVp * density);
      const hPx = Math.round(hVp * density);
      // dialog 窗口有系统最小尺寸（约 240vp），先放宽尺寸限制再 resize，否则高度会被夹到 240vp
      try {
        const lim: window.WindowLimits = {
          minWidth: wPx,
          maxWidth: wPx,
          minHeight: hPx,
          maxHeight: hPx,
          pixelUnit: window.PixelUnit.PX
        };
        // isForcible=true（API 15+）：强制覆盖系统 dialog 最小尺寸（240vp）
        try {
          await win.setWindowLimits(lim, true);
        } catch (e) {
          await win.setWindowLimits(lim);
        }
      } catch (e) {
        // 放宽失败不致命，继续尝试 resize
      }
      await win.resize(wPx, hPx);
      // 子窗口的 moveWindowTo 以父窗口为原点：直接用父窗宽高定位（水平居中、贴底上移 40vp）
      const xPx = Math.max(0, Math.round(hostRect.width * 0.5 - wPx / 2));
      const yPx = Math.max(0, hostRect.height - hPx - Math.round(40 * density));
      await win.moveWindowTo(xPx, yPx);
      win.setWindowBackgroundColor('#00000000');
      await win.showWindow();
      // 显示后再校正一次位置与尺寸（部分版本 move 仅在 show 后生效）
      try {
        await win.resize(wPx, hPx);
        await win.moveWindowTo(xPx, yPx);
      } catch (e) {
        // 校正失败保留初值
      }
      // 异形窗口：按当前收缩态生成 alpha 遮罩（横条卡片 / 小圆徽），
      // 卡片以外的区域裁成透明（API 26+ 支持 setWindowMaskWithAlpha；失败则保持整窗可见，不影响功能）
      this.floatWin = win;
      await this.applyFloatMask();
    } catch (e) {
      promptAction.showToast({ message: '悬浮窗打开失败：' + (e instanceof Error ? e.message : String(e)), duration: 3500 });
    }
  }

  async hideFloatWindow(): Promise<void> {
    const win = this.floatWin;
    if (win === null) {
      return;
    }
    try {
      await win.destroyWindow();
    } catch (e) {
      // ignore
    }
    this.floatWin = null;
  }

  // ================= 会话停止 =================
  stopSession(): void {
    globalTts.pause();
    // 本地引擎同时释放 AudioRenderer；模型对象交由 GC 回收
    void globalTts.releaseAll();
    this.stopTimer();
    stopListenKeepAlive();
    this.setK(TTS_ACTIVE, false);
    this.setK(TTS_PLAYING, false);
    this.setK(TTS_SENT, -1);
    void this.hideFloatWindow();
  }

  sessionActive(): boolean {
    return this.isActiveKey();
  }
}

export const ttsControl: TtsControl = new TtsControl();

