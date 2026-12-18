import { onMounted, onUnmounted } from 'vue';

/**
 * 详情面板的 Esc 关闭。
 *
 * 监听挂在 window 上而不是面板元素上：表格行点开后焦点仍在行上，元素级 keydown 得先
 * 把焦点移进面板，等于要求用户多点一次。监听只在面板挂载期间存在，关闭即摘除。
 */
export function useEscapeKey(handler: () => void) {
  function onKeydown(event: KeyboardEvent) {
    // 输入法组合过程中的 Esc 是取消候选，不是关闭面板
    if (event.key !== 'Escape' || event.isComposing || event.defaultPrevented) return;
    // 上层弹框（添加自选、导入、持仓设置、删除确认）或右键菜单打开时，
    // Esc 应只关闭浮层，不连带关掉底层的详情面板。
    if (document.querySelector('[role="dialog"], .n-modal-mask, .n-dropdown-menu')) return;
    handler();
  }

  onMounted(() => window.addEventListener('keydown', onKeydown));
  onUnmounted(() => window.removeEventListener('keydown', onKeydown));
}
