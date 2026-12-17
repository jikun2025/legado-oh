// TTS 对外门面：统一「系统引擎（CoreSpeechKit）」与「本地引擎（sherpa-onnx）」两套实现。
// 上层（TtsControl / ReadPage / TtsPage）只与 globalTts 打交道，切换引擎不改变调用方式。
//
// 系统引擎：离线 CoreSpeechKit，零体积、依赖系统音色；
// 本地引擎：sherpa-onnx + 自装语音包（VITS/Matcha/Kokoro），完全可控音色、可离线。

import { textToSpeech } from '@kit.CoreSpeechKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { TtsCallbacks } from './TtsTypes';
import { LocalTtsPlayer } from './LocalTts';
import { ttsSettings } from './TtsPrefs';

export class TtsPlayer {
  // ---- 引擎选择 ----
  private kind: string = 'system';           // 'system' | 'sherpa'
  private local: LocalTtsPlayer = new LocalTtsPlayer();
  private cb: TtsCallbacks | null = null;

  // ---- 系统引擎状态 ----
  private engine: textToSpeech.TextToSpeechEngine | null = null;
  private sentences: string[] = [];
  private cursor: number = 0;
  private speed: number = 1.0;
  private pitch: number = 1.0;      // 系统引擎原生支持 pitch（extraParams）
  private pauseMs: number = 60;
  private stopped: boolean = true;
  private seq: number = 0;
  private person: number = 0;

  // ================= 公共 =================
  setCallbacks(cb: TtsCallbacks): void {
    this.cb = cb;
    this.local.setCallbacks(cb);
  }

  setEngineKind(kind: string): void {
    const k = kind === 'sherpa' ? 'sherpa' : 'system';
    if (k === this.kind) {
      return;
    }
    this.pause();
    this.shutdown();
    this.kind = k;
  }

  getEngineKind(): string {
    return this.kind;
  }

  localEngine(): LocalTtsPlayer {
    return this.local;
  }

  setSpeed(speed: number): void {
    this.speed = Math.min(Math.max(speed, 0.5), 2.0);
    this.local.setSpeed(this.speed);
  }

  getSpeed(): number {
    return this.speed;
  }

  // 音调：系统引擎直接透传 pitch；本地引擎用重采样变调（见 LocalTts）
  setPitch(v: number): void {
    this.pitch = Math.min(Math.max(v, 0.75), 1.35);
    this.local.setPitch(this.pitch);
  }

  getPitch(): number {
    return this.pitch;
  }

  setPauseMs(ms: number): void {
    this.pauseMs = Math.min(Math.max(Math.round(ms), 0), 800);
    this.local.setPauseMs(this.pauseMs);
  }

  // ================= 播放 =================
  async playChapter(text: string): Promise<void> {
    if (this.kind === 'sherpa') {
      await this.local.playChapter(text);
      this.stopped = !this.local.isPlaying();
      return;
    }
    await this.ensureEngine();
    const eng = this.engine;
    if (eng === null) {
      return;
    }
    this.sentences = ttsSettings.splitForTts(text);
    this.cursor = 0;
    this.stopped = false;
    if (this.sentences.length === 0) {
      this.stopped = true;
      if (this.cb) {
        this.cb.onChapterDone();
      }
      return;
    }
    const self = this;
    const listener: textToSpeech.SpeakListener = {
      onStart(requestId: string, response: textToSpeech.StartResponse): void {
        if (self.cb) {
          self.cb.onSentenceStart(self.cursor);
        }
      },
      onComplete(requestId: string, response: textToSpeech.CompleteResponse): void {
        if (self.stopped) {
          return;
        }
        if (self.cb) {
          self.cb.onSentenceDone(self.cursor);
        }
        self.cursor++;
        if (self.cursor < self.sentences.length) {
          self.speakCurrent();
        } else {
          self.stopped = true;
          if (self.cb) {
            self.cb.onChapterDone();
          }
        }
      },
      onStop(requestId: string, response: textToSpeech.StopResponse): void {
        // 手动 stop：等待新指令
      },
      onError(requestId: string, errorCode: number, errorMessage: string): void {
        if (self.cb) {
          self.cb.onError('TTS 错误 ' + errorCode + ': ' + errorMessage);
        }
        self.stopped = true;
      }
    };
    eng.setListener(listener);
    this.speakCurrent();
  }

  pause(): void {
    if (this.kind === 'sherpa') {
      this.local.pause();
      return;
    }
    this.stopped = true;
    const eng = this.engine;
    if (eng !== null) {
      try {
        eng.stop();
      } catch (e) {
        // ignore
      }
    }
  }

  resume(): void {
    if (this.kind === 'sherpa') {
      this.local.resume();
      return;
    }
    if (this.sentences.length > 0 && this.cursor < this.sentences.length) {
      this.stopped = false;
      this.speakCurrent();
    }
  }

  jumpToSentence(index: number): void {
    if (this.kind === 'sherpa') {
      this.local.jumpToSentence(index);
      return;
    }
    if (index >= 0 && index < this.sentences.length) {
      this.cursor = index;
      this.stopped = false;
      this.speakCurrent();
    }
  }

  isPlaying(): boolean {
    if (this.kind === 'sherpa') {
      return this.local.isPlaying();
    }
    return !this.stopped;
  }

  currentSentenceIndex(): number {
    if (this.kind === 'sherpa') {
      return this.local.currentSentenceIndex();
    }
    return this.cursor;
  }

  sentenceTotal(): number {
    if (this.kind === 'sherpa') {
      return this.local.sentenceTotal();
    }
    return this.sentences.length;
  }

  // ================= 引擎生命周期 =================
  async ensureEngine(): Promise<void> {
    if (this.kind === 'sherpa') {
      await this.local.ensureEngine();
      return;
    }
    if (this.engine !== null) {
      return;
    }
    // 离线音色包模式优先；失败回落在线模式。两种都失败时给出可操作的提示。
    const errs: string[] = [];
    for (const mode of [0, 1]) {
      const params: textToSpeech.CreateEngineParams = {
        language: 'zh-CN',
        person: this.person,
        online: mode
      };
      try {
        this.engine = await textToSpeech.createEngine(params);
        return;
      } catch (e) {
        const be = e as BusinessError;
        const code = be && be.code !== undefined ? String(be.code) : '';
        const msg = (be && be.message) ? be.message : String(e);
        errs.push((mode === 0 ? '离线' : '在线') + (code ? '(' + code + ')' : '') + ':' + msg);
      }
    }
    throw new Error('系统 TTS 引擎不可用：' + errs.join('；')
      + '。请先在 设置→无障碍→随选朗读 或「语音合成服务」里确认系统 TTS 已安装并下载中文音色'
      + '（HarmonyOS 5 需在应用市场更新"小艺语音包"），或改用本应用的离线语音包朗读');
  }

  // 音色：系统引擎为 person 编号；本地引擎为说话人 sid
  async setPerson(person: number): Promise<void> {
    if (this.kind === 'sherpa') {
      this.local.setSid(person);
      return;
    }
    if (person === this.person && this.engine !== null) {
      return;
    }
    const wasPlaying = !this.stopped;
    const resumeIdx = this.cursor;
    const hasChapter = this.sentences.length > 0 && resumeIdx < this.sentences.length;
    this.shutdown();
    this.person = person;
    try {
      await this.ensureEngine();
    } catch (e) {
      if (person !== 0) {
        this.person = 0;
        await this.ensureEngine();
      } else {
        throw e instanceof Error ? e : new Error(String(e));
      }
    }
    if (wasPlaying && hasChapter) {
      this.stopped = false;
      this.speakCurrent();
    }
  }

  getPerson(): number {
    if (this.kind === 'sherpa') {
      return this.local.getSid();
    }
    return this.person;
  }

  shutdown(): void {
    this.stopped = true;
    if (this.kind === 'sherpa') {
      // 只停播放，保留已加载模型（重开工成本高）
      this.local.pause();
      return;
    }
    const eng = this.engine;
    if (eng !== null) {
      try {
        eng.stop();
      } catch (e) {
        // ignore
      }
      eng.shutdown();
      this.engine = null;
    }
  }

  // 彻底退出（停止听书会话）：本地引擎同时释放 AudioRenderer
  async releaseAll(): Promise<void> {
    this.stopped = true;
    const eng = this.engine;
    if (eng !== null) {
      try {
        eng.stop();
      } catch (e) {
        // ignore
      }
      eng.shutdown();
      this.engine = null;
    }
    await this.local.release();
  }

  // 单句试听（朗读设置页用）：不改动章节会话状态
  async preview(text: string): Promise<void> {
    const body = text.trim();
    if (body.length === 0) {
      return;
    }
    if (this.kind === 'sherpa') {
      await this.local.speakOnce(body);
      return;
    }
    await this.ensureEngine();
    const eng = this.engine;
    if (eng === null) {
      throw new Error('引擎未就绪');
    }
    const sents = ttsSettings.splitForTts(body);
    for (const s of sents) {
      await new Promise<void>((resolve, reject) => {
        const listener: textToSpeech.SpeakListener = {
          onStart(requestId: string, response: textToSpeech.StartResponse): void {
            // 无需处理
          },
          onComplete(requestId: string, response: textToSpeech.CompleteResponse): void {
            resolve();
          },
          onStop(requestId: string, response: textToSpeech.StopResponse): void {
            resolve();
          },
          onError(requestId: string, errorCode: number, errorMessage: string): void {
            reject(new Error('TTS 错误 ' + errorCode + ': ' + errorMessage));
          }
        };
        eng.setListener(listener);
        const sp: textToSpeech.SpeakParams = {
          requestId: this.rid(),
          extraParams: {
            'speed': this.speed,
            'pitch': this.pitch,
            'volume': 1.0,
            'queueMode': 0
          }
        };
        try {
          eng.speak(s, sp);
        } catch (e) {
          reject(e instanceof Error ? e : new Error(String(e)));
        }
      });
    }
  }

  // ================= 系统引擎内部 =================
  private rid(): string {    this.seq++;
    return 'tts-' + this.seq;
  }

  private speakCurrent(): void {
    const eng = this.engine;
    if (eng === null || this.stopped) {
      return;
    }
    const text = this.sentences[this.cursor];
    const speakParams: textToSpeech.SpeakParams = {
      requestId: this.rid(),
      extraParams: {
        'speed': this.speed,
        'pitch': this.pitch,
        'volume': 1.0,
        'queueMode': 0
      }
    };
    try {
      eng.speak(text, speakParams);
    } catch (e) {
      const be = e as BusinessError;
      if (this.cb) {
        this.cb.onError('speak 失败: ' + (be && be.message ? be.message : String(e)));
      }
      this.stopped = true;
    }
  }
}

// 全局单例（跨页面共享播放状态）
export const globalTts: TtsPlayer = new TtsPlayer();
