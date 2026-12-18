// src/utils/position.ts — 持仓输入校验、盈亏计算与格式化
import type { Quote, WatchItem } from '@/types';
import { getQuotePrecision } from './format';

export type PnLDirection = 'up' | 'down' | 'flat';

export interface PositionMetrics {
  costPrice: number;
  shares: number;
  /** 持仓成本（元）= 成本价 × 持仓数 */
  costAmount: number;
  /** 持仓市值（元）= 最新价 × 持仓数；无有效行情时为 null */
  marketValue: number | null;
  /** 持仓盈亏（元）= (最新价 - 成本价) × 持仓数；无有效行情时为 null */
  profit: number | null;
  /** 收益率（%）= (最新价 - 成本价) / 成本价 × 100；无有效行情时为 null */
  profitPct: number | null;
  /** 当日盈亏（元）= 今日涨跌额 × 持仓数；无有效行情时为 null */
  todayProfit: number | null;
  /** 按展示精度（2 位小数）判定的盈亏方向，避免 -0.00 标绿或 +0.00 标红 */
  profitDirection: PnLDirection | null;
  todayDirection: PnLDirection | null;
}

export type ParsedPosition =
  | { ok: true; costPrice: number | null; shares: number | null }
  | { ok: false; field: 'cost' | 'shares' | 'both'; message: string };

const currencyFormatter = new Intl.NumberFormat('en-US', {
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});

const intFormatter = new Intl.NumberFormat('en-US', {
  maximumFractionDigits: 0,
});

/** 某只自选是否已设置有效持仓。 */
export function hasPosition(
  item: Pick<WatchItem, 'cost_price' | 'shares'> | null | undefined,
): item is { cost_price: number; shares: number } {
  return (
    item != null
    && item.cost_price != null
    && item.shares != null
    && Number.isFinite(item.cost_price)
    && item.cost_price > 0
    && Number.isInteger(item.shares)
    && item.shares > 0
  );
}

/** 展示到 2 位小数时的涨跌方向；绝对值 < 0.005 会四舍五入成 0.00，按持平处理。 */
export function directionOf(value: number): PnLDirection {
  if (!Number.isFinite(value) || Math.abs(value) < 0.005) return 'flat';
  return value > 0 ? 'up' : 'down';
}

/**
 * 解析并校验持仓弹框的两个文本输入。
 *
 * - 允许千分位逗号（如从券商软件复制过来的 `1,000`）与首尾空白。
 * - 当原标的已有持仓且两栏同时清空时，视为「清除持仓」（返回 null / null）。
 * - 成本价要求为正有限小数；持仓数要求为安全范围内的正整数。
 */
export function parsePositionInputs(
  rawCost: string,
  rawShares: string,
  hasExisting: boolean,
): ParsedPosition {
  const costText = rawCost.trim().replace(/,/g, '');
  const sharesText = rawShares.trim().replace(/,/g, '');

  if (!costText && !sharesText) {
    if (hasExisting) {
      return { ok: true, costPrice: null, shares: null };
    }
    return { ok: false, field: 'both', message: '请输入成本价和持仓数' };
  }
  if (!costText) {
    return { ok: false, field: 'cost', message: '请输入成本价' };
  }
  if (!sharesText) {
    return { ok: false, field: 'shares', message: '请输入持仓数' };
  }

  if (!/^\d+(\.\d+)?$/.test(costText)) {
    return { ok: false, field: 'cost', message: '成本价格式不正确，请输入正数' };
  }
  const costPrice = Number(costText);
  if (!Number.isFinite(costPrice) || costPrice <= 0) {
    return { ok: false, field: 'cost', message: '成本价必须大于 0' };
  }

  if (!/^\d+$/.test(sharesText)) {
    return { ok: false, field: 'shares', message: '持仓数必须为正整数' };
  }
  const shares = Number(sharesText);
  if (!Number.isSafeInteger(shares) || shares <= 0) {
    return { ok: false, field: 'shares', message: '持仓数必须为大于 0 的整数' };
  }

  return { ok: true, costPrice, shares };
}

/** 根据成本价、持仓数与实时行情计算当前持仓收益指标。 */
export function calculatePositionMetrics(
  costPrice: number | null | undefined,
  shares: number | null | undefined,
  quote: Pick<Quote, 'price' | 'change'> | null | undefined,
): PositionMetrics | null {
  if (
    costPrice == null
    || shares == null
    || !Number.isFinite(costPrice)
    || costPrice <= 0
    || !Number.isInteger(shares)
    || shares <= 0
  ) {
    return null;
  }

  const costAmount = costPrice * shares;
  const hasQuote = quote != null && Number.isFinite(quote.price) && quote.price > 0;

  if (!hasQuote) {
    return {
      costPrice,
      shares,
      costAmount,
      marketValue: null,
      profit: null,
      profitPct: null,
      todayProfit: null,
      profitDirection: null,
      todayDirection: null,
    };
  }

  const marketValue = quote.price * shares;
  const profit = (quote.price - costPrice) * shares;
  const profitPct = ((quote.price - costPrice) / costPrice) * 100;
  const todayProfit = Number.isFinite(quote.change) ? quote.change * shares : null;

  const profitDir = directionOf(profit);
  const profitDirection = profitDir !== 'flat' ? profitDir : directionOf(profitPct);

  return {
    costPrice,
    shares,
    costAmount,
    marketValue,
    profit,
    profitPct,
    todayProfit,
    profitDirection,
    todayDirection: todayProfit !== null ? directionOf(todayProfit) : null,
  };
}

/**
 * 格式化持仓成本价。
 *
 * 最低保留标的自身报价精度（股票 2 位、ETF/LOF 3 位），同时保留用户手工输入
 * 的 3～4 位摊薄成本小数（去掉多余尾零），避免把 12.3456 截成 12.35。
 */
export function formatCostPrice(
  code: string,
  costPrice: number | null | undefined,
  fallback = '--',
): string {
  if (costPrice == null || !Number.isFinite(costPrice)) return fallback;
  const minDigits = getQuotePrecision(code, costPrice);
  const fixed4 = costPrice.toFixed(4);
  const [intPart, fracPart] = fixed4.split('.');
  let trimmed = fracPart;
  while (trimmed.length > minDigits && trimmed.endsWith('0')) {
    trimmed = trimmed.slice(0, -1);
  }
  return `${intPart}.${trimmed}`;
}

/** 格式化无符号金额（保留 2 位小数并带千分位）。 */
export function formatCurrency(value: number | null | undefined, fallback = '--'): string {
  if (value == null || !Number.isFinite(value)) return fallback;
  return currencyFormatter.format(Math.abs(value) < 0.005 ? 0 : value);
}

/**
 * 格式化带符号盈亏金额（保留 2 位小数并带千分位）。
 * 符号保留在文字里，不单靠颜色区分盈亏；四舍五入为 0.00 时不带 +/-。
 */
export function formatSignedCurrency(value: number | null | undefined, fallback = '--'): string {
  if (value == null || !Number.isFinite(value)) return fallback;
  if (Math.abs(value) < 0.005) return '0.00';
  const sign = value > 0 ? '+' : '-';
  return `${sign}${currencyFormatter.format(Math.abs(value))}`;
}

/** 格式化带符号收益率（保留 2 位小数）。四舍五入为 0.00% 时不带 +/-。 */
export function formatSignedPct(pct: number | null | undefined, fallback = '--'): string {
  if (pct == null || !Number.isFinite(pct)) return fallback;
  if (Math.abs(pct) < 0.005) return '0.00%';
  const sign = pct > 0 ? '+' : '-';
  return `${sign}${Math.abs(pct).toFixed(2)}%`;
}

/** 格式化持仓股数（带千分位与「股」单位）。 */
export function formatShares(shares: number | null | undefined, fallback = '--'): string {
  if (shares == null || !Number.isFinite(shares)) return fallback;
  return `${intFormatter.format(Math.trunc(shares))}股`;
}

/**
 * 比较两个可能缺失的可排序数值（如未设置持仓时的收益/成本、或尚未拉到行情的字段），
 * 使无值行在升序与降序下都稳定排在末尾，而不是被当成 0 夹在正负值之间。
 *
 * 返回值遵守「未乘排序方向」的升序约定（调用方会在降序时乘 -1），因此根据 `order`
 * 预先给出能把缺失行推向最终列表尾部的符号。
 */
export function compareNullableMetric(
  a: number | null | undefined,
  b: number | null | undefined,
  order: 'ascend' | 'descend' = 'ascend',
): number {
  const aValid = a != null && Number.isFinite(a);
  const bValid = b != null && Number.isFinite(b);
  if (!aValid && !bValid) return 0;
  const missingAfter = order === 'ascend' ? 1 : -1;
  if (!aValid) return missingAfter;
  if (!bValid) return -missingAfter;
  return a - b;
}
