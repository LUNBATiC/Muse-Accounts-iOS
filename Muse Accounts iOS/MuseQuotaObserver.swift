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
          const PLAN = /(免费版|免费|试用|体验|会员|专业版|基础版|标准版|高级版|套餐|pro\b|plus\b|team|enterprise)/i;
          const RESET = /(重置|刷新|恢复|到期|过期|周期|每日|每周|每月|下周|明天|今天|resets?|renews?|next)/i;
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

          // 「已使用」这样的标签自己不含数字，数字在下一行（常见于大号百分比）。
          function labelWithNumber(lines, i) {
            const line = lines[i] || "";
            if (line.length > 12 || !hasKeyword(line) || /[0-9]/.test(line)) return null;
            const next = lines[i + 1] || "";
            if (!next || next.length > 10 || !/[0-9]/.test(next)) return null;
            const merged = line + " " + next;
            return merged.length <= 40 ? { text: merged, end: i + 1 } : null;
          }

          function readQuota() {
            const raw = document.body.innerText || "";
            if (!raw) return "";
            const lines = raw.split(/\r?\n/).map(normalize);
            const limit = Math.min(lines.length, 4000);
            for (let i = 0; i < limit; i++) {
              const line = lines[i];
              if (!line) continue;
              let core = "";
              let end = i;
              if (looksLikeLabel(line)) {
                core = line;
              } else {
                const paired = labelWithNumber(lines, i);
                if (paired) {
                  core = paired.text;
                  end = paired.end;
                }
              }
              if (!core) continue;

              // 把同一块用量信息拼成一行：套餐名、用量、重置时间。
              const parts = [];
              for (let p = i - 1; p >= Math.max(0, i - 2); p--) {
                const prev = lines[p] || "";
                if (PLAN.test(prev) && prev.length <= 14 && !/[0-9]/.test(prev)) {
                  parts.unshift(prev);
                } else {
                  break;
                }
              }
              parts.push(core);
              for (let n = end + 1; n <= Math.min(limit - 1, end + 2); n++) {
                const next = lines[n] || "";
                if (RESET.test(next) && /[0-9]/.test(next) && next.length <= 30) {
                  parts.push(next);
                } else {
                  break;
                }
              }
              const text = parts.join("，");
              if (text.length <= 90) return text;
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
