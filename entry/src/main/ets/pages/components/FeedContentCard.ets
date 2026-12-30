import { FEED_DIVIDER_ITEM_HORIZONTAL_PADDING_VP } from '../AppPageChrome';
import { feedCardExcerptMaxLines, FeedCardPresentation } from '../FeedCardPresentation';
import { FeedThumbnail } from './FeedThumbnail';

/**
 * “更多”按钮的图标内容（18fp ellipsis_circle、secondary_text）。
 * 页脚布局由 FeedContentCard 负责，按钮与 bindMenu 业务由页面槽位提供；
 * 两页按钮用同一 Builder 保证视觉规格一致。
 */
@Builder
export function feedCardMoreButtonContent() {
  SymbolGlyph($r('sys.symbol.ellipsis_circle'))
    .fontSize(18)
    .fontColor([$r('app.color.secondary_text')])
}

/** 未提供槽位时的空实现：页脚只渲染统计文字。 */
@Builder
function feedCardEmptyMoreSlot() {
}

/**
 * 主页信息流与收藏内容共用的单条内容卡片：外壳（Button + 卡片/分割线两种表面）、
 * 标题、作者行、图文摘要、页脚与“更多”槽位。展示模型经 FeedCardPresentation 适配
 * 后整体传入；组件不持有 repository/controller/session，也不识别页面来源
 * （测试 ID 与点击回调由页面显式传入）。
 */
@Component
export struct FeedContentCard {
  /** 展示模型：整体替换式不可变值；isBlocked 时组件改渲染屏蔽分支。 */
  @Prop presentation: FeedCardPresentation = new FeedCardPresentation();
  /** 当前最终列数（1~4）：决定摘要行数策略。 */
  @Prop columns: number = 1;
  /** 卡片外观：'card' 圆角表面 / 'divider' 底部分割线（与主页 feedCardStyle 同值域）。 */
  @Prop cardStyle: string = 'divider';
  /** “显示信息流缩略图”偏好：false 时按无图布局与行数渲染。 */
  @Prop showThumbnail: boolean = true;
  /** 根节点 / 页脚 / 屏蔽分支的测试 ID，由页面显式传入。 */
  @Prop cardTestId: string = '';
  @Prop footerTestId: string = '';
  @Prop blockedTestId: string = '';
  @Prop blockedRuleTestId: string = '';
  /** 主体点击回调（打开内容）。 */
  onOpen: () => void = (): void => {
  };
  /** 页脚“更多”按钮槽位：按钮与 bindMenu 业务由页面提供，组件只负责布局位置。 */
  @BuilderParam moreSlot: () => void = feedCardEmptyMoreSlot;

  private usesCardSurface(): boolean {
    return this.cardStyle === 'card';
  }

  /** 是否实际显示缩略图：偏好开启且展示模型带有效地址（FeedThumbnail 内再做 https 校验）。 */
  private hasThumbnail(): boolean {
    return this.showThumbnail && (this.presentation.thumbnailUrl ?? '').length > 0;
  }

  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: $r('app.float.spacing_xsmall') }) {
        if (this.presentation.isBlocked) {
          // 对齐上游 FeedDisplayItem（isFiltered）：标题显示“已屏蔽”，原因放摘要位置，
          // 标题/摘要/作者/来源与图片均不展示，页脚与菜单行保留。
          Text('已屏蔽')
            .id(this.blockedTestId)
            .fontSize(16.5)
            .lineHeight(23)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.primary_text'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(this.presentation.blockedReason)
            .id(this.blockedRuleTestId)
            .fontSize(14)
            .lineHeight(20)
            .fontColor($r('app.color.secondary_text'))
            .width('100%')
        } else {
          Text(this.presentation.title)
            .fontSize(16.5)
            .lineHeight(23)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.primary_text'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')

          if (this.presentation.authorName !== undefined) {
            Row({ space: $r('app.float.spacing_xsmall') }) {
              if ((this.presentation.authorAvatarUrl ?? '').length > 0) {
                Image(this.presentation.authorAvatarUrl)
                  .width(18)
                  .height(18)
                  .borderRadius(9)
                  .alt('用户头像')
              }
              Text(this.presentation.authorName ?? '')
                .fontSize($r('app.float.secondary_font_size'))
                .fontColor($r('app.color.secondary_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(VerticalAlign.Center)
          }

          // 对齐官方知乎“左文右图”紧凑布局：左侧摘要与补充说明，右侧固定紧凑缩略图。
          Row({ space: $r('app.float.spacing_small') }) {
            Column({ space: $r('app.float.spacing_xsmall') }) {
              if (this.presentation.excerpt.trim().length > 0) {
                Text(this.presentation.excerpt)
                  .fontSize(14)
                  .lineHeight(20)
                  .fontColor($r('app.color.secondary_text'))
                  .maxLines(feedCardExcerptMaxLines(this.hasThumbnail(), this.columns))
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              if ((this.presentation.supplementaryText?.trim() ?? '').length > 0) {
                Text(this.presentation.supplementaryText ?? '')
                  .fontSize($r('app.float.secondary_font_size'))
                  .fontColor($r('app.color.secondary_text'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            if (this.hasThumbnail()) {
              FeedThumbnail({ url: this.presentation.thumbnailUrl ?? '' })
                .width(96)
                .height(64)
                .borderRadius(8)
                .clip(true)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        }
        // 对齐上游 FeedCardContent：页脚（details）行与右下角“更多”菜单同排。
        Row({ space: $r('app.float.spacing_small') }) {
          Text(this.presentation.detailsText)
            .id(this.footerTestId)
            .fontSize($r('app.float.secondary_font_size'))
            .fontColor($r('app.color.secondary_text'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          this.moreSlot()
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }
    .id(this.cardTestId)
    .width('100%')
    // 分割线样式与正文页两侧留白对齐（容器 page_padding + 这里的 8vp = 20vp），上下收紧为 11vp；
    // 卡片样式四边统一 12vp，保持紧凑清晰的呼吸留白。
    .padding({
      left: this.usesCardSurface() ? 12 : FEED_DIVIDER_ITEM_HORIZONTAL_PADDING_VP,
      right: this.usesCardSurface() ? 12 : FEED_DIVIDER_ITEM_HORIZONTAL_PADDING_VP,
      top: this.usesCardSurface() ? 12 : 11,
      bottom: this.usesCardSurface() ? 12 : 11
    })
    .borderRadius(this.usesCardSurface() ? $r('app.float.card_radius') : 0)
    .backgroundColor(this.usesCardSurface() ? $r('app.color.surface_background') : Color.Transparent)
    // border 的 radius 优先级高于 borderRadius 属性（未指定时按 0 处理），
    // 卡片模式必须把圆角同步写进 border，否则背景圆角被重置成直角。
    .border({
      width: { bottom: !this.usesCardSurface() ? 1 : 0 },
      color: $r('app.color.divider_color'),
      radius: this.usesCardSurface() ? $r('app.float.card_radius') : 0
    })
    .accessibilityText(this.presentation.accessibilityLabel)
    .onClick((): void => this.onOpen())
  }
}
