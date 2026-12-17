// 通用可选芯片（单选态）。
// 说明：读屏面板里用 @Builder 传参数时，ArkUI 的「按值传递」不会刷新，选中态会粘在旧值上；
// 用自定义组件 + @Prop 才能随状态更新。

@Component
export struct ChipV {
  @Prop label: string = '';
  @Prop on: boolean = false;
  hue: string = '#E53935';
  onTap: () => void = () => {
  };

  build() {
    Text(this.label)
      .fontSize(12)
      .fontColor(this.on ? '#FFFFFF' : '#424242')
      .backgroundColor(this.on ? this.hue : '#F0F0F0')
      .borderRadius(14)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .onClick(() => {
        this.onTap();
      })
  }
}
