// PCM 播放器：sherpa-onnx 输出 float32 单声道音频，这里转 16bit 小端、
// 必要时重采样到 AudioRenderer 支持的采样率，用 writeData 回调持续喂数据。
// 队列 + 静音填充保证不爆音，stop() 立即静音（暂停/切章不需要等播放完）。

import { audio } from '@kit.AudioKit';

// AudioRenderer 只接受固定枚举采样率 → 取最近的合法值，并在其前做重采样
const VALID_RATES: number[] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000, 64000, 96000];

function pickRate(src: number): number {
  let best = 22050;
  let diff = 1e9;
  for (const r of VALID_RATES) {
    const d = Math.abs(r - src);
    // 优先不降采样（同等误差时取较大者）
    if (d < diff || (d === diff && r > best)) {
      diff = d;
      best = r;
    }
  }
  return best;
}

// 线性插值重采样（语音够用，且无第三方依赖）
function resample(src: Float32Array, from: number, to: number): Float32Array {
  if (from === to || src.length === 0) {
    return src;
  }
  const ratio = to / from;
  const outLen = Math.max(1, Math.floor(src.length * ratio));
  const out = new Float32Array(outLen);
  for (let i = 0; i < outLen; i++) {
    const x = i / ratio;
    const i0 = Math.floor(x);
    const i1 = Math.min(i0 + 1, src.length - 1);
    const t = x - i0;
    out[i] = src[i0] * (1 - t) + src[i1] * t;
  }
  return out;
}

function toInt16(src: Float32Array): Int16Array {
  const out = new Int16Array(src.length);
  for (let i = 0; i < src.length; i++) {
    let v = src[i];
    if (v > 1) {
      v = 1;
    } else if (v < -1) {
      v = -1;
    }
    out[i] = Math.round(v * 32767);
  }
  return out;
}

export class PcmPlayer {
  private renderer: audio.AudioRenderer | null = null;
  private rate: number = 22050;
  private queue: Int16Array[] = [];
  private cur: Int16Array | null = null;
  private off: number = 0;
  private started: boolean = false;
  private waiter: (() => void) | null = null;

  getSampleRate(): number {
    return this.rate;
  }

  async ensure(srcRate: number): Promise<void> {
    const target = pickRate(srcRate > 0 ? srcRate : 22050);
    if (this.renderer !== null && this.rate === target) {
      return;
    }
    await this.release();
    this.rate = target;
    const opts: audio.AudioRendererOptions = {
      streamInfo: {
        samplingRate: target as audio.AudioSamplingRate,
        channels: audio.AudioChannel.CHANNEL_1,
        sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
      },
      rendererInfo: {
        usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
        rendererFlags: 0
      }
    };
    const r = await audio.createAudioRenderer(opts);
    r.on('writeData', (buf: ArrayBuffer) => {
      this.fill(buf);
      return audio.AudioDataCallbackResult.VALID;
    });
    await r.start();
    this.renderer = r;
    this.started = true;
  }

  private fill(buf: ArrayBuffer): void {
    const dst = new Int16Array(buf);
    let w = 0;
    while (w < dst.length) {
      if (this.cur === null) {
        if (this.queue.length === 0) {
          // 队列空：补静音，避免欠采样时爆音
          dst.fill(0, w);
          return;
        }
        this.cur = this.queue.shift() as Int16Array;
        this.off = 0;
      }
      const n = Math.min(dst.length - w, this.cur.length - this.off);
      dst.set(this.cur.subarray(this.off, this.off + n), w);
      w += n;
      this.off += n;
      if (this.off >= this.cur.length) {
        this.cur = null;
      }
    }
  }

  // 排队一段音频并等待其播完（可被 abort 打断）
  async play(samples: Float32Array, srcRate: number): Promise<void> {
    if (samples.length === 0) {
      return;
    }
    await this.ensure(srcRate);
    const rs = resample(samples, srcRate > 0 ? srcRate : 22050, this.rate);
    const pcm = toInt16(rs);
    this.queue.push(pcm);
    const ms = Math.round(pcm.length * 1000 / this.rate);
    await this.waitAbortable(ms);
  }

  // 排队一段静音并等待（句间停顿）
  async playSilence(ms: number): Promise<void> {
    if (ms <= 0) {
      return;
    }
    const n = Math.max(1, Math.round(ms * this.rate / 1000));
    this.queue.push(new Int16Array(n));
    await this.waitAbortable(ms);
  }

  // 只排队，不等待（用于流式追加）
  async push(samples: Float32Array, srcRate: number): Promise<void> {
    if (samples.length === 0) {
      return;
    }
    await this.ensure(srcRate);
    const rs = resample(samples, srcRate > 0 ? srcRate : 22050, this.rate);
    this.queue.push(toInt16(rs));
  }

  private async waitAbortable(ms: number): Promise<void> {
    await new Promise<void>((resolve) => {
      let finished = false;
      const t = setTimeout(() => {
        if (finished) {
          return;
        }
        finished = true;
        this.waiter = null;
        resolve();
      }, ms);
      this.waiter = (): void => {
        if (finished) {
          return;
        }
        finished = true;
        clearTimeout(t);
        this.waiter = null;
        resolve();
      };
    });
  }

  // 立刻静音（暂停）
  stop(): void {
    this.queue = [];
    this.cur = null;
    this.off = 0;
    if (this.waiter !== null) {
      this.waiter();
    }
  }

  async release(): Promise<void> {
    this.stop();
    const r = this.renderer;
    this.renderer = null;
    this.started = false;
    if (r === null) {
      return;
    }
    try {
      r.off('writeData');
    } catch (e) {
      // ignore
    }
    try {
      await r.stop();
    } catch (e) {
      // ignore
    }
    try {
      await r.release();
    } catch (e) {
      // ignore
    }
  }
}
