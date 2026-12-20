import Foundation

/// Injected into Muse pages. Restores the original working capture logic from
/// 1.0.22: broad message matching with deepest-leaf selection and innerText.
enum MuseMessageObserver {
    static let script = #"""
    (() => {
      const handler = window.webkit?.messageHandlers?.latestMessage;
      if (!handler) return;

      const selectors = [
        "[data-message-author-role]",
        "[data-message-id]",
        "[data-message-content]",
        '[data-testid*="conversation-turn" i]',
        '[data-testid*="message-content" i]',
        '[class*="chat-message" i]',
        '[class*="message-content" i]',
        '[class*="message" i]'
      ];
      let lastSentText = "";
      let debounceTimer;

      function isVisible(element) {
        const rect = element.getBoundingClientRect();
        const style = window.getComputedStyle(element);
        return rect.width > 0 && rect.height > 0 && style.display !== "none" && style.visibility !== "hidden";
      }

      function textContent(element) {
        if (element.matches("input, textarea, [contenteditable='true'], [role='textbox']")) return "";
        return (element.innerText || element.textContent || "").replace(/\s+/g, " ").trim();
      }

      function findLatestMessage() {
        for (const selector of selectors) {
          const candidates = Array.from(document.querySelectorAll(selector))
            .filter(element => element instanceof HTMLElement && isVisible(element))
            .filter(element => {
              const text = textContent(element);
              return text.length > 1 && text.length <= 12000;
            });
          if (candidates.length === 0) continue;

          const leafCandidates = candidates.filter(element => !element.querySelector(selector));
          const latest = leafCandidates[leafCandidates.length - 1] || candidates[candidates.length - 1];
          const text = textContent(latest);
          if (text) return text.slice(0, 2000);
        }
        return "";
      }

      function reportLatestMessage() {
        const text = findLatestMessage();
        if (!text || text === lastSentText) return;
        lastSentText = text;
        handler.postMessage(text);
      }

      function scheduleUpdate() {
        clearTimeout(debounceTimer);
        debounceTimer = setTimeout(reportLatestMessage, 800);
      }

      // The page is laid out below the status bar by the app itself, so Muse's own
      // top bar and avatar clear the Dynamic Island without any script-side shifting.
      // Watch only the conversation area when one exists, falling back to the body.
      const observer = new MutationObserver(scheduleUpdate);
      const root = document.querySelector("main") || document.body || document.documentElement;
      observer.observe(root, { childList: true, subtree: true, characterData: true });
      scheduleUpdate();
    })();
    """#
}
