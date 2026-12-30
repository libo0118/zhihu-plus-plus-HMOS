import {
  channelFeedItemIdentity,
  ChannelFeedItem,
  ChannelFeedItemKind,
  ChannelFeedPage,
  ChannelFeedRepository,
  ChannelFeedSource,
  HttpFailure,
  HttpFailureKind,
  isDailyFeedDateCursor
} from 'data';

export enum ChannelFeedPhase {
  IDLE = 'idle',
  INITIAL_LOADING = 'initial_loading',
  READY = 'ready',
  EMPTY = 'empty',
  ERROR = 'error'
}

export interface ChannelFeedViewState {
  readonly phase: ChannelFeedPhase;
  readonly items: Array<ChannelFeedItem>;
  readonly refreshing: boolean;
  readonly loadingMore: boolean;
  readonly canLoadMore: boolean;
  readonly requiresLogin: boolean;
  readonly errorMessage?: string;
  readonly everyoneSeeingLoading?: boolean;
  readonly everyoneSeeingError?: string;
}

export type ChannelFeedStateObserver = (state: ChannelFeedViewState) => void;

/**
 * Stable callbacks used by the title bar. HdsNavigation may retain a
 * Builder-created content tree, so changing a Builder argument is not a
 * reliable way to reach the live feed controller. The page registers its
 * action while it is mounted and the title bar invokes it directly.
 */
export class ChannelFeedInteractionBridge {
  private hotRefreshAction: (() => void) | undefined = undefined;
  private dailyRefreshAction: (() => void) | undefined = undefined;
  private dailyDateAction: ((date: string) => void) | undefined = undefined;

  registerHotRefresh(action: () => void): void {
    this.hotRefreshAction = action;
  }

  registerDailyRefresh(action: () => void): void {
    this.dailyRefreshAction = action;
  }

  registerDailyDate(action: (date: string) => void): void {
    this.dailyDateAction = action;
  }

  refreshHot(): void {
    this.hotRefreshAction?.();
  }

  refreshDaily(): void {
    this.dailyRefreshAction?.();
  }

  selectDailyDate(date: string): void {
    this.dailyDateAction?.(date);
  }
}

export class ChannelFeedController {
  private readonly source: ChannelFeedSource;
  private readonly repository: ChannelFeedRepository;
  private readonly observer: ChannelFeedStateObserver;
  private active: boolean = false;
  private generation: number = 0;
  private phase: ChannelFeedPhase = ChannelFeedPhase.IDLE;
  private items: Array<ChannelFeedItem> = [];
  private refreshing: boolean = false;
  private loadingMore: boolean = false;
  private nextCursor?: string;
  private reachedEnd: boolean = false;
  private paginationBlocked: boolean = false;
  private retryLoadMore: boolean = false;
  private requiresLogin: boolean = false;
  private restartFirstPageOnActivate: boolean = false;
  private errorMessage?: string;
  private selectedDailyDate?: string;
  private followingTimeOrder: boolean = false;
  /** 热榜底部「大家在看」独立分页状态：失败仅局部降级，绝不覆盖热榜主体。 */
  private everyoneSeeingItems: Array<ChannelFeedItem> = [];
  private everyoneSeeingCursor?: string;
  private everyoneSeeingEnd: boolean = false;
  private everyoneSeeingLoading: boolean = false;
  private everyoneSeeingError?: string;
  private everyoneSeeingStarted: boolean = false;

  constructor(source: ChannelFeedSource, repository: ChannelFeedRepository,
    observer: ChannelFeedStateObserver = (_state: ChannelFeedViewState): void => {
    }) {
    this.source = source;
    this.repository = repository;
    this.observer = observer;
  }

  activate(): void {
    if (this.active) {
      return;
    }
    this.active = true;
    if (this.restartFirstPageOnActivate) {
      this.restartFirstPageOnActivate = false;
      this.phase = this.items.length > 0 ? ChannelFeedPhase.READY : ChannelFeedPhase.IDLE;
      this.loadFirstPage(this.items.length > 0, this.selectedDailyDate, this.selectedDailyDate !== undefined);
      return;
    }
    this.emit();
  }

  deactivate(): void {
    if (!this.active) {
      return;
    }
    this.restartFirstPageOnActivate = this.phase === ChannelFeedPhase.INITIAL_LOADING || this.refreshing;
    this.active = false;
    this.generation += 1;
    this.refreshing = false;
    this.loadingMore = false;
    if (this.everyoneSeeingLoading) {
      this.everyoneSeeingLoading = false;
      if (this.everyoneSeeingItems.length === 0 && !this.everyoneSeeingEnd) {
        this.everyoneSeeingStarted = false;
      }
    }
    this.repository.cancel();
  }

  snapshot(): ChannelFeedViewState {
    let combinedItems: Array<ChannelFeedItem>;
    if (this.followingTimeOrder) {
      combinedItems = mergeChannelFeedItems([], this.items, this.source);
    } else if (this.source === ChannelFeedSource.HOT && this.everyoneSeeingItems.length > 0) {
      combinedItems = this.items.concat(this.everyoneSeeingItems);
    } else {
      combinedItems = this.items.slice();
    }
    const canLoadMain = !this.paginationBlocked && this.hasNextPage();
    return {
      phase: this.phase,
      items: combinedItems,
      refreshing: this.refreshing,
      loadingMore: this.loadingMore || this.everyoneSeeingLoading,
      canLoadMore: canLoadMain || this.canLoadEveryoneSeeing(),
      requiresLogin: this.requiresLogin,
      errorMessage: this.errorMessage,
      everyoneSeeingLoading: this.everyoneSeeingLoading,
      everyoneSeeingError: this.everyoneSeeingError
    };
  }

  /** 排序只改变展示顺序，保留原始响应顺序、分页游标与在途请求。 */
  setFollowingTimeOrder(enabled: boolean): void {
    if (this.source !== ChannelFeedSource.FOLLOWING || this.followingTimeOrder === enabled) {
      return;
    }
    this.followingTimeOrder = enabled;
    this.emit();
  }

  loadInitial(): Promise<void> {
    if (!this.active || this.phase !== ChannelFeedPhase.IDLE) {
      return Promise.resolve();
    }
    return this.loadFirstPage(false);
  }

  refresh(): Promise<void> {
    if (!this.active || this.refreshing || this.loadingMore ||
      this.phase === ChannelFeedPhase.INITIAL_LOADING) {
      return Promise.resolve();
    }
    return this.loadFirstPage(this.items.length > 0);
  }

  /** Explicit title-bar reload. It also restarts an in-flight first page. */
  reloadNow(): Promise<void> {
    if (!this.active) {
      return Promise.resolve();
    }
    if (this.refreshing || this.loadingMore || this.everyoneSeeingLoading ||
      this.phase === ChannelFeedPhase.INITIAL_LOADING) {
      this.generation += 1;
      this.refreshing = false;
      this.loadingMore = false;
      this.everyoneSeeingLoading = false;
      this.repository.cancel();
    }
    return this.loadFirstPage(this.items.length > 0);
  }

  retry(): Promise<void> {
    if (this.retryLoadMore) {
      this.paginationBlocked = false;
      return this.loadMore();
    }
    if (this.everyoneSeeingError !== undefined && this.errorMessage === undefined) {
      return this.retryEveryoneSeeing();
    }
    if (this.selectedDailyDate !== undefined) {
      return this.loadDate(this.selectedDailyDate);
    }
    return this.refresh();
  }

  retryEveryoneSeeing(): Promise<void> {
    if (!this.active || this.source !== ChannelFeedSource.HOT || !this.reachedEnd || this.items.length === 0 ||
      this.everyoneSeeingEnd || this.everyoneSeeingLoading || this.refreshing) {
      return Promise.resolve();
    }
    this.everyoneSeeingError = undefined;
    return this.loadEveryoneSeeingMore();
  }

  /** 以用户选择的日期重建日报列表，保留普通分页与日期跳转的状态边界。 */
  loadDate(date: string): Promise<void> {
    if (this.source !== ChannelFeedSource.DAILY || !isDailyFeedDateCursor(date) || !this.active) {
      return Promise.resolve();
    }
    // 日报的“选日期”是显式跳转操作，优先级高于首屏加载、刷新和触底分页。
    // 先取消旧请求，避免旧页覆盖指定日期的结果。
    if (this.phase === ChannelFeedPhase.INITIAL_LOADING || this.refreshing || this.loadingMore) {
      this.generation += 1;
      this.refreshing = false;
      this.loadingMore = false;
      this.repository.cancel();
    }
    return this.loadFirstPage(false, date, true);
  }

  removeItem(identity: string): void {
    if (!this.active) {
      return;
    }
    this.items = this.items.filter((item: ChannelFeedItem): boolean =>
      channelFeedItemIdentity(item) !== identity);
    if (this.everyoneSeeingItems.length > 0) {
      this.everyoneSeeingItems = this.everyoneSeeingItems.filter((item: ChannelFeedItem): boolean =>
        channelFeedItemIdentity(item) !== identity);
    }
    this.phase = this.items.length > 0 || this.everyoneSeeingItems.length > 0
      ? ChannelFeedPhase.READY : ChannelFeedPhase.EMPTY;
    this.emit();
  }

  async loadMore(): Promise<void> {
    if (!this.active || this.refreshing || this.loadingMore) {
      return;
    }
    if (!this.hasNextPage()) {
      if (this.canLoadEveryoneSeeing()) {
        await this.loadEveryoneSeeingMore();
      }
      return;
    }
    if (this.paginationBlocked) {
      return;
    }
    const cursor = this.nextCursor;
    if (cursor === undefined) {
      return;
    }
    const generation = this.generation;
    this.loadingMore = true;
    this.retryLoadMore = false;
    this.paginationBlocked = false;
    this.requiresLogin = false;
    this.errorMessage = undefined;
    this.emit();
    let shouldAutoStartEveryoneSeeing = false;
    try {
      const page = await this.repository.loadPage(this.source, cursor);
      if (!this.isCurrent(generation)) {
        return;
      }
      this.items = mergeChannelFeedItems(this.items, page.items);
      this.applyCursor(page);
      this.phase = this.items.length > 0 ? ChannelFeedPhase.READY : ChannelFeedPhase.EMPTY;
      this.retryLoadMore = this.items.length === 0 && this.hasNextPage();
      shouldAutoStartEveryoneSeeing = this.canAutoStartEveryoneSeeing();
    } catch (error) {
      if (!this.isCurrent(generation)) {
        return;
      }
      this.applyFailure(error, true);
      this.phase = this.items.length > 0 ? ChannelFeedPhase.READY : ChannelFeedPhase.ERROR;
      this.retryLoadMore = true;
      this.paginationBlocked = true;
    } finally {
      if (this.isCurrent(generation)) {
        this.loadingMore = false;
        if (shouldAutoStartEveryoneSeeing) {
          this.startEveryoneSeeingIfSupported(generation);
        } else {
          this.emit();
        }
      }
    }
  }

  private async loadFirstPage(keepVisibleItems: boolean, cursor?: string, reset: boolean = false): Promise<void> {
    this.selectedDailyDate = this.source === ChannelFeedSource.DAILY ? cursor : undefined;
    if (this.everyoneSeeingLoading) {
      this.everyoneSeeingLoading = false;
      this.repository.cancel();
    }
    const generation = ++this.generation;
    this.refreshing = keepVisibleItems;
    this.loadingMore = false;
    this.paginationBlocked = false;
    this.retryLoadMore = false;
    this.requiresLogin = false;
    this.errorMessage = undefined;
    if (!keepVisibleItems) {
      this.phase = ChannelFeedPhase.INITIAL_LOADING;
      this.resetEveryoneSeeing();
    }
    this.emit();
    let shouldAutoStartEveryoneSeeing = false;
    try {
      const page = await this.repository.loadPage(this.source, cursor, reset);
      if (!this.isCurrent(generation)) {
        return;
      }
      this.items = mergeChannelFeedItems([], page.items);
      this.resetEveryoneSeeing();
      this.applyCursor(page);
      this.phase = this.items.length > 0 ? ChannelFeedPhase.READY : ChannelFeedPhase.EMPTY;
      this.retryLoadMore = this.items.length === 0 && this.hasNextPage();
      shouldAutoStartEveryoneSeeing = this.canAutoStartEveryoneSeeing();
    } catch (error) {
      if (!this.isCurrent(generation)) {
        return;
      }
      this.applyFailure(error, false);
      this.phase = this.items.length > 0 ? ChannelFeedPhase.READY : ChannelFeedPhase.ERROR;
    } finally {
      if (this.isCurrent(generation)) {
        this.refreshing = false;
        if (shouldAutoStartEveryoneSeeing) {
          this.startEveryoneSeeingIfSupported(generation);
        } else {
          this.emit();
        }
      }
    }
  }

  private startEveryoneSeeingIfSupported(generation: number): void {
    const pendingPage = this.repository.loadEveryoneSeeingPage?.(undefined);
    if (pendingPage === undefined) {
      this.everyoneSeeingEnd = true;
      this.emit();
      return;
    }
    // 不提前 emit：直接进入 consumeEveryoneSeeingPage 先置 everyoneSeeingLoading=true 再统一广播，
    // 防止宽屏或过滤后内容不足一屏时 applyState->maybeFillViewport() 同步重入 loadMore() 撞单飞 BUSY。
    void this.consumeEveryoneSeeingPage(pendingPage, generation);
  }

  private async loadEveryoneSeeingMore(): Promise<void> {
    if (!this.active || this.source !== ChannelFeedSource.HOT || this.refreshing || this.loadingMore ||
      this.everyoneSeeingLoading || this.everyoneSeeingEnd || !this.reachedEnd || this.items.length === 0) {
      return;
    }
    const generation = this.generation;
    const cursor = this.everyoneSeeingStarted ? this.everyoneSeeingCursor : undefined;
    if (this.everyoneSeeingStarted && (cursor === undefined || cursor.length === 0)) {
      this.everyoneSeeingEnd = true;
      this.emit();
      return;
    }
    const pendingPage = this.repository.loadEveryoneSeeingPage?.(cursor);
    if (pendingPage === undefined) {
      this.everyoneSeeingEnd = true;
      this.emit();
      return;
    }
    await this.consumeEveryoneSeeingPage(pendingPage, generation);
  }

  private async consumeEveryoneSeeingPage(pendingPage: Promise<ChannelFeedPage>, generation: number): Promise<void> {
    this.everyoneSeeingLoading = true;
    this.everyoneSeeingError = undefined;
    this.emit();
    try {
      const page = await pendingPage;
      if (!this.isCurrent(generation)) {
        return;
      }
      this.everyoneSeeingStarted = true;
      const existingIdentities: Set<string> = new Set<string>();
      this.items.forEach((item: ChannelFeedItem): void => {
        existingIdentities.add(channelFeedItemIdentity(item));
      });
      this.everyoneSeeingItems.forEach((item: ChannelFeedItem): void => {
        existingIdentities.add(channelFeedItemIdentity(item));
      });
      const incoming = page.items.filter((item: ChannelFeedItem): boolean => {
        const identity = channelFeedItemIdentity(item);
        if (existingIdentities.has(identity)) {
          return false;
        }
        existingIdentities.add(identity);
        return true;
      });
      this.everyoneSeeingItems = this.everyoneSeeingItems.concat(incoming);
      this.everyoneSeeingCursor = page.cursor.next;
      this.everyoneSeeingEnd = page.cursor.isEnd || page.cursor.next === undefined || page.cursor.next.length === 0;
    } catch (_error) {
      if (!this.isCurrent(generation)) {
        return;
      }
      // 大家在看失败仅局部降级并支持底部重试，绝不修改 errorMessage 或覆盖已加载的热榜 50 条。
      this.everyoneSeeingError = this.everyoneSeeingItems.length > 0
        ? '加载更多失败，请重试' : '「大家在看」加载失败，请重试';
    } finally {
      if (this.isCurrent(generation)) {
        this.everyoneSeeingLoading = false;
        this.emit();
      }
    }
  }

  private resetEveryoneSeeing(): void {
    this.everyoneSeeingItems = [];
    this.everyoneSeeingCursor = undefined;
    this.everyoneSeeingEnd = false;
    this.everyoneSeeingLoading = false;
    this.everyoneSeeingError = undefined;
    this.everyoneSeeingStarted = false;
  }

  private canAutoStartEveryoneSeeing(): boolean {
    return this.source === ChannelFeedSource.HOT && this.reachedEnd && this.items.length > 0 &&
      !this.everyoneSeeingStarted && !this.everyoneSeeingEnd && !this.everyoneSeeingLoading;
  }

  private canLoadEveryoneSeeing(): boolean {
    if (this.source !== ChannelFeedSource.HOT || !this.reachedEnd || this.items.length === 0 ||
      this.everyoneSeeingEnd || this.everyoneSeeingError !== undefined) {
      return false;
    }
    if (!this.everyoneSeeingStarted) {
      return true;
    }
    return this.everyoneSeeingCursor !== undefined && this.everyoneSeeingCursor.length > 0;
  }

  private applyCursor(page: ChannelFeedPage): void {
    this.nextCursor = page.cursor.next;
    this.reachedEnd = page.cursor.isEnd;
    this.paginationBlocked = false;
  }

  private applyFailure(error: Object, loadingMore: boolean): void {
    let authenticationStatus: number | undefined = undefined;
    let authenticationFailure: boolean = false;
    if (error instanceof HttpFailure && error.kind === HttpFailureKind.AUTHENTICATION) {
      authenticationFailure = true;
      authenticationStatus = error.status;
    }
    const sessionRequired = this.source === ChannelFeedSource.FOLLOWING ||
      this.source === ChannelFeedSource.FOLLOWING_RECOMMEND || this.source === ChannelFeedSource.HOT;
    this.requiresLogin = sessionRequired && authenticationFailure &&
      (authenticationStatus === undefined || authenticationStatus === 401);
    if (authenticationFailure && authenticationStatus === 403) {
      this.errorMessage = '请求被拒绝，可能需要稍后重试或完成风控';
    } else if (this.requiresLogin) {
      this.errorMessage = `${channelFeedTitle(this.source)}需要登录，请登录后重试`;
    } else {
      this.errorMessage = loadingMore ? '加载更多失败，请重试' : `${channelFeedTitle(this.source)}加载失败，请检查网络后重试`;
    }
  }

  private hasNextPage(): boolean {
    return !this.reachedEnd && this.nextCursor !== undefined && this.nextCursor.length > 0;
  }

  private isCurrent(generation: number): boolean {
    return this.active && generation === this.generation;
  }

  private emit(): void {
    if (this.active) {
      this.observer(this.snapshot());
    }
  }
}

export function mergeChannelFeedItems(current: Array<ChannelFeedItem>, incoming: Array<ChannelFeedItem>,
  source?: ChannelFeedSource):
  Array<ChannelFeedItem> {
  const merged: Array<ChannelFeedItem> = [];
  const identities: Set<string> = new Set<string>();
  current.concat(incoming).forEach((item: ChannelFeedItem): void => {
    const identity = channelFeedItemIdentity(item);
    if (!identities.has(identity)) {
      identities.add(identity);
      merged.push(item);
    }
  });
  if (source === ChannelFeedSource.FOLLOWING) {
    // 使用关注动态本身的时间，不能按 target 的发布时间排序：赞同旧文章也是新动态。
    // 跨页去重后对整体排序，缺少时间的条目放在末尾，相同时间保留原顺序。
    merged.sort((left: ChannelFeedItem, right: ChannelFeedItem): number =>
      followingActivityTime(right) - followingActivityTime(left));
  }
  return merged;
}

function followingActivityTime(item: ChannelFeedItem): number {
  if (item.kind !== ChannelFeedItemKind.CONTENT) {
    return 0;
  }
  const created = item.feedItem.createdAt;
  if (Number.isFinite(created) && created > 0) {
    return created;
  }
  const updated = item.feedItem.updatedAt;
  return Number.isFinite(updated) && updated > 0 ? updated : 0;
}

export function channelFeedTitle(source: ChannelFeedSource): string {
  switch (source) {
    case ChannelFeedSource.FOLLOWING:
      return '关注';
    case ChannelFeedSource.FOLLOWING_RECOMMEND:
      return '关注推荐';
    case ChannelFeedSource.HOT:
      return '热榜';
    case ChannelFeedSource.DAILY:
      return '日报';
  }
}
