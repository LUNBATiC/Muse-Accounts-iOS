import Foundation

/// 网页里的下载接住：`blob:` 地址、`data:` 地址，以及跨域带 `download` 的链接，
/// WKWebView 自己下载不了，所以把它们拦下来，读成数据交给 App 存进“文件”App。
enum MuseDownloadObserver {
    static func script() -> String {
        #"""
        (() => {
          const handler = window.webkit && window.webkit.messageHandlers
            ? window.webkit.messageHandlers.fileDownload
            : null;
          if (!handler) return;

          function fileNameFor(anchor, type) {
            const attr = (anchor.getAttribute("download") || "").trim();
            if (attr) return attr;
            try {
              const url = new URL(anchor.href, location.href);
              if (url.protocol !== "blob:" && url.protocol !== "data:") {
                const last = url.pathname.split("/").filter(Boolean).pop();
                if (last) return decodeURIComponent(last);
              }
            } catch (_) {}
            const subtype = (type || "").split(";")[0].split("/")[1] || "";
            const ext = subtype === "jpeg" ? "jpg" : (subtype || "bin");
            return "下载文件." + ext;
          }

          async function sendBlob(blob, name) {
            try {
              const buffer = await blob.arrayBuffer();
              const bytes = new Uint8Array(buffer);
              let binary = "";
              const chunk = 0x8000;
              for (let i = 0; i < bytes.length; i += chunk) {
                binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
              }
              handler.postMessage({ name: name, base64: btoa(binary) });
            } catch (_) {}
          }

          document.addEventListener("click", (event) => {
            const anchor = event.target && event.target.closest
              ? event.target.closest("a[href]")
              : null;
            if (!anchor) return;
            const href = anchor.href || "";
            const isBlob = href.indexOf("blob:") === 0;
            const isData = href.indexOf("data:") === 0;
            const hasDownload = anchor.hasAttribute("download");
            if (!isBlob && !isData && !hasDownload) return;

            let crossOrigin = false;
            try {
              crossOrigin = new URL(href, location.href).origin !== location.origin;
            } catch (_) {}
            if (!isBlob && !isData && !crossOrigin) return;

            event.preventDefault();
            event.stopPropagation();
            const name = fileNameFor(anchor, "");
            fetch(href, { credentials: "include" })
              .then((res) => {
                if (!res || !res.ok) throw new Error("bad response");
                const type = res.headers.get("content-type") || "";
                return res.blob().then((blob) => sendBlob(blob, fileNameFor(anchor, type)));
              })
              .catch(() => {
                if (!isBlob && !isData) {
                  window.location.href = href;
                }
              });
          }, true);
        })();
        """#
    }
}

/// 下载文件统一存到 App 自己的“文件”目录，重名时加时间戳，不覆盖已有文件。
enum MuseDownloadStore {
    static func destinationURL(named suggestedName: String) -> URL? {
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let cleaned = suggestedName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleaned.isEmpty ? "下载文件" : cleaned
        var destination = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            let base = destination.deletingPathExtension().lastPathComponent
            let extensionName = destination.pathExtension
            let stamp = Int(Date().timeIntervalSince1970)
            let unique = extensionName.isEmpty ? "\(base)-\(stamp)" : "\(base)-\(stamp).\(extensionName)"
            destination = directory.appendingPathComponent(unique)
        }
        return destination
    }

    @discardableResult
    static func save(_ data: Data, named suggestedName: String) -> String? {
        guard let destination = destinationURL(named: suggestedName) else { return nil }
        do {
            try data.write(to: destination, options: [.atomic])
            return destination.lastPathComponent
        } catch {
            return nil
        }
    }
}
