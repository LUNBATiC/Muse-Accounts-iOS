import Foundation

/// 网页里的下载接住：`blob:` 地址、`data:` 地址，以及带 `download` 的链接，
/// WKWebView 自己下载不了，所以把它们拦下来，读成数据交给 App 存进“文件”App。
enum MuseDownloadObserver {
    static func script() -> String {
        #"""
        (() => {
          const handler = window.webkit && window.webkit.messageHandlers
            ? window.webkit.messageHandlers.fileDownload
            : null;
          if (!handler) return;

          // 聊天页常见的下载方式：先把内容做成 blob 地址，点一下临时生成的链接，
          // 紧接着就收回地址（收回会让还在进行的下载被取消）。先把做好的 blob
          // 记下来，这样地址收回了也还能读到文件。
          const blobs = new Map();
          const createObjectURL = URL.createObjectURL.bind(URL);
          URL.createObjectURL = function (object) {
            const url = createObjectURL(object);
            try {
              if (object instanceof Blob) blobs.set(url, object);
            } catch (_) {}
            return url;
          };
          const revokeObjectURL = URL.revokeObjectURL.bind(URL);
          URL.revokeObjectURL = function (url) {
            try { revokeObjectURL(url); } catch (_) {}
            setTimeout(() => blobs.delete(url), 30000);
          };

          // 网页自己刚刚触发过一次下载时，原本那次点按的链接不再重复下载。
          let programmaticAt = 0;

          function fileNameFor(href, attr, type) {
            const given = (attr || "").trim();
            if (given) return given;
            try {
              const url = new URL(href, location.href);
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
            } catch (_) {
              handler.postMessage({ name: name, error: true });
            }
          }

          function isDownload(href, attr) {
            if (!href) return false;
            if (href.indexOf("blob:") === 0) return true;
            if (href.indexOf("data:") === 0) return true;
            return attr !== null && attr !== undefined;
          }

          function startDownload(href, attr, allowNavigate) {
            const isBlob = href.indexOf("blob:") === 0;
            const isData = href.indexOf("data:") === 0;
            if (isBlob) {
              const known = blobs.get(href);
              if (known) {
                sendBlob(known, fileNameFor(href, attr, known.type || ""));
                return;
              }
            }
            fetch(href, { credentials: "include" })
              .then((res) => {
                if (!res || !res.ok) throw new Error("bad response");
                const type = res.headers.get("content-type") || "";
                return res.blob().then((blob) => sendBlob(blob, fileNameFor(href, attr, type)));
              })
              .catch(() => {
                if (!isBlob && !isData && allowNavigate) {
                  window.location.href = href;
                } else {
                  handler.postMessage({ name: fileNameFor(href, attr, ""), error: true });
                }
              });
          }

          document.addEventListener("click", (event) => {
            const anchor = event.target && event.target.closest
              ? event.target.closest("a[href]")
              : null;
            if (!anchor) return;
            const href = anchor.href || "";
            const attr = anchor.getAttribute("download");
            const isBlob = href.indexOf("blob:") === 0;
            const isData = href.indexOf("data:") === 0;
            const hasDownload = attr !== null;
            if (!isBlob && !isData && !hasDownload) return;

            let crossOrigin = false;
            try {
              crossOrigin = new URL(href, location.href).origin !== location.origin;
            } catch (_) {}
            if (!isBlob && !isData && !crossOrigin) return;

            event.preventDefault();
            event.stopPropagation();
            if (Date.now() - programmaticAt < 800) return;
            startDownload(href, attr, true);
          }, true);

          // 脚本自己点链接（常常是一个没插进页面的临时链接，点按不会传到 document 上），
          // 在 click() 这一层也接住。
          const nativeClick = HTMLAnchorElement.prototype.click;
          HTMLAnchorElement.prototype.click = function () {
            try {
              if (!this.isConnected) {
                const href = this.href || "";
                const attr = this.getAttribute("download");
                if (isDownload(href, attr)) {
                  programmaticAt = Date.now();
                  startDownload(href, attr, true);
                  return;
                }
              }
            } catch (_) {}
            return nativeClick.call(this);
          };

          // 用新窗口打开文件的站点，WKWebView 会悄悄忽略掉这次下载；
          // blob:、data: 文件在这里直接接到下载。
          const nativeOpen = window.open;
          window.open = function (url, ...rest) {
            try {
              const href = typeof url === "string" ? url : (url && url.href) || "";
              if (href.indexOf("blob:") === 0 || href.indexOf("data:") === 0) {
                programmaticAt = Date.now();
                startDownload(href, "", true);
                return null;
              }
            } catch (_) {}
            return nativeOpen.call(window, url, ...rest);
          };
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
