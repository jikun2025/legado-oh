// 通用书籍条目卡片（搜索/发现列表用），参照 legado 搜索结果样式

import { SearchBook } from '../model/Models';
import { Theme } from '../common/Constants';
import { BookRouteParams, pushBookDetail } from '../common/Router';

@Component
export struct BookItem {
  @Require @Prop book: SearchBook;
  @Prop showSource: boolean = true;

  private toParams(): BookRouteParams {
    const p = new BookRouteParams();
    p.bookUrl = this.book.bookUrl;
    p.tocUrl = this.book.tocUrl.length > 0 ? this.book.tocUrl : this.book.bookUrl;
    p.sourceUrl = this.book.sourceUrl;
    p.name = this.book.name;
    p.author = this.book.author;
    p.intro = this.book.intro;
    p.kind = this.book.kind;
    p.coverUrl = this.book.coverUrl;
    p.lastChapter = this.book.lastChapter;
    p.updateTime = this.book.updateTime;
    return p;
  }

  build() {
    Row({ space: 10 }) {
      // 封面（无图用书名色块）
      Stack() {
        if (this.book.coverUrl.length > 0) {
          Image(this.book.coverUrl)
            .width(56).height(74).borderRadius(4)
            .objectFit(ImageFit.Cover)
        } else {
          Column() {
            Text(this.book.name.substring(0, 4))
              .fontSize(13).fontColor(Color.White).maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width(56).height(74).borderRadius(4)
          .backgroundColor(Theme.ACCENT)
          .justifyContent(FlexAlign.Center)
          .padding(4)
        }
      }

      Column({ space: 4 }) {
        Text(this.book.name)
          .fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(Theme.LIGHT_TEXT)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 8 }) {
          if (this.book.author.length > 0) {
            Text(this.book.author).fontSize(12).fontColor(Theme.LIGHT_SUB).maxLines(1)
          }
          if (this.book.kind.length > 0) {
            Text(this.book.kind).fontSize(11).fontColor(Theme.LIGHT_SUB).maxLines(1)
          }
        }
        if (this.book.intro.length > 0) {
          Text(this.book.intro)
            .fontSize(12).fontColor(Theme.LIGHT_SUB)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.book.lastChapter.length > 0) {
          Text('最新：' + this.book.lastChapter)
            .fontSize(11).fontColor(Theme.LIGHT_SUB)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.showSource && this.book.sourceName.length > 0) {
          Text(this.book.sourceName + (this.book.numResults > 0 ? ' · ' + this.book.numResults + '本' : ''))
            .fontSize(10).fontColor('#9E9E9E')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(10)
    .backgroundColor(Theme.LIGHT_CARD)
    .borderRadius(8)
    .onClick(() => {
      pushBookDetail(this.toParams());
    })
  }
}
