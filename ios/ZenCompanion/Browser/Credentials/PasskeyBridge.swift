import CryptoKit
import Foundation
import WebKit

/// The page side of Z-Browser's passkeys, and the handler behind it.
///
/// The script replaces `navigator.credentials.create/get` for passkey
/// requests (others still go to WebKit) and hands them to the browser. The
/// browser decides everything that matters from what it loaded itself: the
/// page's origin comes from WebKit's frame info, never from the page, so a
/// page can only ever reach its own site's passkeys.
///
/// It runs in frames too: sites such as Google ask for passkeys from a frame
/// of their own inside the page. A frame is answered only when it belongs to
/// the same site as the page around it; any other frame gets a refusal.
enum PasskeyBridge {
    static let handlerName = "zbPasskey"

    static func addScript(to controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        ))
    }

    static let script = #"""
    (function () {
      if (window.__zbPasskeys || !window.isSecureContext || !window.webkit) return;
      var handler = window.webkit.messageHandlers.zbPasskey;
      if (!handler) return;
      var post = handler.postMessage.bind(handler);

      function bytes(source) {
        if (source instanceof ArrayBuffer) return new Uint8Array(source);
        if (ArrayBuffer.isView(source)) return new Uint8Array(source.buffer, source.byteOffset, source.byteLength);
        if (source && typeof source.byteLength === 'number') {
          try { return new Uint8Array(source.buffer || source, source.byteOffset || 0, source.byteLength); } catch (e) {}
        }
        return new Uint8Array(0);
      }
      function toB64(source) {
        var view = bytes(source), text = '';
        for (var i = 0; i < view.length; i++) text += String.fromCharCode(view[i]);
        return btoa(text).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
      }
      function fromB64(text) {
        text = String(text || '').replace(/-/g, '+').replace(/_/g, '/');
        while (text.length % 4) text += '=';
        var raw = atob(text), out = new Uint8Array(raw.length);
        for (var i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
        return out.buffer;
      }
      function ids(list) {
        return (list || []).map(function (entry) { return toB64(entry.id); });
      }

      // Sites that check whether these are the browser's own functions see
      // them as such.
      var disguised = new WeakMap();
      function native(fn, name) {
        disguised.set(fn, 'function ' + name + '() {\n    [native code]\n}');
        return fn;
      }
      function disguiseToString(win) {
        var proto = win.Function && win.Function.prototype;
        if (!proto || proto.toString.__zb) return;
        var original = proto.toString;
        var replaced = function toString() {
          return disguised.has(this) ? disguised.get(this) : original.call(this);
        };
        Object.defineProperty(replaced, '__zb', { value: true });
        disguised.set(replaced, 'function toString() {\n    [native code]\n}');
        try { Object.defineProperty(proto, 'toString', { value: replaced, writable: true, configurable: true }); } catch (e) {}
      }

      // Puts the passkey API into [win]: this page, or a blank frame of the
      // same origin that the page made (some sites read the API from one, to
      // get the browser's own copy). Answers always go through this page's
      // handler, so a frame of another origin, which can't be reached from
      // here, is never answered as this page.
      function install(win) {
        try {
          if (win.__zbPasskeys) return;
          Object.defineProperty(win, '__zbPasskeys', { value: true });
        } catch (e) {
          return;
        }
        disguiseToString(win);
        var nav = win.navigator;

        function error(name, message) {
          return new win.DOMException(message || 'The operation either timed out or was not allowed.', name || 'NotAllowedError');
        }
        function unsupported() {
          return win.Promise.reject(error('NotSupportedError', 'The operation is not supported.'));
        }
        // Without the browser entitlement WebKit may leave the passkey API
        // out altogether; then sites conclude the device has no passkeys.
        // The missing pieces are added here, shaped like the real ones.
        function addClass(name, parent) {
          if (typeof win[name] === 'function') return win[name];
          var made = native(function () { throw new win.TypeError('Illegal constructor'); }, name);
          if (parent) made.prototype = Object.create(parent.prototype, { constructor: { value: made, writable: true, configurable: true } });
          try { Object.defineProperty(made, 'name', { value: name }); } catch (e) {}
          Object.defineProperty(win, name, { value: made, writable: true, configurable: true });
          return made;
        }
        var container = addClass('CredentialsContainer').prototype;
        if (!nav.credentials) {
          if (!container.store) container.store = native(unsupported, 'store');
          if (!container.preventSilentAccess) container.preventSilentAccess = native(function () { return win.Promise.resolve(); }, 'preventSilentAccess');
          var credentials = Object.create(container);
          try {
            Object.defineProperty(win.Navigator.prototype, 'credentials', { get: native(function () { return credentials; }, 'get credentials'), configurable: true, enumerable: true });
          } catch (e) {
            try { Object.defineProperty(nav, 'credentials', { value: credentials, configurable: true }); } catch (e2) {}
          }
        }
        var nativeCreate = container.create || unsupported;
        var nativeGet = container.get || unsupported;
        var Credential = addClass('Credential');
        var PKC = addClass('PublicKeyCredential', Credential);
        var Response = addClass('AuthenticatorResponse');
        addClass('AuthenticatorAttestationResponse', Response);
        addClass('AuthenticatorAssertionResponse', Response);

        function abortable(signal, work) {
          if (signal && signal.aborted) return win.Promise.reject(error('AbortError', 'The operation was aborted.'));
          return new win.Promise(function (resolve, reject) {
            if (signal) signal.addEventListener('abort', function () {
              reject(error('AbortError', 'The operation was aborted.'));
            }, { once: true });
            work().then(resolve, reject);
          });
        }
        function proto(object, type) {
          try { if (win[type]) Object.setPrototypeOf(object, win[type].prototype); } catch (e) {}
          return object;
        }

        function credential(reply, created) {
          var response;
          var json;
          if (created) {
            response = {
              clientDataJSON: fromB64(reply.clientDataJSON),
              attestationObject: fromB64(reply.attestationObject),
              getTransports: function () { return ['internal']; },
              getAuthenticatorData: function () { return fromB64(reply.authenticatorData); },
              getPublicKey: function () { return fromB64(reply.publicKey); },
              getPublicKeyAlgorithm: function () { return -7; }
            };
            json = {
              clientDataJSON: reply.clientDataJSON,
              attestationObject: reply.attestationObject,
              authenticatorData: reply.authenticatorData,
              transports: ['internal'],
              publicKey: reply.publicKey,
              publicKeyAlgorithm: -7
            };
            proto(response, 'AuthenticatorAttestationResponse');
          } else {
            response = {
              clientDataJSON: fromB64(reply.clientDataJSON),
              authenticatorData: fromB64(reply.authenticatorData),
              signature: fromB64(reply.signature),
              userHandle: reply.userHandle ? fromB64(reply.userHandle) : null
            };
            json = {
              clientDataJSON: reply.clientDataJSON,
              authenticatorData: reply.authenticatorData,
              signature: reply.signature,
              userHandle: reply.userHandle || undefined
            };
            proto(response, 'AuthenticatorAssertionResponse');
          }
          var extensions = reply.extensions || {};
          var result = {
            id: reply.id,
            rawId: fromB64(reply.id),
            type: 'public-key',
            authenticatorAttachment: 'platform',
            response: response,
            getClientExtensionResults: function () { return extensions; },
            toJSON: function () {
              return {
                id: reply.id, rawId: reply.id, type: 'public-key', authenticatorAttachment: 'platform',
                clientExtensionResults: extensions, response: json
              };
            }
          };
          return proto(result, 'PublicKeyCredential');
        }

        function ask(message, created) {
          return post(message).then(function (reply) {
            if (!reply || reply.error) throw error(reply && reply.error, reply && reply.message);
            return credential(reply, created);
          });
        }

        container.create = native(function create(options) {
          if (!options || !options.publicKey) return nativeCreate.apply(this, arguments);
          // A silent "upgrade" after a password sign-in: Z-Browser makes
          // passkeys only when asked, so it says no, and the site offers its
          // own button instead.
          if (options.mediation === 'conditional') {
            return win.Promise.reject(error('NotAllowedError'));
          }
          var key = options.publicKey;
          return abortable(options.signal, function () {
            var selection = key.authenticatorSelection || {};
            return ask({
              op: 'create',
              rpId: key.rp && key.rp.id ? String(key.rp.id) : null,
              rpName: key.rp && key.rp.name ? String(key.rp.name) : '',
              userId: toB64(key.user && key.user.id),
              userName: key.user && key.user.name ? String(key.user.name) : '',
              userDisplayName: key.user && key.user.displayName ? String(key.user.displayName) : '',
              challenge: toB64(key.challenge),
              algorithms: (key.pubKeyCredParams || []).map(function (p) { return Number(p.alg); }),
              exclude: ids(key.excludeCredentials),
              attachment: selection.authenticatorAttachment || null,
              credProps: !!(key.extensions && key.extensions.credProps)
            }, true);
          });
        }, 'create');

        container.get = native(function get(options) {
          if (!options || !options.publicKey) return nativeGet.apply(this, arguments);
          var key = options.publicKey;
          // A conditional request waits until the reader picks a passkey
          // from the keyboard bar, as Safari offers it in the QuickType bar.
          var conditional = options.mediation === 'conditional';
          return abortable(options.signal, function () {
            return ask({
              op: 'get',
              conditional: conditional,
              rpId: key.rpId ? String(key.rpId) : null,
              challenge: toB64(key.challenge),
              allow: ids(key.allowCredentials)
            }, false);
          });
        }, 'get');

        function decodeList(list) {
          return (list || []).map(function (entry) {
            var copy = Object.assign({}, entry);
            copy.id = fromB64(entry.id);
            return copy;
          });
        }
        var statics = {
          parseCreationOptionsFromJSON: function (json) {
            var options = Object.assign({}, json);
            options.challenge = fromB64(json.challenge);
            options.user = Object.assign({}, json.user, { id: fromB64(json.user && json.user.id) });
            options.excludeCredentials = decodeList(json.excludeCredentials);
            return options;
          },
          parseRequestOptionsFromJSON: function (json) {
            var options = Object.assign({}, json);
            options.challenge = fromB64(json.challenge);
            options.allowCredentials = decodeList(json.allowCredentials);
            return options;
          },
          isUserVerifyingPlatformAuthenticatorAvailable: function () {
            return win.Promise.resolve(true);
          },
          isConditionalMediationAvailable: function () {
            return win.Promise.resolve(true);
          },
          getClientCapabilities: function () {
            return win.Promise.resolve({
              conditionalCreate: false, conditionalGet: true, hybridTransport: false,
              passkeyPlatformAuthenticator: true, userVerifyingPlatformAuthenticator: true,
              relatedOrigins: false, signalAllAcceptedCredentials: false,
              signalCurrentUserDetails: false, signalUnknownCredential: false
            });
          }
        };
        Object.keys(statics).forEach(function (name) {
          try {
            Object.defineProperty(PKC, name, { value: native(statics[name], name), configurable: true, writable: true });
          } catch (e) {}
        });

        hookFrames(win);
      }

      // A blank frame the page makes gets the API the moment the page
      // reaches into it.
      function hookFrames(win) {
        ['HTMLIFrameElement', 'HTMLFrameElement'].forEach(function (type) {
          var element = win[type];
          if (!element) return;
          ['contentWindow', 'contentDocument'].forEach(function (property) {
            var descriptor = Object.getOwnPropertyDescriptor(element.prototype, property);
            if (!descriptor || !descriptor.get) return;
            var getter = descriptor.get;
            Object.defineProperty(element.prototype, property, {
              configurable: true,
              enumerable: descriptor.enumerable,
              get: native(function () {
                var value = getter.call(this);
                try {
                  var child = property === 'contentWindow' ? value : value && value.defaultView;
                  if (child && child !== win) install(child);
                } catch (e) {}
                return value;
              }, 'get ' + property)
            });
          });
        });
      }

      install(window);
    })();
    """#

    /// The reply for a refused request: a DOMException name and its message.
    static func failure(_ name: String, _ message: String = "") -> [String: Any] {
        ["error": name, "message": message]
    }

    final class Handler: NSObject, WKScriptMessageHandlerWithReply {
        private weak var model: MiniBrowserModel?

        init(model: MiniBrowserModel) {
            self.model = model
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage,
            replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
        ) {
            let origin = message.frameInfo.securityOrigin
            let body = message.body as? [String: Any] ?? [:]
            let isMainFrame = message.frameInfo.isMainFrame
            MainActor.assumeIsolated {
                let top = message.webView?.url
                // Answered exactly once, even if the tab goes away first.
                let answer = DialogAnswer<[String: Any]>(fallback: PasskeyBridge.failure("NotAllowedError")) { reply in
                    replyHandler(reply, nil)
                }
                guard let model, CredentialSettings.shared.passkeysEnabled else {
                    answer.send(PasskeyBridge.failure("NotAllowedError"))
                    return
                }
                var topOrigin: String?
                if !isMainFrame {
                    // A frame of another site never gets an answer, nor one
                    // inside a page that isn't secure itself.
                    guard let top, let topHost = top.host,
                          WebAuthn.isSecure(scheme: top.scheme ?? "", host: topHost),
                          PasskeyRequest.isSameSite(frameHost: origin.host, topHost: topHost) else {
                        answer.send(PasskeyBridge.failure("NotAllowedError"))
                        return
                    }
                    topOrigin = WebAuthn.origin(scheme: top.scheme ?? "https", host: topHost, port: top.port ?? 0)
                }
                let request = PasskeyRequest(
                    body: body,
                    scheme: origin.protocol,
                    host: origin.host,
                    port: origin.port,
                    topOrigin: topOrigin
                )
                PasskeyAuthenticator.shared.handle(request, model: model, answer: answer)
            }
        }
    }
}

/// A page's request, read from the script's message and WebKit's origin.
struct PasskeyRequest {
    let body: [String: Any]
    let scheme: String
    let host: String
    let port: Int
    /// The page's origin, when the request comes from a frame inside it.
    var topOrigin: String?

    var op: String { body["op"] as? String ?? "" }
    var origin: String { WebAuthn.origin(scheme: scheme, host: host, port: port) }

    /// A frame may ask only when it's of the same site as the page:
    /// accounts.google.com inside myaccount.google.com, not another site.
    nonisolated static func isSameSite(frameHost: String, topHost: String) -> Bool {
        guard let frame = WebAuthn.registrableDomain(of: frameHost),
              let top = WebAuthn.registrableDomain(of: topHost) else { return false }
        return frame == top
    }

    /// The site's relying party: the one named, or the page's own host.
    var rpID: String {
        let named = (body["rpId"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        return (named?.isEmpty == false ? named : nil) ?? host.lowercased()
    }

    func data(_ key: String) -> Data? {
        (body[key] as? String).flatMap(Data.init(base64URL:))
    }

    func string(_ key: String) -> String {
        String((body[key] as? String ?? "").prefix(256))
    }

    func ids(_ key: String) -> Set<Data> {
        Set((body[key] as? [String] ?? []).compactMap(Data.init(base64URL:)))
    }
}

/// Answers the passkey requests: checks, asks the reader, signs.
@MainActor
final class PasskeyAuthenticator {
    static let shared = PasskeyAuthenticator()

    private let store = PasskeyStore.shared
    /// One request at a time: a second one while the first waits is refused.
    /// A request left hanging (its tab closed mid-question) stops counting
    /// after two minutes.
    private var busySince: Date?
    private var busy: Bool {
        get { busySince.map { Date().timeIntervalSince($0) < 120 } ?? false }
        set { busySince = newValue ? Date() : nil }
    }

    func handle(_ request: PasskeyRequest, model: MiniBrowserModel, answer: DialogAnswer<[String: Any]>) {
        guard WebAuthn.isSecure(scheme: request.scheme, host: request.host) else {
            answer.send(PasskeyBridge.failure("SecurityError", "Passkeys need a secure page."))
            return
        }
        guard WebAuthn.isValid(rpID: request.rpID, forHost: request.host) else {
            answer.send(PasskeyBridge.failure("SecurityError", "This page can't use passkeys of \(request.rpID)."))
            return
        }
        guard let challenge = request.data("challenge"), challenge.count >= 16 else {
            answer.send(PasskeyBridge.failure("TypeError", "Missing challenge."))
            return
        }
        if request.op == "get", request.body["conditional"] as? Bool == true {
            waitForPick(request, challenge: challenge, model: model, answer: answer)
            return
        }
        guard !busy else {
            answer.send(PasskeyBridge.failure("NotAllowedError", "Another passkey request is open."))
            return
        }
        guard DeviceOwner.hasPasscode else {
            model.showNotice(String(localized: "Passkeys need a passcode on this iPhone"), symbol: "key")
            answer.send(PasskeyBridge.failure("NotAllowedError"))
            return
        }
        switch request.op {
        case "create": create(request, challenge: challenge, model: model, answer: answer)
        case "get": get(request, challenge: challenge, model: model, answer: answer)
        default: answer.send(PasskeyBridge.failure("NotSupportedError"))
        }
    }

    // MARK: Creating

    private func create(_ request: PasskeyRequest, challenge: Data, model: MiniBrowserModel, answer: DialogAnswer<[String: Any]>) {
        let algorithms = request.body["algorithms"] as? [Int] ?? []
        guard algorithms.isEmpty || algorithms.contains(WebAuthn.es256) else {
            answer.send(PasskeyBridge.failure("NotSupportedError", "Only ES256 passkeys are supported."))
            return
        }
        guard request.body["attachment"] as? String != "cross-platform" else {
            answer.send(PasskeyBridge.failure("NotAllowedError", "Security keys aren't supported."))
            return
        }
        guard let userHandle = request.data("userId"), (1...64).contains(userHandle.count) else {
            answer.send(PasskeyBridge.failure("TypeError", "Missing user id."))
            return
        }
        let rpID = request.rpID
        let userName = request.string("userName")
        let displayName = request.string("userDisplayName")
        let account = userName.isEmpty ? displayName : userName
        let storage = CredentialSettings.shared.passkeyStorage
        busy = true
        let question = account.isEmpty
            ? String(localized: "Save a passkey for \(rpID)?")
            : String(localized: "Save a passkey for \(account)?")
        model.showNotice(question, symbol: "person.badge.key", actionTitle: String(localized: "Save")) { [weak self] in
            Task { @MainActor in
                await self?.finishCreate(
                    request, challenge: challenge, userHandle: userHandle, userName: userName,
                    displayName: displayName, storage: storage, model: model, answer: answer
                )
            }
        } onIgnore: { [weak self] in
            self?.busy = false
            answer.send(PasskeyBridge.failure("NotAllowedError"))
        }
    }

    private func finishCreate(
        _ request: PasskeyRequest, challenge: Data, userHandle: Data, userName: String,
        displayName: String, storage: PasskeyStorage, model: MiniBrowserModel, answer: DialogAnswer<[String: Any]>
    ) async {
        defer { busy = false }
        let rpID = request.rpID
        guard await DeviceOwner.confirm(String(localized: "Save a passkey for \(rpID)")) else {
            answer.send(PasskeyBridge.failure("NotAllowedError"))
            return
        }
        // Only now, after the owner said yes: a page must not learn which of
        // its accounts have a passkey here just by asking (WebAuthn §6.3.2).
        let excluded = request.ids("exclude")
        if store.passkeys(for: rpID).contains(where: { excluded.contains($0.credentialID) }) {
            model.showNotice(String(localized: "There\u{2019}s already a passkey for this account"), symbol: "key")
            answer.send(PasskeyBridge.failure("InvalidStateError", "A passkey for this account already exists."))
            return
        }
        do {
            let (passkey, publicKey) = try store.create(
                rpID: rpID, userHandle: userHandle, userName: userName,
                userDisplayName: displayName, storage: storage
            )
            var flags = WebAuthn.Flag.userPresent | WebAuthn.Flag.userVerified
            if storage == .keychain { flags |= WebAuthn.Flag.backupEligible }
            let authData = WebAuthn.authenticatorData(
                rpID: rpID, flags: flags, credentialID: passkey.credentialID, publicKey: publicKey
            )
            let clientData = WebAuthn.clientDataJSON(type: "webauthn.create", challenge: challenge, origin: request.origin, topOrigin: request.topOrigin)
            var reply: [String: Any] = [
                "id": passkey.id,
                "clientDataJSON": clientData.base64URLNoPad,
                "attestationObject": WebAuthn.attestationObject(authenticatorData: authData).base64URLNoPad,
                "authenticatorData": authData.base64URLNoPad,
                "publicKey": publicKey.derRepresentation.base64URLNoPad,
            ]
            if request.body["credProps"] as? Bool == true {
                reply["extensions"] = ["credProps": ["rk": true]]
            }
            answer.send(reply)
            model.showNotice(String(localized: "Passkey saved for \(rpID)"), symbol: "checkmark")
        } catch {
            model.showNotice(error.localizedDescription, symbol: "exclamationmark.triangle")
            answer.send(PasskeyBridge.failure("NotAllowedError"))
        }
    }

    // MARK: Signing in

    private func get(_ request: PasskeyRequest, challenge: Data, model: MiniBrowserModel, answer: DialogAnswer<[String: Any]>) {
        let rpID = request.rpID
        let allowed = request.ids("allow")
        let candidates = store.passkeys(for: rpID).filter { allowed.isEmpty || allowed.contains($0.credentialID) }
        guard !candidates.isEmpty else {
            model.showNotice(
                String(localized: "No Z-Browser passkey for \(rpID). Sign in another way."),
                symbol: "key"
            )
            answer.send(PasskeyBridge.failure("NotAllowedError"))
            return
        }
        busy = true
        if candidates.count == 1 {
            Task { await finishGet(request, challenge: challenge, passkey: candidates[0], model: model, answer: answer) }
            return
        }
        // Most recently used first.
        let ordered = candidates.sorted { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
        let choice = DialogAnswer<Int?>(fallback: nil) { [weak self] index in
            guard let index, ordered.indices.contains(index) else {
                self?.busy = false
                answer.send(PasskeyBridge.failure("NotAllowedError"))
                return
            }
            Task { @MainActor in
                await self?.finishGet(request, challenge: challenge, passkey: ordered[index], model: model, answer: answer)
            }
        }
        model.present(.passkeyAccount(host: rpID, accounts: ordered.map(\.accountName), choice))
    }

    // MARK: Signing in from the keyboard bar

    /// A page's request to sign in with a passkey once the reader picks one
    /// in the keyboard bar ("conditional mediation"). One per tab: a newer
    /// one replaces it.
    private struct Waiting {
        /// The tab; gone when it closed.
        weak var model: MiniBrowserModel?
        let request: PasskeyRequest
        let challenge: Data
        let candidates: [Passkey]
        let answer: DialogAnswer<[String: Any]>
    }

    private var waiting: [ObjectIdentifier: Waiting] = [:]

    private func waitForPick(_ request: PasskeyRequest, challenge: Data, model: MiniBrowserModel, answer: DialogAnswer<[String: Any]>) {
        let allowed = request.ids("allow")
        let candidates = store.passkeys(for: request.rpID)
            .filter { allowed.isEmpty || allowed.contains($0.credentialID) }
            .sorted { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
        let key = ObjectIdentifier(model)
        // The page that asked before is gone or asked again: its old request
        // ends unanswered, as it would in Safari.
        waiting[key]?.answer.send(PasskeyBridge.failure("AbortError", "The operation was aborted."))
        // Requests of closed tabs go too (and their pages' reply handlers).
        for (other, entry) in waiting where entry.model == nil {
            entry.answer.send(PasskeyBridge.failure("AbortError", "The operation was aborted."))
            waiting[other] = nil
        }
        waiting[key] = Waiting(model: model, request: request, challenge: challenge, candidates: candidates, answer: answer)
        model.pageAutofill?.refreshFocusSuggestion()
    }

    /// The tab moved to another page: what the old one waited for ends.
    func pageChanged(in model: MiniBrowserModel) {
        let key = ObjectIdentifier(model)
        guard let entry = waiting[key] else { return }
        waiting[key] = nil
        entry.answer.send(PasskeyBridge.failure("AbortError", "The operation was aborted."))
    }

    /// The passkeys a page of [host] is waiting for in this tab.
    func waitingPasskeys(model: MiniBrowserModel, host: String) -> [Passkey] {
        guard let entry = waiting[ObjectIdentifier(model)], entry.model === model,
              entry.request.host.lowercased() == host.lowercased() else { return [] }
        return entry.candidates
    }

    /// Signs in with [passkey], picked from the keyboard bar.
    func pick(_ passkey: Passkey, model: MiniBrowserModel, host: String) async {
        let key = ObjectIdentifier(model)
        guard let entry = waiting[key], entry.model === model, entry.request.host.lowercased() == host.lowercased(),
              entry.candidates.contains(passkey), !busy else { return }
        waiting[key] = nil
        busy = true
        await finishGet(entry.request, challenge: entry.challenge, passkey: passkey, model: model, answer: entry.answer)
    }

    private func finishGet(
        _ request: PasskeyRequest, challenge: Data, passkey: Passkey,
        model: MiniBrowserModel, answer: DialogAnswer<[String: Any]>
    ) async {
        defer { busy = false }
        var flags = WebAuthn.Flag.userPresent | WebAuthn.Flag.userVerified
        if passkey.storage == .keychain { flags |= WebAuthn.Flag.backupEligible }
        let authData = WebAuthn.authenticatorData(rpID: passkey.rpID, flags: flags)
        let clientData = WebAuthn.clientDataJSON(type: "webauthn.get", challenge: challenge, origin: request.origin, topOrigin: request.topOrigin)
        let message = authData + Data(SHA256.hash(data: clientData))
        do {
            let signature = try await store.sign(
                message, with: passkey,
                reason: String(localized: "Sign in to \(passkey.rpID) as \(passkey.accountName)")
            )
            answer.send([
                "id": passkey.id,
                "clientDataJSON": clientData.base64URLNoPad,
                "authenticatorData": authData.base64URLNoPad,
                "signature": signature.base64URLNoPad,
                "userHandle": passkey.userHandle.base64URLNoPad,
            ])
        } catch {
            answer.send(PasskeyBridge.failure("NotAllowedError"))
        }
    }
}
