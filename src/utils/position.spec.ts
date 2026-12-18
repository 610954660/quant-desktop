import { describe, expect, it } from 'vitest';
import {
  calculatePositionMetrics,
  compareNullableMetric,
  directionOf,
  formatCostPrice,
  formatCurrency,
  formatShares,
  formatSignedCurrency,
  formatSignedPct,
  hasPosition,
  parsePositionInputs,
} from './position';

describe('hasPosition', () => {
  it('只有正成本价与正整数股数成对存在时视为有效持仓', () => {
    expect(hasPosition({ cost_price: 12.5, shares: 100 })).toBe(true);
    expect(hasPosition({ cost_price: null, shares: null })).toBe(false);
    expect(hasPosition({ cost_price: 12.5, shares: null })).toBe(false);
    expect(hasPosition({ cost_price: null, shares: 100 })).toBe(false);
    expect(hasPosition({ cost_price: 0, shares: 100 })).toBe(false);
    expect(hasPosition({ cost_price: -1, shares: 100 })).toBe(false);
    expect(hasPosition({ cost_price: 12.5, shares: 0 })).toBe(false);
    expect(hasPosition({ cost_price: 12.5, shares: 10.5 })).toBe(false);
    expect(hasPosition(null)).toBe(false);
  });
});

describe('parsePositionInputs', () => {
  it('正常解析正数成本价与正整数股数，并忽略首尾空格与千分位逗号', () => {
    expect(parsePositionInputs(' 1,250.345 ', ' 1,000 ', false)).toEqual({
      ok: true,
      costPrice: 1250.345,
      shares: 1000,
    });
    expect(parsePositionInputs('0.725', '5000', false)).toEqual({
      ok: true,
      costPrice: 0.725,
      shares: 5000,
    });
  });

  it('已有持仓时两栏都留空视为清除持仓；原本无持仓时报错', () => {
    expect(parsePositionInputs('', '', true)).toEqual({
      ok: true,
      costPrice: null,
      shares: null,
    });
    expect(parsePositionInputs('   ', '', false)).toMatchObject({
      ok: false,
      field: 'both',
    });
  });

  it('缺任一栏或输入非法数值时返回对应字段错误', () => {
    expect(parsePositionInputs('', '100', false)).toMatchObject({ ok: false, field: 'cost' });
    expect(parsePositionInputs('10.5', '', false)).toMatchObject({ ok: false, field: 'shares' });
    expect(parsePositionInputs('0', '100', false)).toMatchObject({ ok: false, field: 'cost' });
    expect(parsePositionInputs('-5', '100', false)).toMatchObject({ ok: false, field: 'cost' });
    expect(parsePositionInputs('1e5', '100', false)).toMatchObject({ ok: false, field: 'cost' });
    expect(parsePositionInputs('abc', '100', false)).toMatchObject({ ok: false, field: 'cost' });
    expect(parsePositionInputs('10.5', '0', false)).toMatchObject({ ok: false, field: 'shares' });
    expect(parsePositionInputs('10.5', '100.5', false)).toMatchObject({ ok: false, field: 'shares' });
    expect(parsePositionInputs('10.5', '-100', false)).toMatchObject({ ok: false, field: 'shares' });
  });
});

describe('calculatePositionMetrics', () => {
  it('按最新价与今日涨跌额计算市值、浮动盈亏、收益率与当日盈亏', () => {
    const m = calculatePositionMetrics(10, 500, { price: 11.5, change: 0.5 });
    expect(m).not.toBeNull();
    expect(m!.costAmount).toBeCloseTo(5000, 6);
    expect(m!.marketValue).toBeCloseTo(5750, 6);
    expect(m!.profit).toBeCloseTo(750, 6);
    expect(m!.profitPct).toBeCloseTo(15, 6);
    expect(m!.todayProfit).toBeCloseTo(250, 6);
    expect(m!.profitDirection).toBe('up');
    expect(m!.todayDirection).toBe('up');
  });

  it('亏损场景方向为 down，持平场景方向为 flat', () => {
    const loss = calculatePositionMetrics(10, 200, { price: 9.2, change: -0.3 });
    expect(loss!.profit).toBeCloseTo(-160, 6);
    expect(loss!.profitPct).toBeCloseTo(-8, 6);
    expect(loss!.todayProfit).toBeCloseTo(-60, 6);
    expect(loss!.profitDirection).toBe('down');
    expect(loss!.todayDirection).toBe('down');

    const flat = calculatePositionMetrics(10, 200, { price: 10, change: 0 });
    expect(flat!.profit).toBe(0);
    expect(flat!.profitDirection).toBe('flat');
    expect(flat!.todayDirection).toBe('flat');
  });

  it('行情缺失或最新价无效时仍保留持仓成本，盈亏相关字段为 null', () => {
    const noQuote = calculatePositionMetrics(12.5, 400, null);
    expect(noQuote).toEqual({
      costPrice: 12.5,
      shares: 400,
      costAmount: 5000,
      marketValue: null,
      profit: null,
      profitPct: null,
      todayProfit: null,
      profitDirection: null,
      todayDirection: null,
    });

    const zeroPrice = calculatePositionMetrics(12.5, 400, { price: 0, change: 0 });
    expect(zeroPrice!.marketValue).toBeNull();
    expect(zeroPrice!.profit).toBeNull();
  });

  it('未设置持仓或参数非法时返回 null', () => {
    expect(calculatePositionMetrics(null, null, { price: 10, change: 0 })).toBeNull();
    expect(calculatePositionMetrics(0, 100, { price: 10, change: 0 })).toBeNull();
    expect(calculatePositionMetrics(10, 0, { price: 10, change: 0 })).toBeNull();
  });
});

describe('格式化工具', () => {
  it('formatCostPrice 最低保留标的精度，同时保留最多 4 位有效小数', () => {
    expect(formatCostPrice('sh600519', 1250)).toBe('1250.00');
    expect(formatCostPrice('sh600519', 1250.5)).toBe('1250.50');
    expect(formatCostPrice('sh600519', 1250.345)).toBe('1250.345');
    expect(formatCostPrice('sh600519', 1250.3456)).toBe('1250.3456');
    expect(formatCostPrice('sh588760', 0.72)).toBe('0.720');
    expect(formatCostPrice('sh588760', 0.7254)).toBe('0.7254');
    expect(formatCostPrice('sh600519', null)).toBe('--');
  });

  it('formatSignedCurrency / formatSignedPct 保留正负号且避免 -0.00', () => {
    expect(formatSignedCurrency(1234.5)).toBe('+1,234.50');
    expect(formatSignedCurrency(-567.89)).toBe('-567.89');
    expect(formatSignedCurrency(0)).toBe('0.00');
    expect(formatSignedCurrency(-0.001)).toBe('0.00');
    expect(formatSignedCurrency(0.001)).toBe('0.00');
    expect(formatSignedCurrency(null)).toBe('--');

    expect(formatSignedPct(10.4)).toBe('+10.40%');
    expect(formatSignedPct(-2.346)).toBe('-2.35%');
    expect(formatSignedPct(-0.001)).toBe('0.00%');
    expect(formatSignedPct(0)).toBe('0.00%');
    expect(formatSignedPct(undefined)).toBe('--');

    expect(directionOf(-0.001)).toBe('flat');
    expect(directionOf(0.004)).toBe('flat');
    expect(directionOf(0.005)).toBe('up');
    expect(directionOf(-0.005)).toBe('down');
  });

  it('formatCurrency 与 formatShares 正确加千分位', () => {
    expect(formatCurrency(251424)).toBe('251,424.00');
    expect(formatCurrency(-0.001)).toBe('0.00');
    expect(formatShares(1000)).toBe('1,000股');
    expect(formatShares(200)).toBe('200股');
    expect(formatShares(null)).toBe('--');
  });
});

describe('compareNullableMetric', () => {
  it('升序与降序下都将缺失值排在末尾，不被当成 0 夹在正负收益之间', () => {
    const rows: Array<{ name: string; val: number | null }> = [
      { name: '空A', val: null },
      { name: '亏', val: -300 },
      { name: '盈', val: 500 },
      { name: '平', val: 0 },
      { name: '空B', val: null },
    ];

    const asc = [...rows]
      .sort((a, b) => compareNullableMetric(a.val, b.val, 'ascend'))
      .map((r) => r.name);
    expect(asc).toEqual(['亏', '平', '盈', '空A', '空B']);

    // 模拟 naive-ui 与 displayedItems：降序时将比较器结果乘 -1
    const desc = [...rows]
      .sort((a, b) => compareNullableMetric(a.val, b.val, 'descend') * -1)
      .map((r) => r.name);
    expect(desc).toEqual(['盈', '平', '亏', '空A', '空B']);
  });
});
