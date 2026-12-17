// 窗口/系统栏统一策略（v3：仅正文阅读全屏）
// ------------------------------------------------------------------
// 用户要求：整体界面不得占用手机顶部状态栏区域，只有小说正文全屏阅读时占用。
// v3：应用默认「非沉浸式」—— setWindowLayoutFullScreen(false)，
// 由系统把窗口内容整体下移，状态栏/手势条区域不属于应用，任何页面都不会重叠。
// 仅 ReadPage 进入时切 fullscreen(true)（内容延伸到屏幕边缘，正文真全屏），
// 离开时恢复 false。
// 非沉浸式下 AppStorage 的 safeTopVp/safeBottomVp 恒发布 0：
// 各页保留的 `+ safeTop` 写法自动退化为无补偿，不会双重避让。
// ReadPage 自身的安全区由它自己读 window API（computeSafe），不依赖 AppStorage。

import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';

export const SAFE_TOP_KEY: string = 'safeTopVp';
export const SAFE_BOTTOM_KEY: string = 'safeBottomVp';

// 当前是否处于「阅读全屏」状态（由 enter/restore 显式维护，不依赖窗口属性查询）。
// 非全屏时 insets 恒为 0（系统已让出状态栏/手势条，页面不需要任何补偿）；
// 全屏时发布真实 avoid area，供阅读页 push 出的子页（听书/语音设置等）避让。
let fullscreenReading: boolean = false;
let listenerRegistered: boolean = false;
let insetsChangedCb: (() => void) | null = null;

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
  try {
    win.setWindowLayoutFullScreen(false);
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
  // 监听 avoid area 变化：全屏阅读期间发布真实 insets（供阅读期打开的子页避让），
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

// 进入阅读页：正文真全屏（内容延伸到屏幕边缘，状态栏按需隐藏）
export function enterReadingImmersive(ctx: common.UIAbilityContext): void {
  fullscreenReading = true;
  window.getLastWindow(ctx).then((w: window.Window) => {
    try {
      w.setWindowLayoutFullScreen(true);
      publishInsets(w);
    } catch (e) {
      // ignore
    }
  }).catch(() => {
  });
}

// 离开阅读页：恢复非沉浸式（其它界面不占用状态栏区域），并还回状态栏
export function restoreNormalWindow(ctx: common.UIAbilityContext): void {
  fullscreenReading = false;
  window.getLastWindow(ctx).then((w: window.Window) => {
    try {
      w.setWindowLayoutFullScreen(false);
      w.setWindowSystemBarEnable(['status', 'navigation']);
      w.setWindowSystemBarProperties({
        statusBarColor: '#F5F5F5',
        navigationBarColor: '#F5F5F5',
        statusBarContentColor: '#000000',
        navigationBarContentColor: '#000000'
      });
    } catch (e) {
      // ignore
    }
    publishZero();
  }).catch(() => {
  });
}
