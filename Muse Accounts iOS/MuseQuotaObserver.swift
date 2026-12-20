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
          const UNIT = /(%|％|\/|小时|分钟|次|条|天|积分|点|词元|token|hour|minute|message|credit)/i;
          const BAD_END = /[。！？?!，,；;]$/;
          const PLAN = /(免费版|免费|试用|体验|会员|专业版|基础版|标准版|高级版|套餐|pro\b|plus\b|team|enterprise)/i;
          const RESET = /(重置|刷新|恢复|到期|过期|周期|每日|每周|每月|下周|明天|今天|resets?|renews?|next)/i;
          const BULLET = /^[\s\-•·*]+/;
          // 聊天正文里也会出现「每日」「恢复」和数字，所以用量行只认用量自己的关键词，
          // 并且必须带数字和单位（或明确的「重置时间」）。
          const QUOTA_WORD = /(已使用|已用|剩余|用量|使用情况|使用量|额度|配额|限额|套餐|积分)/;
          const QUOTA_UNIT = /(%|％|词元|token|条|次|天|小时|分钟|积分|credit|message)/i;
          const QUOTA_RESET = /(重置时间|重置日期|刷新时间|到期|过期|resets?|renews?)/i;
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
            if (!line || line.length < 3 || line.length > 60) return false;
            if (!/[0-9]/.test(line)) return false;
            if (!hasKeyword(line)) return false;
            if (!UNIT.test(line)) return false;
            if (BAD_END.test(line)) return false;
            return true;
          }

          // 用量这一块里的任意一行：带用量关键词和数字，并且有单位或重置时间。
          function isQuotaLine(line) {
            if (!line || line.length > 80) return false;
            if (BAD_END.test(line)) return false;
            if (!/[0-9]/.test(line)) return false;
            if (!QUOTA_WORD.test(line)) return false;
            if (QUOTA_UNIT.test(line)) return true;
            return QUOTA_RESET.test(line);
          }

          // 只有套餐名的一行（如「免费版」），紧挨着用量行时才收进来。
          function isPlanLine(line) {
            if (!line || line.length > 14) return false;
            if (/[0-9]/.test(line)) return false;
            return PLAN.test(line);
          }

          // 「已使用」这样的标签自己不含数字，数字在下一行（常见于大号百分比）。
          function isLabelOnly(line, next) {
            if (!line || line.length > 14) return false;
            if (/[0-9]/.test(line)) return false;
            if (!hasKeyword(line)) return false;
            return !!next && next.length <= 12 && /[0-9]/.test(next);
          }

          function readQuota() {
            const raw = document.body.innerText || "";
            if (!raw) return "";
            const lines = raw.split(/\r?\n/).map(normalize);
            const limit = Math.min(lines.length, 4000);

            // 页面上的用量往往拆成好几行（套餐、已使用、额外额度、重置时间），
            // 所以把相邻的用量行拼成一块，再挑内容最全的一块，而不是拿第一行就走。
            const blocks = [];
            let current = [];
            for (let i = 0; i < limit; i++) {
              const line = lines[i];
              const next = lines[i + 1] || "";
              if (isQuotaLine(line)) {
                const cleaned = line.replace(BULLET, "").trim();
                if (cleaned) current.push(cleaned);
              } else if (isPlanLine(line) && isQuotaLine(next)) {
                current.push(line);
              } else if (isLabelOnly(line, next)) {
                current.push((line + " " + next).trim());
                i += 1;
              } else if (current.length > 0) {
                blocks.push(current);
                current = [];
              }
            }
            if (current.length > 0) blocks.push(current);
            if (blocks.length === 0) return "";

            let best = "";
            let bestScore = -1;
            for (let b = 0; b < blocks.length; b++) {
              const seen = {};
              const parts = [];
              for (let p = 0; p < blocks[b].length; p++) {
                const part = blocks[b][p];
                if (seen[part]) continue;
                seen[part] = true;
                parts.push(part);
              }
              if (parts.length === 0) continue;

              let text = parts.join("，");
              if (text.length > 160) {
                text = text.slice(0, 160);
                const cut = text.lastIndexOf("，");
                if (cut > 40) text = text.slice(0, cut);
              }

              let score = text.length + parts.length * 8;
              if (RESET.test(text)) score += 40;
              if (PLAN.test(text)) score += 20;
              if (/%/.test(text)) score += 15;
              if (text.length > 12) score += 10;
              if (score > bestScore) {
                bestScore = score;
                best = text;
              }
            }
            return best;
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
