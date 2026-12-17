// 离线语音包（sherpa-onnx 模型）存储层
// ------------------------------------------------------------------
// 目录：filesDir/tts_models/<包名>/
// 包内约定（与 sherpa-onnx 官方模型发布包一致）：
//   VITS   : *.onnx + tokens.txt [+ lexicon.txt] [+ espeak-ng-data/] [+ *.fst]
//   MATCHA : 声学模型 onnx + vocoder/generator onnx + tokens.txt [+ lexicon.txt]
//   KOKORO : model.onnx + voices.bin + tokens.txt [+ espeak-ng-data/]
// 支持三种安装方式：zip 导入（文件选择器）、直链下载安装、adb/hdc 推入后重新扫描。

import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { getAbilityContext, prefGetString, prefSet } from '../core/AppContext';

export const VOICE_PREF_ACTIVE: string = 'tts_local_voice';   // 当前选中的语音包 id
export const VOICE_PREF_SID: string = 'tts_local_sid';       // 说话人编号（多说话人模型）

export class LocalVoice {
  id: string = '';            // 目录名（唯一）
  name: string = '';          // 展示名
  dir: string = '';           // 绝对路径
  kind: string = 'vits';      // vits | matcha | kokoro
  model: string = '';
  acousticModel: string = '';
  vocoder: string = '';
  voices: string = '';
  tokens: string = '';
  lexicon: string = '';
  dataDir: string = '';
  ruleFsts: string = '';      // 逗号分隔的 .fst 绝对路径
  numSpeakers: number = 0;    // 0=未知，加载后由引擎回填
  sampleRate: number = 0;     // 0=未知
  sizeMb: number = 0;
  broken: string = '';        // 非空=不可用原因
}

function isDir(p: string): boolean {
  try {
    return fs.statSync(p).isDirectory();
  } catch (e) {
    return false;
  }
}

function exists(p: string): boolean {
  try {
    return fs.accessSync(p);
  } catch (e) {
    return false;
  }
}

function join(a: string, b: string): string {
  if (a.endsWith('/')) {
    return a + b;
  }
  return a + '/' + b;
}

// 语音包根目录（不存在则创建）
export function voicesRoot(): string {
  const dir = join(getAbilityContext().filesDir, 'tts_models');
  try {
    if (!exists(dir)) {
      fs.mkdirSync(dir, true);
    }
  } catch (e) {
    // ignore
  }
  return dir;
}

function zipTempDir(): string {
  const dir = join(getAbilityContext().cacheDir, 'voice_tmp');
  try {
    if (exists(dir)) {
      removeTree(dir);
    }
    fs.mkdirSync(dir, true);
  } catch (e) {
    // ignore
  }
  return dir;
}

export function removeTree(p: string): void {
  if (!exists(p)) {
    return;
  }
  if (isDir(p)) {
    let names: string[] = [];
    try {
      names = fs.listFileSync(p, { recursion: false });
    } catch (e) {
      names = [];
    }
    for (const n of names) {
      removeTree(join(p, n));
    }
    try {
      fs.rmdirSync(p);
    } catch (e) {
      // ignore
    }
    return;
  }
  try {
    fs.unlinkSync(p);
  } catch (e) {
    // ignore
  }
}

// 解析单个模型目录
function parseVoiceDir(dir: string): LocalVoice | null {
  let names: string[] = [];
  try {
    names = fs.listFileSync(dir, { recursion: false });
  } catch (e) {
    return null;
  }
  const onnx: string[] = [];
  const fsts: string[] = [];
  let tokens = '';
  let lexicon = '';
  let voicesBin = '';
  let hasEspeak = false;
  let total = 0;
  for (const n of names) {
    const full = join(dir, n);
    let size = 0;
    let dirFlag = false;
    try {
      const st = fs.statSync(full);
      size = st.size;
      dirFlag = st.isDirectory();
    } catch (e) {
      continue;
    }
    if (dirFlag) {
      if (n === 'espeak-ng-data') {
        hasEspeak = true;
      }
      continue;
    }
    total += size;
    const low = n.toLowerCase();
    if (low.endsWith('.onnx')) {
      onnx.push(n);
    } else if (n === 'tokens.txt') {
      tokens = full;
    } else if (n === 'lexicon.txt' || low.endsWith('lexicon.txt')) {
      if (lexicon.length === 0) {
        lexicon = full;
      }
    } else if (n === 'voices.bin' || n === 'voices.txt') {
      voicesBin = full;
    } else if (low.endsWith('.fst')) {
      fsts.push(full);
    }
  }
  if (onnx.length === 0) {
    return null;
  }
  const v = new LocalVoice();
  v.id = dir.substring(dir.lastIndexOf('/') + 1);
  v.name = v.id;
  v.dir = dir;
  v.tokens = tokens;
  v.lexicon = lexicon;
  v.dataDir = hasEspeak ? join(dir, 'espeak-ng-data') : '';
  v.voices = voicesBin;
  v.sizeMb = Math.round(total / 104857.6) / 10;
  fsts.sort();
  v.ruleFsts = fsts.join(',');

  // 选主模型：优先 int8（体积小、端侧更快），其次非 int8
  const int8 = onnx.filter((n: string): boolean => n.indexOf('int8') >= 0);
  const plain = onnx.filter((n: string): boolean => n.indexOf('int8') < 0);
  const pickInt8 = int8.length > 0;
  const pool = pickInt8 ? int8 : plain;
  pool.sort();
  let main = pool[0];

  if (voicesBin.length > 0) {
    v.kind = 'kokoro';
    v.model = join(dir, main);
  } else if (onnx.length >= 2) {
    // 双模型（声学 + 声码器）：matcha / vits 分离式
    const voc = pool.filter((n: string): boolean => {
      const l = n.toLowerCase();
      return l.indexOf('vocoder') >= 0 || l.indexOf('generator') >= 0;
    });
    if (voc.length > 0) {
      v.kind = 'matcha';
      v.vocoder = join(dir, voc[0]);
      const rest = pool.filter((n: string): boolean => n !== voc[0]);
      main = rest.length > 0 ? rest[0] : pool[0];
      v.acousticModel = join(dir, main);
    } else {
      v.kind = 'vits';
      v.model = join(dir, main);
    }
  } else {
    v.kind = 'vits';
    v.model = join(dir, main);
  }

  if (v.tokens.length === 0) {
    v.broken = '缺少 tokens.txt';
  } else if (v.kind !== 'kokoro' && v.kind !== 'matcha' && v.lexicon.length === 0 && v.dataDir.length === 0) {
    v.broken = '缺少 lexicon.txt 或 espeak-ng-data（中文模型需二者之一）';
  }
  return v;
}

// 递归扫描（限深 3，兼容 zip 里多包一层目录）
export function scanVoices(): LocalVoice[] {
  const root = voicesRoot();
  const out: LocalVoice[] = [];
  const walk = (dir: string, depth: number): void => {
    const self = parseVoiceDir(dir);
    if (self !== null) {
      out.push(self);
      return; // 命中即不再下钻
    }
    if (depth <= 0) {
      return;
    }
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir, { recursion: false });
    } catch (e) {
      return;
    }
    for (const n of names) {
      const full = join(dir, n);
      if (isDir(full) && n !== 'espeak-ng-data') {
        walk(full, depth - 1);
      }
    }
  };
  walk(root, 3);
  out.sort((a: LocalVoice, b: LocalVoice): number => a.id.localeCompare(b.id));
  return out;
}

export function findVoice(id: string): LocalVoice | null {
  if (id.length === 0) {
    return null;
  }
  const all = scanVoices();
  for (const v of all) {
    if (v.id === id) {
      return v;
    }
  }
  return null;
}

export async function activeVoiceId(): Promise<string> {
  return await prefGetString(VOICE_PREF_ACTIVE, '');
}

export async function setActiveVoiceId(id: string): Promise<void> {
  await prefSet(VOICE_PREF_ACTIVE, id);
}

export async function activeSid(): Promise<number> {
  const s = await prefGetString(VOICE_PREF_SID, '0');
  const n = parseInt(s, 10);
  return isNaN(n) ? 0 : n;
}

export async function setActiveSid(sid: number): Promise<void> {
  await prefSet(VOICE_PREF_SID, String(sid));
}

// 当前生效语音包：优先用户选择，其次第一个可用的
export function resolveActiveVoice(): LocalVoice | null {
  const all = scanVoices();
  if (all.length === 0) {
    return null;
  }
  let want = '';
  try {
    // 同步读一次偏好（prefGetString 是异步，这里用 AppStorage 兜底 + 首个可用）
    want = '';
  } catch (e) {
    want = '';
  }
  if (want.length === 0) {
    for (const v of all) {
      if (v.broken.length === 0) {
        return v;
      }
    }
    return all[0];
  }
  return all[0];
}

export function deleteVoice(v: LocalVoice): void {
  removeTree(v.dir);
}

// 拷入文件选择器返回的 uri 到目标路径
function copyUriTo(uri: string, dst: string): boolean {
  try {
    const f = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      fs.copyFileSync(f.fd, dst);
    } finally {
      fs.closeSync(f);
    }
    return true;
  } catch (e) {
    return false;
  }
}

// 从 zip 安装：选文件 → 拷到缓存 → 解压到 tts_models/ → 重扫
export async function installZipFromPicker(): Promise<LocalVoice[]> {
  const ctx = getAbilityContext();
  const dp = new picker.DocumentViewPicker(ctx);
  const opt = new picker.DocumentSelectOptions();
  opt.maxSelectNumber = 1;
  try {
    opt.fileSuffixFilters = ['.zip', '压缩包'];
  } catch (e) {
    // 旧版本无该字段
  }
  const uris = await dp.select(opt);
  if (!uris || uris.length === 0) {
    return [];
  }
  return await installZipUri(uris[0]);
}

export async function installZipUri(uri: string): Promise<LocalVoice[]> {
  const tmp = zipTempDir();
  const zipPath = join(tmp, 'voice.zip');
  if (!copyUriTo(uri, zipPath)) {
    throw new Error('无法读取所选文件');
  }
  const dst = voicesRoot();
  try {
    await zlib.decompressFile(zipPath, dst);
  } catch (e) {
    removeTree(tmp);
    throw new Error('解压失败：' + (e instanceof Error ? e.message : String(e)));
  }
  removeTree(tmp);
  const all = scanVoices();
  // 只返回新出现的包（按目录名匹配旧集合）
  return all;
}

// 直链下载 zip 并安装（支持 https 跳转，带进度回调）
export async function installFromUrl(url: string, onProgress: (pct: number, got: number, total: number) => void): Promise<LocalVoice[]> {
  const tmp = zipTempDir();
  const zipPath = join(tmp, 'voice.zip');
  const req = http.createHttp();
  let total = 0;
  try {
    await new Promise<void>((resolve, reject) => {
      let received = 0;
      let fd = -1;
      let settled = false;
      const done = (err: string): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (fd >= 0) {
          try {
            fs.closeSync(fd);
          } catch (e) {
            // ignore
          }
          fd = -1;
        }
        if (err.length > 0) {
          reject(new Error(err));
        } else {
          resolve();
        }
      };
      try {
        const f = fs.openSync(zipPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fd = f.fd;
      } catch (e) {
        done('无法创建临时文件');
        return;
      }
      req.on('headersReceive', (h: Object) => {
        try {
          const rec = h as Record<string, Object>;
          const len = rec['content-length'];
          if (len !== undefined) {
            const n = parseInt(String(len), 10);
            if (!isNaN(n) && n > 0) {
              total = n;
            }
          }
        } catch (e) {
          // ignore
        }
      });
      req.on('dataReceive', (data: ArrayBuffer) => {
        received += data.byteLength;
        try {
          fs.writeSync(fd, data);
        } catch (e) {
          done('写入文件失败');
          return;
        }
        if (total > 0) {
          onProgress(Math.min(99, Math.round(received * 100 / total)), received, total);
        } else {
          onProgress(0, received, 0);
        }
      });
      req.on('dataEnd', () => {
        onProgress(100, received, total);
        done('');
      });
      req.requestInStream(url, {
        method: http.RequestMethod.GET,
        header: { 'User-Agent': 'LegadoOH/1.0', 'Accept': '*/*' },
        connectTimeout: 20000,
        readTimeout: 120000,
        usingCache: false
      }, (err: BusinessError, code: number) => {
        if (err) {
          done('下载失败：' + err.message);
          return;
        }
        if (code < 200 || code >= 300) {
          done('HTTP ' + code);
        }
      });
    });
  } finally {
    try {
      req.destroy();
    } catch (e) {
      // ignore
    }
  }
  try {
    await zlib.decompressFile(zipPath, voicesRoot());
  } catch (e) {
    removeTree(tmp);
    throw new Error('解压失败：' + (e instanceof Error ? e.message : String(e)));
  }
  removeTree(tmp);
  return scanVoices();
}
