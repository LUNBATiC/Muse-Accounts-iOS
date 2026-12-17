import Foundation

/// Injected into every Muse frame. Reports the newest visible message text so the
/// account list can show a live preview while the account page is open, including
/// pages rendered in iframes or shadow roots with generated class names.
enum MuseMessageObserver {
    static let script = #"""
    (() => {
      const handler = window.webkit?.messageHandlers?.latestMessage;
      if (!handler) return;

      const chromeSelector = [
        "script", "style", "noscript", "template",
        "button", "input", "textarea", "select", "svg", "nav", "footer", "aside",
        '[role="button"]', '[role="textbox"]', '[role="navigation"]',
        '[role="banner"]', '[role="complementary"]', '[role="menu"]',
        '[aria-hidden="true"]', '[contenteditable="true"]', '[contenteditable=""]',
        '[class*="timestamp" i]', '[class*="avatar" i]', '[class*="toolbar" i]',
        '[class*="action" i]', '[class*="reaction" i]', '[class*="sidebar" i]',
        '[class*="placeholder" i]', '[class*="typing" i]', '[class*="thinking" i]',
        '[class*="disclaimer" i]', '[class*="loading" i]', '[class*="skeleton" i]'
      ].join(",");

      const messageSelector = [
        "[data-message-author-role]",
        "[data-message-id]",
        "[data-message-content]",
        '[data-testid*="conversation-turn" i]',
        '[data-testid*="message" i]',
        '[class*="chat-message" i]',
        '[class*="message-bubble" i]',
        '[class*="message-content" i]',
        '[class*="message-row" i]',
        '[class*="message" i]',
        '[role="article"]'
      ].join(",");

      const wrapperClassPattern = /(list|container|wrapper|layout|panel|input|composer|editor|form|banner|empty|skeleton|loading|scroll|sidebar|toolbar|header|footer|messages\b)/i;

      let lastSentText = "";
      let updateTimer = null;
      let pendingUpdate = false;
      const observedRoots = new WeakSet();

      function isVisible(element) {
        if (!element || !element.isConnected) return false;
        if (element.checkVisibility && !element.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) {
          return false;
        }
        const rect = element.getBoundingClientRect();
        if (rect.width <= 0 || rect.height <= 0) return false;
        const style = window.getComputedStyle(element);
        return style.display !== "none" && style.visibility !== "hidden" && style.opacity !== "0";
      }

      // Walks up through shadow hosts too, so UI chrome is skipped in shadow DOM as well.
      function closestChrome(element) {
        let current = element;
        while (current) {
          if (current.nodeType === 1 && current.matches && current.matches(chromeSelector)) return current;
          if (current.parentElement) {
            current = current.parentElement;
          } else {
            const root = current.getRootNode ? current.getRootNode() : null;
            if (root && root.host) current = root.host;
            else break;
          }
        }
        return null;
      }

      function collectScopes() {
        const scopes = [];
        const seenRoots = new Set();

        function visit(root, offsetTop) {
          if (!root || seenRoots.has(root)) return;
          seenRoots.add(root);
          scopes.push({ root, offsetTop });

          const elements = root.querySelectorAll ? root.querySelectorAll("*") : [];
          for (const element of elements) {
            if (element.shadowRoot) visit(element.shadowRoot, offsetTop);
            if (element.tagName === "IFRAME") {
              try {
                const doc = element.contentDocument;
                if (doc) {
                  const rect = element.getBoundingClientRect();
                  visit(doc, offsetTop + rect.top);
                }
              } catch (error) {}
            }
          }
        }

        visit(document, 0);
        return scopes;
      }

      function observeScope(scope) {
        const root = scope.root;
        if (!root || observedRoots.has(root)) return;
        const target = root.body || root.documentElement || root;
        if (!target) return;
        observedRoots.add(root);
        const observer = new MutationObserver(scheduleUpdate);
        observer.observe(target, { childList: true, subtree: true, characterData: true });
      }

      // Messages sit above the composer; anything below its top edge is toolbar chrome.
      function composerLimit(scopes) {
        let limit = -Infinity;
        for (const scope of scopes) {
          if (!scope.root.querySelectorAll) continue;
          const composers = scope.root.querySelectorAll(
            'textarea, input[type="text"], [contenteditable="true"], [contenteditable=""], [role="textbox"]'
          );
          for (const composer of composers) {
            if (!isVisible(composer)) continue;
            const rect = composer.getBoundingClientRect();
            if (rect.height <= 0) continue;
            const top = rect.top + scope.offsetTop;
            if (top > limit) limit = top;
          }
        }
        return limit === -Infinity ? Infinity : limit;
      }

      function elementText(element, limit = 4000) {
        if (!element) return "";
        const parts = [];
        let total = 0;

        function visit(root) {
          if (!root || total >= limit) return;
          const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          let node;
          while ((node = walker.nextNode())) {
            if (total >= limit) break;
            const parent = node.parentElement;
            if (!parent || parent.closest(chromeSelector) || !isVisible(parent)) continue;
            const value = node.nodeValue;
            if (!value || !value.trim()) continue;
            const trimmed = value.trim();
            parts.push(trimmed);
            total += trimmed.length + 1;
          }
          const elements = root.querySelectorAll ? root.querySelectorAll("*") : [];
          for (const child of elements) {
            if (total >= limit) break;
            if (child.shadowRoot) visit(child.shadowRoot);
            if (child.tagName === "IFRAME") {
              try {
                const doc = child.contentDocument;
                if (doc) visit(doc);
              } catch (error) {}
            }
          }
        }

        visit(element);
        return parts.join(" ").replace(/\s+/g, " ").trim();
      }

      function looksLikeWrapper(element) {
        const className = typeof element.className === "string" ? element.className : "";
        return wrapperClassPattern.test(className);
      }

      function isNoise(text) {
        const trimmed = text.trim();
        if (!trimmed || trimmed === "..." || trimmed === "…" || /^[.。·•\s]+$/.test(trimmed)) return true;
        if (/^\d{1,2}:\d{2}(\s?(AM|PM))?$/i.test(trimmed)) return true;
        if (/^\d{1,2}[月\/.-]\d{1,2}[日\/.-]?(\s*\d{1,2}:\d{2})?$/.test(trimmed)) return true;
        if (/^(今天|昨天|前天)\s*\d{1,2}:\d{2}$/.test(trimmed)) return true;
        if (/^(thinking|thinking…|muse is thinking|正在思考|思考中)[.…\s]*$/i.test(trimmed)) return true;
        return false;
      }

      // Messages the site marks up with recognizable message attributes or class names.
      function structuredCandidates(scopes) {
        const found = new Map();
        for (const scope of scopes) {
          if (!scope.root.querySelectorAll) continue;
          for (const selector of messageSelector.split(",")) {
            let elements;
            try {
              elements = scope.root.querySelectorAll(selector);
            } catch (error) {
              continue;
            }
            for (const element of elements) {
              if (!element || typeof element.getBoundingClientRect !== "function") continue;
              if (found.has(element)) continue;
              if (!isVisible(element)) continue;
              if (closestChrome(element)) continue;
              if (looksLikeWrapper(element)) continue;
              if (element.querySelector("input, textarea, [contenteditable]")) continue;
              const rect = element.getBoundingClientRect();
              if (rect.height <= 0) continue;
              found.set(element, {
                element,
                bottom: rect.bottom + scope.offsetTop,
                text: elementText(element)
              });
            }
          }
        }

        const all = Array.from(found.values());
        return all.filter(candidate => !all.some(other =>
          other !== candidate && candidate.element.contains(other.element)
        ));
      }

      // Fallback for generated class names: the lowest visible block of text above
      // the composer, found by position regardless of the site's markup.
      function blockCandidates(scopes, limit) {
        const blocks = new Map();

        for (const scope of scopes) {
          const walker = document.createTreeWalker(scope.root, NodeFilter.SHOW_TEXT);
          let node;
          while ((node = walker.nextNode())) {
            const value = node.nodeValue;
            if (!value || !value.trim()) continue;
            const parent = node.parentElement;
            if (!parent || closestChrome(parent)) continue;

            let block = parent;
            while (block && block !== scope.root && block !== document.body) {
              if (block.tagName === "BODY") break;
              const display = window.getComputedStyle(block).display;
              if (!display.startsWith("inline") && display !== "contents") break;
              block = block.parentElement;
            }
            if (!block || block === scope.root || block === document.body) block = parent;
            if (!block || block === document.body || block.tagName === "BODY") continue;
            if (closestChrome(block)) continue;

            const rect = block.getBoundingClientRect();
            if (rect.height <= 0) continue;
            const bottom = rect.bottom + scope.offsetTop;
            if (bottom > limit + 2) continue;

            const existing = blocks.get(block);
            if (existing) {
              existing.parts.push(value.trim());
              existing.bottom = Math.max(existing.bottom, bottom);
            } else {
              blocks.set(block, { element: block, bottom, parts: [value.trim()] });
            }
          }
        }

        return Array.from(blocks.values())
          .map(item => ({
            element: item.element,
            bottom: item.bottom,
            text: item.parts.join(" ").replace(/\s+/g, " ").trim()
          }))
          .filter(candidate => candidate.text.length > 1 && !isNoise(candidate.text));
      }

      function latestMessageCandidate(scopes) {
        const limit = composerLimit(scopes);
        const combined = structuredCandidates(scopes)
          .concat(blockCandidates(scopes, limit))
          .sort((first, second) => first.bottom - second.bottom);

        const seen = new Set();
        const positioned = [];
        for (const candidate of combined) {
          if (!candidate.text || candidate.text.length <= 1) continue;
          if (candidate.bottom > limit + 2) continue;
          if (seen.has(candidate.text)) continue;
          seen.add(candidate.text);
          positioned.push(candidate);
        }
        return positioned.length > 0 ? positioned[positioned.length - 1].text : "";
      }

      function reportLatestMessage() {
        const scopes = collectScopes();
        scopes.forEach(observeScope);
        const latest = latestMessageCandidate(scopes);
        if (!latest) return;

        const text = latest.slice(0, 2000);
        if (!text || text === lastSentText) return;
        lastSentText = text;
        handler.postMessage(text);
      }

      function scheduleUpdate() {
        pendingUpdate = true;
        if (updateTimer) return;
        updateTimer = setTimeout(() => {
          updateTimer = null;
          const shouldRun = pendingUpdate;
          pendingUpdate = false;
          if (shouldRun) reportLatestMessage();
        }, 350);
      }

      const observer = new MutationObserver(scheduleUpdate);
      if (document.body) {
        observer.observe(document.body, { childList: true, subtree: true, characterData: true });
      }
      window.addEventListener("popstate", scheduleUpdate);
      window.setInterval(reportLatestMessage, 2000);
      scheduleUpdate();
    })();
    """#
}
