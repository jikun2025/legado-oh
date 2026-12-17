// 本地 TTS 引擎：sherpa-onnx（ohpm 包 sherpa_onnx，内含 arm64-v8a / x86_64 原生库）
// ------------------------------------------------------------------
// 流程：加载语音包（VITS/Matcha/Kokoro onnx）→ 逐句 generateAsync 合成 float32 PCM
//      → PcmPlayer 转 16bit 重采样播放 → 播完推进下一句。
// 合成下一句与当前句播放并行（预取），降低句间停顿。

import {
  OfflineTts, OfflineTtsConfig, OfflineTtsVitsModelConfig, OfflineTtsMatchaModelConfig,
  OfflineTtsKokoroModelConfig, TtsOutput, TtsInput
} from 'sherpa_onnx';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TtsCallbacks } from './TtsTypes';
import { ttsSettings } from './TtsPrefs';
import { PcmPlayer } from './AudioOut';
import { LocalVoice, findVoice, scanVoices, activeVoiceId, activeSid } from './VoiceStore';

export class LocalTtsPlayer {
  private tts: OfflineTts | null = null;
  private voiceId: string = '';
  private voice: LocalVoice | null = null;
  private sid: number = 0;
  private speed: number = 1.0;
  private pitch: number = 1.0;      // 音调因子：>1 升调（重采样实现，语速由合成端反向补偿）
  private pauseMs: number = 60;     // 句间停顿
  private sentences: string[] = [];
  private cursor: number = 0;
  private stopped: boolean = true;
  private token: number = 0;
  private cb: TtsCallbacks | null = null;
  private player: PcmPlayer = new PcmPlayer();
  private loading: boolean = false;

  // 载入耗时/状态（供 UI 显示）
  loadMs: number = 0;

  setCallbacks(cb: TtsCallbacks): void {
    this.cb = cb;
  }

  setSpeed(v: number): void {
    this.speed = Math.min(Math.max(v, 0.5), 2.0);
  }

  setPitch(v: number): void {
    this.pitch = Math.min(Math.max(v, 0.75), 1.35);
  }

  setPauseMs(ms: number): void {
    this.pauseMs = Math.min(Math.max(Math.round(ms), 0), 800);
  }

  // 传给模型的语速：播放端按 pitch 升采样会把时长压缩 1/pitch，故合成端先按 1/pitch 放慢，
  // 两者相乘 = 净语速 speed，音高整体上移 pitch
  private modelSpeed(): number {
    const s = this.speed / this.pitch;
    return Math.min(Math.max(s, 0.1), 4.0);
  }

  setSid(sid: number): void {
    this.sid = sid < 0 ? 0 : sid;
  }

  getSid(): number {
    return this.sid;
  }

  isReady(): boolean {
    return this.tts !== null;
  }

  currentVoiceId(): string {
    return this.voiceId;
  }

  sampleRate(): number {
    return this.tts !== null ? this.tts.sampleRate : 0;
  }

  numSpeakers(): number {
    return this.tts !== null ? this.tts.numSpeakers : 0;
  }

  // 首次安装/切换语音包后调用；voiceIdOverride 用于「试听未选中的包」
  async ensureEngine(forceReload: boolean = false, voiceIdOverride: string = ''): Promise<void> {
    if (this.tts !== null && !forceReload && (voiceIdOverride.length === 0 || voiceIdOverride === this.voiceId)) {
      return;
    }
    if (this.tts !== null && voiceIdOverride.length > 0 && voiceIdOverride !== this.voiceId) {
      forceReload = true;
    }
    if (this.loading) {
      // 等当前加载完（简单的忙等轮询，最多 8s）
      for (let i = 0; i < 160 && this.loading; i++) {
        await new Promise<void>((r) => setTimeout(r, 50));
      }
      if (this.tts !== null && !forceReload) {
        return;
      }
    }
    this.loading = true;
    try {
      const want = await this.pickVoice(voiceIdOverride);
      if (want === null) {
        throw new Error('未安装离线语音包：请到「我的 → 语音包」导入模型（.zip）或填写下载链接');
      }
      if (want.broken.length > 0) {
        throw new Error('语音包「' + want.name + '」不可用：' + want.broken);
      }
      const t0 = Date.now();
      const eng = this.createTts(want);
      this.loadMs = Date.now() - t0;
      this.tts = eng;
      this.voice = want;
      this.voiceId = want.id;
      // 多说话人模型：沿用已保存的说话人编号，越界则归零
      const sid0 = await activeSid();
      const n = eng.numSpeakers;
      this.sid = n > 0 ? (sid0 >= 0 && sid0 < n ? sid0 : 0) : 0;
    } finally {
      this.loading = false;
    }
  }

  private async pickVoice(overrideId: string = ''): Promise<LocalVoice | null> {
    // 优先用户选择的包；不存在则用第一个可用包
    let wantedId = overrideId;
    if (wantedId.length === 0) {
      try {
        wantedId = await activeVoiceId();
      } catch (e) {
        wantedId = '';
      }
    }
    if (wantedId.length > 0) {
      const v = findVoice(wantedId);
      if (v !== null && v.broken.length === 0) {
        return v;
      }
    }
    const all = scanVoices();
    for (const v of all) {
      if (v.broken.length === 0) {
        return v;
      }
    }
    if (all.length > 0) {
      return all[0];
    }
    return null;
  }

  private createTts(v: LocalVoice): OfflineTts {
    const cfg = new OfflineTtsConfig();
    cfg.ruleFsts = v.ruleFsts;
    cfg.ruleFars = '';
    cfg.maxNumSentences = 1;
    cfg.silenceScale = 0.2;
    cfg.model.numThreads = 2;
    cfg.model.debug = false;
    cfg.model.provider = 'cpu';
    if (v.kind === 'matcha') {
      const mc: OfflineTtsMatchaModelConfig = cfg.model.matcha;
      mc.acousticModel = v.acousticModel;
      mc.vocoder = v.vocoder;
      mc.tokens = v.tokens;
      mc.lexicon = v.lexicon;
      mc.dataDir = v.dataDir;
    } else if (v.kind === 'kokoro') {
      const kc: OfflineTtsKokoroModelConfig = cfg.model.kokoro;
      kc.model = v.model;
      kc.voices = v.voices;
      kc.tokens = v.tokens;
      kc.dataDir = v.dataDir;
      kc.lexicon = v.lexicon;
      kc.lang = 'zh';
    } else {
      const vc: OfflineTtsVitsModelConfig = cfg.model.vits;
      vc.model = v.model;
      vc.tokens = v.tokens;
      vc.lexicon = v.lexicon;
      vc.dataDir = v.dataDir;
    }
    return new OfflineTts(cfg);
  }

  // 合成单句（供试听用）
  async synth(text: string): Promise<TtsOutput> {
    await this.ensureEngine();
    const eng = this.tts;
    if (eng === null) {
      throw new Error('引擎未就绪');
    }
    const input = new TtsInput();
    input.text = text;
    input.sid = this.sid;
    input.speed = this.modelSpeed();
    return await eng.generateAsync(input);
  }

  // 试听：合成并播放一句
  async speakOnce(text: string): Promise<void> {
    const t0 = Date.now();
    const out = await this.synth(text);
    this.logAudio('preview', text.length, out);
    await this.player.play(out.samples, out.sampleRate * this.pitch);
    hilog.info(0x0000, 'LocalTts', 'preview done: synth+play %{public}d ms load %{public}d ms',
      Date.now() - t0, this.loadMs);
  }

  private peakOf(samples: Float32Array): number {
    let p = 0;
    for (let i = 0; i < samples.length; i++) {
      const a = Math.abs(samples[i]);
      if (a > p) {
        p = a;
      }
    }
    return p;
  }

  // 音频自检：样本数 / 时长 / 峰值（用于确认真的合成了语音而非静音）
  private logAudio(tag: string, chars: number, out: TtsOutput): void {
    let peak = 0;
    let sum = 0;
    for (let i = 0; i < out.samples.length; i++) {
      const a = Math.abs(out.samples[i]);
      if (a > peak) {
        peak = a;
      }
      sum += a;
    }
    const ms = out.sampleRate > 0 ? Math.round(out.samples.length * 1000 / out.sampleRate) : 0;
    const avg = out.samples.length > 0 ? sum / out.samples.length : 0;
    // hilog 仅支持 %d/%s/%f 基本格式，浮点用整数放大表示
    hilog.info(0x0000, 'LocalTts',
      '%{public}s chars=%{public}d samples=%{public}d rate=%{public}d dur=%{public}d peak_milli=%{public}d avg_e4=%{public}d',
      tag, chars, out.samples.length, out.sampleRate, ms, Math.round(peak * 1000), Math.round(avg * 10000));
  }

  async playChapter(text: string): Promise<void> {
    await this.ensureEngine();
    if (this.tts === null) {
      throw new Error('引擎未就绪');
    }
    const sents = ttsSettings.splitForTts(text);
    if (sents.length === 0) {
      if (this.cb) {
        this.cb.onChapterDone();
      }
      return;
    }
    this.sentences = sents;
    this.cursor = 0;
    this.stopped = false;
    this.token++;
    // 启动即返回：整章播放由后台循环推进，调用方（TtsControl）立刻把状态置为“正在朗读”
    void this.runLoop(this.token);
  }

  private async gen(i: number): Promise<TtsOutput | null> {
    const eng = this.tts;
    if (eng === null || i < 0 || i >= this.sentences.length) {
      return null;
    }
    try {
      const input = new TtsInput();
      input.text = this.sentences[i];
      input.sid = this.sid;
      input.speed = this.modelSpeed();
      return await eng.generateAsync(input);
    } catch (e) {
      return null;
    }
  }

  private async runLoop(tk: number): Promise<void> {
    let prefetched: Promise<TtsOutput | null> | null = null;
    while (!this.stopped && tk === this.token && this.cursor < this.sentences.length) {
      const i = this.cursor;
      if (this.cb) {
        this.cb.onSentenceStart(i);
      }
      const fut = prefetched !== null ? prefetched : this.gen(i);
      prefetched = null;
      const out = await fut;
      if (this.stopped || tk !== this.token) {
        return;
      }
      // 空音频 / 全静音（标点句、模型不支持的字）：跳过，避免无声停顿
      if (out === null || out.samples.length === 0 || this.peakOf(out.samples) < 0.002) {
        // 空音频（生僻字/纯符号）：跳过但不清空计数
        this.cursor = i + 1;
        if (this.cb) {
          this.cb.onSentenceDone(i);
        }
        continue;
      }
      // 预取下一句（与当前句播放并行）
      if (i + 1 < this.sentences.length) {
        prefetched = this.gen(i + 1);
      }
      this.logAudio('sentence#' + i, this.sentences[i].length, out);
      await this.player.play(out.samples, out.sampleRate * this.pitch);
      if (this.stopped || tk !== this.token) {
        return;
      }
      if (this.pauseMs > 0) {
        await this.player.playSilence(this.pauseMs);
      }
      if (this.stopped || tk !== this.token) {
        return;
      }
      this.cursor = i + 1;
      if (this.cb) {
        this.cb.onSentenceDone(i);
      }
    }
    if (tk === this.token && !this.stopped) {
      this.stopped = true;
      if (this.cb) {
        this.cb.onChapterDone();
      }
    }
  }

  jumpToSentence(index: number): void {
    if (index < 0 || index >= this.sentences.length) {
      return;
    }
    this.cursor = index;
    this.stopped = false;
    this.token++;
    void this.runLoop(this.token);
  }

  pause(): void {
    this.stopped = true;
    this.token++;
    this.player.stop();
  }

  resume(): void {
    if (this.sentences.length > 0 && this.cursor < this.sentences.length) {
      this.stopped = false;
      this.token++;
      void this.runLoop(this.token);
    }
  }

  isPlaying(): boolean {
    return !this.stopped;
  }

  currentSentenceIndex(): number {
    return this.cursor;
  }

  sentenceTotal(): number {
    return this.sentences.length;
  }

  // 换语音包/退出时释放
  async release(): Promise<void> {
    this.pause();
    await this.player.release();
    this.tts = null;
    this.voiceId = '';
  }
}
