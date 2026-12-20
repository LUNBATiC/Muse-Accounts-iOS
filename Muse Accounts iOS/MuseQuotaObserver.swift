import Foundation

/// 注入到账号页面，从页面文字里读出额度／用量那一行，卡片上就能直接看到还剩多少。
///
/// Muse 的「设置 → 通用 → 使用情况」和各家的用量页都只是一段文字，没有统一的选择器，
/// 所以这里按关键词找：整行既有关键词又有数字、且长度像一行标签时才回传，
/// 聊天正文（长句、带句号）不会被误当成额度。
enum MuseQuotaObserver {
    static func script() -> String {
        let keywords = jsArray([
            "已使用", "已用", "剩余", "额度", "配额", "用量", "使用情况", "使用量",
            "本月", "重置", "套餐", "积分",
            "usage", "used", "remaining", "quota", "credits", "resets", "limit"
        ])
        return #"""
        (() => {
          const handler = window.webkit && window.webkit.messageHandlers
            ? window.webkit.messageHandlers.quotaInfo
            : null;
          if (!handler || !document.body) return;

          const KEYWORDS = \#(keywords);
          const UNIT = /(%|\/|小时|分钟|次|条|天|积分|点|h\b|hr|m\b|min|hour|minute|message|credit|token)/i;
          const BAD_END = /[。！？?!，,；;]$/;
          let lastSent = "";
          let timer = null;
          let lastRun = 0;

          function normalize(text) {
            return (text || "").replace(/\s+/g, " ").trim();
          }

          function hasKeyword(line) {
            const lower = line.toLowerCase();
            for (let i = 0; i < KEYWORDS.length; i++) {
              if (lower.indexOf(KEYWORDS[i].toLowerCase()) >= 0) return true;
            }
            return false;
          }

          function looksLikeLabel(line) {
            if (!line || line.length < 3 || line.length > 40) return false;
            if (!/[0-9]/.test(line)) return false;
            if (!hasKeyword(line)) return false;
            if (!UNIT.test(line)) return false;
            if (BAD_END.test(line)) return false;
            return true;
          }

          function readQuota() {
            const raw = document.body.innerText || "";
            if (!raw) return "";
            const lines = raw.split(/\r?\n/);
            const limit = Math.min(lines.length, 4000);
            for (let i = 0; i < limit; i++) {
              const line = normalize(lines[i]);
              if (!line) continue;
              if (looksLikeLabel(line)) return line;
              // 「已使用」这样的标签自己不含数字，数字在下一行（常见于大号百分比）。
              if (line.length <= 12 && hasKeyword(line) && !/[0-9]/.test(line)) {
                const next = normalize(lines[i + 1] || "");
                if (next && next.length <= 10 && /[0-9]/.test(next)) {
                  const merged = line + " " + next;
                  if (merged.length <= 40) return merged;
                }
              }
            }
            return "";
          }

          function report() {
            lastRun = Date.now();
            const text = readQuota();
            if (!text || text === lastSent) return;
            lastSent = text;
            handler.postMessage(text);
          }

          function schedule() {
            clearTimeout(timer);
            // 页面文字一直在变，最多每 5 秒看一次，避免白耗电。
            const wait = Math.max(400, 5000 - (Date.now() - lastRun));
            timer = setTimeout(report, wait);
          }

          const observer = new MutationObserver(schedule);
          const root = document.querySelector("main") || document.body;
          observer.observe(root, { childList: true, subtree: true, characterData: true });
          document.addEventListener("visibilitychange", () => {
            if (!document.hidden) schedule();
          });
          setTimeout(report, 1200);
        })();
        """#
    }

    /// 一个 JavaScript 字符串数组，安全地放进注入脚本里。
    private static func jsArray(_ items: [String]) -> String {
        let encoded = items.compactMap { item -> String? in
            guard let data = try? JSONEncoder().encode(item),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return text
        }
        return "[" + encoded.joined(separator: ",") + "]"
    }
}
