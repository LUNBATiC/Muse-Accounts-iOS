import Foundation

/// 一个账号的网页时区、语言与浏览器标识（User-Agent）。三项都可以留空，
/// 留空时网页保持现在的行为；设置后只影响这一个账号自己的网页。
struct ProfileWebIdentity: Equatable {
    let timeZone: String
    let language: String
    let userAgent: String

    init(timeZone: String = "", language: String = "", userAgent: String = "") {
        self.timeZone = Self.normalizedTimeZone(timeZone)
        self.language = Self.normalizedLanguage(language)
        self.userAgent = Self.normalizedUserAgent(userAgent)
    }

    var isEmpty: Bool {
        timeZone.isEmpty && language.isEmpty && userAgent.isEmpty
    }

    /// 页面打开前注入的脚本；时区和语言都没设置时不需要注入。
    var injectionScript: String? {
        var parts: [String] = []
        if !timeZone.isEmpty {
            parts.append(Self.timeZoneScript(timeZone))
        }
        if !language.isEmpty {
            parts.append(Self.languageScript(language))
        }
        guard !parts.isEmpty else { return nil }
        return """
        (() => {
        \(parts.joined(separator: "\n"))
        })();
        """
    }

    static func normalizedTimeZone(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedLanguage(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
    }

    static func normalizedUserAgent(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 留空表示不设置；填写时必须是系统认识的时区标识。
    static func timeZoneError(_ raw: String) -> String? {
        let value = normalizedTimeZone(raw)
        guard !value.isEmpty else { return nil }
        return TimeZone(identifier: value) == nil
            ? "请填写有效的时区，例如 Asia/Shanghai。"
            : nil
    }

    /// 留空表示不设置；填写时必须是语言代码，例如 zh-CN 或 zh-Hans-CN。
    static func languageError(_ raw: String) -> String? {
        let value = normalizedLanguage(raw)
        guard !value.isEmpty else { return nil }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard let primary = parts.first,
              (2...3).contains(primary.count),
              primary.allSatisfy(Self.isASCIILetter) else {
            return "请填写有效的语言，例如 zh-CN 或 en-US。"
        }
        let restValid = parts.dropFirst().allSatisfy { part in
            (1...8).contains(part.count) && part.allSatisfy(Self.isASCIIAlphaNumeric)
        }
        return restValid ? nil : "请填写有效的语言，例如 zh-CN 或 en-US。"
    }

    /// 留空表示不设置；浏览器标识只能是一行文字。
    static func userAgentError(_ raw: String) -> String? {
        let value = normalizedUserAgent(raw)
        guard !value.isEmpty else { return nil }
        return value.contains(where: { $0 == "\n" || $0 == "\r" })
            ? "浏览器标识（User-Agent）只能是一行文字。"
            : nil
    }

    private static func isASCIILetter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return false }
        return (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func isASCIIAlphaNumeric(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return false }
        return (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
            || (scalar.value >= 48 && scalar.value <= 57)
    }

    struct Preset: Identifiable, Hashable {
        let name: String
        let identifier: String

        var id: String { identifier }
    }

    static let commonTimeZones: [Preset] = [
        Preset(name: "北京时间", identifier: "Asia/Shanghai"),
        Preset(name: "香港时间", identifier: "Asia/Hong_Kong"),
        Preset(name: "台北时间", identifier: "Asia/Taipei"),
        Preset(name: "东京时间", identifier: "Asia/Tokyo"),
        Preset(name: "首尔时间", identifier: "Asia/Seoul"),
        Preset(name: "新加坡时间", identifier: "Asia/Singapore"),
        Preset(name: "伦敦时间", identifier: "Europe/London"),
        Preset(name: "巴黎时间", identifier: "Europe/Paris"),
        Preset(name: "纽约时间", identifier: "America/New_York"),
        Preset(name: "洛杉矶时间", identifier: "America/Los_Angeles"),
        Preset(name: "协调世界时", identifier: "UTC")
    ]

    static let commonLanguages: [Preset] = [
        Preset(name: "简体中文", identifier: "zh-CN"),
        Preset(name: "繁体中文（台湾）", identifier: "zh-TW"),
        Preset(name: "繁体中文（香港）", identifier: "zh-HK"),
        Preset(name: "English (US)", identifier: "en-US"),
        Preset(name: "English (UK)", identifier: "en-GB"),
        Preset(name: "日本語", identifier: "ja-JP"),
        Preset(name: "한국어", identifier: "ko-KR"),
        Preset(name: "Deutsch", identifier: "de-DE"),
        Preset(name: "Français", identifier: "fr-FR"),
        Preset(name: "Español", identifier: "es-ES")
    ]

    /// 把日期按目标时区重新计算；和 UTC 的差只取决于那一刻在目标时区里的偏移。
    private static func timeZoneScript(_ identifier: String) -> String {
        let zone = MuseWebView.javascriptString(identifier)
        return #"""
        try {
          const zone = \#(zone);
          const NativeDate = Date;
          const NativeDateTimeFormat = Intl.DateTimeFormat;
          const nativeFormatToParts = NativeDateTimeFormat.prototype.formatToParts;
          const nativeGetTime = NativeDate.prototype.getTime;
          const nativeToLocaleString = NativeDate.prototype.toLocaleString;
          const nativeToLocaleDateString = NativeDate.prototype.toLocaleDateString;
          const nativeToLocaleTimeString = NativeDate.prototype.toLocaleTimeString;
          const partsFormatter = new NativeDateTimeFormat("en-US", {
            timeZone: zone,
            hourCycle: "h23",
            year: "numeric",
            month: "2-digit",
            day: "2-digit",
            hour: "2-digit",
            minute: "2-digit",
            second: "2-digit"
          });

          const offsetMinutes = (time) => {
            try {
              const values = {};
              const parts = nativeFormatToParts.call(partsFormatter, new NativeDate(time));
              for (const part of parts) {
                values[part.type] = part.value;
              }
              const asUTC = NativeDate.UTC(
                Number(values.year),
                Number(values.month) - 1,
                Number(values.day),
                Number(values.hour) % 24,
                Number(values.minute),
                Number(values.second)
              );
              return Math.round((asUTC - Math.floor(time / 1000) * 1000) / 60000);
            } catch (e) {
              return 0;
            }
          };

          const shifted = (date) => {
            const time = nativeGetTime.call(date);
            return new NativeDate(time + offsetMinutes(time) * 60000);
          };

          const proto = NativeDate.prototype;
          proto.getTimezoneOffset = function () {
            return -offsetMinutes(nativeGetTime.call(this));
          };
          proto.getFullYear = function () { return shifted(this).getUTCFullYear(); };
          proto.getMonth = function () { return shifted(this).getUTCMonth(); };
          proto.getDate = function () { return shifted(this).getUTCDate(); };
          proto.getDay = function () { return shifted(this).getUTCDay(); };
          proto.getHours = function () { return shifted(this).getUTCHours(); };
          proto.getMinutes = function () { return shifted(this).getUTCMinutes(); };
          proto.getSeconds = function () { return shifted(this).getUTCSeconds(); };
          proto.getYear = function () { return shifted(this).getUTCFullYear() - 1900; };

          const withZone = (options) => {
            if (options && typeof options === "object" && options.timeZone) { return options; }
            const next = options && typeof options === "object" ? Object.assign({}, options) : {};
            next.timeZone = zone;
            return next;
          };
          proto.toLocaleString = function (locales, options) {
            return nativeToLocaleString.call(this, locales, withZone(options));
          };
          proto.toLocaleDateString = function (locales, options) {
            return nativeToLocaleDateString.call(this, locales, withZone(options));
          };
          proto.toLocaleTimeString = function (locales, options) {
            return nativeToLocaleTimeString.call(this, locales, withZone(options));
          };

          const pad = (value) => String(value).padStart(2, "0");
          const days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
          const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
          const offsetText = (minutes) => {
            const sign = minutes < 0 ? "-" : "+";
            const abs = Math.abs(minutes);
            return "GMT" + sign + pad(Math.floor(abs / 60)) + pad(abs % 60);
          };
          let zoneLabel = zone;
          try {
            const nameParts = nativeFormatToParts.call(
              new NativeDateTimeFormat("en-US", { timeZone: zone, timeZoneName: "long" }),
              new NativeDate()
            );
            for (const part of nameParts) {
              if (part.type === "timeZoneName") { zoneLabel = part.value; break; }
            }
          } catch (e) {}
          const toTimeString = function () {
            const time = nativeGetTime.call(this);
            if (Number.isNaN(time)) { return "Invalid Date"; }
            const date = shifted(this);
            return pad(date.getUTCHours()) + ":" + pad(date.getUTCMinutes()) + ":" +
              pad(date.getUTCSeconds()) + " " + offsetText(offsetMinutes(time)) + " (" + zoneLabel + ")";
          };
          const toDateString = function () {
            const time = nativeGetTime.call(this);
            if (Number.isNaN(time)) { return "Invalid Date"; }
            const date = shifted(this);
            return days[date.getUTCDay()] + " " + months[date.getUTCMonth()] + " " +
              pad(date.getUTCDate()) + " " + date.getUTCFullYear();
          };
          proto.toTimeString = toTimeString;
          proto.toDateString = toDateString;
          proto.toString = function () {
            const time = nativeGetTime.call(this);
            if (Number.isNaN(time)) { return "Invalid Date"; }
            return toDateString.call(this) + " " + toTimeString.call(this);
          };

          function ZoneDateTimeFormat(locales, options) {
            const next = options && typeof options === "object" ? Object.assign({}, options) : {};
            if (!next.timeZone) { next.timeZone = zone; }
            if (new.target && new.target !== ZoneDateTimeFormat) {
              return Reflect.construct(NativeDateTimeFormat, [locales, next], new.target);
            }
            return new NativeDateTimeFormat(locales, next);
          }
          ZoneDateTimeFormat.prototype = NativeDateTimeFormat.prototype;
          ZoneDateTimeFormat.supportedLocalesOf = NativeDateTimeFormat.supportedLocalesOf;
          Intl.DateTimeFormat = ZoneDateTimeFormat;
        } catch (e) {}
        """#
    }

    /// 覆盖网页读到的语言；只改 web 视图里的 navigator，不改 App 自己的语言。
    private static func languageScript(_ identifier: String) -> String {
        let language = MuseWebView.javascriptString(identifier)
        return #"""
        try {
          const language = \#(language);
          const languages = Object.freeze([language]);
          const navProto = Object.getPrototypeOf(navigator);
          try {
            Object.defineProperty(navProto, "language", {
              configurable: true,
              get: () => language
            });
            Object.defineProperty(navProto, "languages", {
              configurable: true,
              get: () => languages
            });
          } catch (e) {
            Object.defineProperty(navigator, "language", {
              configurable: true,
              get: () => language
            });
            Object.defineProperty(navigator, "languages", {
              configurable: true,
              get: () => languages
            });
          }
          try {
            if (navigator.userAgentData) {
              Object.defineProperty(navigator.userAgentData, "languages", {
                configurable: true,
                get: () => languages
              });
            }
          } catch (e) {}
        } catch (e) {}
        """#
    }
}

extension MuseProfile {
    /// 这个账号网页使用的时区、语言与浏览器标识。
    var webIdentity: ProfileWebIdentity {
        ProfileWebIdentity(
            timeZone: webTimeZone,
            language: webLanguage,
            userAgent: webUserAgent
        )
    }
}
