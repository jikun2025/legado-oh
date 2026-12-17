// 全局常量与默认配置
export class Consts {
  // 移动端 UA（起点 m 站对桌面 UA 会 302 到 www 域）
  static readonly UA: string =
    'Mozilla/5.0 (Linux; Android 13; M2102J2SC) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.6099.230 Mobile Safari/537.36';

  static readonly DB_NAME: string = 'legado.db';
  static readonly PREFS_NAME: string = 'legado_prefs';

  // 章节正文缓存目录（应用 filesDir 下）
  static readonly CACHE_DIR: string = 'chapters';

  // rawfile 内置示例书源（起点镜像 v6）
  static readonly SEED_SOURCE_FILE: string = 'booksource_seed.json';

  static readonly DEFAULT_SEARCH_URL: string = '/#s={key}';

  static readonly TIMEOUT_CONNECT: number = 10000;
  static readonly TIMEOUT_READ: number = 20000;
  static readonly MAX_RETRY: number = 2;

  // 单页响应体上限（字符数）：超大页面多为垃圾/跳转壳（内联 JS 塞满全文），
  // 直接解析会把 ArkTS 共享堆打爆（0.2.1 换源刷目录 OOM 闪退）
  static readonly MAX_BODY_CHARS: number = 3000000;

  // 阅读页默认
  static readonly DEF_FONT_SIZE: number = 20;
  static readonly DEF_LINE_HEIGHT: number = 1.6;
  static readonly PREF_FONT_SIZE: string = 'read_font_size';
  static readonly PREF_LINE_HEIGHT: string = 'read_line_height';
  static readonly PREF_NIGHT: string = 'read_night';
  static readonly PREF_TTS_SPEED: string = 'tts_speed';
  static readonly PREF_TTS_VOICE: string = 'tts_voice';

  // 阅读设置 v2（JSON blob，含翻页方式/颜色/边距等全部项）
  static readonly PREF_READ_V2: string = 'read_settings_v2';

  // 备份 / WebDAV
  static readonly BACKUP_FILE_NAME: string = 'legado-oh-backup.json';
  static readonly PREF_WD_URL: string = 'webdav_url';
  static readonly PREF_WD_USER: string = 'webdav_user';
  static readonly PREF_WD_PASS: string = 'webdav_pass';
  static readonly PREF_WD_FILE: string = 'webdav_file';

  // TTS 引擎与音色
  static readonly PREF_TTS_ENGINE: string = 'tts_engine';   // 'system' | 'sherpa'
  static readonly PREF_TTS_PERSON: string = 'tts_person';   // 系统音色编号
  static readonly MODEL_DIR: string = 'tts_models';         // 语音包（sherpa-onnx 模型）目录

  // 自定义字体目录
  static readonly FONT_DIR: string = 'fonts';
}

// 阅读背景预设（bg=页面背景，text=默认字色；用户可单独覆盖字色）
export interface BgPreset {
  name: string;
  bg: string;
  text: string;
}

export class ReadBg {
  // 与高保真原型 legado-reader-full.html 的颜色圆点一一对应（默认 / 微信读书 / 羊皮纸 / 夜间 / 典雅蓝）
  static readonly PRESETS: BgPreset[] = [
    { name: '默认', bg: '#F5F5F5', text: '#000000' },
    { name: '微信读书', bg: '#C0EDC6', text: '#0B0B0B' },
    { name: '羊皮纸', bg: '#E8E0D0', text: '#333333' },
    { name: '夜间', bg: '#2B2B2B', text: '#A9A9A9' },
    { name: '典雅蓝', bg: '#E3F2FD', text: '#0D47A1' }
  ];

  static preset(i: number): BgPreset {
    const n = ReadBg.PRESETS.length;
    const idx = ((i % n) + n) % n;
    return ReadBg.PRESETS[idx];
  }

  // 夜间背景判定（用于状态栏字色等反色处理）：按背景相对亮度判断，不依赖下标
  static isDark(i: number): boolean {
    const h = ReadBg.preset(i).bg;
    const r = parseInt(h.substring(1, 3), 16);
    const g = parseInt(h.substring(3, 5), 16);
    const b = parseInt(h.substring(5, 7), 16);
    return (0.299 * r + 0.587 * g + 0.114 * b) / 255 < 0.5;
  }
}

// 主题色
export class Theme {
  static readonly LIGHT_BG: string = '#F5F5F5';
  static readonly LIGHT_CARD: string = '#FFFFFF';
  static readonly LIGHT_TEXT: string = '#212121';
  static readonly LIGHT_SUB: string = '#757575';
  static readonly DARK_BG: string = '#1E1E1E';
  static readonly DARK_CARD: string = '#2A2A2A';
  static readonly DARK_TEXT: string = '#D8D8D8';
  static readonly DARK_SUB: string = '#9A9A9A';
  static readonly ACCENT: string = '#2E66A8';
  static readonly DANGER: string = '#C0392B';
  static readonly READ_BG_DAY: string = '#EEDFC0';
  static readonly READ_TEXT_DAY: string = '#3E3A33';
  static readonly READ_BG_NIGHT: string = '#1A1A1A';
  static readonly READ_TEXT_NIGHT: string = '#8A8A8A';
}
