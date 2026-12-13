import Foundation

/// Z-Browser's compatibility layer for extensions written for Chrome or
/// Firefox. Added to every package as it is installed: a script that runs
/// before the extension's own code, in its background and in its pages.
/// - Calls WebKit doesn't have (`runtime.onUpdateAvailable`, missing
///   `webRequest` events, and offscreen documents or the side panel for
///   extensions that ask for them) get harmless stand-ins instead of
///   stopping the extension where it starts.
/// - `webRequest` listeners asking to block or change requests just watch
///   them: WebKit can't hold a request, and refusing the listener would stop
///   the code that set it up.
/// - Errors are kept (in the extension's own IndexedDB) for its page in
///   Settings, which reads them through `ExtensionCompatLayer.errorsPage`.
enum ExtensionCompatLayer {
    static let scriptName = "zbrowser-compat.js"
    static let workerName = "zbrowser-compat-worker.js"
    /// An empty page of the extension's own, to read its error log from.
    static let errorsPage = "zbrowser-errors.html"
    static let tag = "<script src=\"/\(scriptName)\"></script>"
    /// Pages made for a desktop window lay out at the phone's width.
    static let viewport = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
    static let popupStyleName = "zbrowser-popup.css"
    static let popupStyleTag = "<link rel=\"stylesheet\" href=\"/\(popupStyleName)\">"
    /// A popup's fixed desktop width gives way to the phone's: it reflows
    /// instead of running off the side. Its height scrolls in the sheet.
    static let popupStyle = """
    html, body { min-width: 0 !important; max-width: 100vw !important; }
    body { overflow-x: hidden; }
    """

    /// The package already has this version of the layer.
    static func isCurrent(in folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(scriptName)) else { return false }
        return data == Data(script.utf8)
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent(popupStyleName).path)
    }

    /// Adds the layer to an unpacked extension in [folder]. Returns false,
    /// leaving the package as it was, when its manifest isn't JSON, even
    /// without the comments Chrome allows in it.
    @discardableResult
    static func apply(to folder: URL) throws -> Bool {
        let manifestURL = folder.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              var manifest = jsonObject(data)
        else { return false }
        if var background = manifest["background"] as? [String: Any] {
            if var scripts = background["scripts"] as? [String], !scripts.contains(scriptName) {
                scripts.insert(scriptName, at: 0)
                background["scripts"] = scripts
            }
            if let worker = background["service_worker"] as? String,
               let path = packagePath(worker), isPlain(path),
               (path as NSString).lastPathComponent != workerName {
                let folderPath = (path as NSString).deletingLastPathComponent
                let wrapper = folderPath.isEmpty ? workerName : folderPath + "/" + workerName
                let body = (background["type"] as? String) == "module"
                    ? "import \"/\(scriptName)\";\nimport \"/\(path)\";\n"
                    : "importScripts(\"/\(scriptName)\", \"/\(path)\");\n"
                let wrapperURL = folder.appendingPathComponent(wrapper)
                try FileManager.default.createDirectory(
                    at: wrapperURL.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try Data(body.utf8).write(to: wrapperURL)
                background["service_worker"] = wrapper
            }
            manifest["background"] = background
        }
        try Data(script.utf8).write(to: folder.appendingPathComponent(scriptName))
        try Data(popupStyle.utf8).write(to: folder.appendingPathComponent(popupStyleName))
        let popups = popupPaths(in: manifest)
        let page = "<!DOCTYPE html><html><head>\(tag)\(viewport)</head><body></body></html>\n"
        try Data(page.utf8).write(to: folder.appendingPathComponent(errorsPage))
        let output = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
        try output.write(to: manifestURL)
        try addTag(toPagesIn: folder, popups: popups)
        return true
    }

    /// [data] read as a JSON object, with `//` and `/* */` comments allowed.
    static func jsonObject(_ data: Data) -> [String: Any]? {
        if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { return object }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(withoutComments(text).utf8))) as? [String: Any]
    }

    /// [json] without its comments; strings are left as they are.
    static func withoutComments(_ json: String) -> String {
        var output = ""
        var characters = Array(json)[...]
        var inString = false
        while let character = characters.popFirst() {
            if inString {
                output.append(character)
                if character == "\\", let next = characters.popFirst() {
                    output.append(next)
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "/", characters.first == "/" {
                while let next = characters.first, next != "\n" { characters.removeFirst() }
            } else if character == "/", characters.first == "*" {
                characters.removeFirst()
                while let next = characters.popFirst() {
                    if next == "*", characters.first == "/" {
                        characters.removeFirst()
                        break
                    }
                }
                output.append(" ")
            } else {
                if character == "\"" { inString = true }
                output.append(character)
            }
        }
        return output
    }

    /// The pages the extension opens as its button's popup.
    static func popupPaths(in manifest: [String: Any]) -> Set<String> {
        var paths = Set<String>()
        for key in ["action", "browser_action", "page_action"] {
            guard let action = manifest[key] as? [String: Any],
                  let popup = action["default_popup"] as? String,
                  let path = packagePath(popup.components(separatedBy: CharacterSet(charactersIn: "?#"))[0]),
                  !path.isEmpty
            else { continue }
            paths.insert(path)
        }
        return paths
    }

    /// Puts the script first in every page of the extension: its popup,
    /// options, background page and the rest.
    static func addTag(toPagesIn folder: URL, popups: Set<String> = []) throws {
        // Resolved, as the walker's files are (/var is /private/var).
        let base = folder.resolvingSymlinksInPath().path
        let root = base.hasSuffix("/") ? base : base + "/"
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return }
        for case let file as URL in walker {
            let ext = file.pathExtension.lowercased()
            guard ext == "html" || ext == "htm", file.lastPathComponent != errorsPage,
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 4 * 1024 * 1024,
                  let text = try? String(contentsOf: file, encoding: .utf8)
            else { continue }
            let filePath = file.resolvingSymlinksInPath().path
            let relative = filePath.hasPrefix(root) ? String(filePath.dropFirst(root.count)) : file.lastPathComponent
            let tagged = withTag(text, popup: popups.contains(relative))
            if tagged != text { try Data(tagged.utf8).write(to: file) }
        }
    }

    /// [html] with the script first in it, a viewport for the phone if it
    /// has none, and for a popup the style that fits it to the screen.
    static func withTag(_ html: String, popup: Bool = false) -> String {
        var added = ""
        if !html.contains(tag) { added += tag }
        if html.range(of: "<meta[^>]+name\\s*=\\s*[\"']?viewport", options: [.regularExpression, .caseInsensitive]) == nil {
            added += viewport
        }
        if popup, !html.contains(popupStyleTag) { added += popupStyleTag }
        guard !added.isEmpty else { return html }
        for name in ["head", "html"] {
            if let open = html.range(of: "<\(name)(\\s[^>]*)?>", options: [.regularExpression, .caseInsensitive]) {
                return html.replacingCharacters(in: open.upperBound..<open.upperBound, with: added)
            }
        }
        return added + html
    }

    /// A path the manifest names, inside the package: manifests may write
    /// it from the package's root (`/popup.html`).
    static func packagePath(_ path: String) -> String? {
        var trimmed = Substring(path)
        while trimmed.hasPrefix("/") { trimmed = trimmed.dropFirst() }
        return ExtensionArchive.safePath(String(trimmed))
    }

    /// A path that's safe inside a JavaScript string.
    private static func isPlain(_ path: String) -> Bool {
        !path.isEmpty && !path.contains { "\"\\\n\r".contains($0) }
    }

    /// Reads the log, newest first: run in the extension's errors page.
    static let readScript = """
    return await new Promise((resolve) => {
      let request;
      try { request = indexedDB.open("zbrowser-errors", 1); } catch (e) { resolve([]); return; }
      request.onupgradeneeded = () => request.result.createObjectStore("log", { autoIncrement: true });
      request.onerror = () => resolve([]);
      request.onsuccess = () => {
        const db = request.result;
        const all = db.transaction("log").objectStore("log").getAll();
        all.onsuccess = () => { resolve(all.result.reverse().map((e) => [e.time, e.where, e.message])); db.close(); };
        all.onerror = () => { resolve([]); db.close(); };
      };
    });
    """

    static let clearScript = """
    return await new Promise((resolve) => {
      let request;
      try { request = indexedDB.open("zbrowser-errors", 1); } catch (e) { resolve(false); return; }
      request.onupgradeneeded = () => request.result.createObjectStore("log", { autoIncrement: true });
      request.onerror = () => resolve(false);
      request.onsuccess = () => {
        const db = request.result;
        const cleared = db.transaction("log", "readwrite").objectStore("log").clear();
        cleared.onsuccess = () => { resolve(true); db.close(); };
        cleared.onerror = () => { resolve(false); db.close(); };
      };
    });
    """

    static let script = #"""
    /* Z-Browser compatibility layer: fills in browser features WebKit
       doesn't have, and keeps this extension's errors for Settings. */
    (function () {
      "use strict";
      var g = typeof globalThis !== "undefined" ? globalThis : self;
      if (g.__zbrowserCompat) return;
      g.__zbrowserCompat = true;
      var where = typeof document === "undefined"
        ? "background"
        : (location.pathname.replace(/^\//, "") || "page");
      var KEEP = 50;
      var manifest = {};
      try {
        var ownRuntime = (g.chrome && g.chrome.runtime) || (g.browser && g.browser.runtime);
        manifest = (ownRuntime && ownRuntime.getManifest && ownRuntime.getManifest()) || {};
      } catch (e) {}
      var asked = [].concat(manifest.permissions || [], manifest.optional_permissions || []);
      function asks(name) { return asked.indexOf(name) >= 0; }

      function report(message) {
        try {
          var text = String(message).slice(0, 2000);
          if (typeof indexedDB === "undefined") return;
          var request = indexedDB.open("zbrowser-errors", 1);
          request.onupgradeneeded = function () {
            request.result.createObjectStore("log", { autoIncrement: true });
          };
          request.onsuccess = function () {
            var db = request.result;
            var tx = db.transaction("log", "readwrite");
            var store = tx.objectStore("log");
            store.add({ time: Date.now(), where: where, message: text });
            var count = store.count();
            count.onsuccess = function () {
              var extra = count.result - KEEP;
              if (extra <= 0) return;
              var cursor = store.openCursor();
              cursor.onsuccess = function () {
                var c = cursor.result;
                if (c && extra-- > 0) { c.delete(); c.continue(); }
              };
            };
            tx.oncomplete = function () { db.close(); };
          };
        } catch (e) {}
      }
      g.__zbrowserReport = report;

      if (g.addEventListener) {
        g.addEventListener("error", function (event) {
          var file = event.filename ? String(event.filename).split("/").pop() : "";
          report((event.message || "Error") + (file ? " (" + file + ":" + event.lineno + ")" : ""));
        });
        // Kept only if nothing handles the promise within a second.
        var pending = typeof Map === "function" ? new Map() : null;
        g.addEventListener("unhandledrejection", function (event) {
          var reason = event.reason;
          var text = reason && (reason.message || reason.name) ? (reason.name || "Error") + ": " + reason.message : String(reason);
          var line = "Unhandled promise rejection: " + text;
          var promise = event.promise;
          if (!pending || !promise || typeof setTimeout !== "function") { report(line); return; }
          pending.set(promise, line);
          setTimeout(function () {
            if (pending.has(promise)) { pending.delete(promise); report(line); }
          }, 1000);
        });
        g.addEventListener("rejectionhandled", function (event) {
          if (pending && event.promise) pending.delete(event.promise);
        });
      }

      function event() {
        var listeners = [];
        return {
          addListener: function (f) { if (listeners.indexOf(f) < 0) listeners.push(f); },
          removeListener: function (f) { var i = listeners.indexOf(f); if (i >= 0) listeners.splice(i, 1); },
          hasListener: function (f) { return listeners.indexOf(f) >= 0; },
          hasListeners: function () { return listeners.length > 0; }
        };
      }
      // Answers callers that pass a callback as well as those that await.
      function later(callback, args) {
        try { setTimeout(function () { callback.apply(null, args); }, 0); } catch (e) {}
      }
      function resolved(value) {
        return function () {
          var last = arguments[arguments.length - 1];
          if (typeof last === "function") later(last, [value]);
          return Promise.resolve(value);
        };
      }
      function fill(object, name, value) {
        try {
          if (object && object[name] === undefined) {
            Object.defineProperty(object, name, { value: value, configurable: true, writable: true, enumerable: true });
          }
        } catch (e) {}
      }
      function replace(object, name, value) {
        try { object[name] = value; } catch (e) {}
        try {
          if (object[name] !== value) {
            Object.defineProperty(object, name, { value: value, configurable: true, writable: true });
          }
        } catch (e) {}
      }

      var requestEvents = [
        "onBeforeRequest", "onBeforeSendHeaders", "onSendHeaders", "onHeadersReceived", "onAuthRequired",
        "onResponseStarted", "onBeforeRedirect", "onCompleted", "onErrorOccurred"
      ];

      function patch(api) {
        if (!api || typeof api !== "object") return;
        try { if (api.__zbrowserPatched) return; api.__zbrowserPatched = true; } catch (e) {}
        var runtime = api.runtime;
        if (runtime) {
          ["onUpdateAvailable", "onRestartRequired", "onSuspend", "onSuspendCanceled", "onBrowserUpdateAvailable"]
            .forEach(function (name) { fill(runtime, name, event()); });
          fill(runtime, "requestUpdateCheck", function () {
            var last = arguments[arguments.length - 1];
            if (typeof last === "function") later(last, ["no_update", {}]);
            return Promise.resolve({ status: "no_update", version: "" });
          });
        }
        // Only for extensions that ask for them, so one that checks
        // whether they exist still takes its other way.
        if (asks("offscreen")) fill(api, "offscreen", {
          Reason: {},
          createDocument: resolved(undefined),
          closeDocument: resolved(undefined),
          hasDocument: resolved(false)
        });
        if (asks("sidePanel") || manifest.side_panel) fill(api, "sidePanel", {
          setOptions: resolved(undefined),
          getOptions: resolved({}),
          setPanelBehavior: resolved(undefined),
          getPanelBehavior: resolved({}),
          open: resolved(undefined)
        });
        if (manifest.sidebar_action) fill(api, "sidebarAction", {
          setPanel: resolved(undefined), getPanel: resolved(""), open: resolved(undefined),
          close: resolved(undefined), toggle: resolved(undefined), isOpen: resolved(false),
          setTitle: resolved(undefined), getTitle: resolved(""), setIcon: resolved(undefined)
        });
        var webRequest = api.webRequest;
        if (webRequest) {
          requestEvents.forEach(function (name) {
            var target = webRequest[name];
            if (!target) { fill(webRequest, name, event()); return; }
            var add = target.addListener;
            if (typeof add !== "function" || add.__zbrowser) return;
            var watching = function (callback, filter, spec) {
              var options = Array.isArray(spec)
                ? spec.filter(function (s) { return s !== "blocking" && s !== "asyncBlocking"; })
                : spec;
              try {
                return options === undefined ? add.call(target, callback, filter) : add.call(target, callback, filter, options);
              } catch (e) {
                report("webRequest." + name + ": " + (e && e.message ? e.message : e));
              }
            };
            watching.__zbrowser = true;
            replace(target, "addListener", watching);
          });
        }
      }

      try { patch(g.chrome); } catch (e) {}
      try { if (g.browser !== g.chrome) patch(g.browser); } catch (e) {}
    })();
    """#
}
