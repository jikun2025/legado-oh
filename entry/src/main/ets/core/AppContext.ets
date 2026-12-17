// 全局上下文与偏好存取（EntryAbility 注入；TTS 保活需要 common.Context）

import { common, Context } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { Consts } from '../common/Constants';

let appCtx: common.UIAbilityContext | null = null;
let prefs: preferences.Preferences | null = null;
let winStage: window.WindowStage | null = null;

export function setAbilityContext(ctx: common.UIAbilityContext): void {
  appCtx = ctx;
}

// WindowStage 是 createSubWindow / createSubWindowWithOptions 的唯一入口（Window 上没有这两个方法），
// 悬浮听书小窗需要它来创建**非模态**子窗口（TYPE_DIALOG 会抢占应用级触摸焦点）。
export function setWindowStage(s: window.WindowStage | null): void {
  winStage = s;
}

export function getWindowStage(): window.WindowStage | null {
  return winStage;
}

export function getAbilityContext(): common.UIAbilityContext {
  if (appCtx === null) {
    throw new Error('UIAbilityContext 未初始化');
  }
  return appCtx;
}

export function baseContext(): Context {
  return getAbilityContext();
}

export async function getPrefs(): Promise<preferences.Preferences> {
  if (prefs === null) {
    prefs = await preferences.getPreferences(getAbilityContext(), Consts.PREFS_NAME);
  }
  return prefs;
}

export async function prefGetNumber(key: string, def: number): Promise<number> {
  const p = await getPrefs();
  const v = await p.get(key, def);
  return typeof v === 'number' ? v : def;
}

export async function prefGetBool(key: string, def: boolean): Promise<boolean> {
  const p = await getPrefs();
  const v = await p.get(key, def);
  return typeof v === 'boolean' ? v : def;
}

export async function prefGetString(key: string, def: string): Promise<string> {
  const p = await getPrefs();
  const v = await p.get(key, def);
  return typeof v === 'string' ? v : def;
}

export async function prefSet(key: string, val: preferences.ValueType): Promise<void> {
  const p = await getPrefs();
  await p.put(key, val);
  await p.flush();
}
