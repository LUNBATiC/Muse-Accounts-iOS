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

          function send(text) {
            if (!text || text === lastSent) return;
            lastSent = text;
            handler.postMessage(text);
          }

          function report() {
            lastRun = Date.now();
            send(readQuota());
          }

          // ---- Muse 自己的用量接口 --------------------------------------------
          // 用量面板没打开过时页面上没有那段文字，所以直接叫 Muse 自己的
          // fetchSubscriptionAction，从返回的用量数据里读出套餐、百分比、
          // 重置时间和额外额度（和「叠号」用的是同一份数据）。
          const ACTION_RE = /createServerReference\)\("([0-9a-f]{32,64})"[^)]*"fetchSubscriptionAction"\)/;
          const FALLBACK_ACTION = "40e0249eeae158685b6a8d0c3b203f53dd4f2c7d63";

          function isMuseHost() {
            const host = (location.hostname || "").toLowerCase();
            return host === "muse.ai" || host.endsWith(".muse.ai");
          }

          function jsonValue(text, key) {
            const idx = text.indexOf('"' + key + '"');
            if (idx < 0) return null;
            let i = idx + key.length + 2;
            while (i < text.length && /[\s:]/.test(text[i])) i++;
            if (text[i] === '"') {
              let j = i + 1;
              let out = "";
              while (j < text.length && text[j] !== '"' && out.length < 80) {
                if (text[j] === "\\") { j++; }
                if (j < text.length && text[j] !== '"') out += text[j];
                j++;
              }
              return out;
            }
            let num = "";
            while (i < text.length && /[-0-9.]/.test(text[i]) && num.length < 24) {
              num += text[i];
              i++;
            }
            return num ? Number(num) : null;
          }

          function buildMuseText(raw) {
            const parts = [];
            const rowLabel = jsonValue(raw, "usageRowLabel");
            const rowValue = jsonValue(raw, "usageRowValueLabel");
            const rowFooter = jsonValue(raw, "usageRowFooter");
            // 和 Muse 用量面板的行顺序一致：套餐、重置时间那一行、已用多少。
            if (rowLabel) parts.push(rowLabel);
            if (rowFooter) parts.push(rowFooter);
            if (rowValue) {
              parts.push(rowValue);
            } else if (!rowLabel) {
              const pct = jsonValue(raw, "percentUsed");
              if (typeof pct === "number") {
                const free = jsonValue(raw, "subscriptionType") === "FREE";
                parts.push((free ? "免费版" : "") + "已使用 " + Math.round(pct) + "%");
              }
            }
            const topupLabel = jsonValue(raw, "topupRowLabel");
            const topupValue = jsonValue(raw, "topupRowValueLabel");
            const topupFooter = jsonValue(raw, "topupRowFooter");
            if (topupLabel || topupValue) {
              parts.push((topupLabel || "") + (topupValue || ""));
            }
            if (topupFooter) parts.push(topupFooter);
            if (parts.length === 0) return "";
            return parts.join("，").slice(0, 140);
          }

          async function findMuseActionId() {
            const urls = [];
            const scripts = document.querySelectorAll("script[src]");
            for (let i = 0; i < scripts.length && urls.length < 30; i++) {
              if (scripts[i].src) urls.push(scripts[i].src);
            }
            try {
              const entries = performance.getEntriesByType("resource") || [];
              for (let i = 0; i < entries.length && urls.length < 60; i++) {
                const name = entries[i].name || "";
                if (/\.js(\?|$)/.test(name) && urls.indexOf(name) < 0) urls.push(name);
              }
            } catch (_) {}
            for (let i = 0; i < urls.length; i++) {
              try {
                const res = await fetch(urls[i], { cache: "force-cache" });
                if (!res || !res.ok) continue;
                const src = await res.text();
                const m = ACTION_RE.exec(src);
                if (m) return m[1];
              } catch (_) {}
            }
            return "";
          }

          async function refreshMuseQuota(force) {
            if (!isMuseHost()) return "";
            if (document.hidden && !force) return "";
            const now = Date.now();
            if (!force && window.__maamQuotaAt && now - window.__maamQuotaAt < 60000) return "";
            window.__maamQuotaAt = now;
            let actionId = window.__maamQuotaAction || "";
            if (!actionId) {
              actionId = await findMuseActionId();
              if (actionId) window.__maamQuotaAction = actionId;
            }
            if (!actionId) actionId = FALLBACK_ACTION;
            try {
              const res = await fetch(location.href, {
                method: "POST",
                credentials: "include",
                cache: "no-store",
                headers: {
                  Accept: "text/x-component",
                  "Content-Type": "text/plain;charset=UTF-8",
                  "Next-Action": actionId
                },
                body: JSON.stringify([{ includeAgreement: true }])
              });
              if (!res || !res.ok) return "";
              const raw = (await res.text()).replace(/\\"/g, '"');
              const text = buildMuseText(raw);
              if (!text) return "";
              // 页面上本来就显示着 Muse 自己的用量文字时以它为准，免得同一份数据
              // 在两种写法之间来回跳，卡片上的用量一直闪。
              const shown = readQuota();
              const chosen = shown || text;
              send(chosen);
              return chosen;
            } catch (_) {}
            return "";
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
            if (!document.hidden) {
              schedule();
              refreshMuseQuota();
            }
          });
          // App 刚为需重新登录的账号打开页面后调用这里：马上读一次页面上的用量，
          // 后台打开的页面也照读；读不到时什么都不发，卡片沿用原来的用量。
          window.__maamQuotaNow = function () {
            report();
            refreshMuseQuota(true);
          };

          // 单个账号手动「刷新用量」调用这里，并把读到的用量文字交回 App：
          // 先看页面上现成显示的用量，没有再问 Muse 自己的用量数据；
          // 都没读到就交回空文字，卡片沿用原来的用量。
          window.__maamRefreshQuotaNow = async function () {
            const shown = readQuota();
            if (shown) {
              send(shown);
              return shown;
            }
            try {
              return (await refreshMuseQuota(true)) || "";
            } catch (_) {
              return "";
            }
          };

          setTimeout(report, 1200);
          setTimeout(refreshMuseQuota, 1600);
          setInterval(refreshMuseQuota, 120000);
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
