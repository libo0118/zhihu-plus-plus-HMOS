import { FeedTargetKind, FeedTargetSummary } from 'data';

/** 信息流和问题回答卡片共享正文、作者及统计的排版。 */
@Component
export struct FeedContentSummary {
  target: FeedTargetSummary = {
    kind: FeedTargetKind.ANSWER, id: '', title: '', excerpt: '', url: '', voteupCount: 0, commentCount: 0,
    topicIds: []
  };
  showTitle: boolean = true;
  showStatistics: boolean = true;
  /** 摘要行数：信息流多列时收窄卡宽传入 2，其余场景保持默认 3 行。 */
  summaryMaxLines: number = 3;
  /** 是否显示作者行：热榜条目是问题（无作者），显示会退化成「空头像 + 知乎用户」。 */
  showAuthor: boolean = true;

  build() {
    Column({ space: 6 }) {
      if (this.showTitle && this.target.title.length > 0) {
        Text(this.target.title)
          .fontSize(16.5)
          .lineHeight(23)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.primary_text'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if (this.showAuthor) {
        Row({ space: 6 }) {
          if ((this.target.author?.avatarUrl ?? '').length > 0) {
            Image(this.target.author?.avatarUrl)
              .width(18).height(18).borderRadius(9).objectFit(ImageFit.Cover)
          }
          Text(this.target.author?.name || '知乎用户')
            .fontSize($r('app.float.secondary_font_size'))
            .fontColor($r('app.color.secondary_text'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Center)
      }
      if (this.target.excerpt.trim().length > 0) {
        Text(this.target.excerpt)
          .fontSize(14)
          .lineHeight(20)
          .fontColor($r('app.color.primary_text'))
          .maxLines(this.summaryMaxLines).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }
      if (this.showStatistics) {
        Text(`${this.target.voteupCount ?? '—'} 赞同 · ${this.target.commentCount ?? '—'} 评论`)
          .width('100%')
          .fontSize($r('app.float.secondary_font_size'))
          .fontColor($r('app.color.secondary_text'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
