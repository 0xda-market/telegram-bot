export function createTelegramHost(
  telegram = globalThis.Telegram?.WebApp,
  { recipientPicker } = {}
) {
  const host = {
    initialize() {
      telegram?.ready();
      telegram?.expand?.();
      telegram?.setHeaderColor?.("secondary_bg_color");
      telegram?.setBackgroundColor?.("secondary_bg_color");
    },
    locale() {
      return telegram?.initDataUnsafe?.user?.language_code || globalThis.navigator?.language || "en";
    },
    viewport() {
      return {
        width: globalThis.innerWidth,
        height: telegram?.viewportStableHeight || globalThis.innerHeight
      };
    },
    onViewportChanged(callback) {
      telegram?.onEvent?.("viewportChanged", callback);
      globalThis.addEventListener?.("resize", callback, { passive: true });
    },
    selectionFeedback() {
      telegram?.HapticFeedback?.selectionChanged?.();
    },
    // Telegram's own back control for a screen above the workspace. Returns the function that removes it.
    showBack(callback) {
      const back = telegram?.BackButton;
      if (!back?.show) return () => {};
      back.onClick(callback);
      back.show();
      return () => {
        back.offClick(callback);
        back.hide();
      };
    }
  };

  if (typeof telegram?.requestChat === "function" && typeof recipientPicker === "function") {
    host.pickRecipient = recipientPicker;
  }

  return host;
}
