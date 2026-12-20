import Foundation

/// Injected into an account's page. Reads the newest assistant message from the page and,
/// when the page draws its chat in a way no selector can reach, from the network replies
/// the page itself received.
///
/// Both sources run in the same page, so they share one "last sent" value and one debounce:
/// a message is reported once, and the page's own markup always wins when it is readable.
enum MuseMessageObserver {
    /// The script for one account's adapter. Selectors come from `SiteAdapter`, so a site
    /// the app has never seen can be read by editing the adapter instead of the app.
    static func script(adapter: SiteAdapter) -> String {
        let messageSelectors = jsArray(adapter.messageSelectors)
        let assistantSelectors = jsArray(adapter.assistantSelectors)
        let transientWords = jsArray(adapter.transientWords)
        return #"""
        (() => {
          const handler = window.webkit && window.webkit.messageHandlers
            ? window.webkit.messageHandlers.latestMessage
            : null;
          if (!handler) return;

          const MESSAGE_SELECTORS = \#(messageSelectors);
          const ASSISTANT_SELECTORS = \#(assistantSelectors);
          const TRANSIENT_WORDS = \#(transientWords);

          let lastSentText = "";
          let debounceTimer = null;
          const net = { text: "", at: 0 };

          function isVisible(element) {
            const rect = element.getBoundingClientRect();
            const style = window.getComputedStyle(element);
            return rect.width > 0 && rect.height > 0
              && style.display !== 'none' && style.visibility !== 'hidden';
          }

          function textContent(element) {
            if (element.matches("input, textarea, [contenteditable='true'], [role='textbox']")) return "";
            return (element.innerText || element.textContent || "").replace(/\s+/g, " ").trim();
          }

          function isTransient(text) {
            if (text.length <= 1) return true;
            for (let i = 0; i < TRANSIENT_WORDS.length; i++) {
              if (TRANSIENT_WORDS[i] && text === TRANSIENT_WORDS[i]) return true;
            }
            return false;
          }

          function newestFrom(selectors) {
            for (let s = 0; s < selectors.length; s++) {
              const selector = selectors[s];
              let nodes;
              try {
                nodes = Array.from(document.querySelectorAll(selector));
              } catch (_) {
                continue;
              }
              const candidates = nodes
                .filter(element => element instanceof HTMLElement && isVisible(element))
                .filter(element => {
                  const text = textContent(element);
                  return text.length > 1 && text.length <= 12000;
                });
              if (candidates.length === 0) continue;
              const leaves = candidates.filter(element => !element.querySelector(selector));
              const latest = leaves[leaves.length - 1] || candidates[candidates.length - 1];
              const text = textContent(latest);
              if (text) return text.slice(0, 2000);
            }
            return "";
          }

          function findLatestMessage() {
            return newestFrom(ASSISTANT_SELECTORS) || newestFrom(MESSAGE_SELECTORS);
          }

          function reportLatestMessage() {
            const domText = findLatestMessage();
            // The page's own markup is authoritative; the network text only fills in when
            // the page shows no readable message at all (canvas, images, odd markup).
            const useNetwork = !domText && net.text && (Date.now() - net.at) < 15000;
            const text = domText || (useNetwork ? net.text : "");
            if (!text || text === lastSentText) return;
            if (!domText && isTransient(text)) return;
            lastSentText = text;
            handler.postMessage(text);
          }

          function scheduleUpdate() {
            clearTimeout(debounceTimer);
            debounceTimer = setTimeout(reportLatestMessage, 700);
          }

          // ---- network capture -------------------------------------------------
          // Many AI pages stream the reply into the page without leaving readable
          // markup; reading the reply as it arrives covers those pages.
          const SKIP_URL = /(analytics|gtag|doubleclick|sentry|static\/|\.js|\.css|\.png|\.jpe?g|\.svg|\.woff)/i;

          function pickPiece(value) {
            if (!value || typeof value !== 'object') return "";
            if (Array.isArray(value.choices) && value.choices[0]) {
              const choice = value.choices[0];
              if (choice.delta && typeof choice.delta.content === 'string') return choice.delta.content;
              if (choice.message && typeof choice.message.content === 'string') return choice.message.content;
              if (typeof choice.text === 'string') return choice.text;
            }
            if (value.delta && typeof value.delta.text === 'string') return value.delta.text;
            if (value.type === 'content_block_delta' && value.delta && typeof value.delta.text === 'string') {
              return value.delta.text;
            }
            if (typeof value.delta === 'string') return value.delta;
            if (typeof value.completion === 'string') return value.completion;
            if (typeof value.answer === 'string') return value.answer;
            if (typeof value.reply === 'string') return value.reply;
            if (typeof value.text === 'string' && !value.role) return value.text;
            return "";
          }

          function appendNetworkPiece(piece) {
            if (!piece) return;
            net.text = (net.text + piece).slice(-4000);
            net.at = Date.now();
            scheduleUpdate();
          }

          function readEventStream(response) {
            try {
              if (!response.body || !response.body.getReader) return;
              const reader = response.body.getReader();
              const decoder = new TextDecoder('utf-8', { fatal: false });
              let buffer = "";
              let bytes = 0;
              const pump = () => reader.read().then(({ done, value }) => {
                if (done) return;
                bytes += value.byteLength;
                if (bytes > 262144) { try { reader.cancel(); } catch (_) {} return; }
                buffer += decoder.decode(value, { stream: true });
                const lines = buffer.split(/\r?\n/);
                buffer = lines.pop() || "";
                for (let i = 0; i < lines.length; i++) {
                  const line = lines[i].trim();
                  if (line.indexOf('data:') !== 0) continue;
                  const payload = line.slice(5).trim();
                  if (!payload || payload === '[DONE]') continue;
                  try { appendNetworkPiece(pickPiece(JSON.parse(payload))); } catch (_) {}
                }
                return pump();
              }).catch(() => {});
              pump();
            } catch (_) {}
          }

          if (typeof window.fetch === 'function') {
            const originalFetch = window.fetch.bind(window);
            window.fetch = function (input, init) {
              const promise = originalFetch(input, init);
              try {
                const url = typeof input === 'string' ? input : (input && input.url) || "";
                const method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                if (!url || method !== 'POST' || SKIP_URL.test(url)) return promise;
                promise.then(response => {
                  try {
                    if (!response || !response.clone) return;
                    const type = (response.headers.get('content-type') || '').toLowerCase();
                    const isStream = type.indexOf('event-stream') >= 0
                      || type.indexOf('ndjson') >= 0
                      || type.indexOf('stream') >= 0;
                    const isJSON = type.indexOf('json') >= 0;
                    if (!isStream && !isJSON) return;
                    const copy = response.clone();
                    if (isStream) {
                      readEventStream(copy);
                    } else {
                      copy.text().then(raw => {
                        try {
                          const slice = (raw || '').slice(0, 200000).trim();
                          if (slice) appendNetworkPiece(pickPiece(JSON.parse(slice)));
                        } catch (_) {}
                      }).catch(() => {});
                    }
                  } catch (_) {}
                }).catch(() => {});
              } catch (_) {}
              return promise;
            };
          }

          if (typeof window.EventSource === 'function') {
            const OriginalEventSource = window.EventSource;
            const PatchedEventSource = function (url, config) {
              const source = new OriginalEventSource(url, config);
              try {
                source.addEventListener('message', event => {
                  const raw = String((event && event.data) || '').trim();
                  if (!raw || raw === '[DONE]') return;
                  try { appendNetworkPiece(pickPiece(JSON.parse(raw))); } catch (_) {}
                });
              } catch (_) {}
              return source;
            };
            PatchedEventSource.prototype = OriginalEventSource.prototype;
            window.EventSource = PatchedEventSource;
          }

          // ---- observe the page ------------------------------------------------
          const observer = new MutationObserver(scheduleUpdate);
          const root = document.querySelector("main") || document.body || document.documentElement;
          observer.observe(root, { childList: true, subtree: true, characterData: true });
          scheduleUpdate();
        })();
        """#
    }

    /// A JavaScript array literal for the given strings, safe inside the injected script.
    private static func jsArray(_ items: [String]) -> String {
        let encoded = items.compactMap { item -> String? in
            guard let data = try? JSONEncoder().encode(item),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return text
        }
        return "[" + encoded.joined(separator: ",") + "]"
    }
}
