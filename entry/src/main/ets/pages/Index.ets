// 主框架：底部四 Tab（书架 / 发现 / 搜索 / 我的），参照 legado 主界面布局
import { ShelfTab } from '../components/ShelfTab';
import { DiscoverTab } from '../components/DiscoverTab';
import { SearchTab } from '../components/SearchTab';
import { MineTab } from '../components/MineTab';
import { Theme } from '../common/Constants';
import { ttsControl } from '../tts/TtsControl';

const TAB_ON: string = '#E53935';
const TAB_OFF: string = '#9E9E9E';

@Entry
@Component
struct Index {
  @State currentTab: number = 0;
  @StorageProp('dbReady') dbReady: boolean = false;
  @StorageProp('dbError') dbError: string = '';
  // 沉浸式全屏下的安全区（由 WindowUtil 全局发布）：顶部避状态栏、底部避手势条
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  onPageShow(): void {
    // 从任意子页面返回主框架：朗读进行中则自动弹出悬浮小窗
    // （仅 show：离开本页进子页时不 hide，保证浮窗跨页面持续存在）
    ttsControl.autoFloatShow();
  }

  // 线性图标（与安卓版底栏一致：书店 / 罗盘 / 放大镜 / 人形），避免 Emoji 带来的彩色不一致
  @Builder
  tabIcon(index: number, color: string) {
    Stack() {
      if (index === 0) {
        // 书架：三本高低不同的书
        Row({ space: 3 }) {
          Rect().width(4).height(13).radius(1).fill(color)
          Rect().width(4).height(18).radius(1).fill(color)
          Rect().width(4).height(15).radius(1).fill(color)
        }
      } else if (index === 1) {
        // 发现：罗盘（圆 + 中心指针）
        Circle().width(18).height(18).fill(Color.Transparent)
          .stroke(color).strokeWidth(1.6)
        Row().width(5).height(5).backgroundColor(color).borderRadius(1)
          .rotate({ angle: 45 })
      } else if (index === 2) {
        // 搜索：放大镜
        Stack({ alignContent: Alignment.BottomEnd }) {
          Circle().width(13).height(13).fill(Color.Transparent)
            .stroke(color).strokeWidth(1.7)
            .offset({ x: -2, y: -2 })
          Row().width(7).height(1.8).borderRadius(1).backgroundColor(color)
            .rotate({ angle: 45 })
        }
        .width(18).height(18)
      } else {
        // 我的：头 + 肩
        Column({ space: 1 }) {
          Circle().width(7).height(7).fill(Color.Transparent)
            .stroke(color).strokeWidth(1.6)
          Row().width(14).height(7)
            .borderRadius({ topLeft: 7, topRight: 7 })
            .border({ width: 1.6, color: color })
        }
      }
    }
    .width(26).height(22)
    .align(Alignment.Center)
  }

  @Builder
  tabItem(title: string, index: number) {
    Column({ space: 3 }) {
      this.tabIcon(index, this.currentTab === index ? TAB_ON : TAB_OFF)
      Text(title)
        .fontSize(11)
        .fontColor(this.currentTab === index ? TAB_ON : TAB_OFF)
    }
    .width('100%')
    .height(52 + this.safeBottom)
    .padding({ bottom: this.safeBottom })
    .justifyContent(FlexAlign.Center)
  }

  build() {
    Column() {
      if (!this.dbReady && this.dbError.length === 0) {
        Column() {
          LoadingProgress().width(48).height(48)
          Text('初始化数据库…').fontSize(14).fontColor(Theme.LIGHT_SUB).margin({ top: 8 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.dbError.length > 0) {
        Column({ space: 10 }) {
          Text('初始化失败').fontSize(16).fontColor(Theme.DANGER)
          Text(this.dbError).fontSize(13).fontColor(Theme.LIGHT_SUB)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Tabs({ barPosition: BarPosition.End, index: this.currentTab }) {
          TabContent() {
            ShelfTab()
          }
          .tabBar(this.tabItem('书架', 0))

          TabContent() {
            DiscoverTab()
          }
          .tabBar(this.tabItem('发现', 1))

          TabContent() {
            SearchTab()
          }
          .tabBar(this.tabItem('搜索', 2))

          TabContent() {
            MineTab()
          }
          .tabBar(this.tabItem('我的', 3))
        }
        .barHeight(56 + this.safeBottom)
        .scrollable(false)
        .onChange((i: number) => {
          this.currentTab = i;
          // Tab 是子组件切页不触发 onPageShow，用 AppStorage 事件驱动书架/统计刷新
          AppStorage.setOrCreate('shelfRefresh', Date.now());
        })
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.LIGHT_BG)
  }
}
