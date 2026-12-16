import Observation
import SwiftUI
import WebKit

/// The back camera's flash for web video calls. Call sites rarely offer it,
/// and while a page has the camera the system's flashlight is greyed out.
///
/// The page's own camera track turns it on (`torch`, where WebKit has it);
/// otherwise the camera itself, through AVFoundation. Either way only while
/// the back camera is in use.
@MainActor
@Observable
final class BackFlash {
    static let shared = BackFlash()

    /// The small button over the page.
    var showsPill = false
    /// Where the button was dragged to, from its home spot.
    var pillOffset: CGSize = .zero

    private init() {}

    /// Turns the flash on or off for the page in [model], through the
    /// page's own camera track. The camera can't be reached directly meanwhile:
    /// taking it from the page blacks the call out.
    func set(_ on: Bool, for model: MiniBrowserModel) {
        guard model.isUsingCamera else {
            if on {
                model.showNotice(
                    String(localized: "The flash works while a call uses the back camera."),
                    symbol: "flashlight.off.fill"
                )
            }
            model.backFlashOn = false
            return
        }
        guard let webView = model.webView else { return }
        model.backFlashOn = on
        Task {
            let answer = await Self.askPage(webView, on: on)
            guard on, !answer.hasPrefix("ok") else { return }
            model.backFlashOn = false
            if answer.hasPrefix("front") {
                model.showNotice(
                    String(localized: "Switch to the back camera to use the flash."),
                    symbol: "camera.rotate"
                )
            } else {
                model.showNotice(
                    String(localized: "This site's camera can't use the flash."),
                    symbol: "flashlight.off.fill"
                )
            }
        }
    }

    /// The page's camera stopped: so did its flash.
    func cameraStopped(for model: MiniBrowserModel) {
        model.backFlashOn = false
    }

    // MARK: Page

    /// In every frame: keeps the page's camera tracks, and turns the torch
    /// on or off in this frame and the frames inside it, when asked.
    static let script = """
    (function () {
      if (window.__zbFlash) return;
      var tracks = [];
      function keep(stream) {
        if (stream && stream.getVideoTracks) stream.getVideoTracks().forEach(function (t) { tracks.push(t); });
      }
      function liveTracks() {
        var all = tracks.slice();
        var videos = document.querySelectorAll('video');
        for (var i = 0; i < videos.length; i++) {
          var stream = videos[i].srcObject;
          if (stream && stream.getVideoTracks) all = all.concat(stream.getVideoTracks());
        }
        return all.filter(function (t, i) { return t.readyState === 'live' && all.indexOf(t) === i; });
      }
      async function torch(on) {
        var list = liveTracks(), notes = [], done = false, back = false, front = false;
        for (var i = 0; i < list.length; i++) {
          var track = list[i];
          var settings = track.getSettings ? track.getSettings() : {};
          if (settings.facingMode === 'user') { front = true; continue; }
          back = true;
          var caps = track.getCapabilities ? track.getCapabilities() : {};
          notes.push('caps.torch=' + caps.torch);
          // iOS misreports the torch in getSettings: a constraint taken
          // without an error is the answer.
          try {
            await track.applyConstraints({ advanced: [{ torch: on }] });
            done = true;
          } catch (e) {
            notes.push((e && e.name) || 'error');
          }
        }
        // Frames inside this one answer for their own camera.
        var answers = await askFrames(on);
        if (done || answers.indexOf('ok') >= 0) return 'ok';
        if (front && !back) return 'front';
        if (answers.indexOf('front') >= 0 && !back) return 'front';
        if (!list.length && !answers.length) return 'no tracks';
        return notes.concat(answers.map(function (a) { return 'frame: ' + a; })).join('; ');
      }
      var waiting = null;
      function askFrames(on) {
        var count = window.frames.length;
        if (!count) return Promise.resolve([]);
        return new Promise(function (resolve) {
          var answers = [];
          waiting = function (answer) {
            answers.push(answer);
            if (answers.length >= count) { waiting = null; resolve(answers); }
          };
          for (var f = 0; f < count; f++) {
            try { window.frames[f].postMessage({ __zbTorch: true, on: on }, '*'); } catch (e) {}
          }
          setTimeout(function () { waiting = null; resolve(answers); }, 1500);
        });
      }
      Object.defineProperty(window, '__zbFlash', { value: torch, enumerable: false });
      window.addEventListener('message', function (e) {
        if (!e.data) return;
        if (e.data.__zbTorch === true && e.source === window.parent) {
          torch(!!e.data.on).then(function (answer) {
            try { e.source.postMessage({ __zbTorchAnswer: answer }, '*'); } catch (err) {}
          });
        } else if (e.data.__zbTorchAnswer !== undefined && waiting) {
          waiting(String(e.data.__zbTorchAnswer));
        }
      });
      // The camera, wherever the site takes it: asked for, shown, or sent.
      var proto = window.MediaDevices && MediaDevices.prototype;
      if (proto && proto.getUserMedia) {
        var original = proto.getUserMedia;
        proto.getUserMedia = function getUserMedia() {
          return original.apply(this, arguments).then(function (stream) {
            keep(stream);
            return stream;
          });
        };
      }
      var media = window.HTMLMediaElement && HTMLMediaElement.prototype;
      var srcObject = media && Object.getOwnPropertyDescriptor(media, 'srcObject');
      if (srcObject && srcObject.set) {
        Object.defineProperty(media, 'srcObject', {
          configurable: true, enumerable: srcObject.enumerable,
          get: srcObject.get,
          set: function (value) {
            if (value) keep(value);
            return srcObject.set.call(this, value);
          }
        });
      }
      var peer = window.RTCPeerConnection && RTCPeerConnection.prototype;
      if (peer) {
        ['addTrack', 'addTransceiver'].forEach(function (name) {
          var fn = peer[name];
          if (!fn) return;
          peer[name] = function (track) {
            if (track && track.kind === 'video') tracks.push(track);
            return fn.apply(this, arguments);
          };
        });
        if (peer.addStream) {
          var addStream = peer.addStream;
          peer.addStream = function (stream) { keep(stream); return addStream.apply(this, arguments); };
        }
      }
    })();
    """

    static func addScript(to controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        ))
    }

    /// "ok": done. "front": only the front camera is on. Otherwise, what
    /// the track said.
    private static func askPage(_ webView: WKWebView, on: Bool) async -> String {
        let body = "return window.__zbFlash ? await window.__zbFlash(on) : 'no script';"
        let result = try? await webView.callAsyncJavaScript(body, arguments: ["on": on], in: nil, contentWorld: .page)
        return result as? String ?? "no answer"
    }
}

/// The flash's row in the page menu.
struct BackFlashMenuRow: View {
    let model: MiniBrowserModel
    let ink: Color
    /// Shows the flash as a button on the page; the menu closes.
    let onPopOut: () -> Void

    var body: some View {
        // Read here, so the switch always shows the flash as it is.
        let isOn = model.backFlashOn
        HStack(spacing: 12) {
            MenuRowIcon(systemName: isOn ? "flashlight.on.fill" : "flashlight.off.fill", isOn: isOn)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text("Back flash")
                    .zenFont(16, weight: .medium, design: .rounded)
                if !model.isUsingCamera {
                    Text("While a call uses the back camera")
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button(action: onPopOut) {
                Image(systemName: "pip.exit")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Show the flash button on the page"))
            Toggle("", isOn: Binding(get: { isOn }, set: { BackFlash.shared.set($0, for: model) }))
                .labelsHidden()
                .tint(Palette.switchTint(ink: ink))
                .accessibilityLabel(Text("Back flash"))
        }
        .foregroundStyle(Color.primary)
        .frame(minHeight: 44)
    }
}

/// The flash as a small button over the page: white when on, dark when off.
/// Drag it anywhere; × puts it away.
struct BackFlashPill: View {
    @Bindable private var flash = BackFlash.shared
    let model: MiniBrowserModel?
    var hidden: Bool
    @State private var drag: CGSize = .zero
    @State private var area: CGSize = .zero

    private static let size = CGSize(width: 84, height: 44)
    private static let topInset: CGFloat = 172

    private var isShown: Bool { flash.showsPill && !hidden && model != nil }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if isShown, let model {
                pill(model)
                    .offset(clamped(CGSize(
                        width: flash.pillOffset.width + drag.width,
                        height: flash.pillOffset.height + drag.height
                    )))
                    .padding(.top, Self.topInset)
                    .padding(.trailing, 16)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { area = $0 }
        .animation(.spring(duration: 0.25, bounce: 0), value: isShown)
    }

    private func pill(_ model: MiniBrowserModel) -> some View {
        let isOn = model.backFlashOn
        return HStack(spacing: 2) {
            Button {
                BackFlash.shared.set(!isOn, for: model)
            } label: {
                Image(systemName: isOn ? "flashlight.on.fill" : "flashlight.off.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isOn ? Color.black : Color.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 36, height: 36)
                    .background(isOn ? Color.white : Color.black.opacity(0.75), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(isOn ? 0 : 0.25), lineWidth: 0.5))
                    .shadow(color: isOn ? .white.opacity(0.6) : .clear, radius: 8)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: isOn)
            .animation(.spring(duration: 0.25, bounce: 0.2), value: isOn)
            .accessibilityLabel(Text("Back flash"))
            .accessibilityValue(isOn ? Text("On") : Text("Off"))

            Button {
                flash.showsPill = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.1), in: Circle())
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Hide the flash button"))
        }
        .padding(.leading, 4)
        .padding(.trailing, 2)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .contentShape(Capsule())
        // Ahead of the button, once the finger moves: otherwise the button
        // keeps the touch and the pill only jumps when it's let go. A tap
        // still reaches the button.
        .highPriorityGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { drag = $0.translation }
                .onEnded { value in
                    flash.pillOffset = clamped(CGSize(
                        width: flash.pillOffset.width + value.translation.width,
                        height: flash.pillOffset.height + value.translation.height
                    ))
                    drag = .zero
                }
        )
    }

    /// Keeps the whole button on screen. Its home is the top trailing corner.
    private func clamped(_ offset: CGSize) -> CGSize {
        guard area.width > 0, area.height > 0 else { return offset }
        let minX = -(area.width - Self.size.width - 32)
        let minY = -Self.topInset + 8
        let maxY = max(minY, area.height - Self.topInset - Self.size.height - 8)
        return CGSize(
            width: min(max(offset.width, min(0, minX)), 8),
            height: min(max(offset.height, minY), maxY)
        )
    }
}
