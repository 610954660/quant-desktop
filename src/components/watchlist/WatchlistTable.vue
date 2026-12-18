<script setup lang="ts">
import { computed, defineAsyncComponent, defineComponent, h, inject, onMounted, ref, watch } from 'vue';
import { NButton, NDataTable, NDropdown, NSwitch, useMessage } from 'naive-ui';
import type { DataTableBaseColumn, DataTableColumns, DataTableSortState, DropdownOption } from 'naive-ui';
import { useWatchlistStore } from '@/stores/watchlist';
import { useQuoteStore } from '@/stores/quote';
import { useMarketStore } from '@/stores/market';
import { useSettingsStore } from '@/stores/settings';
import type { WatchItem } from '@/types';
import { GripVertical, Inbox, Plus, Upload, Wallet } from '@lucide/vue';
import { formatPrice, formatVolume, formatCode, cnCategory, getQuotePrecision } from '@/utils/format';
import { appFontScale, columnLabel, type ColumnKey, type DefaultSort } from '@/utils/prefs';
import {
  calculatePositionMetrics,
  compareNullableMetric,
  formatCostPrice,
  formatCurrency,
  formatShares,
  formatSignedCurrency,
  formatSignedPct,
  hasPosition,
  type PnLDirection,
} from '@/utils/position';
import { reorderByDragIds } from '@/utils/dragSort';
import AddStockDialog from './AddStockDialog.vue';
import ImportWatchlistDialog from './ImportWatchlistDialog.vue';
import DeleteStockDialog from './DeleteStockDialog.vue';
import PositionDialog from './PositionDialog.vue';
import GroupTabs from './GroupTabs.vue';
import MarketTag from './MarketTag.vue';
import DetailLoading from '@/components/detail/DetailLoading.vue';
import { prefetchWhenIdle } from '@/utils/prefetch';
import { CLEAR_INDEX_DETAIL_KEY } from '@/utils/keys';

/**
 * 详情面板懒加载：它（经 KLineChart）把 klinecharts 整包带进来，约 235KB，
 * 只在点开某一行时才用得上。空闲时预取，避免首次点击等 chunk。
 */
const loadStockDetail = () => import('@/components/detail/StockDetail.vue');

const StockDetail = defineAsyncComponent({
  loader: loadStockDetail,
  loadingComponent: defineComponent({
    render: () => h(DetailLoading, { variant: 'stock' }),
  }),
  delay: 120,
});

const watchlist = useWatchlistStore();
const quoteStore = useQuoteStore();
const market = useMarketStore();
const settings = useSettingsStore();
const message = useMessage();
const showAddDialog = ref(false);
const showImportDialog = ref(false);

const indexDetailCoord = inject<{
  clearIndexDetail: () => void;
  registerClearStockFn?: (fn: () => void) => void;
} | undefined>(CLEAR_INDEX_DETAIL_KEY);

onMounted(() => {
  indexDetailCoord?.registerClearStockFn?.(() => {
    selectedWatchId.value = null;
  });
  prefetchWhenIdle(loadStockDetail);
});

/**
 * 按自选 id 追踪当前展开详情的行，再从 store 派生实时对象。
 * 这样修改持仓信息（或重拉自选快照）后，已打开的详情栏立即同步最新数据，
 * 被删除的标的也会随之关闭，不会滞留旧快照。
 */
const selectedWatchId = ref<number | null>(null);
const selectedRow = computed<WatchItem | null>(() =>
  selectedWatchId.value === null
    ? null
    : (watchlist.itemsById.get(selectedWatchId.value) ?? null),
);

// ── 列定义 ──
// 表格列按设置里的 key 顺序动态拼装。宽度写死而不是自适应：金融数据列需要
// 数字成列对齐（tabular-nums），自适应宽度会让每次行情跳动都重排列宽。

const COLUMN_WIDTHS: Record<ColumnKey, number> = {
  code: 76,
  name: 190,
  price: 100,
  change_pct: 100,
  change: 90,
  volume: 90,
  turnover: 100,
  turnover_rate: 80,
  cost_price: 88,
  shares: 88,
  market_value: 112,
  today_profit: 108,
  holding_profit: 168,
};

/** 涨跌色列。统一走 .pct-col 的 up/down 类，配色方案切换时无需改这里。 */
function coloredPct(row: WatchItem, text: string) {
  const q = quoteStore.getQuote(row.code, row.market);
  if (!q) return '--';
  return h('span', { class: `pct-col ${q.change_pct >= 0 ? 'up' : 'down'}` }, text);
}

function pnlColClass(dir: PnLDirection | null, extra = ''): string {
  const base = extra ? `pct-col num-text ${extra}` : 'pct-col num-text';
  if (dir === 'up') return `${base} up`;
  if (dir === 'down') return `${base} down`;
  return `${base} flat`;
}

function emptyCell() {
  return h('span', { class: 'muted-cell' }, '--');
}

function positionMetricsOf(row: WatchItem) {
  if (!hasPosition(row)) return null;
  return calculatePositionMetrics(
    row.cost_price,
    row.shares,
    quoteStore.getQuote(row.code, row.market),
  );
}

/** 可排序的数值列。排除 code/name —— 它们是字符串，做减法没有意义。 */
type NumericColumnKey =
  | 'price'
  | 'change_pct'
  | 'change'
  | 'volume'
  | 'turnover'
  | 'turnover_rate'
  | 'cost_price'
  | 'shares'
  | 'market_value'
  | 'today_profit'
  | 'holding_profit';

const NUMERIC_COLUMNS: ReadonlySet<ColumnKey> = new Set([
  'price',
  'change_pct',
  'change',
  'volume',
  'turnover',
  'turnover_rate',
  'cost_price',
  'shares',
  'market_value',
  'today_profit',
  'holding_profit',
]);

function isNumericColumn(key: ColumnKey): key is NumericColumnKey {
  return NUMERIC_COLUMNS.has(key);
}

function metricValueOf(row: WatchItem, key: NumericColumnKey): number | null {
  switch (key) {
    case 'cost_price':
      return hasPosition(row) ? row.cost_price : null;
    case 'shares':
      return hasPosition(row) ? row.shares : null;
    case 'market_value':
      return positionMetricsOf(row)?.marketValue ?? null;
    case 'today_profit':
      return positionMetricsOf(row)?.todayProfit ?? null;
    case 'holding_profit':
      return positionMetricsOf(row)?.profit ?? null;
    default: {
      const q = quoteStore.getQuote(row.code, row.market);
      return q?.[key] ?? null;
    }
  }
}

function sorterOf(key: NumericColumnKey, order: 'ascend' | 'descend' = 'ascend') {
  return (a: WatchItem, b: WatchItem) =>
    compareNullableMetric(metricValueOf(a, key), metricValueOf(b, key), order);
}

/**
 * 当前生效的列头排序状态（受控）。
 *
 * 初始值取自设置里的 `watchlistDefaultSort`；用户点列头可临时切换。
 * 拖动行排序或右键手动调整顺序时会清空列头排序，使新的手动顺序立刻生效，
 * 不会被活跃的数值列排序再次拉回原位。
 */
const activeSort = ref<DefaultSort | null>(null);

watch(
  () => settings.watchlistDefaultSort,
  (def) => {
    activeSort.value = def && isNumericColumn(def.key) ? { ...def } : null;
  },
  { immediate: true },
);

function handleUpdateSorter(sorter: DataTableSortState | DataTableSortState[] | null) {
  const state = Array.isArray(sorter) ? sorter[0] : sorter;
  if (!state || !state.order) {
    activeSort.value = null;
    return;
  }
  const key = String(state.columnKey) as ColumnKey;
  if (!isNumericColumn(key)) {
    activeSort.value = null;
    return;
  }
  activeSort.value = { key, order: state.order };
}

/** 与表格视觉顺序一致的行列表：未开列头排序时即组内顺序，开启时按同一比较器派生。 */
const displayedItems = computed<WatchItem[]>(() => {
  const sort = activeSort.value;
  if (!sort || !isNumericColumn(sort.key)) return watchlist.visibleItems;
  const cmp = sorterOf(sort.key, sort.order);
  const dir = sort.order === 'ascend' ? 1 : -1;
  return [...watchlist.visibleItems].sort((a, b) => cmp(a, b) * dir);
});

// ── 拖拽排序 ──
// 直接在自选行上启用 HTML5 拖拽，无需切换模式或额外按钮；松手即落库生效。
// 用行 id 而非数组下标跟踪起止行，避免行情刷新或列排序期间出现下标错位。

const dragRowId = ref<number | null>(null);
const overRowId = ref<number | null>(null);
const dropAfter = ref(false);
/** 鼠标按下落在行内交互控件（如轮播开关）时阻止本次拖拽，防止手抖误拖。 */
let pointerDownInControl = false;
/** 标记刚发生过拖拽，避免部分 webview 在 dragend 后补发一次 click 误开详情面板。 */
let didDrag = false;

const canDragRows = computed(() => watchlist.visibleItems.length > 1);

watch(
  () => watchlist.activeGroupId,
  () => {
    handleRowDragEnd();
  },
);

function handleRowMouseDown(e: MouseEvent) {
  didDrag = false;
  const target = e.target as HTMLElement | null;
  pointerDownInControl = Boolean(target?.closest('.ticker-toggle-cell, .n-switch, button, input'));
}

function handleRowDragStart(e: DragEvent, row: WatchItem) {
  if (!canDragRows.value || pointerDownInControl) {
    e.preventDefault();
    return;
  }
  didDrag = true;
  dragRowId.value = row.id;
  // 不设 dataTransfer 时部分 webview 不会启动拖拽
  e.dataTransfer?.setData('text/plain', String(row.id));
  if (e.dataTransfer) e.dataTransfer.effectAllowed = 'move';
}

function handleRowDragOver(e: DragEvent, row: WatchItem) {
  if (!canDragRows.value || dragRowId.value === null) return;
  e.preventDefault();
  if (e.dataTransfer) e.dataTransfer.dropEffect = 'move';
  if (row.id === dragRowId.value) {
    overRowId.value = null;
    return;
  }
  overRowId.value = row.id;
  const rect = (e.currentTarget as HTMLElement).getBoundingClientRect();
  dropAfter.value = e.clientY > rect.top + rect.height / 2;
}

function handleRowDrop(e: DragEvent, row: WatchItem) {
  e.preventDefault();
  if (dragRowId.value === null) return;
  const fromId = dragRowId.value;
  const targetId = overRowId.value ?? row.id;
  const after = dropAfter.value;
  handleRowDragEnd();

  const nextIds = reorderByDragIds(
    displayedItems.value.map((i) => i.id),
    fromId,
    targetId,
    after,
  );
  if (!nextIds) return;
  activeSort.value = null;
  void watchlist.reorderGroupMembers(nextIds);
}

function handleRowDragEnd() {
  dragRowId.value = null;
  overRowId.value = null;
  dropAfter.value = false;
  pointerDownInControl = false;
  if (didDrag) {
    setTimeout(() => {
      didDrag = false;
    }, 0);
  }
}

function handleRowClick(row: WatchItem) {
  if (didDrag) return;
  if (selectedWatchId.value === row.id) {
    selectedWatchId.value = null;
  } else {
    indexDetailCoord?.clearIndexDetail();
    // 详情面板要占竖向空间,先把同样吃高度的市场概览收起(已折叠时是 no-op)
    market.setExpanded(false);
    selectedWatchId.value = row.id;
  }
}

function rowClassName(row: WatchItem): string {
  const classes = ['watchlist-row'];
  if (selectedWatchId.value === row.id) classes.push('is-selected');
  if (dragRowId.value === row.id) classes.push('is-dragging');
  if (overRowId.value === row.id) {
    classes.push(dropAfter.value ? 'drop-after' : 'drop-before');
  }
  return classes.join(' ');
}

const fontScale = computed(() => appFontScale(settings.appFontSize));
const rowHeightPx = computed(() => Math.round(36 * fontScale.value));

function buildColumn(key: ColumnKey): DataTableBaseColumn<WatchItem> {
  const widthScale = Math.max(1, fontScale.value);
  const width = Math.round(COLUMN_WIDTHS[key] * widthScale);
  const title = columnLabel(key);

  switch (key) {
    case 'code':
      return {
        title, key, width,
        render: (row) => h('span', { class: 'code-text' }, formatCode(row.code)),
      };
    case 'name':
      return {
        title, key, width,
        render: (row) => h('div', { class: 'name-cell' }, [
          h(MarketTag, { code: row.code, category: cnCategory(row.code) }),
          h('span', { class: 'name-text' }, row.name),
        ]),
      };
    case 'price':
      return {
        title, key, width, sorter: sorterOf('price'),
        render: (row) => {
          const q = quoteStore.getQuote(row.code, row.market);
          if (!q) return '--';
          return coloredPct(row, formatPrice(q.price, '--', getQuotePrecision(row.code, q.price)));
        },
      };
    case 'change_pct':
      return {
        title, key, width, sorter: sorterOf('change_pct'),
        render: (row) => {
          const q = quoteStore.getQuote(row.code, row.market);
          if (!q) return '--';
          return coloredPct(row, `${q.change_pct >= 0 ? '+' : ''}${q.change_pct.toFixed(2)}%`);
        },
      };
    case 'change':
      return {
        title, key, width, sorter: sorterOf('change'),
        render: (row) => {
          const q = quoteStore.getQuote(row.code, row.market);
          if (!q) return '--';
          // ETF/LOF 固定 3 位：涨跌额与价格同精度，整分变化也显示 +0.010 而不是 +0.01
          return coloredPct(row, `${q.change >= 0 ? '+' : ''}${formatPrice(q.change, '--', getQuotePrecision(row.code, q.change))}`);
        },
      };
    case 'volume':
      return {
        title, key, width, sorter: sorterOf('volume'),
        render: (row) => {
          const q = quoteStore.getQuote(row.code, row.market);
          if (!q || q.volume == null) return '--';
          return h('span', formatVolume(q.volume));
        },
      };
    case 'turnover':
      return {
        title, key, width, sorter: sorterOf('turnover'),
        render: (row) => {
          const q = quoteStore.getQuote(row.code, row.market);
          if (!q || q.turnover == null) return '--';
          const wan = q.turnover / 10000;
          if (wan >= 10000) return h('span', `${(wan / 10000).toFixed(2)}亿`);
          if (wan > 0) return h('span', `${wan.toFixed(2)}万`);
          return h('span', '0');
        },
      };
    case 'turnover_rate':
      return {
        title, key, width, sorter: sorterOf('turnover_rate'),
        render: (row) => {
          const q = quoteStore.getQuote(row.code, row.market);
          if (!q || q.turnover_rate == null) return '--';
          return h('span', `${q.turnover_rate.toFixed(2)}%`);
        },
      };
    case 'cost_price':
      return {
        title, key, width,
        render: (row) => {
          if (!hasPosition(row)) return emptyCell();
          return h('span', { class: 'num-text' }, formatCostPrice(row.code, row.cost_price));
        },
      };
    case 'shares':
      return {
        title, key, width,
        render: (row) => {
          if (!hasPosition(row)) return emptyCell();
          return h('span', { class: 'num-text' }, formatShares(row.shares));
        },
      };
    case 'market_value':
      return {
        title, key, width,
        render: (row) => {
          const m = positionMetricsOf(row);
          if (!m || m.marketValue === null) return emptyCell();
          return h('span', { class: 'num-text' }, formatCurrency(m.marketValue));
        },
      };
    case 'today_profit':
      return {
        title, key, width,
        render: (row) => {
          const m = positionMetricsOf(row);
          if (!m || m.todayProfit === null) return emptyCell();
          return h(
            'span',
            { class: pnlColClass(m.todayDirection) },
            formatSignedCurrency(m.todayProfit),
          );
        },
      };
    case 'holding_profit':
      return {
        title, key, width,
        render: (row) => {
          const m = positionMetricsOf(row);
          if (!m || m.profit === null) return emptyCell();
          return h(
            'span',
            { class: pnlColClass(m.profitDirection, 'holding-profit-cell') },
            [
              h('span', formatSignedCurrency(m.profit)),
              m.profitPct !== null
                ? h('span', { class: 'holding-profit-pct' }, `(${formatSignedPct(m.profitPct)})`)
                : null,
            ],
          );
        },
      };
  }
}

/**
 * 列配置 + 受控排序一起决定表格形态。
 *
 * 首列是固定的拖拽手柄指示列（整行均可直接拖动，手柄仅作视觉提示），
 * 尾列是固定的「轮播范围」开关列，与设置页「行情条 → 轮播范围」实时同步。
 */
const columns = computed<DataTableColumns<WatchItem>>(() => {
  const sort = activeSort.value;
  const dragHandleColumn: DataTableColumns<WatchItem>[number] = {
    title: '',
    key: '__drag_handle',
    width: 32,
    align: 'center',
    className: 'drag-handle-col',
    render: (row) => h(
      'span',
      {
        class: ['row-drag-handle', { disabled: !canDragRows.value }],
        title: canDragRows.value ? `拖动调整「${row.name}」排序` : undefined,
        'aria-hidden': 'true',
      },
      [h(GripVertical, { size: 13 })],
    ),
  };

  const dataColumns = settings.watchlistColumns.map((key) => {
    const col = buildColumn(key);
    if (isNumericColumn(key)) {
      const order = sort && sort.key === key ? sort.order : (false as const);
      return {
        ...col,
        sorter: sorterOf(key, order || 'ascend'),
        sortOrder: order,
      };
    }
    return col;
  });

  const tickerToggleColumn: DataTableColumns<WatchItem>[number] = {
    title: () => h('span', { title: '控制该股票是否参与桌面行情条轮播' }, '轮播范围'),
    key: 'ticker_enabled',
    width: 88,
    align: 'center',
    render: (row) => h(
      'div',
      {
        class: 'ticker-toggle-cell',
        onClick: (e: MouseEvent) => e.stopPropagation(),
        onMousedown: () => {
          pointerDownInControl = true;
        },
      },
      [
        h(NSwitch, {
          value: row.ticker_enabled,
          size: 'small',
          'aria-label': `${row.name} 参与行情条轮播`,
          'onUpdate:value': (v: boolean) => {
            // store 内部已乐观更新并在失败时从库重新同步，不会 reject。
            void watchlist.setTickerEnabled(row.id, v);
          },
        }),
      ],
    ),
  };

  return [dragHandleColumn, ...dataColumns, tickerToggleColumn];
});

/** 所有启用列的总宽度。窄窗口或开启全部列时提供横向滚动，避免数值被挤压截断。 */
const tableScrollX = computed(() =>
  columns.value.reduce((sum, col) => sum + (typeof col.width === 'number' ? col.width : 0), 0),
);

// ── 右键菜单 ──

const ctxX = ref(0);
const ctxY = ref(0);
const ctxItem = ref<WatchItem | null>(null);
const showCtxMenu = ref(false);

function handleContextMenu(e: MouseEvent, row: WatchItem) {
  e.preventDefault();
  // 菜单大致尺寸，用来把位置夹进视口
  const menuW = 176;
  const menuH = 268;
  ctxX.value = Math.min(e.clientX, window.innerWidth - menuW);
  ctxY.value = Math.min(e.clientY, window.innerHeight - menuH);
  ctxItem.value = row;
  showCtxMenu.value = true;
}

/** 当前分组里的位置，用于禁用首/末行的上移/下移。 */
const ctxIndex = computed(() =>
  ctxItem.value ? watchlist.visibleItems.findIndex((i) => i.id === ctxItem.value!.id) : -1,
);

/**
 * 「从本组移除」在只剩这一个分组时与「删除自选」是同一件事（后端会连股票
 * 一起删掉），菜单里直接不出现这一项 —— 两条同名菜单项只会让人以为其中一个
 * 更轻。删除的确认交给「删除自选」那条统一做。
 */
const isOnlyGroup = computed(() => {
  if (!ctxItem.value) return false;
  return watchlist.groupsOf(ctxItem.value.id).length <= 1;
});

const iconTop = () => h('svg', { viewBox: '0 0 16 16', width: 14, height: 14, fill: 'none', stroke: 'currentColor', strokeWidth: 2, style: 'vertical-align:middle;margin-right:6px' }, [
  h('path', { d: 'M8 2V14' }),
  h('polyline', { points: '4 6 8 2 12 6' }),
  h('line', { x1: 2, y1: 14, x2: 14, y2: 14 }),
]);
const iconUp = () => h('svg', { viewBox: '0 0 16 16', width: 14, height: 14, fill: 'none', stroke: 'currentColor', strokeWidth: 2, style: 'vertical-align:middle;margin-right:6px' }, [
  h('polyline', { points: '4 9 8 5 12 9' }),
]);
const iconDown = () => h('svg', { viewBox: '0 0 16 16', width: 14, height: 14, fill: 'none', stroke: 'currentColor', strokeWidth: 2, style: 'vertical-align:middle;margin-right:6px' }, [
  h('polyline', { points: '4 5 8 9 12 5' }),
]);
const iconPosition = () => h(Wallet, { size: 14, style: 'vertical-align:middle;margin-right:6px' });
const iconFolder = () => h('svg', { viewBox: '0 0 16 16', width: 14, height: 14, fill: 'none', stroke: 'currentColor', strokeWidth: 1.6, style: 'vertical-align:middle;margin-right:6px' }, [
  h('rect', { x: 2, y: 3.5, width: 9, height: 9, rx: 1.5 }),
  h('path', { d: 'M13.5 5.5v6a2 2 0 0 1-2 2h-6' }),
]);
const iconRemove = () => h('svg', { viewBox: '0 0 16 16', width: 14, height: 14, fill: 'none', stroke: 'currentColor', strokeWidth: 1.6, style: 'vertical-align:middle;margin-right:6px' }, [
  h('path', { d: 'M3 8h10' }),
  h('path', { d: 'M8 3l5 5-5 5' }),
]);
const iconDelete = () => h('svg', { viewBox: '0 0 16 16', width: 14, height: 14, fill: 'none', stroke: '#f85149', strokeWidth: 1.5, style: 'vertical-align:middle;margin-right:6px' }, [
  h('path', { d: 'M3 4h10' }),
  h('path', { d: 'M5 4V3a1 1 0 011-1h4a1 1 0 011 1v1' }),
  h('path', { d: 'M6 7v4' }),
  h('path', { d: 'M10 7v4' }),
  h('path', { d: 'M4 4l1 9h6l1-9' }),
]);

const checkMark = () => h('svg', { viewBox: '0 0 16 16', width: 14, height: 14, fill: 'none', stroke: 'currentColor', strokeWidth: 2, style: 'vertical-align:middle;margin-right:6px' }, [
  h('polyline', { points: '3 8.5 6.5 12 13 4' }),
]);

/**
 * 「添加到分组」子菜单：多归属，所以是**勾选**而不是单选移动。
 * 勾选状态来自每只股票当前的分组集合。
 */
const groupOptions = computed<DropdownOption[]>(() => {
  const item = ctxItem.value;
  if (!item) return [];
  const memberOf = new Set(watchlist.groupsOf(item.id).map((g) => g.id));
  return watchlist.groups.map((g) => ({
    key: `grp:${g.id}`,
    label: g.name,
    // naive-ui 的 dropdown 没有 checkbox 类型，用 icon 位置画勾
    icon: memberOf.has(g.id) ? checkMark : undefined,
  }));
});

const ctxOptions = computed<DropdownOption[]>(() => [
  { label: '置顶', key: 'top', icon: iconTop, disabled: ctxIndex.value <= 0 },
  { label: '上移', key: 'up', icon: iconUp, disabled: ctxIndex.value <= 0 },
  { label: '下移', key: 'down', icon: iconDown, disabled: ctxIndex.value >= watchlist.visibleItems.length - 1 },
  { type: 'divider', key: 'd1' },
  { label: '设置持仓信息', key: 'position', icon: iconPosition },
  { label: '添加到分组', key: 'groups', icon: iconFolder, children: groupOptions.value },
  { type: 'divider', key: 'd2' },
  // 只剩一个分组时「从本组移除」就是删除，不重复列出（见 isOnlyGroup 注释）
  ...(isOnlyGroup.value
    ? []
    : [{ label: '从本组移除', key: 'remove', icon: iconRemove }]),
  { label: '删除自选', key: 'delete', icon: iconDelete },
]);

function toggleMembership(groupId: number, checked: boolean) {
  const item = ctxItem.value;
  if (!item) return;
  const current = watchlist.groupsOf(item.id).map((g) => g.id);
  const next = checked
    ? [...current, groupId]
    : current.filter((id) => id !== groupId);
  if (next.length === 0) {
    // 后端也会拒绝空集合，但这里先给出可执行的解释，而不是把原始报错甩给用户
    message.warning('至少要属于一个分组。如果确实不需要了，请用「删除自选」。');
    return;
  }
  void watchlist.setWatchGroups(item.id, next);
}

/**
 * 右键菜单里的「删除自选」不可逆，先过一道确认框。
 *
 * 确认框里要说明它会从哪些分组里消失 —— 多归属下用户往往正看着某一个分组，
 * 「删除自选」删的是股票池里的整条记录，不只是当前分组里的那一行。
 */
const pendingDelete = ref<WatchItem | null>(null);

/** 正在设置持仓信息的自选 id；null 表示持仓弹框关闭。 */
const positionWatchId = ref<number | null>(null);
const positionItem = computed<WatchItem | null>(() =>
  positionWatchId.value === null
    ? null
    : (watchlist.itemsById.get(positionWatchId.value) ?? null),
);

function openPositionDialog(item: WatchItem) {
  positionWatchId.value = item.id;
}

/** 待删自选当前所属的分组，确认框用它说明会从哪些分组里消失。 */
const pendingGroups = computed(() =>
  pendingDelete.value ? watchlist.groupsOf(pendingDelete.value.id) : [],
);

async function confirmDelete() {
  const item = pendingDelete.value;
  pendingDelete.value = null;
  if (item) await watchlist.removeStock(item.code, item.market);
}

async function handleCtxSelect(key: string) {
  const item = ctxItem.value;
  showCtxMenu.value = false;
  if (!item) return;

  if (key.startsWith('grp:')) {
    const gid = Number(key.slice(4));
    const wasMember = watchlist.groupsOf(item.id).some((g) => g.id === gid);
    toggleMembership(gid, !wasMember);
    return;
  }

  switch (key) {
    case 'top':
      activeSort.value = null;
      await watchlist.moveTop(item.id);
      break;
    case 'up':
      activeSort.value = null;
      await watchlist.moveUp(item.id);
      break;
    case 'down':
      activeSort.value = null;
      await watchlist.moveDown(item.id);
      break;
    case 'position':
      openPositionDialog(item);
      break;
    case 'remove':
      // 这一项只在「还有别的分组」时出现（见 isOnlyGroup），只是移除归属
      await watchlist.removeFromActiveGroup(item.id);
      break;
    case 'delete':
      pendingDelete.value = item;
      break;
  }
}

const emptyGroupName = computed(() => watchlist.groupName(watchlist.activeGroupId));

defineExpose({ clearSelection: () => { selectedWatchId.value = null; } });
</script>

<template>
  <div class="watchlist-container">
    <div class="watchlist-header">
      <GroupTabs />
      <div class="header-actions">
        <button
          class="import-btn"
          @click="showImportDialog = true"
          aria-label="导入自选"
        >
          <Upload :size="14" aria-hidden="true" />
          导入自选
        </button>
        <button class="add-btn" @click="showAddDialog = true" aria-label="添加自选股票">
          <Plus :size="14" aria-hidden="true" />
          添加自选
        </button>
      </div>
    </div>

    <div v-if="watchlist.error" class="error-state" role="alert">
      <p class="error-text">{{ watchlist.error }}</p>
      <NButton size="tiny" @click="watchlist.fetchWatchlist()">重试</NButton>
    </div>
    <div v-else-if="watchlist.visibleItems.length === 0" class="empty-state">
      <Inbox class="empty-icon" :size="32" aria-hidden="true" />
      <!-- 区分「整个自选是空的」与「只是这个分组空」：后者用户会以为数据丢了 -->
      <template v-if="watchlist.items.length === 0">
        <p class="empty-text">暂无自选股票</p>
        <p class="empty-hint">点击「添加自选」搜索并添加股票</p>
      </template>
      <template v-else>
        <p class="empty-text">「{{ emptyGroupName }}」分组下暂无自选</p>
        <p class="empty-hint">切换到其它分组，或点上方「添加自选」加入本组</p>
      </template>
    </div>

    <NDataTable
      v-else
      :columns="columns"
      :data="watchlist.visibleItems"
      :scroll-x="tableScrollX"
      :row-key="(row: WatchItem) => row.id"
      :row-class-name="rowClassName"
      :bordered="false"
      :single-line="true"
      size="small"
      :row-props="(row: WatchItem) => ({
        style: `height: ${rowHeightPx}px; cursor: pointer;`,
        draggable: canDragRows,
        onMousedown: handleRowMouseDown,
        onDragstart: (e: DragEvent) => handleRowDragStart(e, row),
        onDragover: (e: DragEvent) => handleRowDragOver(e, row),
        onDrop: (e: DragEvent) => handleRowDrop(e, row),
        onDragend: handleRowDragEnd,
        onContextmenu: (e: MouseEvent) => handleContextMenu(e, row),
        onClick: () => handleRowClick(row),
      })"
      @update:sorter="handleUpdateSorter"
      flex-height
      class="watchlist-table"
    />

    <StockDetail
      v-if="selectedRow"
      :item="selectedRow"
      @close="selectedWatchId = null"
      @edit-position="openPositionDialog"
    />

    <AddStockDialog v-model:show="showAddDialog" />
    <ImportWatchlistDialog v-model:show="showImportDialog" />
    <PositionDialog
      :item="positionItem"
      @close="positionWatchId = null"
    />
    <DeleteStockDialog
      :stock-name="pendingDelete?.name ?? null"
      :groups="pendingGroups"
      @close="pendingDelete = null"
      @confirm="confirmDelete"
    />

    <NDropdown
      :show="showCtxMenu"
      :x="ctxX"
      :y="ctxY"
      :options="ctxOptions"
      placement="bottom-start"
      trigger="manual"
      @select="handleCtxSelect"
      @clickoutside="showCtxMenu = false"
    />
  </div>
</template>

<style scoped>
.watchlist-container {
  flex: 1;
  display: flex;
  flex-direction: column;
  overflow: hidden;
  padding: 0 var(--space-4);
}
.watchlist-header {
  display: flex;
  align-items: flex-end;
  justify-content: space-between;
  gap: var(--space-3);
  /* 下留 8px：分组标签原本直接压在分隔线上，标签文字与线之间只剩标签自身
     的内边距，视觉上"触底"。8px 也符合 4/8 间距节奏。标签的选中下划线跟着
     标签一起上移 —— 它是标签自身的状态指示，不必贴在分隔线上。 */
  padding: var(--space-2) 0;
  flex-shrink: 0;
  border-bottom: 1px solid var(--color-border-0);
}
/* 导入是低频操作，做成描边按钮 —— 每个区域只留一个主按钮（添加自选） */
.header-actions {
  display: flex;
  align-items: center;
  gap: var(--space-2);
  margin-bottom: 2px;
  flex-shrink: 0;
}
.import-btn {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  padding: 0 10px;
  min-height: 1.75rem;
  border: 1px solid var(--color-border-1);
  border-radius: var(--radius-sm);
  background: transparent;
  color: var(--color-text-secondary);
  font-size: var(--text-xs);
  font-family: var(--font-sans);
  font-weight: var(--font-weight-medium);
  cursor: pointer;
  transition: border-color var(--transition-fast), color var(--transition-fast),
    background var(--transition-fast);
}
.import-btn:hover {
  border-color: var(--color-accent);
  color: var(--color-accent);
  background: var(--color-accent-dim);
}
.import-btn:focus-visible {
  outline: 2px solid var(--color-accent);
  outline-offset: 1px;
}
.add-btn {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  padding: 0 12px;
  min-height: 1.75rem;
  border: none;
  border-radius: var(--radius-sm);
  background: var(--color-accent);
  color: #fff;
  font-size: var(--text-xs);
  font-family: var(--font-sans);
  font-weight: var(--font-weight-medium);
  cursor: pointer;
  flex-shrink: 0;
  transition: filter var(--transition-fast);
}
.add-btn:hover {
  filter: brightness(1.15);
}
.add-btn:active {
  filter: brightness(0.9);
}

.empty-state {
  flex: 1;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: var(--space-2);
  color: var(--color-text-tertiary);
}
.empty-icon { color: var(--color-text-tertiary); opacity: 0.4; }
.empty-text { font-size: var(--text-md); font-weight: var(--font-weight-medium); color: var(--color-text-secondary); }
.empty-hint { font-size: var(--text-xs); }
.error-state {
  flex: 1;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: var(--space-3);
}
.error-text {
  font-size: var(--text-sm);
  color: var(--color-warning);
  text-align: center;
  max-width: 300px;
}

:deep(.watchlist-table) {
  flex: 1;
  /* 详情面板有固定高度，表格必须能缩到 0 而不是撑住 min-content，否则二者合力
     再次超出容器（详情底部被裁）。overflow:hidden 防止极短窗口下被压到 0 时
     表头（sticky 层）溢出到详情标题上方。 */
  min-height: 0;
  overflow: hidden;
  margin-top: var(--space-1);
}
/* P&L color classes (used via render functions) */
:deep(.pct-col) { font-weight: 500; }
:deep(.pct-col.up) { color: var(--color-up); }
:deep(.pct-col.down) { color: var(--color-down); }
:deep(.pct-col.flat) { color: var(--color-text-secondary); }
:deep(.num-text) {
  font-family: var(--font-mono);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}
:deep(.muted-cell) {
  color: var(--color-text-tertiary);
}
:deep(.holding-profit-cell) {
  display: inline-flex;
  align-items: baseline;
  gap: 4px;
  white-space: nowrap;
}
:deep(.holding-profit-pct) {
  font-size: var(--text-xs);
  font-weight: var(--font-weight-normal);
  opacity: 0.85;
}
/* 列渲染内容由 NDataTable 挂载，scoped 样式需用 :deep() 才能生效 */
:deep(.code-text) {
  font-family: var(--font-mono);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}
:deep(.name-cell) {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
}
:deep(.name-text) {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
:deep(.drag-handle-col) {
  padding-left: 6px !important;
  padding-right: 2px !important;
}
:deep(.row-drag-handle) {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  color: var(--color-text-tertiary);
  opacity: 0.35;
  cursor: grab;
  transition: opacity var(--transition-fast), color var(--transition-fast);
}
:deep(.watchlist-row:hover .row-drag-handle:not(.disabled)) {
  opacity: 0.85;
  color: var(--color-text-secondary);
}
:deep(.row-drag-handle:active:not(.disabled)) {
  cursor: grabbing;
}
:deep(.row-drag-handle.disabled) {
  opacity: 0.15;
  cursor: default;
}
:deep(.watchlist-row.is-selected > td) {
  background: var(--color-bg-elevated, rgba(255, 255, 255, 0.04));
}
:deep(.watchlist-row.is-dragging > td) {
  opacity: 0.4;
}
/* 落点指示用 inset 阴影画在每个单元格上：border 会改行高导致整表抖动，
   而直接画在 tr 上在部分 webview 中会被 td 底色盖住。 */
:deep(.watchlist-row.drop-before > td) {
  box-shadow: inset 0 2px 0 var(--color-accent);
}
:deep(.watchlist-row.drop-after > td) {
  box-shadow: inset 0 -2px 0 var(--color-accent);
}
:deep(.ticker-toggle-cell) {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  height: 100%;
}
</style>
