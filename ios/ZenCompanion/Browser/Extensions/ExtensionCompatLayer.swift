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
    /// Stand-ins for a service worker's own features, for one run as a page.
    static let workerEnvironmentName = "zbrowser-worker-env.js"
    /// The background page a service worker runs in.
    static let backgroundPageName = "zbrowser-background.html"
    /// An empty page of the extension's own, to read its error log from.
    static let errorsPage = "zbrowser-errors.html"
    /// Left in a package whose manifest got `nativeMessaging` from the
    /// layer, not from its authors: the permission is only the layer's
    /// line out to the app's log, so the review doesn't list it.
    static let nativeAddedName = "zbrowser-native-added"
    /// The application id the layer's log lines go to.
    static let logApplication = "zbrowser.log"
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
    /// Runs in the page's own world on the sites an extension's content
    /// scripts are made for, when the extension can't be messaged from web
    /// pages (no `externally_connectable`). WebKit still offers those pages
    /// a `runtime.sendMessage`, and sites that see it (Proton's, taking it
    /// for Safari's) never use the content scripts' route.
    static let pageBridgeName = "zbrowser-page.js"
    static let pageBridge = #"""
    // Added by Z-Browser: this extension reaches this site through its
    // content scripts, not through the page's runtime.sendMessage.
    (function () {
      var found = false, returns = 0, shown = "";
      // Hides [name]'s runtime.sendMessage from the page; true when it was
      // there to hide. WebKit can put the API back after the page starts.
      function hide(name) {
        try {
          var api = window[name];
          if (!api || (typeof api !== "object" && typeof api !== "function") || !api.runtime || !api.runtime.sendMessage) return false;
          found = true;
          try { Object.defineProperty(window, name, { get: function () { return undefined; }, set: function () {}, configurable: false }); } catch (e) {}
          if (window[name] === undefined) return true;
          try { delete window[name]; } catch (e) {}
          if (window[name] === undefined) return true;
          try { Object.defineProperty(window, name, { value: undefined, configurable: true, writable: true }); } catch (e) {}
          if (window[name] === undefined) return true;
          try { window[name] = undefined; } catch (e) {}
          if (window[name] === undefined) return true;
          // A global that can't be changed: hide the method itself, on the
          // prototype too, since the global can hand out a new object.
          var runtime = api.runtime;
          var proto = Object.getPrototypeOf(runtime);
          try { if (proto && proto !== Object.prototype) Object.defineProperty(proto, "sendMessage", { value: undefined, configurable: true, writable: true }); } catch (e) {}
          try { Object.defineProperty(runtime, "sendMessage", { value: undefined, configurable: true, writable: true }); } catch (e) {}
          return true;
        } catch (e) { return false; }
      }
      // For the content scripts' note and Z-Browser's own, in the
      // extension's log.
      function mark() {
        try {
          var left = (window.browser || window.chrome);
          var state = !found ? "no page runtime" : (left && left.runtime && left.runtime.sendMessage ? "sendMessage still visible" : "sendMessage hidden");
          if (returns) state += ", put back " + returns + (returns === 1 ? " time" : " times");
          if (state === shown) return;
          shown = state;
          document.documentElement.setAttribute("data-zbrowser-bridge", state);
          document.documentElement.setAttribute("data-zbrowser-page", state);
        } catch (e) {}
      }
      function sweep(later) {
        ["browser", "chrome"].forEach(function (name) { if (hide(name) && later) returns++; });
        mark();
      }
      sweep(false);
      // A site that puts the runtime back does so while it starts: four
      // times a second for the first 15 s, then never again, so an open
      // page doesn't keep the phone busy.
      try {
        var sweeps = 0;
        var sweeper = setInterval(function () {
          sweep(true);
          if (++sweeps >= 60) clearInterval(sweeper);
        }, 250);
      } catch (e) {}
      try { document.addEventListener("DOMContentLoaded", function () { sweep(true); }); } catch (e) {}
      try { window.addEventListener("load", function () { sweep(true); }); } catch (e) {}
    })();
    """#

    /// A match pattern for named sites, not every site (`https://a.example/*`).
    static func isSpecificSite(_ pattern: String) -> Bool {
        guard let scheme = pattern.range(of: "://") else { return false }
        let host = pattern[scheme.upperBound...].split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return !host.isEmpty && !host.contains("*")
    }

    /// Runs first in what an extension injects into a page's own world:
    /// the idle-callback stand-ins Safari's pages lack.
    static let pageIdleName = "zbrowser-idle.js"
    static let pageIdle = #"""
    // Added by Z-Browser: stand-ins for what Safari lacks.
    (function () {
      var g = typeof globalThis !== "undefined" ? globalThis : self;
      if (typeof g.requestIdleCallback !== "function") {
        g.requestIdleCallback = function (callback) {
          var start = Date.now();
          return setTimeout(function () {
            callback({ didTimeout: false, timeRemaining: function () { return Math.max(0, 50 - (Date.now() - start)); } });
          }, 1);
        };
      }
      if (typeof g.cancelIdleCallback !== "function") {
        g.cancelIdleCallback = function (id) { clearTimeout(id); };
      }
    })();
    """#

    /// Goes in front of the scripts an extension lets pages load
    /// (`web_accessible_resources`): a page can run one from a plain
    /// `<script>` tag, where `pageIdleName` doesn't come first. On one line,
    /// so the file's own line numbers move by one only.
    static let pagePrefix = "/* Added by Z-Browser: stand-ins for what Safari lacks. */ "
        + pageIdle.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") }
            .joined(separator: " ")
        + "\n"

    /// The scripts `web_accessible_resources` names exactly (no wildcards),
    /// as paths inside the package.
    static func pageResourceScripts(in manifest: [String: Any]) -> [String] {
        let listed = manifest["web_accessible_resources"] as? [Any] ?? []
        let names = listed.flatMap { item -> [String] in
            if let name = item as? String { return [name] }
            return (item as? [String: Any])?["resources"] as? [String] ?? []
        }
        let paths = names.compactMap { name -> String? in
            guard name.lowercased().hasSuffix(".js"), !name.contains("*"),
                  let path = packagePath(name), !path.isEmpty
            else { return nil }
            return path
        }
        return Array(Set(paths)).sorted()
    }

    /// [text] with `pagePrefix` in front, or as it is: it's there already,
    /// or the file opens with "use strict", which the prefix would switch off.
    static func withPagePrefix(_ text: String) -> String {
        let start = text.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        if text.hasPrefix(pagePrefix) || start.hasPrefix("\"use strict\"") || start.hasPrefix("'use strict'") {
            return text
        }
        return pagePrefix + text
    }

    /// Every script pages may load has the prefix, or needs none.
    private static func pageResourcesArePrepared(in folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = jsonObject(data)
        else { return true }
        return pageResourceScripts(in: manifest).allSatisfy { path in
            guard let text = try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8) else { return true }
            return withPagePrefix(text) == text
        }
    }

    /// Runs first in an extension's content scripts: what Safari lacks that
    /// they call freely in Chrome and Firefox.
    static let contentScriptName = "zbrowser-content.js"
    static let contentScript = #"""
    // Added by Z-Browser: stand-ins for what Safari lacks.
    (function () {
      var g = typeof globalThis !== "undefined" ? globalThis : self;
      if (typeof g.requestIdleCallback !== "function") {
        g.requestIdleCallback = function (callback) {
          var start = Date.now();
          return setTimeout(function () {
            callback({ didTimeout: false, timeRemaining: function () { return Math.max(0, 50 - (Date.now() - start)); } });
          }, 1);
        };
      }
      if (typeof g.cancelIdleCallback !== "function") {
        g.cancelIdleCallback = function (id) { clearTimeout(id); };
      }
      // Notes in the extension's log the first few kinds of message a
      // page and its content scripts post to each other, which shows
      // whether a website's link to the extension gets an answer.
      try {
        if (g.__zbrowserContentWatch || typeof window === "undefined" || window.top !== window) return;
        g.__zbrowserContentWatch = true;
        var api = g.browser || g.chrome;
        if (!api || !api.runtime || typeof api.runtime.sendMessage !== "function") return;
        var note = function (text) {
          try {
            var sent = api.runtime.sendMessage({ __zbrowserNote: text });
            if (sent && typeof sent.catch === "function") sent.catch(function () {});
          } catch (e) {}
        };
        // The content scripts' own warnings and errors, the first few of
        // each: an extension that refuses a tap, or loses a message on its
        // way, usually says so only there.
        try {
          var told = {}, toldCount = 0;
          ["warn", "error"].forEach(function (level) {
            var original = g.console && g.console[level];
            if (typeof original !== "function" || original.__zbrowserContent) return;
            var teed = function () {
              try {
                var parts = [];
                for (var i = 0; i < arguments.length; i++) {
                  var value = arguments[i];
                  parts.push(value instanceof Error ? value.name + ": " + value.message : typeof value === "object" ? Object.prototype.toString.call(value) : String(value));
                }
                var line = parts.join(" ").slice(0, 200);
                if (line && !told[line] && toldCount < 8) {
                  told[line] = true;
                  toldCount++;
                  note("console." + level + " on " + location.host + ": " + line);
                }
              } catch (e) {}
              return original.apply(this, arguments);
            };
            teed.__zbrowserContent = true;
            g.console[level] = teed;
          });
        } catch (e) {}
        // On the named sites the extension's content scripts are made for,
        // notes that they ran, and what the page-world script found.
        try {
          var named = false;
          ((api.runtime.getManifest() || {}).content_scripts || []).forEach(function (entry) {
            (entry.matches || []).forEach(function (pattern) {
              var m = /^[a-z*]+:\/\/([^\/*]+)\//.exec(String(pattern));
              if (m && m[1] === location.host) named = true;
            });
          });
          if (named) {
            try { document.documentElement.setAttribute("data-zbrowser-content", "ran"); } catch (e) {}
            var mark = document.documentElement && document.documentElement.getAttribute("data-zbrowser-bridge");
            if (mark) document.documentElement.removeAttribute("data-zbrowser-bridge");
            note("content scripts ran on " + location.host + "; page-world script: " + (mark || "didn't run"));
          }
        } catch (e) {}
        // An extension that lays its own frames over a page (a password
        // manager's icon and list in a login field) places them with fixed
        // coordinates inside top-layer popovers and repositions on window
        // scroll or resize. When iOS WebKit has a non-zero visual viewport
        // offset around keyboard transitions, those top-layer iframes can
        // render shifted by that offset. Compensate synchronously whenever
        // a pixel top/left applied to an overlay iframe drifts from its
        // measured rect, reverting immediately if the adjustment doesn't
        // move it closer.
        try {
          var overlays = ((api.runtime.getManifest() || {}).web_accessible_resources || []).some(function (entry) {
            var list = typeof entry === "string" ? [entry] : (entry && entry.resources) || [];
            return list.some(function (name) { return /\.html/.test(String(name)); });
          });
          var vv = g.visualViewport;
          if (overlays && vv && !g.__zbrowserKeyboardRelay) {
            g.__zbrowserKeyboardRelay = true;
            var fixCount = 0;
            var lastDrift = "0";
            var roots = [];
            try {
              var origAttachShadow = Element.prototype.attachShadow;
              if (origAttachShadow && !origAttachShadow.__zbrowserTrack) {
                var trackedAttach = function (init) {
                  var root = origAttachShadow.call(this, init);
                  try {
                    if (roots.length >= 24) roots.shift();
                    roots.push({ host: this, root: root });
                  } catch (e) {}
                  return root;
                };
                trackedAttach.__zbrowserTrack = true;
                Element.prototype.attachShadow = trackedAttach;
              }
            } catch (e) {}
            var overlayFrames = function () {
              var out = [];
              for (var i = 0; i < roots.length; i++) {
                var item = roots[i];
                if (!item || !item.host || !item.host.isConnected || !item.root) continue;
                var frames = item.root.querySelectorAll("iframe");
                for (var j = 0; j < frames.length; j++) {
                  out.push({ host: item.host, frame: frames[j] });
                }
              }
              return out;
            };
            var findOverlayFrameByStyle = function (style) {
              var items = overlayFrames();
              for (var i = 0; i < items.length; i++) {
                if (items[i].frame.style === style) return items[i].frame;
              }
              return null;
            };
            var pxPattern = /^-?\d+(?:\.\d+)?px$/;
            var adjustDrift = function (style, prop, rawValue, applyFn) {
              try {
                if (prop !== "top" && prop !== "left") return;
                var str = String(rawValue);
                if (!pxPattern.test(str)) return;
                var frame = findOverlayFrameByStyle(style);
                if (!frame || !frame.isConnected) return;
                var cs = g.getComputedStyle ? g.getComputedStyle(frame) : null;
                if (!cs || cs.position !== "fixed" || cs.display === "none") return;
                var wanted = parseFloat(str);
                var rect = frame.getBoundingClientRect();
                var drift = rect[prop] - wanted;
                if (Math.abs(drift) < 1 || Math.abs(drift) >= 500) return;
                var corrected = Math.round((wanted - drift) * 100) / 100;
                applyFn(corrected + "px");
                var rect2 = frame.getBoundingClientRect();
                if (Math.abs(rect2[prop] - wanted) >= Math.abs(drift)) {
                  applyFn(str);
                  return;
                }
                fixCount++;
                lastDrift = prop + ":" + Math.round(drift);
              } catch (e) {}
            };
            try {
              var styleProto = g.CSSStyleDeclaration && g.CSSStyleDeclaration.prototype;
              var origSetProperty = styleProto && styleProto.setProperty;
              if (origSetProperty && !origSetProperty.__zbrowserDrift) {
                var wrappedSetProperty = function (property, value, priority) {
                  var res = origSetProperty.call(this, property, value, priority);
                  var prop = String(property || "").toLowerCase();
                  if (prop === "top" || prop === "left") {
                    var self = this;
                    adjustDrift(self, prop, value, function (v) {
                      origSetProperty.call(self, property, v, priority);
                    });
                  }
                  return res;
                };
                wrappedSetProperty.__zbrowserDrift = true;
                styleProto.setProperty = wrappedSetProperty;
              }
              if (styleProto) {
                ["top", "left"].forEach(function (axis) {
                  var desc = Object.getOwnPropertyDescriptor(styleProto, axis);
                  if (!desc || !desc.configurable || typeof desc.set !== "function" || desc.set.__zbrowserDrift) return;
                  var origSet = desc.set;
                  var wrappedSet = function (value) {
                    origSet.call(this, value);
                    var self = this;
                    adjustDrift(self, axis, value, function (v) {
                      origSet.call(self, v);
                    });
                  };
                  wrappedSet.__zbrowserDrift = true;
                  Object.defineProperty(styleProto, axis, {
                    get: desc.get,
                    set: wrappedSet,
                    configurable: true,
                    enumerable: desc.enumerable
                  });
                });
              }
            } catch (e) {}
            var typing = function () {
              var el = document.activeElement;
              return !!el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName || ""));
            };
            var nudge = function () {
              try { window.dispatchEvent(new Event("resize")); } catch (e) {}
            };
            var noted = 0;
            var rnd = function (n) { return Math.round(n); };
            var reportPlace = function (tag) {
              try {
                if (noted >= 8) return;
                var el = document.activeElement;
                if (!el || !typing()) return;
                var f = el.getBoundingClientRect();
                var docTop = document.documentElement ? rnd(document.documentElement.getBoundingClientRect().top) : "-";
                var items = overlayFrames();
                var parts = [];
                for (var i = 0; i < items.length && parts.length < 4; i++) {
                  var h = items[i].host, fr = items[i].frame;
                  var b = fr.getBoundingClientRect();
                  var cssTop = fr.style.top || "-";
                  var pop = "no";
                  try { pop = h.matches(":popover-open") ? "open" : (h.hasAttribute("popover") ? "pop" : "no"); } catch (e) {}
                  var hid = (fr.style.opacity === "0" || fr.style.display === "none") ? "hid" : "vis";
                  parts.push(cssTop + "/" + rnd(b.top) + " " + rnd(b.width) + "x" + rnd(b.height) + " " + pop + " " + hid);
                }
                noted++;
                note("place(" + tag + "): field " + rnd(f.left) + "," + rnd(f.top) + " " + rnd(f.width) + "x" + rnd(f.height)
                  + "; fix " + fixCount + " (" + lastDrift + ")"
                  + "; doc " + docTop + " scroll " + rnd(window.scrollY || 0)
                  + "; view " + rnd(vv.height) + "/" + rnd(innerHeight) + " top " + rnd(vv.offsetTop)
                  + "; ifr [" + (parts.join(" | ") || "none") + "] #" + noted);
              } catch (e) {}
            };
            var watching = 0;
            var focusReportTimer = null;
            var watch = function () {
              var el = document.activeElement;
              if (!el || !typing()) return;
              var run = ++watching;
              var r0 = el.getBoundingClientRect();
              var lastTop = r0.top + (window.scrollY || 0);
              var lastLeft = r0.left + (window.scrollX || 0);
              var still = 0, moving = false, frames = 0;
              clearTimeout(focusReportTimer);
              focusReportTimer = setTimeout(function () { reportPlace("focus"); }, 1600);
              var step = function () {
                if (run !== watching || document.activeElement !== el) return;
                frames++;
                var now = el.getBoundingClientRect();
                var docTopNow = now.top + (window.scrollY || 0);
                var docLeftNow = now.left + (window.scrollX || 0);
                var shifted = Math.abs(docTopNow - lastTop) >= 1 || Math.abs(docLeftNow - lastLeft) >= 1;
                lastTop = docTopNow;
                lastLeft = docLeftNow;
                if (shifted) {
                  still = 0;
                  if (!moving) { moving = true; nudge(); }
                } else if (moving && ++still >= 6) {
                  moving = false;
                  nudge();
                }
                if (frames < 120) { requestAnimationFrame(step); return; }
                if (moving) nudge();
              };
              requestAnimationFrame(step);
            };
            var lastHeight = vv.height;
            var kbTimer = null;
            var resized = function () {
              if (Math.abs(vv.height - lastHeight) < 40) return;
              lastHeight = vv.height;
              watch();
              clearTimeout(kbTimer);
              kbTimer = setTimeout(function () {
                if (typing()) {
                  var items = overlayFrames();
                  var visible = items.some(function (it) {
                    var b = it.frame.getBoundingClientRect();
                    return b.width > 0 && b.height > 0 && it.frame.style.opacity !== "0";
                  });
                  if (visible) nudge();
                }
                setTimeout(function () { reportPlace("kb"); }, 150);
              }, 250);
            };
            vv.addEventListener("resize", resized);
            vv.addEventListener("scroll", function () { if (typing()) watch(); });
            document.addEventListener("focusin", watch, true);
          }
        } catch (e) {}
        var posted = {}, count = 0;
        window.addEventListener("message", function (event) {
          try {
            var data = event.data;
            if (event.origin !== location.origin || !data || typeof data !== "object" || typeof data.type !== "string") return;
            if (count >= 6 || posted[data.type]) return;
            posted[data.type] = true;
            count++;
            note("posted on " + location.host + ": " + data.type.slice(0, 60));
          } catch (e) {}
        });
      } catch (e) {}
    })();
    // Added by Z-Browser: when a content script cancels a touch's
    // pointerdown (an autofill icon in a field does, to open its list),
    // other browsers send no mousedown or mouseup for that tap. Safari on
    // iOS still sends them a moment later, and the extension's own "tapped
    // outside the list" check then closes what the tap just opened. Those
    // two are held back here. This world's preventDefault only sees the
    // extension's own calls, so a website's taps are never touched.
    (function () {
      try {
        var g = typeof globalThis !== "undefined" ? globalThis : self;
        if (g.__zbrowserTapFix || typeof window === "undefined" || typeof Event === "undefined") return;
        g.__zbrowserTapFix = true;
        var cancelled = null;
        var original = Event.prototype.preventDefault;
        if (typeof original !== "function") return;
        Event.prototype.preventDefault = function () {
          try {
            if (this.type === "pointerdown" && this.pointerType && this.pointerType !== "mouse") {
              cancelled = { at: Date.now(), x: this.clientX, y: this.clientY, left: 2 };
            }
          } catch (e) {}
          return original.apply(this, arguments);
        };
        var hold = function (event) {
          try {
            if (!cancelled) return;
            if (Date.now() - cancelled.at > 1000) { cancelled = null; return; }
            if (Math.abs(event.clientX - cancelled.x) > 30 || Math.abs(event.clientY - cancelled.y) > 30) return;
            event.stopImmediatePropagation();
            cancelled.left--;
            if (cancelled.left <= 0) cancelled = null;
          } catch (e) {}
        };
        window.addEventListener("mousedown", hold, true);
        window.addEventListener("mouseup", hold, true);
      } catch (e) {}
    })();
    // Added by Z-Browser: a backup route for messages the background page
    // sends to this frame with tabs.sendMessage. WebKit can report such a
    // message as sent without ever delivering it; the background also sends
    // a copy over a port this frame keeps open, and if WebKit's own delivery
    // hasn't arrived shortly after, the copy goes to the extension's
    // listeners instead.
    (function () {
      try {
        var g = typeof globalThis !== "undefined" ? globalThis : self;
        if (g.__zbrowserRelayPage) return;
        var api = g.browser || g.chrome;
        if (!api || !api.runtime || typeof api.runtime.connect !== "function") return;
        g.__zbrowserRelayPage = true;
        var put = function (target, name, value) {
          try { Object.defineProperty(target, name, { value: value, configurable: true, writable: true, enumerable: true }); } catch (e) {}
          try { if (target[name] !== value) target[name] = value; } catch (e) {}
          return target[name] === value;
        };
        var listeners = [], delivered = {};
        var runtimes = [];
        [g.browser, g.chrome].forEach(function (candidate) {
          if (candidate && candidate.runtime && runtimes.indexOf(candidate.runtime) < 0) runtimes.push(candidate.runtime);
        });
        runtimes.forEach(function (runtime) {
          var event = runtime.onMessage;
          if (!event || typeof event.addListener !== "function") return;
          try {
            event.addListener(function (message) {
              if (message && typeof message === "object" && typeof message.__zbrowserRelayId === "string") delivered[message.__zbrowserRelayId] = true;
              return undefined;
            });
          } catch (e) {}
          var add = event.addListener, remove = event.removeListener;
          if (add.__zbrowserRelay) return;
          var watchedAdd = function (listener) {
            if (typeof listener === "function" && listeners.indexOf(listener) < 0) listeners.push(listener);
            return add.apply(event, arguments);
          };
          watchedAdd.__zbrowserRelay = true;
          put(event, "addListener", watchedAdd);
          if (typeof remove === "function") {
            put(event, "removeListener", function (listener) {
              var index = listeners.indexOf(listener);
              if (index >= 0) listeners.splice(index, 1);
              return remove.apply(event, arguments);
            });
          }
        });
        var relayed = 0, reconnects = 0, current = null, checkedAt = 0, startedAt = Date.now(), seen = 0;
        var open = function () {
          var port;
          try { port = api.runtime.connect({ name: "__zbrowser-relay" }); } catch (e) { return; }
          current = port;
          port.onMessage.addListener(function (packet) {
            try {
              if (!packet || typeof packet.__zbrowserRelay !== "string") return;
              var id = packet.__zbrowserRelay, message = packet.message;
              if (typeof packet.at === "number" && packet.at < startedAt - 500) return;
              setTimeout(function () {
                if (delivered[id]) return;
                if (++seen > 2000) { delivered = {}; seen = 1; }
                delivered[id] = true;
                var kind = message && typeof message.type === "string" ? message.type.slice(0, 60) : typeof message;
                if (relayed < 6) {
                  relayed++;
                  try {
                    var sent = api.runtime.sendMessage({ __zbrowserNote: "relayed " + kind + " on " + location.host + " (WebKit didn't deliver it), to " + listeners.length + " listeners" });
                    if (sent && typeof sent.catch === "function") sent.catch(function () {});
                  } catch (e) {}
                }
                var sender = { id: api.runtime.id };
                listeners.slice().forEach(function (listener) {
                  try {
                    var answer = listener(message, sender, function () {});
                    if (answer && typeof answer.catch === "function") answer.catch(function () {});
                  } catch (e) {}
                });
              }, 300);
            } catch (e) {}
          });
          try {
            port.onDisconnect.addListener(function () {
              if (current !== port) return;
              current = null;
              if (reconnects < 20) { reconnects++; setTimeout(open, 500); }
            });
          } catch (e) {}
        };
        // Asks the background whether it holds this frame's port; one opened
        // before the background (re)started can be lost without a word.
        var check = function () {
          checkedAt = Date.now();
          try {
            var asked = send.call(api.runtime, { __zbrowserRelayCheck: true });
            if (!asked || typeof asked.then !== "function") return;
            asked.then(function (answer) {
              if (answer && answer.connected === false && reconnects < 20) {
                reconnects++;
                var old = current;
                current = null;
                try { if (old) old.disconnect(); } catch (e) {}
                open();
              }
            }, function () {});
          } catch (e) {}
        };
        var send = api.runtime.sendMessage;
        if (typeof send === "function" && !send.__zbrowserRelayCheck) {
          var checkingSend = function (message) {
            try {
              if (!(message && typeof message === "object" && (message.__zbrowserNote || message.__zbrowserRelayCheck)) && Date.now() - checkedAt > 2000) {
                setTimeout(check, 0);
              }
            } catch (e) {}
            return send.apply(api.runtime, arguments);
          };
          checkingSend.__zbrowserRelayCheck = true;
          checkingSend.__zbrowserContent = send.__zbrowserContent;
          put(api.runtime, "sendMessage", checkingSend);
        }
        open();
        [1000, 4000, 12000].forEach(function (delay) { setTimeout(check, delay); });
      } catch (e) {}
    })();
    """#

    /// The package already has this version of the layer.
    static func isCurrent(in folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(scriptName)) else { return false }
        return data == Data(script.utf8)
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent(popupStyleName).path)
            && (try? Data(contentsOf: folder.appendingPathComponent(contentScriptName))) == Data(contentScript.utf8)
            && (try? Data(contentsOf: folder.appendingPathComponent(pageBridgeName))) == Data(pageBridge.utf8)
            && (try? Data(contentsOf: folder.appendingPathComponent(pageIdleName))) == Data(pageIdle.utf8)
            && pageResourcesArePrepared(in: folder)
            && backgroundPageIsCurrent(in: folder)
            && asksForNativeMessaging(in: folder)
    }

    private static func asksForNativeMessaging(in folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = jsonObject(data)
        else { return false }
        return (manifest["permissions"] as? [String])?.contains("nativeMessaging") == true
    }

    /// [permissions] as the package's authors asked for them, without the
    /// one the layer added for its log.
    static func authorPermissions(_ permissions: [String], in folder: URL) -> [String] {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(nativeAddedName).path) else {
            return permissions
        }
        return permissions.filter { $0 != "nativeMessaging" }
    }

    /// A worker run as a background page by an earlier version of the layer
    /// has the page and stand-ins this version would write.
    static func backgroundPageIsCurrent(in folder: URL) -> Bool {
        guard let made = madeBackgroundPage(in: folder) else { return true }
        let chunks = workerChunks(in: folder, original: made.original)
        let directory = (made.original as NSString).deletingLastPathComponent
        return (try? Data(contentsOf: folder.appendingPathComponent(made.page)))
                == Data(backgroundPage(original: made.original, isModule: made.isModule, chunks: chunks).utf8)
            && (try? Data(contentsOf: folder.appendingPathComponent(workerEnvironmentName)))
                == Data(workerEnvironment(base: directory, chunkLists: chunkLists(in: folder, chunks: chunks)).utf8)
    }

    /// The background page the layer made from a service worker, and what
    /// it runs.
    private static func madeBackgroundPage(in folder: URL) -> (page: String, original: String, isModule: Bool)? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = jsonObject(data),
              let page = (manifest["background"] as? [String: Any])?["page"] as? String,
              (page as NSString).lastPathComponent == backgroundPageName, isPlain(page),
              let html = try? String(contentsOf: folder.appendingPathComponent(page), encoding: .utf8),
              let start = html.range(of: "<script", options: .backwards),
              let source = html[start.upperBound...].firstMatch(of: #/src="\/([^"]+)"/#)
        else { return nil }
        let original = String(source.1)
        guard isPlain(original) else { return nil }
        return (page, original, html[start.upperBound...].hasPrefix(" type=\"module\""))
    }

    /// Webpack chunks in the worker's folder that it loads with
    /// `importScripts` while it starts. A page can't load a script on the
    /// spot, so the background page loads them ahead of the worker.
    static func workerChunks(in folder: URL, original: String) -> [String] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent(original), encoding: .utf8) else { return [] }
        let lists = Set(text.matches(of: #/webpackChunk[A-Za-z0-9_$]*/#).map { String($0.0) })
        guard !lists.isEmpty else { return [] }
        let directory = (original as NSString).deletingLastPathComponent
        let name = (original as NSString).lastPathComponent
        let url = directory.isEmpty ? folder : folder.appendingPathComponent(directory)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return files.filter { $0.hasSuffix(".js") && $0 != name && !$0.hasPrefix("zbrowser-") }.sorted().compactMap { file in
            guard let list = chunkList(of: url.appendingPathComponent(file)), lists.contains(list) else { return nil }
            return directory.isEmpty ? file : directory + "/" + file
        }
    }

    /// The webpack chunk list a chunk file adds itself to, from its start.
    private static func chunkList(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 400)) ?? Data(), as: UTF8.self)
        let pattern = #/^\s*(?:"use strict";)?\s*\(\s*(?:self|globalThis|this|window)\.(webpackChunk[A-Za-z0-9_$]*)\s*=/#
        return head.firstMatch(of: pattern).map { String($0.1) }
    }

    private static func chunkLists(in folder: URL, chunks: [String]) -> [String] {
        Array(Set(chunks.compactMap { chunkList(of: folder.appendingPathComponent($0)) })).sorted()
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
            if background["service_worker"] != nil, let scripts = background["scripts"] as? [String],
               scripts.contains(where: { $0 != scriptName }) {
                // Made for Firefox as well: its background scripts are used.
                background["service_worker"] = nil
            } else if let worker = background["service_worker"] as? String,
               let path = packagePath(worker), isPlain(path) {
                // An app without Apple's browser entitlement has no service
                // workers in its web views, so WebKit can't start one: the
                // worker runs as a background page instead, with stand-ins
                // for what only workers have.
                let isModule = (background["type"] as? String) == "module"
                let original: String? = (path as NSString).lastPathComponent == workerName
                    ? existingWorkerTarget(in: folder.appendingPathComponent(path))
                    : path
                if let original, isPlain(original) {
                    let page = try writeBackgroundPage(in: folder, original: original, isModule: isModule)
                    background["service_worker"] = nil
                    background["type"] = nil
                    background["scripts"] = nil
                    background["page"] = page
                }
            } else if let made = madeBackgroundPage(in: folder) {
                // Made by an earlier version of the layer: made again.
                _ = try writeBackgroundPage(in: folder, original: made.original, isModule: made.isModule)
            } else if background["page"] != nil || background["scripts"] != nil,
                      (manifest["manifest_version"] as? Int ?? 2) < 3 {
                // WebKit on iOS runs only non-persistent backgrounds, and an
                // MV2 one without `persistent` counts as persistent.
                if (background["persistent"] as? Bool) != false {
                    background["persistent"] = false
                }
            }
            manifest["background"] = background
        }
        if var entries = manifest["content_scripts"] as? [[String: Any]] {
            for index in entries.indices {
                guard (entries[index]["world"] as? String)?.uppercased() != "MAIN",
                      var js = entries[index]["js"] as? [String], !js.isEmpty, !js.contains(contentScriptName)
                else { continue }
                js.insert(contentScriptName, at: 0)
                entries[index]["js"] = js
            }
            let sites = Set(entries.flatMap { entry -> [String] in
                guard (entry["world"] as? String)?.uppercased() != "MAIN",
                      entry["js"] != nil, let matches = entry["matches"] as? [String] else { return [] }
                return matches.filter(isSpecificSite)
            })
            let bridged = entries.contains { ($0["js"] as? [String])?.contains(pageBridgeName) == true }
            if manifest["externally_connectable"] == nil, !sites.isEmpty, !bridged {
                entries.append([
                    "matches": sites.sorted(), "js": [pageBridgeName],
                    "run_at": "document_start", "world": "MAIN"
                ])
            }
            manifest["content_scripts"] = entries
        }
        // The log's line out of the extension: what it writes reaches the
        // app even when its pages hang and their own log can't be read.
        var permissions = manifest["permissions"] as? [String] ?? []
        let nativeFlag = folder.appendingPathComponent(nativeAddedName)
        if !permissions.contains("nativeMessaging") {
            permissions.append("nativeMessaging")
            manifest["permissions"] = permissions
            try Data().write(to: nativeFlag)
        }
        try Data(script.utf8).write(to: folder.appendingPathComponent(scriptName))
        try Data(contentScript.utf8).write(to: folder.appendingPathComponent(contentScriptName))
        try Data(pageBridge.utf8).write(to: folder.appendingPathComponent(pageBridgeName))
        try Data(pageIdle.utf8).write(to: folder.appendingPathComponent(pageIdleName))
        try Data(popupStyle.utf8).write(to: folder.appendingPathComponent(popupStyleName))
        for path in pageResourceScripts(in: manifest) {
            let url = folder.appendingPathComponent(path)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let prepared = withPagePrefix(text)
            if prepared != text { try Data(prepared.utf8).write(to: url) }
        }
        let popups = popupPaths(in: manifest)
        let page = "<!DOCTYPE html><html><head>\(tag)\(viewport)</head><body></body></html>\n"
        try Data(page.utf8).write(to: folder.appendingPathComponent(errorsPage))
        let output = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
        try output.write(to: manifestURL)
        try addTag(toPagesIn: folder, popups: popups)
        return true
    }

    /// Writes the page that runs a service worker, and its stand-ins.
    /// Returns the page's path.
    private static func writeBackgroundPage(in folder: URL, original: String, isModule: Bool) throws -> String {
        let directory = (original as NSString).deletingLastPathComponent
        let chunks = workerChunks(in: folder, original: original)
        try Data(workerEnvironment(base: directory, chunkLists: chunkLists(in: folder, chunks: chunks)).utf8)
            .write(to: folder.appendingPathComponent(workerEnvironmentName))
        // In the worker's folder, so relative addresses in its code lead
        // where they did.
        let page = directory.isEmpty ? backgroundPageName : directory + "/" + backgroundPageName
        let pageURL = folder.appendingPathComponent(page)
        try FileManager.default.createDirectory(at: pageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(backgroundPage(original: original, isModule: isModule, chunks: chunks).utf8).write(to: pageURL)
        return page
    }

    /// A page that runs a service worker's script after the layer, with the
    /// webpack [chunks] it loads while it starts.
    static func backgroundPage(original: String, isModule: Bool, chunks: [String] = []) -> String {
        let type = isModule ? " type=\"module\"" : ""
        let early = chunks.map { "<script src=\"/\($0)\"></script>" }.joined()
        // With the viewport `addTag` gives every page, so tagging leaves it
        // as written and it still reads as this version's.
        return "<!DOCTYPE html><html><head>\(tag)\(viewport)<script src=\"/\(workerEnvironmentName)\"></script>\(early)"
            + "<script\(type) src=\"/\(original)\"></script></head><body></body></html>\n"
    }

    /// What a service worker has that a page doesn't: `importScripts`
    /// (relative to the worker's folder, [base]), `skipWaiting`, `clients`,
    /// `registration`, and its `install` and `activate` events.
    /// [chunkLists]: webpack chunk lists whose chunks load ahead of the
    /// worker; each waits for the worker's loader and hands them to it.
    static func workerEnvironment(base: String, chunkLists: [String] = []) -> String {
        let folder = base.isEmpty ? "/" : "/" + base + "/"
        let quoted = (try? JSONSerialization.data(withJSONObject: [folder], options: [.withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"/\"]"
        let lists = (try? JSONSerialization.data(withJSONObject: chunkLists))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        /* Z-Browser: this extension's service worker runs as a background page. */
        (function () {
          "use strict";
          var g = globalThis;
          var base = location.protocol + "//" + location.host + \(quoted)[0];
          function done() { return Promise.resolve(); }
          if (typeof g.importScripts !== "function") {
            g.importScripts = function () {
              for (var i = 0; i < arguments.length; i++) {
                var src = new URL(String(arguments[i]), base).href;
                if (document.readyState === "loading") {
                  document.write('<script src="' + src.replace(/"/g, "&quot;") + '"><\\/script>');
                } else if (typeof g.__zbrowserReport === "function") {
                  g.__zbrowserReport("importScripts(" + src + ") came after the background started");
                }
              }
            };
          }
          // Chunks loaded ahead of the worker wait in their list. When the
          // worker's loader takes over the list's push, they go to it, as
          // if importScripts had loaded them then.
          \(lists).forEach(function (name) {
            var list = Array.isArray(g[name]) ? g[name] : (g[name] = []);
            var loader = null;
            Object.defineProperty(list, "push", {
              configurable: true,
              get: function () { return loader || Array.prototype.push; },
              set: function (fn) {
                loader = fn;
                list.slice().forEach(function (entry) {
                  try { fn(entry); } catch (e) {
                    if (typeof g.__zbrowserReport === "function") g.__zbrowserReport("an early chunk failed: " + e);
                  }
                });
              }
            });
          });
          // Where the background's start got to, in its Errors log: page
          // load, WebAssembly work, and whether its thread stops answering.
          // A frozen page takes its extension's other pages with it, so the
          // last line written says where it stopped.
          var began = Date.now();
          function trace(text) {
            if (typeof g.__zbrowserReport === "function") g.__zbrowserReport("background trace, " + (Date.now() - began) + " ms: " + text);
          }
          function sizeOf(source) {
            var bytes = source && (source.byteLength || (source.buffer && source.buffer.byteLength));
            return bytes ? " (" + Math.round(bytes / 104857.6) / 10 + " MB)" : "";
          }
          var wasm = g.WebAssembly;
          if (wasm) {
            ["instantiate", "instantiateStreaming", "compile", "compileStreaming"].forEach(function (name) {
              var original = wasm[name];
              if (typeof original !== "function") return;
              wasm[name] = function (source) {
                var start = Date.now();
                trace("WebAssembly." + name + " started" + sizeOf(source));
                var result = original.apply(wasm, arguments);
                if (result && typeof result.then === "function") {
                  result.then(function () {
                    trace("WebAssembly." + name + " finished after " + (Date.now() - start) + " ms");
                  }, function (e) {
                    trace("WebAssembly." + name + " failed after " + (Date.now() - start) + " ms: " + e);
                  });
                }
                return result;
              };
            });
            ["Module", "Instance"].forEach(function (name) {
              var original = wasm[name];
              if (typeof original !== "function") return;
              var wrapped = function () {
                var start = Date.now();
                trace("new WebAssembly." + name + " started" + sizeOf(arguments[0]));
                var made = Reflect.construct(original, arguments, new.target || original);
                trace("new WebAssembly." + name + " finished after " + (Date.now() - start) + " ms");
                return made;
              };
              wrapped.prototype = original.prototype;
              Object.getOwnPropertyNames(original).forEach(function (key) {
                if (key !== "prototype" && key !== "length" && key !== "name") {
                  try { wrapped[key] = original[key]; } catch (e) {}
                }
              });
              wasm[name] = wrapped;
            });
          }
          trace("worker environment ready");
          g.addEventListener("load", function () { trace("page loaded"); });
          // A beat every 5 s for the first minute; one that comes late means
          // the thread was busy that long.
          var beats = 0, last = Date.now();
          var beat = setInterval(function () {
            var now = Date.now(), late = now - last - 5000;
            last = now;
            beats++;
            trace(late > 1500 ? "alive, but the thread was busy for " + Math.round(late / 1000) + " s" : "alive");
            if (beats >= 12) clearInterval(beat);
          }, 5000);
          if (typeof g.skipWaiting !== "function") g.skipWaiting = done;
          if (!g.clients) {
            g.clients = {
              claim: done,
              get: function () { return Promise.resolve(undefined); },
              matchAll: function () { return Promise.resolve([]); },
              openWindow: function () { return Promise.resolve(null); }
            };
          }
          if (!g.registration) {
            g.registration = {
              scope: base,
              update: done,
              unregister: function () { return Promise.resolve(false); },
              showNotification: done,
              getNotifications: function () { return Promise.resolve([]); }
            };
          }
          // A worker's first start: its install and activate events.
          g.addEventListener("load", function () {
            ["install", "activate"].forEach(function (type) {
              try {
                var event = new Event(type);
                event.waitUntil = function () {};
                g.dispatchEvent(event);
              } catch (e) {}
            });
          });
        })();

        """
    }

    /// Generates the service worker wrapper that runs `zbrowser-compat.js`
    /// before the extension's own worker.
    ///
    /// - Module workers MUST use static `import` statements (WebKit rejects
    ///   dynamic `import()` inside Service Workers).
    /// - Classic workers wrap `importScripts` in `try/catch`: a throw while
    ///   the extension's code starts is logged, and the worker stays alive
    ///   long enough for the log to be written.
    static func workerWrapper(original: String, isModule: Bool) -> String {
        if isModule {
            return "// zbrowser-original: \(original)\nimport \"/\(scriptName)\";\nimport \"/\(original)\";\n"
        }
        return """
        // zbrowser-original: \(original)
        importScripts("/\(scriptName)");
        try {
          importScripts("/\(original)");
        } catch (e) {
          if (typeof __zbrowserReport === "function") {
            var detail = e && e.stack ? e.stack : (e && e.message ? (e.name || "Error") + ": " + e.message : String(e));
            __zbrowserReport("Background startup error: " + detail);
          }
        }

        """
    }

    /// Extracts the original worker path from a previously generated wrapper,
    /// so upgrades re-generate the wrapper cleanly without touching manifest.json.
    static func existingWorkerTarget(in wrapperURL: URL) -> String? {
        guard let text = try? String(contentsOf: wrapperURL, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("// zbrowser-original:") {
                let value = trimmed.dropFirst("// zbrowser-original:".count).trimmingCharacters(in: .whitespaces)
                if let path = packagePath(value), isPlain(path) { return path }
            }
        }
        // Legacy wrappers created before the header comment.
        let patterns = [
            #"importScripts\("/zbrowser-compat\.js",\s*"/([^"]+)"\)"#,
            #"import\s+"/([^"]+)";\s*$"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let matches = regex.matches(in: text, range: range)
            for match in matches.reversed() where match.numberOfRanges > 1 {
                guard let swiftRange = Range(match.range(at: 1), in: text) else { continue }
                let candidate = String(text[swiftRange])
                if candidate == scriptName { continue }
                if let path = packagePath(candidate), isPlain(path) { return path }
            }
        }
        return nil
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
        const seen = [];
        try {
          for (let i = 0; i < localStorage.length; i++) {
            const key = localStorage.key(i);
            if (!key || !key.startsWith("zbrowser-seen:")) continue;
            const value = JSON.parse(localStorage.getItem(key) || "{}");
            seen.push([value.time, key.slice(14), value.watched ? "__seen__" : "__seen_unwatched__"]);
          }
        } catch (e) {}
        seen.sort((a, b) => b[0] - a[0]);
        const all = db.transaction("log").objectStore("log").getAll();
        all.onsuccess = () => { resolve(seen.concat(all.result.reverse().map((e) => [e.time, e.where, e.message]))); db.close(); };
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
        try {
          for (let i = localStorage.length - 1; i >= 0; i--) {
            const key = localStorage.key(i);
            if (key && key.startsWith("zbrowser-seen:")) localStorage.removeItem(key);
          }
        } catch (e) {}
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
      // Explicit resource management: WebKit doesn't have it yet, and code
      // built with wasm-bindgen defines `[Symbol.dispose]` on its classes.
      try {
        if (typeof Symbol === "function") {
          if (!Symbol.dispose) Object.defineProperty(Symbol, "dispose", { value: Symbol("Symbol.dispose") });
          if (!Symbol.asyncDispose) Object.defineProperty(Symbol, "asyncDispose", { value: Symbol("Symbol.asyncDispose") });
        }
      } catch (e) {}
      // The layer's own line to the app, taken before the extension's code
      // runs: the extension itself doesn't see native messaging (there's no
      // app on iOS for it to talk to).
      var nativeSend = null;
      try {
        var nativeRuntime = [g.browser, g.chrome].map(function (a) { return a && a.runtime; })
          .filter(function (r) { return r && typeof r.sendNativeMessage === "function"; })[0];
        if (nativeRuntime) nativeSend = nativeRuntime.sendNativeMessage.bind(nativeRuntime);
      } catch (e) {}
      function toApp(body) {
        if (!nativeSend) return;
        try {
          var sent = nativeSend("zbrowser.log", body);
          if (sent && typeof sent.catch === "function") sent.catch(function () {});
        } catch (e) {}
      }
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
      var isExtensionPage = typeof document !== "undefined" && typeof location !== "undefined"
        && /-extension:$/.test(location.protocol);
      var backgroundPage = manifest.background && typeof manifest.background.page === "string"
        ? manifest.background.page.replace(/^\//, "") : "";
      var isBackgroundPage = typeof document === "undefined"
        || where === "_generated_background_page.html"
        || (backgroundPage !== "" && where === backgroundPage);

      function formatValue(v) {
        if (v instanceof Error) {
          return v.stack ? String(v.stack) : ((v.name || "Error") + ": " + v.message);
        }
        if (v && typeof v === "object") {
          if (typeof v.stack === "string" && v.stack) return v.stack;
          if (typeof v.message === "string" && v.message) return (v.name || "Error") + ": " + v.message;
          try { return JSON.stringify(v); } catch (e) {}
        }
        return String(v);
      }

      // An extension can log the same failure hundreds of times a second;
      // storing each one keeps the phone busy. The same line is kept once a
      // minute, and at most 30 lines a minute.
      var seenAt = {}, seenCount = 0, minuteStart = 0, inMinute = 0, leftOut = 0;
      // Every line, kept or not, for the beat: a flood of them is a sign of
      // an extension looping on a failure.
      var reportedSinceBeat = 0;
      function admitted(text, now) {
        if (now - minuteStart > 60000) {
          var dropped = leftOut;
          minuteStart = now; inMinute = 0; leftOut = 0;
          if (seenCount > 500) { seenAt = {}; seenCount = 0; }
          if (dropped > 0) {
            inMinute++;
            store({ time: now, where: where, message: dropped + " more lines like the ones above were left out in a minute" });
          }
        }
        var key = text.slice(0, 300);
        if ((seenAt[key] && now - seenAt[key] < 60000) || inMinute >= 30) { leftOut++; return false; }
        if (!seenAt[key]) seenCount++;
        seenAt[key] = now;
        inMinute++;
        return true;
      }
      function report(message) {
        var entry = { time: Date.now(), where: where, message: String(message).slice(0, 2000) };
        g.__zbrowserLastError = entry.message;
        reportedSinceBeat++;
        if (!admitted(entry.message, entry.time)) return;
        store(entry);
      }
      function store(entry) {
        // A copy straight to the app, which keeps it even if this page's
        // process hangs before it's stored here or read.
        toApp({ zbrowserLog: entry.message, where: where, time: entry.time });
        try {
          if (typeof indexedDB === "undefined") return;
          var request = indexedDB.open("zbrowser-errors", 1);
          request.onupgradeneeded = function () {
            request.result.createObjectStore("log", { autoIncrement: true });
          };
          request.onsuccess = function () {
            var db = request.result;
            var tx = db.transaction("log", "readwrite");
            var store = tx.objectStore("log");
            store.add(entry);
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
      // A beat to the app every 10 s from the background, for as long as it
      // runs: one that stops coming while its pages don't load either means
      // it's stuck, and the app stops it. Each beat says how busy the thread
      // was: how late a 1 s timer ran, added up, and how many lines it
      // logged. Busy for most of a minute, the app asks whether to turn it
      // off.
      var inWorker = typeof WorkerGlobalScope !== "undefined" && g instanceof WorkerGlobalScope;
      if (!inWorker && (isBackgroundPage || /(^|\/)zbrowser-background\.html$/.test(where))) {
        try {
          var busyMs = 0, lastTick = Date.now();
          setInterval(function () {
            var now = Date.now(), late = now - lastTick - 1000;
            lastTick = now;
            // Longer than that, the process was asleep, not busy.
            if (late > 0 && late < 30000) busyMs += late;
          }, 1000);
          toApp({ zbrowserBeat: true, busy: 0, lines: 0 });
          setInterval(function () {
            toApp({ zbrowserBeat: true, busy: busyMs, lines: reportedSinceBeat });
            busyMs = 0;
            reportedSinceBeat = 0;
          }, 10000);
        } catch (e) {}
      }

      // Safari has no requestIdleCallback; extensions made for Chrome and
      // Firefox call it freely.
      if (typeof g.requestIdleCallback !== "function" && typeof setTimeout === "function") {
        g.requestIdleCallback = function (callback) {
          var start = Date.now();
          return setTimeout(function () {
            callback({ didTimeout: false, timeRemaining: function () { return Math.max(0, 50 - (Date.now() - start)); } });
          }, 1);
        };
        g.cancelIdleCallback = function (id) { clearTimeout(id); };
      }

      if (g.addEventListener) {
        g.addEventListener("error", function (event) {
          var detail = event.error ? formatValue(event.error) : (event.message || "Error");
          var file = event.filename ? String(event.filename).split("/").pop() : "";
          var loc = file ? " (" + file + ":" + event.lineno + (event.colno ? ":" + event.colno : "") + ")" : "";
          report(detail.indexOf(file) >= 0 && file ? detail : detail + loc);
        });
        // Kept only if nothing handles the promise within a second.
        var pending = typeof Map === "function" ? new Map() : null;
        g.addEventListener("unhandledrejection", function (event) {
          var line = "Unhandled promise rejection: " + formatValue(event.reason);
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

      // The message's own type, when it has one, to tell messages apart.
      function messageKind(args) {
        for (var i = 0; i < args.length; i++) {
          var a = args[i];
          if (a && typeof a === "object") {
            return typeof a.type === "string" ? " (" + a.type.slice(0, 60) + ")" : "";
          }
        }
        return "";
      }
      // What an answer shaped like an error says: { type: "error", error }
      // or { error }, as many extensions reply.
      function errorReply(reply) {
        try {
          if (!reply || typeof reply !== "object") return null;
          var error = reply.error;
          if (reply.type === "error" || (error && (typeof error === "string" || typeof error === "object"))) {
            var text = typeof error === "string" ? error : (error ? formatValue(error) : (reply.message || "error"));
            return String(text).slice(0, 500);
          }
        } catch (e) {}
        return null;
      }

      // Warnings that say something failed are kept too.
      try {
        if (g.console && typeof g.console.warn === "function" && !g.console.warn.__zbrowser) {
          var origConsoleWarn = g.console.warn;
          var wrappedConsoleWarn = function () {
            try {
              var parts = [];
              for (var i = 0; i < arguments.length; i++) parts.push(formatValue(arguments[i]));
              var line = parts.join(" ");
              if (/fail|error|unauthori|denied|cannot|can't|unable|not initiali/i.test(line)) {
                report("[console.warn] " + line);
              }
            } catch (e) {}
            return origConsoleWarn.apply(this, arguments);
          };
          wrappedConsoleWarn.__zbrowser = true;
          g.console.warn = wrappedConsoleWarn;
        }
      } catch (e) {}

      // Tee console.error so caught extension failures still reach Settings > Errors.
      try {
        if (g.console && typeof g.console.error === "function" && !g.console.error.__zbrowser) {
          var origConsoleError = g.console.error;
          var wrappedConsoleError = function () {
            try {
              var parts = [];
              for (var i = 0; i < arguments.length; i++) parts.push(formatValue(arguments[i]));
              if (parts.length) report("[console.error] " + parts.join(" "));
            } catch (e) {}
            return origConsoleError.apply(this, arguments);
          };
          wrappedConsoleError.__zbrowser = true;
          g.console.error = wrappedConsoleError;
        }
      } catch (e) {}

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
      function rejected(message) {
        return function () {
          return Promise.reject(new Error(message));
        };
      }
      function defineOn(target, name, value) {
        if (!target) return false;
        try {
          Object.defineProperty(target, name, {
            value: value, configurable: true, writable: true, enumerable: true
          });
          if (target[name] === value) return true;
        } catch (e) {}
        try {
          target[name] = value;
          if (target[name] === value) return true;
        } catch (e) {}
        return false;
      }
      // WebKit's JSWebExtensionAPI* host objects silently ignore
      // Object.defineProperty on the instance. Fall back to their prototype
      // so missing members appear on both `chrome` and `browser` without
      // replacing either global (which WebKit uses to dispatch native events).
      function fill(object, name, value) {
        if (!object) return false;
        try { if (object[name] !== undefined) return false; } catch (e) { return false; }
        if (defineOn(object, name, value)) return true;
        try {
          var proto = Object.getPrototypeOf(object);
          if (proto && proto !== Object.prototype && proto[name] === undefined) {
            return defineOn(proto, name, value);
          }
        } catch (e) {}
        return false;
      }
      function chromeSetting(defaultValue) {
        return {
          get: resolved({ value: defaultValue, levelOfControl: "not_controllable" }),
          set: resolved(undefined),
          clear: resolved(undefined),
          onChange: event()
        };
      }
      function managedStorageArea() {
        var readEmpty = function (keys) {
          var out = {};
          if (keys && typeof keys === "object" && !Array.isArray(keys)) {
            var names = Object.keys(keys);
            for (var i = 0; i < names.length; i++) out[names[i]] = keys[names[i]];
          }
          var last = arguments[arguments.length - 1];
          if (typeof last === "function") later(last, [out]);
          return Promise.resolve(out);
        };
        return {
          get: readEmpty,
          getKeys: resolved([]),
          getBytesInUse: resolved(0),
          set: rejected("storage.managed is read-only"),
          remove: rejected("storage.managed is read-only"),
          clear: rejected("storage.managed is read-only"),
          onChanged: event()
        };
      }

      var resourceTypes = {
        MAIN_FRAME: "main_frame", SUB_FRAME: "sub_frame", STYLESHEET: "stylesheet",
        SCRIPT: "script", IMAGE: "image", FONT: "font", OBJECT: "object",
        XMLHTTPREQUEST: "xmlhttprequest", PING: "ping", CSP_REPORT: "csp_report",
        MEDIA: "media", WEBSOCKET: "websocket", WEBTRANSPORT: "webtransport",
        WEBBUNDLE: "webbundle", OTHER: "other"
      };
      var requestEvents = [
        "onBeforeRequest", "onBeforeSendHeaders", "onSendHeaders", "onHeadersReceived", "onAuthRequired",
        "onResponseStarted", "onBeforeRedirect", "onCompleted", "onErrorOccurred"
      ];
      var navEvents = [
        "onBeforeNavigate", "onCommitted", "onDOMContentLoaded", "onCompleted",
        "onErrorOccurred", "onCreatedNavigationTarget", "onReferenceFragmentUpdated",
        "onTabReplaced", "onHistoryStateUpdated"
      ];
      var webRequestTargets = typeof WeakSet === "function" ? new WeakSet() : null;
      function stripBlocking(spec) {
        return Array.isArray(spec)
          ? spec.filter(function (s) { return s !== "blocking" && s !== "asyncBlocking"; })
          : spec;
      }

      function wrapWebRequestEvent(target, name) {
        var add = target.addListener;
        if (typeof add !== "function" || add.__zbrowser) return;
        if (add.__zbrowserProto) {
          if (webRequestTargets) webRequestTargets.add(target);
          return;
        }
        var watching = function (callback, filter, spec) {
          var options = stripBlocking(spec);
          try {
            return options === undefined ? add.call(target, callback, filter) : add.call(target, callback, filter, options);
          } catch (e) {
            report("webRequest." + name + ": " + formatValue(e));
          }
        };
        watching.__zbrowser = true;
        if (defineOn(target, "addListener", watching)) return;
        // WebKit's event objects share a prototype whose addListener can be
        // wrapped once, filtering only registered webRequest event targets.
        if (!webRequestTargets) return;
        webRequestTargets.add(target);
        try {
          var proto = Object.getPrototypeOf(target);
          if (!proto || proto === Object.prototype) return;
          var protoAdd = proto.addListener;
          if (typeof protoAdd !== "function" || protoAdd.__zbrowserProto) return;
          var protoWatching = function (callback, filter, spec) {
            if (!webRequestTargets.has(this)) {
              return protoAdd.apply(this, arguments);
            }
            var options = stripBlocking(spec);
            try {
              return options === undefined ? protoAdd.call(this, callback, filter) : protoAdd.call(this, callback, filter, options);
            } catch (e) {
              report("webRequest.addListener: " + formatValue(e));
            }
          };
          protoWatching.__zbrowserProto = true;
          defineOn(proto, "addListener", protoWatching);
        } catch (e) {}
      }

      // Labels already reported as returning no promise, once each.
      var returnedNothing = {};
      // In the background: a kind of message none of its listeners
      // answered, once per kind, with who sent it.
      var pendingChecks = {}, unanswered = {};
      function noteAnswer(message, sender, answered) {
        if (!isBackgroundPage || typeof setTimeout !== "function") return;
        if (!message || typeof message !== "object" || typeof message.type !== "string") return;
        var type = message.type.slice(0, 60);
        var check = pendingChecks[type];
        if (!check) {
          check = pendingChecks[type] = { answered: false, listeners: 0 };
          setTimeout(function () {
            delete pendingChecks[type];
            if (check.answered || unanswered[type]) return;
            unanswered[type] = true;
            var from = "";
            try {
              var own = (g.chrome && g.chrome.runtime && g.chrome.runtime.id) || "";
              from = " (from " + String((sender && (sender.url || sender.origin)) || "?").slice(0, 120)
                + ", " + (sender && sender.id === own ? "same extension" : "id " + String(sender && sender.id)) + ")";
            } catch (e) {}
            report("runtime.onMessage (" + type + "): none of its " + check.listeners + " listeners answered" + from);
          }, 100);
        }
        check.listeners++;
        if (answered) check.answered = true;
      }
      // A listener that throws, or whose promise fails, is kept too:
      // the extension's own message code often swallows it.
      // WebKit leaves documentId out of a content script's sender, and
      // ignores it as a tabs.sendMessage target. An extension that replies
      // per document (Dark Reader) then reaches every frame of the tab, and
      // what it meant for an iframe undoes the page. The background gets a
      // stand-in id naming the tab and frame, and tabs.sendMessage turns
      // it back into that frame.
      function giveDocumentId(sender) {
        try {
          if (!sender || typeof sender !== "object" || sender.documentId != null) return;
          if (!sender.tab || typeof sender.tab.id !== "number" || typeof sender.frameId !== "number") return;
          var id = "zbrowser-doc-" + sender.tab.id + "-" + sender.frameId;
          try { Object.defineProperty(sender, "documentId", { value: id, configurable: true, writable: true, enumerable: true }); } catch (e) {}
          try { if (sender.documentId !== id) sender.documentId = id; } catch (e) {}
        } catch (e) {}
      }
      function wrapListenerEvent(owner, label) {
        try {
          var evt = owner && owner.onMessage;
          if (!evt || typeof evt.addListener !== "function" || evt.addListener.__zbrowser) return;
          var originals = typeof WeakMap === "function" ? new WeakMap() : null;
          if (!originals) return;
          var add = evt.addListener, remove = evt.removeListener, has = evt.hasListener;
          var wrappedAdd = function (listener) {
            if (typeof listener !== "function") return add.apply(this, arguments);
            var wrapper = originals.get(listener);
            if (!wrapper) {
              wrapper = function (message) {
                if (message && typeof message === "object"
                    && (message.__zbrowserPing === true || typeof message.__zbrowserNote === "string")) {
                  try { return listener.apply(this, arguments); } catch (e) { return undefined; }
                }
                var kind = message && typeof message === "object" && typeof message.type === "string"
                  ? " (" + message.type.slice(0, 60) + ")" : "";
                if (isBackgroundPage) giveDocumentId(arguments[1]);
                var result;
                try {
                  result = listener.apply(this, arguments);
                } catch (e) {
                  report(label + kind + " listener threw: " + formatValue(e));
                  throw e;
                }
                try { noteAnswer(message, arguments[1], result !== undefined && result !== false); } catch (e) {}
                if (result && typeof result.then === "function") {
                  try {
                    result.then(null, function (err) {
                      report(label + kind + " listener failed: " + formatValue(err));
                    });
                  } catch (e) {}
                }
                return result;
              };
              originals.set(listener, wrapper);
            }
            var args = Array.prototype.slice.call(arguments);
            args[0] = wrapper;
            return add.apply(this, args);
          };
          wrappedAdd.__zbrowser = true;
          var wrappedRemove = function (listener) {
            var wrapper = typeof listener === "function" && originals.get(listener);
            return remove.apply(this, wrapper ? [wrapper] : arguments);
          };
          var wrappedHas = function (listener) {
            var wrapper = typeof listener === "function" && originals.get(listener);
            return has.apply(this, wrapper ? [wrapper] : arguments);
          };
          if (!defineOn(evt, "addListener", wrappedAdd)) return;
          if (typeof remove === "function") defineOn(evt, "removeListener", wrappedRemove);
          if (typeof has === "function") defineOn(evt, "hasListener", wrappedHas);
        } catch (e) {}
      }

      // A popup can open before the background has added its listeners,
      // and WebKit then answers its first message with nothing, which
      // extensions take as broken. Extension pages hold their messages
      // until the background answers a check.
      var backgroundReady = false, waitingForBackground = null, firstSendNoted = false;
      function waitForBackground(orig, self) {
        if (waitingForBackground) return waitingForBackground;
        var started = Date.now(), tries = 0;
        waitingForBackground = new Promise(function (resolve) {
          var finished = false;
          function finish(note) {
            if (finished) return;
            finished = true;
            backgroundReady = true;
            if (note) report(note);
            resolve();
          }
          function seconds() { return ((Date.now() - started) / 1000).toFixed(1); }
          function again() {
            if (finished) return;
            if (Date.now() - started >= 10000) {
              finish("runtime.sendMessage: the background didn't answer for 10 seconds");
            } else {
              setTimeout(attempt, 250);
            }
          }
          function attempt() {
            if (finished) return;
            tries++;
            var ping;
            try { ping = orig.call(self, { __zbrowserPing: true }); } catch (e) { ping = null; }
            if (!ping || typeof ping.then !== "function") { finish("runtime.sendMessage: couldn't check the background"); return; }
            var settled = false;
            var timer = setTimeout(function () { if (!settled) { settled = true; again(); } }, 2000);
            ping.then(function (reply) {
              if (reply !== undefined) {
                finish(tries > 1 ? "runtime.sendMessage: waited " + seconds() + " s for the background to start"
                  : "runtime.sendMessage: the background was already running");
              } else if (!settled) { settled = true; clearTimeout(timer); again(); }
            }, function () {
              if (!settled) { settled = true; clearTimeout(timer); again(); }
            });
          }
          if (typeof setTimeout !== "function") { finish(null); return; }
          attempt();
        });
        return waitingForBackground;
      }

      function wrapMessaging(runtime) {
        if (!runtime) return;
        wrapListenerEvent(runtime, "runtime.onMessage");
        if (isBackgroundPage) {
          // Answers the pages' check once its scripts have all run.
          try {
            var loadedYet = false;
            var loaded = new Promise(function (resolve) {
              if (typeof document === "undefined" || document.readyState === "complete") { loadedYet = true; resolve(true); return; }
              g.addEventListener("load", function () { loadedYet = true; resolve(true); }, { once: true });
            });
            // Notes what reaches the background, once per kind, so the log
            // shows whether pages' messages arrive at all.
            var pingNoted = false, arrived = {}, arrivedCount = 0, notesCount = 0;
            runtime.onMessage.addListener(function (message, sender) {
              if (message && typeof message === "object" && message.__zbrowserPing === true) {
                if (!pingNoted) {
                  pingNoted = true;
                  report("background got the pages' check" + (loadedYet ? "" : ", answering once its scripts have loaded"));
                }
                return loaded;
              }
              if (message && typeof message === "object" && typeof message.__zbrowserNote === "string") {
                if (!arrived["note:" + message.__zbrowserNote] && notesCount < 40) {
                  arrived["note:" + message.__zbrowserNote] = true;
                  notesCount++;
                  report("content script: " + message.__zbrowserNote.slice(0, 200));
                }
                return undefined;
              }
              try {
                var kind = message && typeof message === "object" && typeof message.type === "string"
                  ? message.type.slice(0, 60) : typeof message;
                if (!arrived[kind] && arrivedCount < 12) {
                  arrived[kind] = true;
                  arrivedCount++;
                  var from = String((sender && sender.url) || "?").replace(/^[a-z-]+:\/\/[^\/]+/, "").slice(0, 80);
                  report("background got " + kind + " from " + from);
                }
              } catch (e) {}
              return undefined;
            });
          } catch (e) {}
          // Notes the first ports opened to the background, with the tab and
          // frame WebKit says each came from, and the first kinds of message
          // on them: what one frame sends another (an autofill list to its
          // page) is often relayed this way.
          try {
            if (runtime.onConnect && typeof runtime.onConnect.addListener === "function") {
              var portsNoted = 0, portKinds = {}, portKindsCount = 0;
              runtime.onConnect.addListener(function (port) {
                try {
                  var sender = (port && port.sender) || {};
                  var where = String(sender.url || "?").replace(/^[a-z-]+:\/\/[^\/]+/, "").replace(/[?#].*$/, "").slice(0, 60)
                    + " (tab " + (sender.tab && sender.tab.id != null ? sender.tab.id : "none")
                    + ", frame " + (sender.frameId != null ? sender.frameId : "?") + ")";
                  if (portsNoted < 16 && port.name !== "__zbrowser-relay") {
                    portsNoted++;
                    report("background: port \"" + String(port.name || "").slice(0, 60) + "\" opened from " + where);
                  }
                  port.onMessage.addListener(function (message) {
                    try {
                      var kind = message && typeof message === "object" && typeof message.type === "string" ? message.type.slice(0, 40) : typeof message;
                      var inner = message && message.payload && typeof message.payload.type === "string" ? " carrying " + message.payload.type.slice(0, 40) : "";
                      var key = kind + inner + where;
                      if (portKinds[key] || portKindsCount >= 24) return;
                      portKinds[key] = true;
                      portKindsCount++;
                      var target = message && typeof message.forwardTo === "string" ? ", for \"" + message.forwardTo.slice(0, 60) + "\"" : "";
                      report("background: port message " + kind + inner + " from " + where + target);
                    } catch (e) {}
                  });
                } catch (e) {}
              });
            }
          } catch (e) {}
          // The background half of the content scripts' backup route: each
          // tabs.sendMessage also goes, tagged, over the target frames'
          // relay ports.
          try {
            if (!g.__zbrowserRelay && runtime.onConnect && typeof runtime.onConnect.addListener === "function") {
              g.__zbrowserRelay = true;
              var relayPorts = [], waiting = [];
              var matches = function (entry, tabId, frameId) {
                return entry.tab === tabId && (frameId === null || entry.frame === frameId);
              };
              runtime.onConnect.addListener(function (port) {
                try {
                  if (!port || port.name !== "__zbrowser-relay") return;
                  var sender = port.sender || {};
                  var entry = { port: port, tab: sender.tab ? sender.tab.id : null, frame: sender.frameId };
                  relayPorts.push(entry);
                  var now = Date.now();
                  waiting = waiting.filter(function (item) {
                    if (now - item.at > 15000) return false;
                    if (!matches(entry, item.tab, item.frame)) return true;
                    try { port.postMessage(item.packet); } catch (e) {}
                    return item.frame === null;
                  });
                  port.onDisconnect.addListener(function () {
                    var index = relayPorts.indexOf(entry);
                    if (index >= 0) relayPorts.splice(index, 1);
                  });
                } catch (e) {}
              });
              runtime.onMessage.addListener(function (message, sender) {
                if (!message || typeof message !== "object" || message.__zbrowserRelayCheck !== true) return undefined;
                var tabId = sender && sender.tab ? sender.tab.id : null, frameId = sender && sender.frameId != null ? sender.frameId : null;
                return Promise.resolve({ connected: relayPorts.some(function (entry) { return entry.tab === tabId && entry.frame === frameId; }) });
              });
              var relayCount = 0;
              var wrapTabsSend = function (orig, owner) {
                var wrapped = function (tabId, message, options) {
                  var args = Array.prototype.slice.call(arguments);
                  try {
                    if (options && typeof options === "object" && "documentId" in options) {
                      var target = {};
                      for (var name in options) if (name !== "documentId" && Object.prototype.hasOwnProperty.call(options, name)) target[name] = options[name];
                      var stand = /^zbrowser-doc-(-?\d+)-(\d+)$/.exec(String(options.documentId));
                      if (stand && Number(stand[1]) === tabId) target.frameId = Number(stand[2]);
                      args[2] = options = target;
                    }
                  } catch (e) {}
                  var id = null;
                  try {
                    if (typeof tabId === "number" && message && typeof message === "object" && !Array.isArray(message)
                        && Object.getPrototypeOf(message) === Object.prototype) {
                      id = "r" + Date.now().toString(36) + "-" + (++relayCount);
                      var tagged = {};
                      for (var key in message) if (Object.prototype.hasOwnProperty.call(message, key)) tagged[key] = message[key];
                      tagged.__zbrowserRelayId = id;
                      args[1] = tagged;
                    }
                  } catch (e) { id = null; args[1] = message; }
                  var result = orig.apply(this && this !== g ? this : owner, args);
                  try {
                    var frameId = options && typeof options === "object" && options.frameId != null ? options.frameId : null;
                    var targets = id === null ? [] : relayPorts.filter(function (entry) { return matches(entry, tabId, frameId); });
                    var packet = { __zbrowserRelay: id, message: args[1], at: Date.now() };
                    targets.forEach(function (entry) {
                      try { entry.port.postMessage(packet); } catch (e) {}
                    });
                    // No port for that frame yet: keep the copy a while for
                    // when one opens. Pages drop copies older than themselves.
                    if (id !== null && targets.length === 0) {
                      waiting.push({ tab: tabId, frame: frameId, packet: packet, at: Date.now() });
                      if (waiting.length > 20) waiting.shift();
                    }
                  } catch (e) {}
                  return result;
                };
                wrapped.__zbrowserRelay = true;
                return wrapped;
              };
              [g.browser, g.chrome].forEach(function (candidate) {
                try {
                  var tabs = candidate && candidate.tabs;
                  if (!tabs || typeof tabs.sendMessage !== "function" || tabs.sendMessage.__zbrowserRelay) return;
                  defineOn(tabs, "sendMessage", wrapTabsSend(tabs.sendMessage, tabs));
                  var proto = Object.getPrototypeOf(tabs);
                  if (proto && proto !== Object.prototype && typeof proto.sendMessage === "function" && !proto.sendMessage.__zbrowserRelay) {
                    defineOn(proto, "sendMessage", wrapTabsSend(proto.sendMessage, tabs));
                  }
                } catch (e) {}
              });
            }
          } catch (e) {}
        }
        var wrapMethod = function (methodName, wrapperFactory) {
          var fn = runtime[methodName];
          if (typeof fn !== "function" || fn.__zbrowser) return;
          var wrapped = wrapperFactory(fn);
          wrapped.__zbrowser = true;
          defineOn(runtime, methodName, wrapped);
          // Also on the prototype: WebKit can hand out a fresh runtime
          // object later, without what was added to this one.
          try {
            var proto = Object.getPrototypeOf(runtime);
            if (proto && proto !== Object.prototype && typeof proto[methodName] === "function" && !proto[methodName].__zbrowser) {
              var protoWrapped = wrapperFactory(proto[methodName]);
              protoWrapped.__zbrowser = true;
              defineOn(proto, methodName, protoWrapped);
            }
          } catch (e) {}
        };
        wrapMethod("sendMessage", function (orig) {
          var watched = function () {
            var args = Array.prototype.slice.call(arguments);
            var lastIdx = args.length - 1;
            var hasCallback = lastIdx >= 0 && typeof args[lastIdx] === "function";
            var selfRuntime = this;
            var label = "runtime.sendMessage" + messageKind(args);
            // An answer that is itself an error, or none at all, is often
            // why a popup gives up: the extension rarely says so itself.
            var settled = false;
            var timer = typeof setTimeout === "function" ? setTimeout(function () {
              if (!settled) report(label + ": no answer after 10 seconds");
            }, 10000) : null;
            var answered = function (reply, lastError) {
              settled = true;
              if (timer !== null) { try { clearTimeout(timer); } catch (e) {} }
              var problem = errorReply(reply);
              if (problem) report(label + " was answered with an error: " + problem);
              else if (reply === undefined && !(lastError && lastError.message) && isExtensionPage && !isBackgroundPage
                       && label !== "runtime.sendMessage" && !returnedNothing["nothing:" + label]) {
                returnedNothing["nothing:" + label] = true;
                report(label + " was answered with nothing");
              }
            };
            if (hasCallback) {
              var cb = args[lastIdx];
              args[lastIdx] = function (reply) {
                try {
                  var err = selfRuntime && selfRuntime.lastError;
                  answered(reply, err);
                  if (err && err.message) report(label + ": " + err.message);
                } catch (e) {}
                return cb.apply(this, arguments);
              };
            }
            var result;
            try {
              result = orig.apply(this, args);
            } catch (e) {
              settled = true;
              report(label + " threw: " + formatValue(e));
              throw e;
            }
            if (!hasCallback && result && typeof result.then === "function") {
              result.then(answered, function (err) {
                settled = true;
                if (timer !== null) { try { clearTimeout(timer); } catch (e) {} }
                report(label + " rejected: " + formatValue(err));
              });
            } else if (!hasCallback) {
              settled = true;
              if (timer !== null) { try { clearTimeout(timer); } catch (e) {} }
              // WebKit gives a promise when there's no callback; without
              // one, a caller that awaits it reads no answer at all.
              if (!returnedNothing[label]) {
                returnedNothing[label] = true;
                report(label + " returned " + (result === undefined ? "nothing" : typeof result) + " instead of a promise");
              }
            }
            return result;
          };
          return function () {
            if (!firstSendNoted && where !== "zbrowser-errors.html") {
              firstSendNoted = true;
              report("first runtime.sendMessage" + messageKind(Array.prototype.slice.call(arguments))
                + (isExtensionPage && !isBackgroundPage && !backgroundReady ? ", held until the background answers" : ", sent straight away"));
            }
            if (!isExtensionPage || isBackgroundPage || backgroundReady) return watched.apply(this, arguments);
            var self = this, args = arguments;
            var wait = waitForBackground(orig, self);
            if (args.length > 0 && typeof args[args.length - 1] === "function") {
              wait.then(function () { watched.apply(self, args); });
              return undefined;
            }
            return wait.then(function () { return watched.apply(self, args); });
          };
        });
        wrapMethod("connect", function (orig) {
          return function () {
            var port;
            try {
              port = orig.apply(this, arguments);
            } catch (e) {
              report("runtime.connect threw: " + formatValue(e));
              throw e;
            }
            try {
              if (port && port.onDisconnect && typeof port.onDisconnect.addListener === "function") {
                var selfRuntime = this;
                port.onDisconnect.addListener(function (p) {
                  try {
                    var err = (p && p.error) || (selfRuntime && selfRuntime.lastError);
                    if (err && err.message) report("runtime.connect (" + (port.name || "port") + "): " + err.message);
                  } catch (e) {}
                });
              }
            } catch (e) {}
            return port;
          };
        });
      }

      // Files an extension injects get the content-script stand-ins first,
      // as its manifest's content scripts do.
      // Files injected into the page's own world get only the idle stand-ins.
      var contentHelper = "zbrowser-content.js", pageHelper = "zbrowser-idle.js";
      function withContentHelper(details) {
        try {
          if (!details || typeof details !== "object" || !Array.isArray(details.files) || !details.files.length) return details;
          var helper = String(details.world || "").toUpperCase() === "MAIN" ? pageHelper : contentHelper;
          for (var i = 0; i < details.files.length; i++) {
            if (String(details.files[i]).replace(/^\//, "") === helper) return details;
          }
          var copy = {};
          for (var key in details) copy[key] = details[key];
          copy.files = [helper].concat(details.files);
          return copy;
        } catch (e) { return details; }
      }
      function injecting(original) {
        var wrapped = function () {
          var args = Array.prototype.slice.call(arguments);
          if (args.length) args[0] = withContentHelper(args[0]);
          return original.apply(this, args);
        };
        wrapped.__zbrowser = true;
        return wrapped;
      }
      function wrapExecuteScript(scripting) {
        try {
          var fn = scripting.executeScript;
          if (typeof fn !== "function" || fn.__zbrowser) return;
          defineOn(scripting, "executeScript", injecting(fn));
          var proto = Object.getPrototypeOf(scripting);
          if (proto && proto !== Object.prototype && typeof proto.executeScript === "function" && !proto.executeScript.__zbrowser) {
            defineOn(proto, "executeScript", injecting(proto.executeScript));
          }
        } catch (e) {}
      }

      // The layer asks for nativeMessaging only for its own line to the app.
      // To the extension it doesn't exist: an extension that sees it keeps
      // trying to reach its desktop app, which iOS doesn't have.
      function withoutNative(list) {
        return Array.isArray(list) ? list.filter(function (name) { return name !== "nativeMessaging"; }) : list;
      }
      function hideNativeMessaging(api) {
        var runtime = api.runtime;
        ["sendNativeMessage", "connectNative"].forEach(function (name) {
          try {
            if (runtime[name] === undefined) return;
            defineOn(runtime, name, undefined);
            var proto = Object.getPrototypeOf(runtime);
            if (proto && proto !== Object.prototype && proto[name] !== undefined) defineOn(proto, name, undefined);
          } catch (e) {}
        });
        try {
          var getManifest = runtime.getManifest;
          if (typeof getManifest === "function" && !getManifest.__zbrowser) {
            var shown = function () {
              var m = getManifest.apply(runtime, arguments);
              if (!m || !Array.isArray(m.permissions) || m.permissions.indexOf("nativeMessaging") < 0) return m;
              var copy = {};
              for (var key in m) copy[key] = m[key];
              copy.permissions = withoutNative(m.permissions);
              return copy;
            };
            shown.__zbrowser = true;
            defineOn(runtime, "getManifest", shown);
          }
        } catch (e) {}
        var permissions = api.permissions;
        if (!permissions) return;
        try {
          var contains = permissions.contains;
          if (typeof contains === "function" && !contains.__zbrowser) {
            var checked = function (details, callback) {
              var asksNative = details && Array.isArray(details.permissions) && details.permissions.indexOf("nativeMessaging") >= 0;
              if (!asksNative) return contains.apply(permissions, arguments);
              if (typeof callback === "function") later(callback, [false]);
              return Promise.resolve(false);
            };
            checked.__zbrowser = true;
            defineOn(permissions, "contains", checked);
          }
          var getAll = permissions.getAll;
          if (typeof getAll === "function" && !getAll.__zbrowser) {
            var listed = function (callback) {
              var clean = function (all) {
                if (!all || !Array.isArray(all.permissions)) return all;
                var copy = {};
                for (var key in all) copy[key] = all[key];
                copy.permissions = withoutNative(all.permissions);
                return copy;
              };
              if (typeof callback === "function") {
                return getAll.call(permissions, function (all) { callback(clean(all)); });
              }
              var result = getAll.call(permissions);
              return result && typeof result.then === "function" ? result.then(clean) : result;
            };
            listed.__zbrowser = true;
            defineOn(permissions, "getAll", listed);
          }
        } catch (e) {}
      }

      var patched = typeof WeakSet === "function" ? new WeakSet() : null;
      // WebKit may drop an API object nothing holds and make a new one,
      // without the layer's changes, the next time a page reads it. The
      // layer holds every object it touches so pages keep getting them.
      var kept = [];
      function keep(api) {
        var names = ["runtime", "extension", "storage", "tabs", "windows", "i18n", "scripting", "permissions",
          "action", "browserAction", "pageAction", "alarms", "cookies", "commands", "contextMenus", "menus",
          "notifications", "webNavigation", "webRequest", "declarativeNetRequest", "devtools", "sidePanel", "offscreen"];
        try { for (var key in api) if (names.indexOf(key) < 0) names.push(key); } catch (e) {}
        kept.push(api);
        names.forEach(function (name) {
          try {
            var space = api[name];
            if (!space || (typeof space !== "object" && typeof space !== "function")) return;
            kept.push(space);
            for (var member in space) {
              if (!/^on[A-Z]/.test(member)) continue;
              try { var evt = space[member]; if (evt && typeof evt === "object") kept.push(evt); } catch (e) {}
            }
            if (space.local && typeof space.local === "object") kept.push(space.local);
            ["onMessage", "onConnect", "onMessageExternal", "onConnectExternal", "onInstalled", "onStartup"].forEach(function (name) {
              try { var evt = space[name]; if (evt && typeof evt === "object") kept.push(evt); } catch (e) {}
            });
          } catch (e) {}
        });
        g.__zbrowserKept = kept;
      }
      function patch(api) {
        if (!api || typeof api !== "object") return;
        if (patched) {
          if (patched.has(api)) return;
          patched.add(api);
        }
        try { keep(api); } catch (e) {}
        var runtime = api.runtime;
        if (runtime) {
          ["onUpdateAvailable", "onRestartRequired", "onSuspend", "onSuspendCanceled", "onBrowserUpdateAvailable", "onUserScriptMessage", "onUserScriptConnect"]
            .forEach(function (name) { fill(runtime, name, event()); });
          fill(runtime, "requestUpdateCheck", function () {
            var last = arguments[arguments.length - 1];
            if (typeof last === "function") later(last, ["no_update", {}]);
            return Promise.resolve({ status: "no_update", version: "" });
          });
          fill(runtime, "setUninstallURL", resolved(undefined));
          fill(runtime, "getContexts", resolved([]));
          fill(runtime, "OnInstalledReason", {
            INSTALL: "install", UPDATE: "update", CHROME_UPDATE: "chrome_update", SHARED_MODULE_UPDATE: "shared_module_update"
          });
          fill(runtime, "OnRestartRequiredReason", {
            APP_UPDATE: "app_update", OS_UPDATE: "os_update", PERIODIC: "periodic"
          });
          fill(runtime, "ContextType", {
            TAB: "TAB", POPUP: "POPUP", BACKGROUND: "BACKGROUND",
            OFFSCREEN_DOCUMENT: "OFFSCREEN_DOCUMENT", SIDE_PANEL: "SIDE_PANEL"
          });
          fill(runtime, "PlatformOs", {
            MAC: "mac", WIN: "win", ANDROID: "android", CROS: "cros",
            LINUX: "linux", OPENBSD: "openbsd", FUCHSIA: "fuchsia"
          });
          fill(runtime, "PlatformArch", {
            ARM: "arm", ARM64: "arm64", X86_32: "x86-32", X86_64: "x86-64", MIPS: "mips", MIPS64: "mips64"
          });
          wrapMessaging(runtime);
          hideNativeMessaging(api);
          if (typeof runtime.reload === "function" && !runtime.reload.__zbrowser) {
            var origReload = runtime.reload;
            var heldReload = function () {
              var self = this, args = arguments;
              report("runtime.reload: the extension restarted itself");
              if (typeof setTimeout !== "function") return origReload.apply(self, args);
              setTimeout(function () { origReload.apply(self, args); }, 500);
            };
            heldReload.__zbrowser = true;
            defineOn(runtime, "reload", heldReload);
          }
          // A popup that can't see the tab it was opened on shows nothing for
          // it ("not a website"). Notes what the active-tab lookup returned
          // when it isn't a usable website address: no addresses noted.
          if (isExtensionPage && !isBackgroundPage) {
            var queryNotes = 0;
            [g.browser, g.chrome].forEach(function (candidate) {
              try {
                var tabs = candidate && candidate.tabs;
                if (!tabs || typeof tabs.query !== "function" || tabs.query.__zbrowser) return;
                var origQuery = tabs.query;
                var watchedQuery = function (info) {
                  var result = origQuery.apply(this && this !== g ? this : tabs, arguments);
                  try {
                    if (info && info.active === true && result && typeof result.then === "function") {
                      result.then(function (found) {
                        if (queryNotes >= 4) return;
                        var tab = found && found[0];
                        var address = tab && typeof tab.url === "string" ? tab.url : "";
                        if (/^https?:\/\/[^\/]/.test(address)) return;
                        queryNotes++;
                        var where = String(location.pathname || "").slice(0, 60);
                        report("tabs.query for the active tab from " + where + ": "
                          + (!tab ? (found && found.length === 0 ? "no tab" : "nothing back")
                            : "tab " + tab.id + " in window " + tab.windowId + ", private " + (tab.incognito ? "yes" : "no")
                              + ", address " + (address ? address.split(":")[0] + " (not a website)" : "hidden")));
                      }, function () {});
                    }
                  } catch (e) {}
                  return result;
                };
                watchedQuery.__zbrowser = true;
                defineOn(tabs, "query", watchedQuery);
              } catch (e) {}
            });
          }
        }
        if (api.extension) {
          fill(api.extension, "isAllowedFileSchemeAccess", resolved(false));
          fill(api.extension, "isAllowedIncognitoAccess", resolved(false));
        }
        if (api.scripting) {
          fill(api.scripting, "ExecutionWorld", { ISOLATED: "ISOLATED", MAIN: "MAIN" });
          wrapExecuteScript(api.scripting);
        } else if (asks("scripting")) {
          // Not granted: its constants still exist, as code reads them as
          // it loads; calls fail as they would without the permission.
          fill(api, "scripting", {
            ExecutionWorld: { ISOLATED: "ISOLATED", MAIN: "MAIN" },
            executeScript: rejected("scripting isn't allowed for this extension"),
            insertCSS: rejected("scripting isn't allowed for this extension"),
            removeCSS: rejected("scripting isn't allowed for this extension"),
            registerContentScripts: rejected("scripting isn't allowed for this extension"),
            getRegisteredContentScripts: resolved([]),
            unregisterContentScripts: resolved(undefined)
          });
        }
        if (api.storage) {
          fill(api.storage, "managed", managedStorageArea());
        }
        if (api.permissions) {
          fill(api.permissions, "onAdded", event());
          fill(api.permissions, "onRemoved", event());
        }
        if (api.action) {
          fill(api.action, "getUserSettings", resolved({ isOnToolbar: true }));
        }
        if (api.browserAction) {
          fill(api.browserAction, "getUserSettings", resolved({ isOnToolbar: true }));
        }
        if (api.declarativeNetRequest) {
          fill(api.declarativeNetRequest, "DYNAMIC_RULESET_ID", "_dynamic");
          fill(api.declarativeNetRequest, "SESSION_RULESET_ID", "_session");
          fill(api.declarativeNetRequest, "ResourceType", resourceTypes);
          fill(api.declarativeNetRequest, "RuleActionType", {
            BLOCK: "block", REDIRECT: "redirect", ALLOW: "allow",
            UPGRADE_SCHEME: "upgradeScheme", MODIFY_HEADERS: "modifyHeaders",
            ALLOW_ALL_REQUESTS: "allowAllRequests"
          });
          fill(api.declarativeNetRequest, "HeaderOperation", {
            APPEND: "append", SET: "set", REMOVE: "remove"
          });
          fill(api.declarativeNetRequest, "DomainType", {
            FIRST_PARTY: "firstParty", THIRD_PARTY: "thirdParty"
          });
        }
        if (api.webNavigation) {
          navEvents.forEach(function (name) { fill(api.webNavigation, name, event()); });
        }
        if (manifest.commands) {
          fill(api, "commands", { onCommand: event(), getAll: resolved([]) });
          if (api.commands) {
            fill(api.commands, "onCommand", event());
            fill(api.commands, "getAll", resolved([]));
          }
        }
        if (asks("contextMenus") || asks("menus")) {
          var menuTypes = {
            ALL: "all", PAGE: "page", FRAME: "frame", SELECTION: "selection",
            LINK: "link", EDITABLE: "editable", IMAGE: "image", VIDEO: "video",
            AUDIO: "audio", LAUNCHER: "launcher", BROWSER_ACTION: "browser_action",
            PAGE_ACTION: "page_action", ACTION: "action"
          };
          if (api.contextMenus) {
            fill(api.contextMenus, "ContextType", menuTypes);
            fill(api.contextMenus, "onClicked", event());
          }
          if (api.menus) {
            fill(api.menus, "ContextType", menuTypes);
            fill(api.menus, "onClicked", event());
          }
        }
        // Only for extensions that ask for them, so one that checks
        // whether they exist still takes its other way.
        if (asks("offscreen")) fill(api, "offscreen", {
          Reason: {
            TESTING: "TESTING", AUDIO_PLAYBACK: "AUDIO_PLAYBACK",
            IFRAME_SCRIPTING: "IFRAME_SCRIPTING", DOM_SCRAPING: "DOM_SCRAPING",
            BLOBS: "BLOBS", DOM_PARSER: "DOM_PARSER", USER_MEDIA: "USER_MEDIA",
            DISPLAY_MEDIA: "DISPLAY_MEDIA", WEB_RTC: "WEB_RTC", CLIPBOARD: "CLIPBOARD",
            LOCAL_STORAGE: "LOCAL_STORAGE", WORKERS: "WORKERS",
            BATTERY_STATUS: "BATTERY_STATUS", MATCH_MEDIA: "MATCH_MEDIA",
            GEOLOCATION: "GEOLOCATION"
          },
          createDocument: resolved(undefined),
          closeDocument: resolved(undefined),
          hasDocument: resolved(false)
        });
        if (asks("privacy")) fill(api, "privacy", {
          network: {
            networkPredictionEnabled: chromeSetting(false),
            webRTCIPHandlingPolicy: chromeSetting("default")
          },
          services: {
            autofillEnabled: chromeSetting(false),
            autofillAddressEnabled: chromeSetting(false),
            autofillCreditCardEnabled: chromeSetting(false),
            passwordSavingEnabled: chromeSetting(false)
          },
          websites: {
            thirdPartyCookiesAllowed: chromeSetting(false),
            hyperlinkAuditingEnabled: chromeSetting(false),
            referrersEnabled: chromeSetting(true),
            doNotTrackEnabled: chromeSetting(false)
          }
        });
        if (asks("notifications")) fill(api, "notifications", {
          onClicked: event(),
          onClosed: event(),
          onButtonClicked: event(),
          onPermissionLevelChanged: event(),
          onShowSettings: event()
        });
        if (asks("sidePanel") || manifest.side_panel) fill(api, "sidePanel", {
          setOptions: resolved(undefined),
          getOptions: resolved({}),
          setPanelBehavior: resolved(undefined),
          getPanelBehavior: resolved({}),
          open: resolved(undefined),
          onOpened: event(),
          onClosed: event()
        });
        if (manifest.sidebar_action) fill(api, "sidebarAction", {
          setPanel: resolved(undefined), getPanel: resolved(""), open: resolved(undefined),
          close: resolved(undefined), toggle: resolved(undefined), isOpen: resolved(false),
          setTitle: resolved(undefined), getTitle: resolved(""), setIcon: resolved(undefined)
        });
        var webRequest = api.webRequest;
        if (webRequest) {
          fill(webRequest, "ResourceType", resourceTypes);
          fill(webRequest, "OnBeforeRequestOptions", { BLOCKING: "blocking", REQUEST_BODY: "requestBody", EXTRA_HEADERS: "extraHeaders" });
          fill(webRequest, "OnBeforeSendHeadersOptions", { REQUEST_HEADERS: "requestHeaders", BLOCKING: "blocking", EXTRA_HEADERS: "extraHeaders" });
          fill(webRequest, "OnSendHeadersOptions", { REQUEST_HEADERS: "requestHeaders", EXTRA_HEADERS: "extraHeaders" });
          fill(webRequest, "OnHeadersReceivedOptions", { BLOCKING: "blocking", RESPONSE_HEADERS: "responseHeaders", EXTRA_HEADERS: "extraHeaders" });
          fill(webRequest, "OnAuthRequiredOptions", { RESPONSE_HEADERS: "responseHeaders", BLOCKING: "blocking", ASYNC_BLOCKING: "asyncBlocking", EXTRA_HEADERS: "extraHeaders" });
          fill(webRequest, "OnResponseStartedOptions", { RESPONSE_HEADERS: "responseHeaders", EXTRA_HEADERS: "extraHeaders" });
          fill(webRequest, "OnBeforeRedirectOptions", { RESPONSE_HEADERS: "responseHeaders", EXTRA_HEADERS: "extraHeaders" });
          fill(webRequest, "OnCompletedOptions", { RESPONSE_HEADERS: "responseHeaders", EXTRA_HEADERS: "extraHeaders" });
          fill(webRequest, "OnErrorOccurredOptions", { EXTRA_HEADERS: "extraHeaders" });
          requestEvents.forEach(function (name) {
            var target = webRequest[name];
            if (!target) { fill(webRequest, name, event()); return; }
            wrapWebRequestEvent(target, name);
          });
        }
      }

      try { patch(g.chrome); } catch (e) {}
      try { if (g.browser !== g.chrome) patch(g.browser); } catch (e) {}

      // Some extensions swap the `browser` and `chrome` globals for a locked
      // Proxy once they hold their own reference (Proton Pass does). WebKit
      // delivers messages and events through those globals, so after the
      // swap nothing reaches the page. Extension pages keep the real ones.
      if (isExtensionPage || isBackgroundPage) {
        ["browser", "chrome"].forEach(function (name) {
          try {
            var real = g[name];
            if (!real) return;
            var tried = false, held = false;
            try {
              Object.defineProperty(g, name, {
                configurable: true, enumerable: true,
                get: function () { return real; },
                set: function (value) {
                  if (value === real || tried) return;
                  tried = true;
                  report("kept " + name + " in place: the extension tried to replace it");
                }
              });
              held = g[name] === real;
            } catch (e) {}
            if (!held) {
              try { Object.defineProperty(g, name, { writable: false }); } catch (e) {}
              var d = Object.getOwnPropertyDescriptor(g, name);
              held = !!d && d.writable === false && g[name] === real;
            }
            if (!held) report("couldn't keep " + name + " in place");
          } catch (e) {}
        });
      }

      // Each page notes that the layer ran in it, and whether its messages
      // are watched, for the extension's page in Settings.
      try {
        if (where !== "zbrowser-errors.html" && typeof localStorage !== "undefined") {
          var api = g.browser || g.chrome;
          var send = api && api.runtime && api.runtime.sendMessage;
          localStorage.setItem("zbrowser-seen:" + where, JSON.stringify({
            time: Date.now(), watched: !!(send && send.__zbrowser)
          }));
          report("page " + (typeof location !== "undefined" ? location.protocol : "?")
            + (isBackgroundPage ? " (background)" : isExtensionPage ? " (extension page)" : " (other)")
            + ", same API object: " + (g.browser === g.chrome ? "yes" : "no")
            + (isBackgroundPage ? ", message watch " + (api && api.runtime && api.runtime.onMessage
              && api.runtime.onMessage.addListener && api.runtime.onMessage.addListener.__zbrowser ? "on" : "off") : ""));
          // An extension page inside a website's frame (a password
          // manager's list).
          var inWebsite = false;
          try { inWebsite = isExtensionPage && g.parent && g.parent !== g; } catch (e) { inWebsite = true; }
          if (inWebsite && typeof g.addEventListener === "function") {
            // Extensions check that the page around their own frames is an
            // extension's: Bitwarden's list accepts only chrome-, moz- and
            // safari-web-extension: addresses, and quietly draws nothing for
            // WebKit's webkit-extension:. Here the scheme reads as Safari's;
            // the address itself, and its origin, stay as they are.
            try {
              var protocol = Object.getOwnPropertyDescriptor(URL.prototype, "protocol");
              if (protocol && protocol.get && !protocol.get.__zbrowser) {
                var readProtocol = protocol.get;
                var asSafari = function () {
                  var value = readProtocol.call(this);
                  return value === "webkit-extension:" ? "safari-web-extension:" : value;
                };
                asSafari.__zbrowser = true;
                Object.defineProperty(URL.prototype, "protocol", {
                  get: asSafari, set: protocol.set, configurable: true, enumerable: protocol.enumerable
                });
              }
            } catch (e) {}
          }
          // Says if the page later reads a runtime without the layer's
          // message watch, which would hide its messages from this log.
          if (typeof setTimeout === "function") {
            var firstRuntime = api && api.runtime;
            setTimeout(function () {
              try {
                var now = api && api.runtime;
                var fn = now && now.sendMessage;
                if (fn && !fn.__zbrowser) report("runtime.sendMessage lost the layer's watch after 3 seconds");
                else if (now && now !== firstRuntime) report("the page got a new runtime object, still watched");
              } catch (e) {}
            }, 3000);
          }
        }
      } catch (e) {}
    })();
    """#
}
