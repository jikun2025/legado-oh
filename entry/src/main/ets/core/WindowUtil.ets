// 窗口/系统栏统一策略（v4：主窗口引用 + 页面可见性驱动全屏）
// ------------------------------------------------------------------
// 用户要求：整体界面不得占用手机顶部状态栏区域，只有小说正文全屏阅读时占用。
// 应用默认「非沉浸式」—— setWindowLayoutFullScreen(false)，由系统把窗口内容
// 整体下移，状态栏/手势条区域不属于应用，任何页面都不会重叠。
// 仅 ReadPage「可见」时切 fullscreen(true)（正文真全屏），不可见即恢复。
//
// v4 修复 v3 的两处状态栏侵占根因：
// A. v3 把全屏切换挂在 ReadPage 的 aboutToAppear/aboutToDisappear（组件创建/
//    销毁）上。从阅读页 push 到听书页/详情页等子页时 ReadPage 并不销毁，
//    主窗口仍是 fullscreen(true)；子页全靠 + safeTop 补偿，insets 发布
//    时序稍有偏差（或页面漏补偿）就顶进状态栏。
//    → v4 改挂 onPageShow/onPageHide：push 离开阅读页即恢复非全屏，
//      返回阅读页（或从后台回前台）即重新全屏。
// B. v3 用 window.getLastWindow(ctx) 取窗口。TTS 悬浮子窗口存在时，
//    getLastWindow 会命中悬浮子窗 → setWindowLayoutFullScreen 被设到子窗上，
//    主窗口的全屏标志还不回来。
//    → v4 由 EntryAbility 在 onWindowStageCreate 缓存主窗口引用
//      （setMainWindow），全部窗口操作走该引用（同步、恒指主窗）；
//      getLastWindow 仅作兜底。
//
// 非沉浸式下 AppStorage 的 safeTopVp/safeBottomVp 恒发布 0：
// 各页保留的 `+ safeTop` 写法自动退化为无补偿，不会双重避让。
// ReadPage 自身的安全区由它自己读窗口 avoid area（computeSafe），不依赖 AppStorage。

import { window } from '@kit.ArkUI';

export const SAFE_TOP_KEY: string = 'safeTopVp';
export const SAFE_BOTTOM_KEY: string = 'safeBottomVp';

// 当前是否处于「阅读页可见」状态（由 enter/leave 显式维护，不依赖窗口属性查询）。
// 非全屏时 insets 恒为 0（系统已让出状态栏/手势条，页面不需要任何补偿）；
// 全屏时发布真实 avoid area，供全屏期间 push 出的子页避让。
let fullscreenReading: boolean = false;
let listenerRegistered: boolean = false;
let insetsChangedCb: (() => void) | null = null;

// 主窗口引用（EntryAbility onWindowStageCreate 注入）。
// v4 起全部窗口操作走这里：getLastWindow 在存在子窗口（TTS 悬浮小窗）时
// 可能返回子窗口，导致全屏/系统栏设置打错对象。
let mainWin: window.Window | null = null;

export function setMainWindow(win: window.Window): void {
  mainWin = win;
}

export function getMainWindow(): window.Window | null {
  return mainWin;
}

// 阅读页注册：avoid area 变化（全屏切换/状态栏显隐）时回调重算自身安全区
export function setOnInsetsChanged(cb: (() => void) | null): void {
  insetsChangedCb = cb;
}

export function publishInsets(w: window.Window): void {
  if (!fullscreenReading) {
    publishZero();
    return;
  }
  try {
    const a = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    AppStorage.setOrCreate(SAFE_TOP_KEY, px2vp(a.topRect.height));
    AppStorage.setOrCreate(SAFE_BOTTOM_KEY, px2vp(a.bottomRect.height));
  } catch (e) {
    publishZero();
  }
}

function publishZero(): void {
  AppStorage.setOrCreate(SAFE_TOP_KEY, 0);
  AppStorage.setOrCreate(SAFE_BOTTOM_KEY, 0);
}

// 应用级：默认非沉浸式（系统让出状态栏/手势条，UI 不与信息栏重叠）
export function setupNormalWindow(win: window.Window): void {
  mainWin = win;
  applyNormalBar(win);
  // 监听 avoid area 变化：全屏阅读期间发布真实 insets（供全屏期打开的子页避让），
  // 非全屏时归零（各页保留的 + safeTop 写法自动退化）。
  if (!listenerRegistered) {
    listenerRegistered = true;
    try {
      win.on('avoidAreaChange', () => {
        publishInsets(win);
        if (insetsChangedCb !== null) {
          insetsChangedCb();
        }
      });
    } catch (e) {
      listenerRegistered = false;
    }
  }
  publishZero();
}

function applyNormalBar(win: window.Window): void {
  try {
    win.setWindowSystemBarEnable(['status', 'navigation']);
    win.setWindowSystemBarProperties({
      statusBarColor: '#F5F5F5',
      navigationBarColor: '#F5F5F5',
      statusBarContentColor: '#000000',
      navigationBarContentColor: '#000000'
    });
  } catch (e) {
    // 部分设备不支持某些属性，忽略即可（不影响布局）
  }
}

// 阅读页可见（onPageShow）：正文真全屏（内容延伸到屏幕边缘，状态栏按需隐藏）
export function enterReadingImmersive(): void {
  fullscreenReading = true;
  const w = mainWin;
  if (w === null) {
    return;
  }
  try {
    w.setWindowLayoutFullScreen(true);
    publishInsets(w);
  } catch (e) {
    // ignore
  }
}

// 阅读页不可见（onPageHide：push 到子页 / 应用退后台）：
// 立即恢复非沉浸式 + 还回状态栏。其它界面一律不占用状态栏区域。
export function leaveReadingImmersive(): void {
  fullscreenReading = false;
  const w = mainWin;
  if (w === null) {
    return;
  }
  try {
    w.setWindowLayoutFullScreen(false);
  } catch (e) {
    // ignore
  }
  applyNormalBar(w);
  publishZero();
}

// 兼容旧调用名（ReadPage aboutToDisappear 已不再使用，保留导出防编译断裂）
export function restoreNormalWindow(): void {
  leaveReadingImmersive();
}
