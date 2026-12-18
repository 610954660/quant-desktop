<script setup lang="ts">
// 个股持仓设置弹框（成本价 + 持仓数）。
//
// 入口有两处：自选表右键菜单「设置持仓信息」、个股信息栏里的持仓收益条点击。
// 两个输入采用纯文本 NInput + utils/position 的 parsePositionInputs 校验，避免
// NInputNumber 在未失焦时直接按回车提交旧值、或限制 3～4 位摊薄成本小数。
import { computed, nextTick, ref, watch } from 'vue';
import { NButton, NCard, NInput, NModal, useMessage } from 'naive-ui';
import type { InputInst } from 'naive-ui';
import { CircleAlert } from '@lucide/vue';
import type { WatchItem } from '@/types';
import { useWatchlistStore } from '@/stores/watchlist';
import { useQuoteStore } from '@/stores/quote';
import { cnCategory, formatCode, formatPrice, getQuotePrecision } from '@/utils/format';
import {
  calculatePositionMetrics,
  formatCostPrice,
  formatCurrency,
  formatSignedCurrency,
  formatSignedPct,
  hasPosition,
  parsePositionInputs,
  type PnLDirection,
} from '@/utils/position';
import MarketTag from './MarketTag.vue';

const props = defineProps<{
  /** 正在设置持仓的自选；null 表示关闭 */
  item: WatchItem | null;
}>();

const emit = defineEmits<{
  (e: 'close'): void;
}>();

const watchlist = useWatchlistStore();
const quoteStore = useQuoteStore();
const message = useMessage();

const costInput = ref('');
const sharesInput = ref('');
const saving = ref(false);
const errorMsg = ref('');
const errorField = ref<'cost' | 'shares' | 'both' | null>(null);

const costInputRef = ref<InputInst | null>(null);
const sharesInputRef = ref<InputInst | null>(null);

const quote = computed(() =>
  props.item ? quoteStore.getQuote(props.item.code, props.item.market) : undefined,
);

const existingPosition = computed(() => hasPosition(props.item));

const currentPriceText = computed(() => {
  const q = quote.value;
  if (!q || !props.item || q.price <= 0) return null;
  return formatPrice(q.price, '--', getQuotePrecision(props.item.code, q.price));
});

/** 输入合法时实时预览持仓成本、市值与预估盈亏，方便核对小数点与位数。 */
const preview = computed(() => {
  const parsed = parsePositionInputs(costInput.value, sharesInput.value, false);
  if (!parsed.ok || parsed.costPrice === null || parsed.shares === null) return null;
  return calculatePositionMetrics(parsed.costPrice, parsed.shares, quote.value);
});

function pnlClass(dir: PnLDirection | null): string {
  if (dir === 'up') return 'is-up';
  if (dir === 'down') return 'is-down';
  return 'is-flat';
}

/**
 * 仅在打开弹框或切换标的时初始化表单，避免后台刷新 watchlist 快照时覆盖正在输入的内容。
 */
watch(
  () => props.item,
  async (next, prev) => {
    if (!next) return;
    if (prev && prev.id === next.id) return;
    costInput.value = next.cost_price != null ? formatCostPrice(next.code, next.cost_price, '') : '';
    sharesInput.value = next.shares != null ? String(next.shares) : '';
    errorMsg.value = '';
    errorField.value = null;
    saving.value = false;
    await nextTick();
    costInputRef.value?.focus();
    costInputRef.value?.select();
  },
  { immediate: true },
);

watch([costInput, sharesInput], () => {
  if (errorMsg.value) {
    errorMsg.value = '';
    errorField.value = null;
  }
});

function close() {
  if (saving.value) return;
  emit('close');
}

function fillCurrentPrice() {
  if (!currentPriceText.value || currentPriceText.value === '--') return;
  costInput.value = currentPriceText.value;
  void nextTick(() => {
    sharesInputRef.value?.focus();
    sharesInputRef.value?.select();
  });
}

function onCostEnter() {
  if (sharesInput.value.trim()) {
    void handleSave();
  } else {
    sharesInputRef.value?.focus();
  }
}

async function handleSave() {
  const target = props.item;
  if (!target || saving.value) return;

  const parsed = parsePositionInputs(costInput.value, sharesInput.value, existingPosition.value);
  if (!parsed.ok) {
    errorMsg.value = parsed.message;
    errorField.value = parsed.field;
    if (parsed.field === 'shares') {
      sharesInputRef.value?.focus();
    } else {
      costInputRef.value?.focus();
    }
    return;
  }

  saving.value = true;
  errorMsg.value = '';
  errorField.value = null;
  try {
    await watchlist.setPosition(target.id, parsed.costPrice, parsed.shares);
    message.success(
      parsed.costPrice === null
        ? `已清除「${target.name}」持仓信息`
        : `已保存「${target.name}」持仓信息`,
    );
    emit('close');
  } catch (e) {
    errorMsg.value = `保存失败: ${e}`;
    errorField.value = 'both';
  } finally {
    saving.value = false;
  }
}

async function handleClear() {
  const target = props.item;
  if (!target || saving.value) return;

  saving.value = true;
  errorMsg.value = '';
  errorField.value = null;
  try {
    await watchlist.setPosition(target.id, null, null);
    message.success(`已清除「${target.name}」持仓信息`);
    emit('close');
  } catch (e) {
    errorMsg.value = `清除失败: ${e}`;
    errorField.value = 'both';
  } finally {
    saving.value = false;
  }
}
</script>

<template>
  <NModal
    :show="item !== null"
    :auto-focus="false"
    :mask-closable="!saving"
    :close-on-esc="!saving"
    @update:show="(v: boolean) => { if (!v) close(); }"
  >
    <NCard
      v-if="item"
      title="设置持仓信息"
      role="dialog"
      aria-modal="true"
      style="width: 400px; max-width: calc(100vw - 48px);"
      :closable="!saving"
      :bordered="false"
      @close="close"
    >
      <div class="position-body">
        <div class="stock-banner">
          <div class="stock-identity">
            <MarketTag :code="item.code" :category="cnCategory(item.code)" />
            <span class="stock-name">{{ item.name }}</span>
            <span class="stock-code tabular-nums">{{ formatCode(item.code) }}</span>
          </div>
          <button
            v-if="currentPriceText"
            type="button"
            class="quote-price-btn tabular-nums"
            title="点击将当前最新价填入成本价"
            @click="fillCurrentPrice"
          >
            现价 {{ currentPriceText }}
          </button>
        </div>

        <div class="form-grid">
          <label class="field">
            <span class="field-label">成本价</span>
            <NInput
              ref="costInputRef"
              v-model:value="costInput"
              inputmode="decimal"
              placeholder="输入持仓成本价"
              clearable
              size="medium"
              :disabled="saving"
              :status="errorField === 'cost' || errorField === 'both' ? 'error' : undefined"
              @keydown.enter.prevent="onCostEnter"
            >
              <template #suffix>
                <span class="unit-suffix">元</span>
              </template>
            </NInput>
          </label>

          <label class="field">
            <span class="field-label">持仓数</span>
            <NInput
              ref="sharesInputRef"
              v-model:value="sharesInput"
              inputmode="numeric"
              placeholder="输入持仓股数"
              clearable
              size="medium"
              :disabled="saving"
              :status="errorField === 'shares' || errorField === 'both' ? 'error' : undefined"
              @keydown.enter.prevent="handleSave"
            >
              <template #suffix>
                <span class="unit-suffix">股</span>
              </template>
            </NInput>
          </label>
        </div>

        <p v-if="errorMsg" class="form-error" role="alert">
          <CircleAlert :size="14" class="error-icon" aria-hidden="true" />
          <span>{{ errorMsg }}</span>
        </p>

        <div v-if="preview" class="preview-card">
          <div class="preview-item">
            <span class="preview-label">持仓成本</span>
            <span class="preview-value tabular-nums">{{ formatCurrency(preview.costAmount) }}</span>
          </div>
          <div class="preview-item">
            <span class="preview-label">持仓市值</span>
            <span class="preview-value tabular-nums">{{ formatCurrency(preview.marketValue) }}</span>
          </div>
          <div class="preview-item">
            <span class="preview-label">预估盈亏</span>
            <span
              class="preview-value tabular-nums"
              :class="pnlClass(preview.profitDirection)"
            >
              <template v-if="preview.profit !== null">
                {{ formatSignedCurrency(preview.profit) }}
                <span v-if="preview.profitPct !== null" class="preview-pct">
                  ({{ formatSignedPct(preview.profitPct) }})
                </span>
              </template>
              <template v-else>--</template>
            </span>
          </div>
        </div>
      </div>

      <template #footer>
        <div class="footer-actions" :class="{ 'has-clear': existingPosition }">
          <button
            v-if="existingPosition"
            type="button"
            class="clear-btn"
            :disabled="saving"
            @click="handleClear"
          >
            清除持仓
          </button>
          <div class="footer-right">
            <button
              type="button"
              class="btn btn-ghost"
              :disabled="saving"
              @click="close"
            >
              取消
            </button>
            <NButton
              type="primary"
              size="small"
              :loading="saving"
              @click="handleSave"
            >
              保存
            </NButton>
          </div>
        </div>
      </template>
    </NCard>
  </NModal>
</template>

<style scoped>
.position-body {
  display: flex;
  flex-direction: column;
  gap: var(--space-3);
}

.stock-banner {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: var(--space-2);
  padding: var(--space-2) var(--space-3);
  border: 1px solid var(--color-border-0);
  border-radius: var(--radius-md);
  background: var(--color-surface-2);
}

.stock-identity {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
}

.stock-name {
  font-size: var(--text-md);
  font-weight: var(--font-weight-semibold);
  color: var(--color-text-primary);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.stock-code {
  flex-shrink: 0;
  font-size: var(--text-xs);
  font-family: var(--font-mono);
  color: var(--color-text-tertiary);
}

.quote-price-btn {
  flex-shrink: 0;
  padding: 2px 6px;
  border: 1px solid transparent;
  border-radius: var(--radius-sm);
  background: transparent;
  color: var(--color-accent);
  font-family: var(--font-mono);
  font-size: var(--text-xs);
  cursor: pointer;
  transition: background var(--transition-fast), border-color var(--transition-fast);
}
.quote-price-btn:hover {
  background: var(--color-accent-dim);
  border-color: var(--color-accent);
}
.quote-price-btn:focus-visible {
  outline: 2px solid var(--color-accent);
  outline-offset: 1px;
}

.form-grid {
  display: flex;
  flex-direction: column;
  gap: var(--space-3);
}

.field {
  display: flex;
  flex-direction: column;
  gap: var(--space-1);
}

.field-label {
  font-size: var(--text-sm);
  font-weight: var(--font-weight-medium);
  color: var(--color-text-secondary);
}

.unit-suffix {
  font-size: var(--text-xs);
  color: var(--color-text-tertiary);
}

.form-error {
  display: flex;
  align-items: center;
  gap: 6px;
  margin: 0;
  font-size: var(--text-xs);
  color: var(--color-error);
}
.error-icon {
  flex-shrink: 0;
}

.preview-card {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: var(--space-2);
  padding: var(--space-2) var(--space-3);
  border: 1px solid var(--color-border-0);
  border-radius: var(--radius-md);
  background: var(--color-surface-1);
}

.preview-item {
  display: flex;
  flex-direction: column;
  gap: 2px;
  min-width: 0;
}

.preview-label {
  font-size: var(--text-xs);
  color: var(--color-text-tertiary);
}

.preview-value {
  font-size: var(--text-sm);
  font-family: var(--font-mono);
  font-weight: var(--font-weight-medium);
  color: var(--color-text-primary);
  word-break: break-word;
}
.preview-value.is-up { color: var(--color-up); }
.preview-value.is-down { color: var(--color-down); }
.preview-value.is-flat { color: var(--color-text-secondary); }

.preview-pct {
  display: inline-block;
  font-size: var(--text-xs);
}

.footer-actions {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: var(--space-2);
}
.footer-actions.has-clear {
  justify-content: space-between;
}

.footer-right {
  display: flex;
  align-items: center;
  gap: var(--space-2);
}

.clear-btn {
  padding: 2px 6px;
  border: none;
  border-radius: var(--radius-sm);
  background: transparent;
  color: var(--color-error);
  font-family: var(--font-sans);
  font-size: var(--text-sm);
  cursor: pointer;
  transition: background var(--transition-fast);
}
.clear-btn:hover:not(:disabled) {
  background: var(--color-error-bg);
}
.clear-btn:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}
.clear-btn:focus-visible {
  outline: 2px solid var(--color-error);
  outline-offset: 2px;
}

.footer-actions :deep(.n-button) {
  font-size: var(--text-sm);
}
</style>
