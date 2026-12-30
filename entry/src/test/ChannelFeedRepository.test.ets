import { describe, expect, it } from '@ohos/hypium';
import {
  buildChannelFeedRequestUrl,
  BlockableContentSummary,
  BlockingMatch,
  BlockingRuleKind,
  canonicalChannelFeedCursorKey,
  ChannelFeedItemKind,
  ChannelFeedPage,
  ChannelFeedRepositoryFailure,
  ChannelFeedRepositoryFailureKind,
  ChannelFeedSource,
  ContentBlockingMatcher,
  ContentBlockingSession,
  DAILY_FALLBACK_BASE_URL,
  DefaultChannelFeedRepository,
  decodeChannelContentPage,
  decodeDailyFeedPage,
  decodeEveryoneSeeingPage,
  decodeQuestionAnswerFeedPage,
  EVERYONE_SEEING_BASE_URL,
  FeedDecodeOptions,
  FeedTargetKind,
  FOLLOWING_FEED_BASE_URL,
  FOLLOWING_RECOMMEND_FEED_BASE_URL,
  HOT_FEED_BASE_URL,
  HttpFailure,
  HttpFailureKind,
  isChannelFeedCursorUrl,
  isEveryoneSeeingCursorUrl,
  PreparedZhihuHttpRequest,
  SessionCookie,
  SessionCookieProvider,
  ZhihuHttpClient,
  ZhihuHttpResponse,
  ZhihuHttpTransport,
  ZhihuHttpTransportFactory,
  ZhihuMobileHttpClient
} from 'data';

class ChannelCookieProvider implements SessionCookieProvider {
  readCount: number = 0;

  getCookies(): Array<SessionCookie> {
    this.readCount += 1;
    return [
      { name: 'z_c0', value: 'session-token' },
      { name: 'd_c0', value: 'device-token' }
    ];
  }
}

class ChannelOutcome {
  readonly response?: ZhihuHttpResponse;
  readonly error?: HttpFailure;

  constructor(response?: ZhihuHttpResponse, error?: HttpFailure) {
    this.response = response;
    this.error = error;
  }
}

class TestHttpResponse implements ZhihuHttpResponse {
  statusCode: number;
  body: string;

  constructor(statusCode: number, body: string) {
    this.statusCode = statusCode;
    this.body = body;
  }
}

class ChannelTransport implements ZhihuHttpTransport {
  private readonly outcome: ChannelOutcome;
  private readonly requests: Array<PreparedZhihuHttpRequest>;
  destroyed: boolean = false;

  constructor(outcome: ChannelOutcome, requests: Array<PreparedZhihuHttpRequest>) {
    this.outcome = outcome;
    this.requests = requests;
  }

  request(request: PreparedZhihuHttpRequest): Promise<ZhihuHttpResponse> {
    this.requests.push(request);
    if (this.outcome.error !== undefined) {
      return Promise.reject(this.outcome.error);
    }
    if (this.outcome.response !== undefined) {
      return Promise.resolve(this.outcome.response);
    }
    return Promise.reject(new Error('missing test outcome'));
  }

  destroy(): void {
    this.destroyed = true;
  }
}

class SequenceChannelTransportFactory implements ZhihuHttpTransportFactory {
  private readonly outcomes: Array<ChannelOutcome>;
  private index: number = 0;
  readonly requests: Array<PreparedZhihuHttpRequest> = [];

  constructor(outcomes: Array<ChannelOutcome>) {
    this.outcomes = outcomes;
  }

  create(): ZhihuHttpTransport {
    const outcome = this.outcomes[this.index];
    this.index += 1;
    return new ChannelTransport(outcome, this.requests);
  }
}

class PendingChannelTransport implements ZhihuHttpTransport {
  destroyed: boolean = false;

  request(_request: PreparedZhihuHttpRequest): Promise<ZhihuHttpResponse> {
    return new Promise<ZhihuHttpResponse>((_resolve, _reject) => {
    });
  }

  destroy(): void {
    this.destroyed = true;
  }
}

class PendingChannelTransportFactory implements ZhihuHttpTransportFactory {
  readonly transport: PendingChannelTransport = new PendingChannelTransport();

  create(): ZhihuHttpTransport {
    return this.transport;
  }
}

class TitleBlockingSession implements ContentBlockingSession {
  private readonly summaries: Array<BlockableContentSummary>;

  constructor(summaries: Array<BlockableContentSummary>) {
    this.summaries = summaries;
  }

  match(content: BlockableContentSummary): BlockingMatch | undefined {
    this.summaries.push(content);
    if (content.title.includes('热榜')) {
      return {
        kind: BlockingRuleKind.KEYWORD,
        ruleId: '1',
        reason: '命中屏蔽关键词'
      };
    }
    return undefined;
  }
}

class TitleBlockingMatcher implements ContentBlockingMatcher {
  readonly summaries: Array<BlockableContentSummary> = [];
  createSessionCount: number = 0;

  createSession(): Promise<ContentBlockingSession> {
    this.createSessionCount += 1;
    return Promise.resolve(new TitleBlockingSession(this.summaries));
  }
}

function actionTextOf(page: ChannelFeedPage, index: number): string | undefined {
  const item = page.items[index];
  return item !== undefined && item.kind === ChannelFeedItemKind.CONTENT ? item.feedItem.actionText : undefined;
}

const FOLLOW_PAGE = '{"data":[{"type":"moments_feed","id":"follow-wrapper","moment_desc":"张三赞同了回答",' +
  '"target":{"type":"answer","id":"101","excerpt":"摘要","question":{"title":"关注问题"},' +
  '"author":{"id":"author-1","name":"张三"}}}],"paging":{"is_end":false,' +
  '"next":"https://www.zhihu.com/api/v3/moments?desktop=true&limit=10&offset=10"}}';
const FOLLOW_PAGE_WITH_TARGETLESS = '{"data":[{"type":"feed","id":"agg-1","verb":"MEMBER_FOLLOW",' +
  '"created_time":1,"updated_time":1},{"type":"moments_feed","id":"follow-wrapper",' +
  '"moment_desc":"张三赞同了回答","target":{"type":"answer","id":"101","excerpt":"摘要",' +
  '"question":{"title":"关注问题"},"author":{"id":"author-1","name":"张三"}}}],' +
  '"paging":{"is_end":true}}';
const HOT_PAGE = '{"data":[{"type":"hot_list_feed","id":"hot-wrapper","detail_text":"1234 万热度",' +
  '"target":{"type":"question","id":1993016651038364760,"title":"热榜问题",' +
  '"answer_count":123,"comment_count":7,"follower_count":456,' +
  '"bound_topic_ids":[1,"2",1]}}],' +
  '"paging":{"is_end":true}}';
const FILTER_PAGE = '{"data":[{"id":"blocked","target":{"type":"question","id":"202",' +
  '"title":"热榜问题","bound_topic_ids":[1,"2",1]}},{"id":"visible",' +
  '"target":{"type":"article","id":"203","title":"普通文章"}}],"paging":{"is_end":true}}';
const DAILY_PAGE = '{"date":"20260811","stories":[{"id":303,"title":"日报标题",' +
  '"hint":"作者 · 栏目","url":"https://daily.zhihu.com/story/303",' +
  '"images":["https://pic.example/303.jpg"],"type":0}]}';

export default function channelFeedRepositoryTest(): void {
  describe('channelFeedRepositoryTest', () => {
    it('buildsExactInitialUrlsAndCanonicalContentCursors', 0, () => {
      expect(buildChannelFeedRequestUrl(ChannelFeedSource.FOLLOWING).startsWith(FOLLOWING_FEED_BASE_URL)).assertTrue();
      expect(buildChannelFeedRequestUrl(ChannelFeedSource.FOLLOWING_RECOMMEND)
        .startsWith(FOLLOWING_RECOMMEND_FEED_BASE_URL)).assertTrue();
      expect(buildChannelFeedRequestUrl(ChannelFeedSource.HOT).startsWith(HOT_FEED_BASE_URL)).assertTrue();
      expect(buildChannelFeedRequestUrl(ChannelFeedSource.DAILY)).assertEqual(
        'https://daily.zhihu.com/api/4/stories/latest'
      );
      expect(buildChannelFeedRequestUrl(ChannelFeedSource.DAILY, '20260810')).assertEqual(
        'https://daily.zhihu.com/api/4/stories/before/20260810'
      );
      expect(canonicalChannelFeedCursorKey(
        ChannelFeedSource.FOLLOWING,
        'https://www.zhihu.com/api/v3/moments?offset=10&limit=10'
      )).assertEqual(canonicalChannelFeedCursorKey(
        ChannelFeedSource.FOLLOWING,
        'https://www.zhihu.com/api/v3/moments?limit=10&offset=10'
      ));
    });

    it('rejectsCrossEndpointAndMalformedCursors', 0, () => {
      expect(isChannelFeedCursorUrl(
        ChannelFeedSource.FOLLOWING,
        'https://www.zhihu.com/api/v3/moments?offset=10'
      )).assertTrue();
      expect(isChannelFeedCursorUrl(
        ChannelFeedSource.FOLLOWING_RECOMMEND,
        'https://api.zhihu.com/moments_v3?feed_type=recommend&offset=10'
      )).assertTrue();
      expect(isChannelFeedCursorUrl(
        ChannelFeedSource.FOLLOWING,
        'https://www.zhihu.com/api/v3/feed/topstory/hot-lists/total?offset=10'
      )).assertFalse();
      expect(isChannelFeedCursorUrl(
        ChannelFeedSource.HOT,
        'https://www.zhihu.com.evil.example/api/v3/feed/topstory/hot-lists/total'
      )).assertFalse();
      let failure: ChannelFeedRepositoryFailure | undefined = undefined;
      try {
        buildChannelFeedRequestUrl(ChannelFeedSource.DAILY, '../latest');
      } catch (error) {
        if (error instanceof ChannelFeedRepositoryFailure) {
          failure = error;
        }
      }
      expect(failure?.kind).assertEqual(ChannelFeedRepositoryFailureKind.INVALID_CURSOR);
      expect(() => buildChannelFeedRequestUrl(ChannelFeedSource.DAILY, '20261340')).assertThrowError(
        '频道返回了不受信任的分页游标'
      );
    });

    it('usesSignedSessionForFollowingAndHot', 0, async () => {
      const provider = new ChannelCookieProvider();
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, FOLLOW_PAGE)),
        new ChannelOutcome(new TestHttpResponse(200, HOT_PAGE))
      ]);
      const client = new ZhihuHttpClient(provider, factory);
      const following = await new DefaultChannelFeedRepository(client).loadPage(ChannelFeedSource.FOLLOWING);
      const hot = await new DefaultChannelFeedRepository(client).loadPage(ChannelFeedSource.HOT);

      expect(following.items[0].kind).assertEqual(ChannelFeedItemKind.CONTENT);
      expect(factory.requests[0].headers.Cookie).assertEqual('z_c0=session-token; d_c0=device-token');
      expect(JSON.stringify(factory.requests[0].headers).includes('x-zse-96')).assertTrue();
      expect(factory.requests[1].headers.Cookie).assertEqual('z_c0=session-token; d_c0=device-token');
      expect(JSON.stringify(factory.requests[1].headers).includes('x-zse-96')).assertTrue();
      expect(provider.readCount).assertEqual(2);
    });

    it('rendersFollowingHtmlExcerptsAsReadableText', 0, () => {
      const excerpt = 'Q： <a href="https://www.zhihu.com/question/123/answer/456" ' +
        'data-draft-type="text-link" data-title="1 > 0">游戏有哪些设计？</a>' +
        '<a class="member_mention" href="https://www.zhihu.com/people/author">@作者</a>' +
        '：<b>扛着柱子的 boss</b><br>下一段&nbsp;&amp;&quot;引文&quot;';
      const page = decodeChannelContentPage('{"data":[{"id":"moment","moment_desc":"发表了文章",' +
        '"target":{"type":"article","id":"203","title":"瞎扯","excerpt":' +
        JSON.stringify(excerpt) + '}}],"paging":{"is_end":true}}');
      expect(page.items.length).assertEqual(1);
      if (page.items[0].kind === ChannelFeedItemKind.CONTENT) {
        expect(page.items[0].feedItem.target.excerpt).assertEqual(
          'Q： 游戏有哪些设计？ @作者 ： 扛着柱子的 boss 下一段 &"引文"');
        expect(page.items[0].feedItem.target.id).assertEqual('203');
        expect(page.items[0].feedItem.actionText).assertEqual('发表了文章');
      } else {
        expect(false).assertTrue();
      }
    });

    it('preservesPlainExcerptTextAndDropsTruncatedMarkup', 0, () => {
      const excerpts: Array<string> = [
        '普通摘要：1 < 2，3 > 2',
        '&lt;示例&gt; &amp;lt;原文&amp;gt;',
        '<p>完整文字</p><a href="https://www.zhihu.com/unfinished',
        '正文<!--截断注释'
      ];
      const expected: Array<string> = [
        '普通摘要：1 < 2，3 > 2', '<示例> &lt;原文&gt;', '完整文字', '正文'
      ];
      excerpts.forEach((excerpt: string, index: number): void => {
        const page = decodeChannelContentPage('{"data":[{"id":"moment","target":' +
          '{"type":"answer","id":"101","question":{"title":"问题"},"excerpt":' +
          JSON.stringify(excerpt) + '}}],"paging":{"is_end":true}}');
        expect(page.items.length).assertEqual(1);
        if (page.items[0].kind === ChannelFeedItemKind.CONTENT) {
          expect(page.items[0].feedItem.target.excerpt).assertEqual(expected[index]);
        } else {
          expect(false).assertTrue();
        }
      });
      const answers = decodeQuestionAnswerFeedPage('{"data":[{"target":{"type":"answer",' +
        '"id":"101","excerpt":"<em>回答</em>&nbsp;摘要"}}],"paging":{"is_end":true}}');
      expect(answers.items.length).assertEqual(1);
      if (answers.items[0].kind === ChannelFeedItemKind.CONTENT) {
        expect(answers.items[0].feedItem.target.excerpt).assertEqual('回答 摘要');
      } else {
        expect(false).assertTrue();
      }
    });

    it('skipsTargetlessMomentsEntries', 0, async () => {
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, FOLLOW_PAGE_WITH_TARGETLESS))
      ]);
      const page = await new DefaultChannelFeedRepository(
        new ZhihuHttpClient(new ChannelCookieProvider(), factory)
      ).loadPage(ChannelFeedSource.FOLLOWING);

      expect(page.items.length).assertEqual(1);
      if (page.items[0].kind === ChannelFeedItemKind.CONTENT) {
        expect(page.items[0].feedItem.target.id).assertEqual('101');
        expect(page.items[0].feedItem.actionText).assertEqual('张三赞同了回答');
      } else {
        expect(false).assertTrue();
      }
    });

    it('preservesFollowingAndHotDisplayLabelsAndTopicIds', 0, async () => {
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, FOLLOW_PAGE)),
        new ChannelOutcome(new TestHttpResponse(200, HOT_PAGE))
      ]);
      const following = await new DefaultChannelFeedRepository(
        new ZhihuHttpClient(new ChannelCookieProvider(), factory)
      ).loadPage(ChannelFeedSource.FOLLOWING);
      const hot = await new DefaultChannelFeedRepository(
        new ZhihuHttpClient(new ChannelCookieProvider(), factory)
      ).loadPage(ChannelFeedSource.HOT);

      if (following.items[0].kind === ChannelFeedItemKind.CONTENT &&
        hot.items[0].kind === ChannelFeedItemKind.CONTENT) {
        expect(following.items[0].feedItem.actionText).assertEqual('张三赞同了回答');
        expect(hot.items[0].feedItem.actionText).assertEqual('1234 万热度');
        expect(hot.items[0].feedItem.target.id).assertEqual('1993016651038364760');
        expect(hot.items[0].topicIds.join(',')).assertEqual('1,2');
        expect(hot.items[0].feedItem.target.answerCount).assertEqual(123);
        expect(hot.items[0].feedItem.target.commentCount).assertEqual(7);
        expect(hot.items[0].feedItem.target.followerCount).assertEqual(456);
        expect(hot.items[0].feedItem.target.visitCount).assertUndefined();
      } else {
        expect(false).assertTrue();
      }
    });

    it('usesHotItemChildThumbnailAsCardCover', 0, () => {
      const page = decodeChannelContentPage('{"data":[{"type":"hot_list_feed","id":"hot-video",' +
        '"detail_text":"99 万热度","children":[{"type":"zvideo","thumbnail":"https://pic.example/v.jpg"}],' +
        '"target":{"type":"question","id":"301","title":"带视频的热榜问题","excerpt":"[视频]"}}],' +
        '"paging":{"is_end":true}}');
      expect(page.items.length).assertEqual(1);
      if (page.items[0].kind === ChannelFeedItemKind.CONTENT) {
        expect(page.items[0].feedItem.target.title).assertEqual('带视频的热榜问题');
        expect(page.items[0].feedItem.target.thumbnailUrl).assertEqual('https://pic.example/v.jpg');
      } else {
        expect(false).assertTrue();
      }
    });

    it('filtersContentThroughInjectedBlockingContract', 0, async () => {
      const matcher = new TitleBlockingMatcher();
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, FILTER_PAGE))
      ]);
      const page = await new DefaultChannelFeedRepository(
        new ZhihuHttpClient(new ChannelCookieProvider(), factory),
        matcher
      ).loadPage(ChannelFeedSource.HOT);

      expect(page.items.length).assertEqual(1);
      expect(matcher.createSessionCount).assertEqual(1);
      expect(matcher.summaries.length).assertEqual(2);
      expect(matcher.summaries[0].topicIds.join(',')).assertEqual('1,2');
    });

    it('skipsExplicitUnsupportedTargetsAndMalformedItemsLikeUpstream', 0, () => {
      const unsupported = decodeChannelContentPage('{"data":[{"id":"skip",' +
        '"target":{"type":"pin","id":"1"}}],"paging":{"is_end":true}}');
      expect(unsupported.items.length).assertEqual(0);

      // 对齐上游 PaginationViewModel.decodePage：单条条目字段畸形（如 action_text 类型无效）
      // 记日志并跳过该条，其余条目照常返回，不使整页失败。
      const malformed = decodeChannelContentPage('{"data":[{"id":"bad","action_text":7,' +
        '"target":{"type":"question","id":"1","title":"标题"}},' +
        '{"id":"ok","target":{"type":"question","id":"2","title":"正常"}}],"paging":{"is_end":true}}');
      expect(malformed.items.length).assertEqual(1);
      expect(malformed.items[0].kind).assertEqual(ChannelFeedItemKind.CONTENT);
      if (malformed.items[0].kind === ChannelFeedItemKind.CONTENT) {
        expect(malformed.items[0].feedItem.target.id).assertEqual('2');
      }
      expect(() => decodeDailyFeedPage('{"date":"20260230","stories":[]}')).assertThrowError(
        'daily.date 格式无效'
      );
    });

    it('decodesDailyAndStopsRepeatedDateCursor', 0, async () => {
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, DAILY_PAGE)),
        new ChannelOutcome(new TestHttpResponse(200, DAILY_PAGE)),
        new ChannelOutcome(new TestHttpResponse(200, DAILY_PAGE))
      ]);
      const repository = new DefaultChannelFeedRepository(new ZhihuHttpClient(undefined, factory));
      const latest = await repository.loadPage(ChannelFeedSource.DAILY);
      const older = await repository.loadPage(ChannelFeedSource.DAILY, latest.cursor.next);

      expect(latest.items[0].kind).assertEqual(ChannelFeedItemKind.DAILY_STORY);
      expect(latest.cursor.next).assertEqual('20260811');
      expect(factory.requests[0].url).assertEqual('https://daily.zhihu.com/api/4/stories/latest');
      expect(factory.requests[1].url).assertEqual('https://daily.zhihu.com/api/4/stories/before/20260811');
      expect(factory.requests[0].headers.Cookie).assertUndefined();
      expect(JSON.stringify(factory.requests[0].headers).includes('x-zse-')).assertFalse();
      expect(older.items.length).assertEqual(0);
      expect(older.cursor.isEnd).assertTrue();
      expect(older.cursor.next).assertUndefined();

      const selectedDate = await repository.loadPage(ChannelFeedSource.DAILY, '20260810', true);
      expect(selectedDate.items.length).assertEqual(1);
      expect(factory.requests[2].url).assertEqual('https://daily.zhihu.com/api/4/stories/before/20260811');
    });

    it('loadsConsecutiveDailyEditionsAcrossYearBoundary', 0, async () => {
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, dailyEdition('20260101', '1'))),
        new ChannelOutcome(new TestHttpResponse(200, dailyEdition('20251231', '2'))),
        new ChannelOutcome(new TestHttpResponse(200, dailyEdition('20251230', '3')))
      ]);
      const repository = new DefaultChannelFeedRepository(new ZhihuHttpClient(undefined, factory));
      const first = await repository.loadPage(ChannelFeedSource.DAILY);
      const second = await repository.loadPage(ChannelFeedSource.DAILY, first.cursor.next);
      const third = await repository.loadPage(ChannelFeedSource.DAILY, second.cursor.next);
      expect(factory.requests[1].url).assertEqual('https://daily.zhihu.com/api/4/stories/before/20260101');
      expect(factory.requests[2].url).assertEqual('https://daily.zhihu.com/api/4/stories/before/20251231');
      expect(first.items.length + second.items.length + third.items.length).assertEqual(3);
      expect(third.cursor.next).assertEqual('20251230');
      expect(third.cursor.isEnd).assertFalse();
    });

    it('selectsExactDateThenContinuesHistoryAndAllowsReselecting', 0, async () => {
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, dailyEdition('20240229', '1'))),
        new ChannelOutcome(new TestHttpResponse(200, dailyEdition('20240228', '2'))),
        new ChannelOutcome(new TestHttpResponse(200, dailyEdition('20240229', '1'))),
        new ChannelOutcome(new TestHttpResponse(200, dailyEdition('20251231', '3')))
      ]);
      const repository = new DefaultChannelFeedRepository(new ZhihuHttpClient(undefined, factory));
      const selected = await repository.loadPage(ChannelFeedSource.DAILY, '20240229', true);
      expect(selected.cursor.isEnd).assertFalse();
      const older = await repository.loadPage(ChannelFeedSource.DAILY, selected.cursor.next);
      expect(older.items.length).assertEqual(1);
      expect(older.cursor.next).assertEqual('20240228');
      const reselected = await repository.loadPage(ChannelFeedSource.DAILY, '20240229', true);
      expect(reselected.items.length).assertEqual(1);
      await repository.loadPage(ChannelFeedSource.DAILY, '20251231', true);
      expect(factory.requests[0].url).assertEqual('https://daily.zhihu.com/api/4/stories/before/20240301');
      expect(factory.requests[1].url).assertEqual('https://daily.zhihu.com/api/4/stories/before/20240229');
      expect(factory.requests[2].url).assertEqual(factory.requests[0].url);
      expect(factory.requests[3].url).assertEqual('https://daily.zhihu.com/api/4/stories/before/20260101');
    });

    it('fallsBackOnlyWhenPrimaryHostResolutionFails', 0, async () => {
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(undefined, new HttpFailure(HttpFailureKind.NETWORK, undefined, 2300006)),
        new ChannelOutcome(new TestHttpResponse(200, DAILY_PAGE))
      ]);
      const page = await new DefaultChannelFeedRepository(
        new ZhihuHttpClient(undefined, factory)
      ).loadPage(ChannelFeedSource.DAILY);

      expect(page.items.length).assertEqual(1);
      expect(factory.requests.length).assertEqual(2);
      expect(factory.requests[1].url.startsWith(DAILY_FALLBACK_BASE_URL)).assertTrue();
    });

    it('doesNotFallbackForTimeoutOrCancellation', 0, async () => {
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(undefined, new HttpFailure(HttpFailureKind.TIMEOUT, undefined, 2300028))
      ]);
      let failure: HttpFailure | undefined = undefined;
      try {
        await new DefaultChannelFeedRepository(
          new ZhihuHttpClient(undefined, factory)
        ).loadPage(ChannelFeedSource.DAILY);
      } catch (error) {
        if (error instanceof HttpFailure) {
          failure = error;
        }
      }
      expect(failure?.kind).assertEqual(HttpFailureKind.TIMEOUT);
      expect(factory.requests.length).assertEqual(1);

      const pendingFactory = new PendingChannelTransportFactory();
      const repository = new DefaultChannelFeedRepository(new ZhihuHttpClient(undefined, pendingFactory));
      const pending = repository.loadPage(ChannelFeedSource.DAILY);
      repository.cancel();
      let cancelled: boolean = false;
      try {
        await pending;
      } catch (_error) {
        cancelled = true;
      }
      expect(cancelled).assertTrue();
      expect(pendingFactory.transport.destroyed).assertTrue();
    });

    it('allowsRetryAfterFailureAndDeduplicatesAcrossPages', 0, async () => {
      const second = '{"data":[{"id":"duplicate","target":{"type":"answer","id":"101",' +
        '"question":{"title":"重复"}}},{"id":"new","target":{"type":"article","id":"404",' +
        '"title":"新文章"}}],' +
        '"paging":{"is_end":true}}';
      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, FOLLOW_PAGE)),
        new ChannelOutcome(new TestHttpResponse(503, 'secret')),
        new ChannelOutcome(new TestHttpResponse(200, second))
      ]);
      const repository = new DefaultChannelFeedRepository(new ZhihuHttpClient(new ChannelCookieProvider(), factory));
      const first = await repository.loadPage(ChannelFeedSource.FOLLOWING);
      try {
        await repository.loadPage(ChannelFeedSource.FOLLOWING, first.cursor.next);
      } catch (_error) {
      }
      const retried = await repository.loadPage(ChannelFeedSource.FOLLOWING, first.cursor.next);
      expect(retried.items.length).assertEqual(1);
      expect(factory.requests.length).assertEqual(3);
    });

    it('derivesMomentActionTextFromVerbActorsAndSource', 0, () => {
      const json = '{"data":[' +
        '{"id":"m1","verb":"MEMBER_VOTEUP_ANSWER","actors":[{"name":"张三"}],' +
        '"target":{"type":"answer","id":"101","question":{"title":"问题一"},"excerpt":"摘要"}},' +
        '{"id":"m2","verb":"MEMBER_CREATE_ARTICLE","source":{"action_text":"发表了文章","actor_text":"李四"},' +
        '"target":{"type":"article","id":"102","title":"文章二","excerpt":"摘要"}},' +
        '{"id":"m3","verb":"RAW_UNKNOWN_VERB",' +
        '"target":{"type":"answer","id":"103","question":{"title":"问题三"},"excerpt":"摘要"}}' +
        '],"paging":{"is_end":true}}';
      const page = decodeChannelContentPage(json);
      expect(page.items.length).assertEqual(3);
      if (page.items[0].kind === ChannelFeedItemKind.CONTENT &&
        page.items[1].kind === ChannelFeedItemKind.CONTENT &&
        page.items[2].kind === ChannelFeedItemKind.CONTENT) {
        expect(page.items[0].feedItem.actionText).assertEqual('张三 赞同了回答');
        expect(page.items[1].feedItem.actionText).assertEqual('李四 发表了文章');
        expect(page.items[2].feedItem.actionText).assertUndefined();
      } else {
        expect(false).assertTrue();
      }
    });

    it('usesSourceActionTypeWhenMomentTextAndVerbAreMissing', 0, () => {
      const json = '{"data":[' +
        '{"id":"m1","source":{"action_type":"MEMBER_VOTEUP_ANSWER","actor":{"name":"张三"}},' +
        '"target":{"type":"answer","id":"101","question":{"title":"问题"}}},' +
        '{"id":"m2","verb":"  ","source":{"action_type":"MEMBER_CREATE_ARTICLE","actor":{"name":"李四"}},' +
        '"target":{"type":"article","id":"102","title":"文章"}},' +
        '{"id":"m3","verb":"ANSWER_CREATE","source":{"action_type":"MEMBER_VOTEUP_ANSWER"},' +
        '"target":{"type":"answer","id":"103","question":{"title":"另一问题"}}}' +
        '],"paging":{"is_end":true}}';
      const page = decodeChannelContentPage(json, { omitActorForOriginalContent: true });
      expect(page.items.length).assertEqual(3);
      expect(actionTextOf(page, 0)).assertEqual('张三 赞同了回答');
      expect(actionTextOf(page, 1)).assertEqual('发表了文章');
      expect(actionTextOf(page, 2)).assertEqual('回答了问题');
    });

    it('omitsActorForOriginalContentOnlyInFollowingRecommend', 0, async () => {
      // 关注推荐（moments_v3）条目没有顶层 verb：动作类型在 source.action_type，发起者在 source.actor。
      const json = '{"data":[' +
        '{"id":"m1","type":"moments_feed",' +
        '"source":{"action_type":"MEMBER_VOTEUP_ANSWER","action_text":"赞同了回答","actor":{"name":"张三"}},' +
        '"target":{"type":"answer","id":"101","question":{"title":"问题一"},"excerpt":"摘要"}},' +
        '{"id":"m2","type":"moments_feed",' +
        '"source":{"action_type":"MEMBER_CREATE_ARTICLE","action_text":"发表了文章","actor":{"name":"李四"}},' +
        '"target":{"type":"article","id":"102","title":"文章二","excerpt":"摘要"}},' +
        '{"id":"m3","verb":"ANSWER_CREATE","actors":[{"name":"王五"}],' +
        '"target":{"type":"answer","id":"104","question":{"title":"问题三"},"excerpt":"摘要"}}' +
        '],"paging":{"is_end":true}}';
      // 默认解码保持原行为：动作文案带发起者姓名。
      const defaults: ChannelFeedPage = decodeChannelContentPage(json);
      expect(defaults.items.length).assertEqual(3);
      expect(actionTextOf(defaults, 0)).assertEqual('张三 赞同了回答');
      expect(actionTextOf(defaults, 1)).assertEqual('李四 发表了文章');
      expect(actionTextOf(defaults, 2)).assertEqual('王五 回答了问题');

      const recommendedOptions: FeedDecodeOptions = { omitActorForOriginalContent: true };
      const recommended: ChannelFeedPage = decodeChannelContentPage(json, recommendedOptions);
      // 非原创动作（赞同别人的回答）仍带发起者；原创内容只保留动作。
      expect(actionTextOf(recommended, 0)).assertEqual('张三 赞同了回答');
      expect(actionTextOf(recommended, 1)).assertEqual('发表了文章');
      expect(actionTextOf(recommended, 2)).assertEqual('回答了问题');

      const factory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, json)),
        new ChannelOutcome(new TestHttpResponse(200, json)),
        new ChannelOutcome(new TestHttpResponse(200, json))
      ]);
      // 关注推荐接口要求登录态，三条路径都带测试 Cookie 提供者。
      const client = new ZhihuHttpClient(new ChannelCookieProvider(), factory);
      const activities = await new DefaultChannelFeedRepository(client).loadPage(ChannelFeedSource.FOLLOWING);
      const followingRecommend = await new DefaultChannelFeedRepository(client)
        .loadPage(ChannelFeedSource.FOLLOWING_RECOMMEND);
      const hot = await new DefaultChannelFeedRepository(client).loadPage(ChannelFeedSource.HOT);
      // 只有关注推荐流省略；关注动态与热榜保持原行为。
      expect(actionTextOf(activities, 1)).assertEqual('李四 发表了文章');
      expect(actionTextOf(followingRecommend, 0)).assertEqual('张三 赞同了回答');
      expect(actionTextOf(followingRecommend, 1)).assertEqual('发表了文章');
      expect(actionTextOf(followingRecommend, 2)).assertEqual('回答了问题');
      expect(actionTextOf(hot, 1)).assertEqual('李四 发表了文章');
    });

    it('decodesV3HotLabelsAndMobileStyle10HotItems', 0, () => {
      const v3Json = '{"data":[' +
        '{"type":"hot_list_feed","id":"h1","detail_text":"539 万热度","debut":true,' +
        '"target":{"type":"question","id":"1001","title":"新上榜问题","answer_count":208}},' +
        '{"type":"hot_list_feed","id":"h2","detail_text":"410 万热度","trend":2,' +
        '"target":{"type":"question","id":"1002","title":"升温热榜问题","answer_count":99}}' +
        '],"paging":{"is_end":true}}';
      const v3Page = decodeChannelContentPage(v3Json);
      expect(v3Page.items.length).assertEqual(2);
      if (v3Page.items[0].kind === ChannelFeedItemKind.CONTENT &&
        v3Page.items[1].kind === ChannelFeedItemKind.CONTENT) {
        expect(v3Page.items[0].hotLabel).assertEqual('new');
        expect(v3Page.items[0].hotMetricsText).assertEqual('539 万热度');
        expect(v3Page.items[1].hotLabel).assertEqual('hot');
        expect(v3Page.items[1].hotMetricsText).assertEqual('410 万热度');
      } else {
        expect(false).assertTrue();
      }

      const mobileHotJson = '{"data":[' +
        '{"type":"hot_list_feed","style_type":"10","id":"0_1","card_id":"Q_2121570204727645984",' +
        '"card_label":{"type":"hot"},"feed_specific":{"answer_count":211},' +
        '"target":{"title_area":{"text":"移动端热榜标题"},"excerpt_area":{"text":"摘要"},' +
        '"image_area":{"url":"https://pic2.zhimg.com/cover.jpg"},"metrics_area":{"text":"541 万热度"},' +
        '"link":{"url":"https://www.zhihu.com/question/2121570204727645984"}}},' +
        '{"type":"hot_list_feed","style_type":"10","id":"1_1","card_id":"Q_484150077",' +
        '"card_label":{"type":"new"},"feed_specific":{"answer_count":483},' +
        '"target":{"title_area":{"text":"新上榜移动端热榜"},"excerpt_area":{"text":"[视频]"},' +
        '"image_area":{"url":""},"metrics_area":{"text":"319 万热度"},' +
        '"link":{"url":"https://www.zhihu.com/question/484150077"}}}' +
        '],"paging":{"is_end":true}}';
      const mobilePage = decodeChannelContentPage(mobileHotJson);
      expect(mobilePage.items.length).assertEqual(2);
      if (mobilePage.items[0].kind === ChannelFeedItemKind.CONTENT &&
        mobilePage.items[1].kind === ChannelFeedItemKind.CONTENT) {
        expect(mobilePage.items[0].feedItem.target.kind).assertEqual(FeedTargetKind.QUESTION);
        expect(mobilePage.items[0].feedItem.target.id).assertEqual('2121570204727645984');
        expect(mobilePage.items[0].feedItem.target.title).assertEqual('移动端热榜标题');
        expect(mobilePage.items[0].feedItem.target.thumbnailUrl).assertEqual('https://pic2.zhimg.com/cover.jpg');
        expect(mobilePage.items[0].feedItem.target.answerCount).assertEqual(211);
        expect(mobilePage.items[0].hotLabel).assertEqual('hot');
        expect(mobilePage.items[0].hotMetricsText).assertEqual('541 万热度');
        expect(mobilePage.items[1].hotLabel).assertEqual('new');
        expect(mobilePage.items[1].feedItem.target.excerpt).assertEqual('');
        expect(mobilePage.items[1].feedItem.target.thumbnailUrl).assertUndefined();
      } else {
        expect(false).assertTrue();
      }
    });

    it('decodesEveryoneSeeingItemsWithHotCommentRecReasonAndRoutes', 0, () => {
      const json = '{"module":{"name":"大家在看"},"data":[' +
        '{"type":"hot_list_feed","style_type":"11","id":"0_1","card_id":"A_2041471416189673492",' +
        '"target":{"title_area":{"text":"追妻火葬场为什么追不回来？"},' +
        '"excerpt_area":{"text":"春日围猎摘要"},"image_area":{"url":"","fb_mut_pic":"1"},' +
        '"link":{"url":"https://zhihu.com/question/656009024/answer/2041471416189673492"},' +
        '"author_area":{"id":"a1","name":"腼腆小美","avatar_url":"https://pic4.zhimg.com/a1.jpg","is_following":false},' +
        '"rec_reason_area":{"action_text":"等 4541 人赞同","tag_area":{"text":"热度飙升","type":"soaring_popularity"},' +
        '"avatars":["https://pica.zhimg.com/u1.jpg"]}}},' +
        '{"type":"hot_list_feed","style_type":"11","id":"1_1","card_id":"A_2045929464589022827",' +
        '"target":{"title_area":{"text":"清醒到极致的女主是怎样的？"},' +
        '"excerpt_area":{"text":"及笄那年摘要"},' +
        '"image_area":{"url":"","urls":["https://pic3.zhimg.com/multi.jpg"]},' +
        '"link":{"url":"https://zhihu.com/question/654616896/answer/2045929464589022827"},' +
        '"author_area":{"id":"a2","name":"宫墙往事","avatar_url":"https://picx.zhimg.com/a2.jpg"}},' +
        '"extra":{"ui_content":{"avatar":"https://pica.zhimg.com/c1.jpg","name":"鄢世韵",' +
        '"action":"的热评：","desc":"脑子转得快"}}},' +
        '{"type":"hot_list_feed","style_type":"11","id":"2_1","card_id":"P_987654321",' +
        '"target":{"title_area":{"text":"专栏文章兜底"},"excerpt_area":{"text":"文章摘要"},' +
        '"link":{"url":""}}}' +
        '],"paging":{"is_end":false,"next":"https://api.zhihu.com/topstory/hot-lists/everyone-seeing?fb_mut_pic=1&limit=15&offset=15"}}';
      const decoded = decodeEveryoneSeeingPage(json);
      expect(decoded.items.length).assertEqual(3);
      expect(decoded.cursor.isEnd).assertFalse();
      expect(decoded.cursor.next).assertEqual(
        'https://api.zhihu.com/topstory/hot-lists/everyone-seeing?fb_mut_pic=1&limit=15&offset=15'
      );
      if (decoded.items[0].kind === ChannelFeedItemKind.CONTENT &&
        decoded.items[1].kind === ChannelFeedItemKind.CONTENT &&
        decoded.items[2].kind === ChannelFeedItemKind.CONTENT) {
        expect(decoded.items[0].isEveryoneSeeing).assertTrue();
        expect(decoded.items[0].feedItem.target.kind).assertEqual(FeedTargetKind.ANSWER);
        expect(decoded.items[0].feedItem.target.id).assertEqual('2041471416189673492');
        expect(decoded.items[0].feedItem.target.questionId).assertEqual('656009024');
        expect(decoded.items[0].feedItem.target.author?.name).assertEqual('腼腆小美');
        expect(decoded.items[0].recReasonText).assertEqual('等 4541 人赞同');
        expect(decoded.items[0].recReasonAvatarUrl).assertEqual('https://pica.zhimg.com/u1.jpg');
        expect(decoded.items[0].recReasonTag).assertEqual('热度飙升');
        expect(decoded.items[0].hotCommentPreview).assertUndefined();

        expect(decoded.items[1].feedItem.target.thumbnailUrl).assertEqual('https://pic3.zhimg.com/multi.jpg');
        expect(decoded.items[1].hotCommentPreview?.authorName).assertEqual('鄢世韵');
        expect(decoded.items[1].hotCommentPreview?.actionText).assertEqual('的热评：');
        expect(decoded.items[1].hotCommentPreview?.content).assertEqual('脑子转得快');
        expect(decoded.items[1].hotCommentPreview?.avatarUrl).assertEqual('https://pica.zhimg.com/c1.jpg');

        expect(decoded.items[2].feedItem.target.kind).assertEqual(FeedTargetKind.ARTICLE);
        expect(decoded.items[2].feedItem.target.id).assertEqual('987654321');
      } else {
        expect(false).assertTrue();
      }
    });

    it('loadsEveryoneSeeingViaMobileClientWithoutZseAndFiltersBlocked', 0, async () => {
      expect(isEveryoneSeeingCursorUrl(EVERYONE_SEEING_BASE_URL)).assertTrue();
      expect(isEveryoneSeeingCursorUrl(
        'https://api.zhihu.com/topstory/hot-lists/everyone-seeing?fb_mut_pic=1&limit=15&offset=15'
      )).assertTrue();
      expect(isEveryoneSeeingCursorUrl('https://evil.example/topstory/hot-lists/everyone-seeing')).assertFalse();
      expect(isEveryoneSeeingCursorUrl('https://www.zhihu.com/api/v3/feed/topstory/hot-lists/total')).assertFalse();

      const pageJson = '{"data":[' +
        '{"id":"e1","card_id":"A_11","target":{"title_area":{"text":"热榜屏蔽词命中"},"excerpt_area":{"text":"摘要"},' +
        '"link":{"url":"https://zhihu.com/question/1/answer/11"},"author_area":{"id":"u1","name":"作者1"}}},' +
        '{"id":"e2","card_id":"A_22","target":{"title_area":{"text":"保留的大家在看"},"excerpt_area":{"text":"正常摘要"},' +
        '"link":{"url":"https://zhihu.com/question/2/answer/22"},"author_area":{"id":"u2","name":"作者2"}}}' +
        '],"paging":{"is_end":true}}';
      const mobileFactory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, pageJson))
      ]);
      const matcher = new TitleBlockingMatcher();
      const repository = new DefaultChannelFeedRepository(
        new ZhihuHttpClient(),
        matcher,
        new ZhihuMobileHttpClient(undefined, mobileFactory)
      );
      const page = await repository.loadEveryoneSeeingPage();
      expect(page.items.length).assertEqual(1);
      expect(mobileFactory.requests.length).assertEqual(1);
      expect(mobileFactory.requests[0].url).assertEqual(EVERYONE_SEEING_BASE_URL);
      expect(JSON.stringify(mobileFactory.requests[0].headers).includes('x-zse-96')).assertFalse();
      if (page.items[0].kind === ChannelFeedItemKind.CONTENT) {
        expect(page.items[0].feedItem.target.id).assertEqual('22');
      } else {
        expect(false).assertTrue();
      }

      let invalidFailure: ChannelFeedRepositoryFailure | undefined = undefined;
      try {
        await repository.loadEveryoneSeeingPage('https://evil.example/topstory/hot-lists/everyone-seeing');
      } catch (error) {
        if (error instanceof ChannelFeedRepositoryFailure) {
          invalidFailure = error;
        }
      }
      expect(invalidFailure?.kind).assertEqual(ChannelFeedRepositoryFailureKind.INVALID_CURSOR);
    });

    it('normalizesHttpEveryoneSeeingNextAndRequestCursorsToHttps', 0, async () => {
      const firstPageJson = '{"data":[' +
        '{"id":"","card_id":"A_31","target":{"title_area":{"text":"第一页大家在看"},"excerpt_area":{"text":"摘要"},' +
        '"link":{"url":"https://zhihu.com/question/3/answer/31"}}}' +
        '],"paging":{"is_end":false,' +
        '"next":"http://api.zhihu.com/topstory/hot-lists/everyone-seeing?fb_mut_pic=1&limit=15&offset=15"}}';
      const secondPageJson = '{"data":[' +
        '{"id":"e32","card_id":"A_32","target":{"title_area":{"text":"第二页大家在看"},"excerpt_area":{"text":"摘要"},' +
        '"link":{"url":"https://zhihu.com/question/3/answer/32"}}}' +
        '],"paging":{"is_end":true}}';
      const mobileFactory = new SequenceChannelTransportFactory([
        new ChannelOutcome(new TestHttpResponse(200, firstPageJson)),
        new ChannelOutcome(new TestHttpResponse(200, secondPageJson))
      ]);
      const repository = new DefaultChannelFeedRepository(
        new ZhihuHttpClient(),
        undefined,
        new ZhihuMobileHttpClient(undefined, mobileFactory)
      );
      const first = await repository.loadEveryoneSeeingPage();
      expect(first.items.length).assertEqual(1);
      expect(first.cursor.next).assertEqual(
        'https://api.zhihu.com/topstory/hot-lists/everyone-seeing?fb_mut_pic=1&limit=15&offset=15'
      );
      if (first.items[0].kind === ChannelFeedItemKind.CONTENT) {
        expect(first.items[0].feedItem.id).assertEqual('answer_31');
      } else {
        expect(false).assertTrue();
      }
      const second = await repository.loadEveryoneSeeingPage(
        'http://api.zhihu.com/topstory/hot-lists/everyone-seeing?fb_mut_pic=1&limit=15&offset=15'
      );
      expect(second.items.length).assertEqual(1);
      expect(mobileFactory.requests[1].url).assertEqual(
        'https://api.zhihu.com/topstory/hot-lists/everyone-seeing?fb_mut_pic=1&limit=15&offset=15'
      );
    });
  });
}

function dailyEdition(date: string, id: string): string {
  return `{"date":"${date}","stories":[{"id":${id},"title":"日报标题","hint":"作者","images":[]}]}`;
}
