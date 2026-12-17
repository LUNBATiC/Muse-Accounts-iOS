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
        debounceTimer = setTimeout(reportLatestMessage, 350);
      }

      // Pushes only Muse's own top bar down, leaving the conversation content
      // underneath it so messages show behind the bar and status area.
      window.__museSetTopInset = function(inset) {
        const offset = Number(inset) || 0;
        let attempts = 0;

        function apply() {
          const viewportWidth = window.innerWidth || document.documentElement.clientWidth;
          const candidates = [];
          const elements = document.querySelectorAll("body *");
          for (const element of elements) {
            if (!(element instanceof HTMLElement)) continue;
            const rect = element.getBoundingClientRect();
            if (rect.height <= 0 || rect.height > 240) continue;
            if (rect.width < viewportWidth * 0.5) continue;
            const style = window.getComputedStyle(element);
            const isFixedOrSticky = style.position === "fixed" || style.position === "sticky";
            const isHeader = element.tagName === "HEADER" || element.getAttribute("role") === "banner";
            if (!isFixedOrSticky && !isHeader) continue;
            if (rect.top > 1 && !isHeader) continue;
            candidates.push(element);
          }

          for (const element of candidates) {
            if (candidates.some(other => other !== element && other.contains(element))) continue;
            element.style.transform = offset > 0 ? `translateY(${offset}px)` : "";
            element.style.webkitTransform = element.style.transform;
            element.setAttribute("data-muse-top-offset", "true");
          }

          if (candidates.length === 0 && attempts < 12) {
            attempts += 1;
            window.setTimeout(apply, 500);
          }
        }

        apply();
      };

      const observer = new MutationObserver(scheduleUpdate);
      observer.observe(document.documentElement, { childList: true, subtree: true, characterData: true });
      scheduleUpdate();
    })();
    """#
}
