import Foundation
import WebKit

/// Filling sign-in forms and address forms from Z-Browser's own store.
///
/// The script runs in a world of its own, apart from the page's scripts: the
/// page can't read it or post to its handler, so it can't ask for a fill or
/// pretend a form was sent. It reports which kind of field has the focus and
/// what a sign-in form sent; the browser answers with a suggestion in the
/// keyboard bar, and fills only after the reader taps it.
enum AutofillBridge {
    static let handlerName = "zbAutofill"
    static let world = WKContentWorld.world(name: "zbAutofill")

    static func addScript(to controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: script,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        ))
    }

    static let script = #"""
    (function () {
      if (window.__zbAutofill) return;
      var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.zbAutofill;
      if (!handler) return;
      window.__zbAutofill = true;

      var TOKENS = {
        'name': 'name', 'given-name': 'given', 'family-name': 'family', 'email': 'email',
        'tel': 'tel', 'tel-national': 'tel', 'organization': 'organization',
        'street-address': 'street', 'address-line1': 'line1', 'address-line2': 'line2',
        'address-level1': 'region', 'address-level2': 'city', 'postal-code': 'postal',
        'country': 'country', 'country-name': 'country'
      };
      var PATTERNS = [
        ['email', /e-?mail/],
        ['tel', /phone|mobile|handy|cellul|telefon|\btel\b/],
        ['postal', /zip|postal|post.?code|\bplz\b|\bcap\b|cod.?post|eircode/],
        ['city', /city|town|\bort\b|stadt|citt|ville|ciudad|localit|suburb/],
        ['region', /state|province|region|county|bundesland|provincia|prefecture/],
        ['country', /country|\bland\b|paese|nazione|\bpays\b|pa[ií]s/],
        ['line2', /address.?(line)?.?2|apartment|\bapt\b|suite|\bunit\b|interno|zusatz/],
        ['line1', /address|street|stra(ss|ß)e|indirizzo|\bvia\b|adresse|direcci/],
        ['organization', /company|organi[sz]ation|firma|azienda|business/],
        ['given', /first.?name|given|fname|vorname|\bnome\b|pr[eé]nom/],
        ['family', /last.?name|surname|family|lname|nachname|cognome|\bnom\b/],
        ['name', /full.?name|your.?name|^name$|\bname\b/]
      ];
      var TEXT_TYPES = ['', 'text', 'email', 'tel'];

      // A field the reader can see: not hidden by its style, and not pushed
      // off the page, where a site could collect what was filled unseen.
      function visible(field) {
        if (field.disabled || field.readOnly || field.type === 'hidden') return false;
        var rect = field.getBoundingClientRect();
        if (rect.width <= 1 || rect.height <= 1) return false;
        if (rect.right + window.scrollX <= 0 || rect.bottom + window.scrollY <= 0) return false;
        var style = window.getComputedStyle(field);
        if (style.visibility === 'hidden' || style.display === 'none' || parseFloat(style.opacity) < 0.1) return false;
        return true;
      }
      function tokens(field) {
        return (field.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/).filter(Boolean);
      }
      function describe(field) {
        var label = field.labels && field.labels.length ? field.labels[0].textContent : '';
        return [field.name, field.id, field.placeholder, field.getAttribute('aria-label'), label]
          .join(' ').toLowerCase();
      }
      function isTextInput(field) {
        return field.tagName === 'INPUT' && TEXT_TYPES.indexOf((field.getAttribute('type') || '').toLowerCase()) >= 0;
      }
      function scope(field) {
        return (field && field.form) || document;
      }
      function passwords(root) {
        return Array.prototype.filter.call(root.querySelectorAll('input[type=password]'), visible);
      }

      function loginKind(field) {
        if (!field || field.tagName !== 'INPUT') return null;
        if (field.type === 'password') {
          return tokens(field).indexOf('new-password') >= 0 ? null : 'password';
        }
        if (!isTextInput(field)) return null;
        var marks = tokens(field);
        if (marks.indexOf('username') >= 0) return 'username';
        var text = describe(field);
        if (/user.?name|login|identifier|benutzer|utente|account/.test(text)) return 'username';
        if ((field.type === 'email' || /e-?mail/.test(text)) && passwords(scope(field)).length) return 'username';
        return null;
      }

      function contactKind(field) {
        if (!field || !(isTextInput(field) || field.tagName === 'SELECT' || field.tagName === 'TEXTAREA')) return null;
        var marks = tokens(field);
        for (var i = 0; i < marks.length; i++) {
          if (/^(cc-|one-time-code|current-password|new-password|username)/.test(marks[i])) return null;
          if (TOKENS[marks[i]]) return TOKENS[marks[i]];
        }
        if (field.type === 'email') return 'email';
        if (field.type === 'tel') return 'tel';
        var text = describe(field);
        if (/search|captcha|coupon|promo|card|cvv|iban/.test(text)) return null;
        for (var j = 0; j < PATTERNS.length; j++) {
          if (PATTERNS[j][1].test(text)) return PATTERNS[j][0];
        }
        return null;
      }

      var lastUser = '';
      var userTouched = false;
      var initialFocused = document.activeElement;
      if (initialFocused === document || initialFocused === document.body || initialFocused === document.documentElement) {
        initialFocused = null;
      }
      function reportFocus(field) {
        if (!field || field === document || field === document.body || field === document.documentElement) return;
        var login = loginKind(field);
        handler.postMessage({ op: 'focus', login: login, contact: login ? null : contactKind(field) });
      }
      document.addEventListener('focusin', function (event) {
        if (!userTouched) initialFocused = event.target;
        else initialFocused = null;
        reportFocus(event.target);
      }, true);
      document.addEventListener('touchstart', function (event) {
        userTouched = true;
        if (event.target && event.target === document.activeElement) {
          var field = event.target;
          if (initialFocused && field === initialFocused && loginKind(field)) {
            initialFocused = null;
            try {
              field.dispatchEvent(new FocusEvent('focus', { bubbles: false }));
              field.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));
            } catch (e) {}
          }
          reportFocus(field);
        }
      }, { capture: true, passive: true });
      document.addEventListener('focusout', function () {
        initialFocused = null;
        handler.postMessage({ op: 'focus', login: null, contact: null });
      }, true);
      reportFocus(document.activeElement);
      document.addEventListener('input', function (event) {
        if (loginKind(event.target) === 'username') lastUser = event.target.value || '';
      }, true);

      // What a sign-in form sends, once per username and password.
      var lastSent = '';
      function capture(root) {
        var fields = passwords(root).filter(function (field) { return field.value; });
        if (!fields.length) return;
        var fresh = fields.filter(function (field) { return tokens(field).indexOf('new-password') >= 0; });
        var password;
        if (fresh.length) password = fresh[0].value;
        else if (fields.length >= 3) password = fields[1].value;
        else if (fields.length === 2) password = fields[1].value;
        else password = fields[0].value;
        var username = '';
        var candidates = Array.prototype.filter.call(root.querySelectorAll('input'), function (field) {
          return isTextInput(field) && field.value && (visible(field) || tokens(field).indexOf('username') >= 0);
        });
        var marked = candidates.filter(function (field) { return tokens(field).indexOf('username') >= 0; });
        if (marked.length) {
          username = marked[0].value;
        } else {
          var first = fields[0];
          var before = candidates.filter(function (field) {
            return field.compareDocumentPosition(first) & Node.DOCUMENT_POSITION_FOLLOWING;
          });
          username = before.length ? before[before.length - 1].value : lastUser;
        }
        var key = username + '\n' + password;
        if (key === lastSent) return;
        lastSent = key;
        handler.postMessage({ op: 'submit', username: String(username).trim(), password: password });
      }
      document.addEventListener('submit', function (event) { capture(event.target); }, true);
      document.addEventListener('click', function (event) {
        var target = event.target && event.target.closest &&
          event.target.closest('button, input[type=submit], input[type=button], [role=button]');
        if (target) capture(scope(target));
      }, true);
      document.addEventListener('keydown', function (event) {
        if (event.key === 'Enter' && event.target && event.target.type === 'password') capture(scope(event.target));
      }, true);

      var setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
      var setAreaValue = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set;
      function put(field, value) {
        if (field.tagName === 'SELECT') {
          var wanted = [].concat(value).map(function (v) { return String(v).toLowerCase(); });
          for (var i = 0; i < field.options.length; i++) {
            var option = field.options[i];
            if (wanted.indexOf(option.value.toLowerCase()) >= 0 || wanted.indexOf(option.text.trim().toLowerCase()) >= 0) {
              field.selectedIndex = i;
              field.dispatchEvent(new Event('change', { bubbles: true }));
              return true;
            }
          }
          return false;
        }
        var text = Array.isArray(value) ? value[value.length > 1 ? 1 : 0] : String(value);
        if (field.tagName === 'TEXTAREA') setAreaValue.call(field, text); else setValue.call(field, text);
        field.dispatchEvent(new Event('input', { bubbles: true }));
        field.dispatchEvent(new Event('change', { bubbles: true }));
        return true;
      }

      window.__zbFill = function (data) {
        var active = document.activeElement;
        var root = scope(active);
        var filled = 0;
        if (data.login) {
          var fields = Array.prototype.filter.call(root.querySelectorAll('input'), visible);
          fields.forEach(function (field) {
            var kind = loginKind(field);
            if (kind === 'password' && data.login.password && put(field, data.login.password)) filled++;
            if (kind === 'username' && data.login.username && put(field, data.login.username)) filled++;
          });
        }
        if (data.contact) {
          var all = Array.prototype.filter.call(root.querySelectorAll('input, select, textarea'), visible);
          all.forEach(function (field) {
            var kind = contactKind(field);
            if (!kind || data.contact[kind] == null) return;
            if (field !== active && field.tagName !== 'SELECT' && field.value) return;
            if (put(field, data.contact[kind])) filled++;
          });
        }
        return filled;
      };
    })();
    """#

    /// Holds the tab's autofill; that holds the tab weakly.
    final class Handler: NSObject, WKScriptMessageHandler {
        private let autofill: PageAutofill

        init(autofill: PageAutofill) {
            self.autofill = autofill
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            let origin = message.frameInfo.securityOrigin
            let scheme = origin.protocol
            let host = origin.host
            MainActor.assumeIsolated {
                switch body["op"] as? String {
                case "focus":
                    autofill.focusChanged(
                        login: body["login"] as? String,
                        contact: body["contact"] as? String,
                        scheme: scheme,
                        host: host
                    )
                case "submit":
                    autofill.formSent(
                        username: String((body["username"] as? String ?? "").prefix(256)),
                        password: String((body["password"] as? String ?? "").prefix(1_024)),
                        scheme: scheme,
                        host: host
                    )
                default:
                    break
                }
            }
        }
    }
}

/// What the keyboard bar offers to fill. One option fills on tap; more
/// open a menu.
struct FillSuggestion {
    struct Option {
        let title: String
        let action: () -> Void
    }

    let title: String
    let systemImage: String
    let options: [Option]
}

/// One tab's side of autofill: suggestions in its keyboard bar, saving what
/// its sign-in forms send, and the fills themselves.
@MainActor
final class PageAutofill {
    private weak var model: MiniBrowserModel?
    private var clearTask: Task<Void, Never>?
    private var lastFocus: (login: String?, contact: String?, scheme: String, host: String)?

    init(model: MiniBrowserModel) {
        self.model = model
        model.pageAutofill = self
    }

    private var webView: MiniBrowserWebView? { model?.webView as? MiniBrowserWebView }

    /// The host on screen now; a fill for another site is dropped.
    private var currentHost: String? { model?.webView?.url?.host?.lowercased() }

    /// The page on screen, only when it is secure (https, or this device):
    /// nothing is offered or filled on a page anyone on the network can read
    /// or change.
    private var securePage: (host: String, origin: String)? {
        guard let url = model?.webView?.url, let host = url.host?.lowercased(),
              WebAuthn.isSecure(scheme: url.scheme ?? "", host: host),
              let origin = WebAuthn.origin(of: url) else { return nil }
        return (host, origin)
    }

    func focusChanged(login: String?, contact: String?, scheme: String, host: String) {
        clearTask?.cancel()
        if login != nil || contact != nil {
            lastFocus = (login: login, contact: contact, scheme: scheme, host: host)
        }
        let suggestion = WebAuthn.isSecure(scheme: scheme, host: host)
            ? suggestion(login: login, contact: contact, host: host)
            : nil
        if suggestion == nil {
            let blurred = login == nil && contact == nil
            // Focus moving between two fields reports a blur first: wait a
            // moment so the bar doesn't flicker.
            clearTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.webView?.fillSuggestion = nil
                if blurred { self?.lastFocus = nil }
            }
        } else {
            webView?.fillSuggestion = suggestion
        }
    }

    func refreshFocusSuggestion() {
        guard let focus = lastFocus, focus.login != nil,
              currentHost == focus.host.lowercased() else { return }
        focusChanged(login: focus.login, contact: focus.contact, scheme: focus.scheme, host: focus.host)
    }

    private func suggestion(login: String?, contact: String?, host: String) -> FillSuggestion? {
        guard let login else { return otherSuggestion(login: nil, contact: contact, host: host) }
        let other = otherSuggestion(login: login, contact: contact, host: host)
        guard let model, CredentialSettings.shared.passkeysEnabled else { return other }
        // A page waiting for a passkey: its accounts come first.
        let passkeys = PasskeyAuthenticator.shared.waitingPasskeys(model: model, host: host)
        guard !passkeys.isEmpty else { return other }
        let options = passkeys.map { passkey in
            FillSuggestion.Option(title: String(localized: "Passkey: \(passkey.accountName)")) { [weak self] in
                Task { await self?.signIn(with: passkey, host: host) }
            }
        }
        return FillSuggestion(
            title: passkeys.count == 1
                ? String(localized: "Passkey: \(passkeys[0].accountName)")
                : String(localized: "Sign in with a passkey"),
            systemImage: "person.badge.key.fill",
            options: options + (other?.options ?? [])
        )
    }

    private func signIn(with passkey: Passkey, host: String) async {
        guard let model, currentHost == host.lowercased() else { return }
        webView?.fillSuggestion = nil
        await PasskeyAuthenticator.shared.pick(passkey, model: model, host: host)
    }

    private func otherSuggestion(login: String?, contact: String?, host: String) -> FillSuggestion? {
        let settings = CredentialSettings.shared
        if let login, settings.loginMode == .hybrid {
            return hybridSuggestion(field: login, host: host)
        }
        if login != nil, settings.loginMode == .full {
            // On a password field only logins with a password: a username
            // alone has nothing to put there.
            let onPassword = login == "password"
            let allLogins = LoginStore.shared.logins(forHost: host)
            let logins = allLogins.filter { !onPassword || LoginStore.shared.hasPassword($0) }
            // Usernames kept without a password (from Hybrid mode) too, on a
            // username field: filled alone, then the password typed is
            // offered for saving.
            let names = onPassword ? [] : UsernameStore.shared.usernames(forHost: host)
                .filter { name in !allLogins.contains { $0.username == name.username } }
            let count = logins.count + names.count
            guard count > 0 else { return nil }
            let title: String
            if count == 1 {
                title = logins.first?.displayName ?? names[0].username
            } else if names.isEmpty {
                title = String(localized: "\(logins.count) saved passwords")
            } else {
                title = String(localized: "\(count) saved accounts")
            }
            let passwords = logins.map { saved in
                FillSuggestion.Option(title: saved.displayName) { [weak self] in
                    Task { await self?.fill(saved, host: host) }
                }
            }
            let usernames = names.map { saved in
                FillSuggestion.Option(title: saved.username) { [weak self] in
                    Task { await self?.fillUsername(saved, host: host) }
                }
            }
            return FillSuggestion(title: title, systemImage: "key.fill", options: passwords + usernames)
        }
        if contact != nil {
            let info = ContactInfoStore.shared.info
            guard !info.isEmpty else { return nil }
            return FillSuggestion(
                title: String(localized: "Fill contact info"),
                systemImage: "person.text.rectangle",
                options: [FillSuggestion.Option(title: info.fullName) { [weak self] in
                    Task { await self?.fillContact(host: host) }
                }]
            )
        }
        return nil
    }

    /// Hybrid mode: the usernames on a username field; on a password field,
    /// the site's name to copy for the search in Apple Passwords.
    private func hybridSuggestion(field: String, host: String) -> FillSuggestion? {
        let term = UsernameStore.searchTerm(forHost: host)
        if field == "password" {
            guard CredentialSettings.shared.copySiteName, !term.isEmpty else { return nil }
            return FillSuggestion(
                title: String(localized: "Copy \u{201C}\(term)\u{201D}"),
                systemImage: "doc.on.doc",
                options: [FillSuggestion.Option(title: term) { [weak self] in
                    Task { self?.copySearchTerm(term) }
                }]
            )
        }
        let names = UsernameStore.shared.usernames(forHost: host)
        guard !names.isEmpty else { return nil }
        let title = names.count == 1
            ? names[0].username
            : String(localized: "\(names.count) saved usernames")
        return FillSuggestion(
            title: title,
            systemImage: "person.crop.circle",
            options: names.map { saved in
                FillSuggestion.Option(title: saved.username) { [weak self] in
                    Task { await self?.fillUsername(saved, host: host) }
                }
            }
        )
    }

    // MARK: Filling

    private func fill(_ login: SavedLogin, host: String) async {
        guard let page = securePage,
              WebAuthn.offers(savedHost: page.host, onHost: host),
              WebAuthn.offers(savedHost: login.host, onHost: page.host) else { return }
        guard LoginStore.shared.hasPassword(login) else {
            // A username saved without a password yet: filled alone, and the
            // password typed is offered for saving.
            if CredentialSettings.shared.usernameAuth {
                guard await DeviceOwner.confirm(String(localized: "Fill your username for \(login.site)")),
                      securePage?.origin == page.origin else { return }
            }
            await run(["login": ["username": login.username]], origin: page.origin)
            return
        }
        guard await DeviceOwner.confirm(String(localized: "Fill your password for \(login.site)")),
              securePage?.origin == page.origin,
              let password = await LoginStore.shared.password(for: login) else { return }
        await run(["login": ["username": login.username, "password": password]], origin: page.origin)
    }

    private func fillUsername(_ saved: SavedUsername, host: String) async {
        guard let page = securePage,
              WebAuthn.offers(savedHost: page.host, onHost: host),
              WebAuthn.offers(savedHost: saved.host, onHost: page.host) else { return }
        if CredentialSettings.shared.usernameAuth {
            guard await DeviceOwner.confirm(String(localized: "Fill your username for \(saved.site)")),
                  securePage?.origin == page.origin else { return }
        }
        await run(["login": ["username": saved.username]], origin: page.origin)
        if CredentialSettings.shared.loginMode == .hybrid, CredentialSettings.shared.copySiteName {
            copySearchTerm(UsernameStore.searchTerm(forHost: page.host))
        }
    }

    private func copySearchTerm(_ term: String) {
        UsernameStore.copySearchTerm(term)
        model?.showNotice(
            String(localized: "Copied \u{201C}\(term)\u{201D} for the Passwords search"),
            symbol: "doc.on.doc"
        )
    }

    private func fillContact(host: String) async {
        guard let page = securePage, page.host == host.lowercased() else { return }
        if CredentialSettings.shared.contactLocked {
            guard await DeviceOwner.confirm(String(localized: "Fill your contact info")),
                  securePage?.origin == page.origin else { return }
        }
        await run(["contact": ContactInfoStore.shared.info.fillValues()], origin: page.origin)
    }

    /// Fills only if the page in the tab is still [origin] when the script
    /// runs: a navigation in between gets nothing.
    private func run(_ data: [String: Any], origin: String) async {
        _ = try? await webView?.callAsyncJavaScript(
            "if (location.origin !== origin) return 0; return window.__zbFill ? window.__zbFill(data) : 0;",
            arguments: ["data": data, "origin": origin],
            in: nil,
            contentWorld: AutofillBridge.world
        )
    }

    // MARK: Saving

    func formSent(username: String, password: String, scheme: String, host: String) {
        let mode = CredentialSettings.shared.loginMode
        guard mode != .off,
              let model, !model.isPrivate,
              scheme.lowercased() == "https", !password.isEmpty,
              DeviceOwner.canLock else { return }
        let host = host.lowercased()
        if mode == .hybrid {
            usernameSent(username, password: password, host: host)
            return
        }
        let store = LoginStore.shared
        let known = store.knownPasswords(host: host, sent: password)
        let offer = LoginStore.offer(username: username, password: password, known: known)
        let site = BrowsingData.site(of: host) ?? host
        switch offer {
        case .none:
            return
        case .update where known[username]?.isEmpty == true:
            // A username copied over from Hybrid mode, waiting for its password.
            let name = username.isEmpty ? site : username
            model.showNotice(
                String(localized: "Add the password for \(name)?"),
                symbol: "key.fill",
                actionTitle: String(localized: "Save")
            ) { [weak model] in
                if store.save(host: host, username: username, password: password) {
                    model?.showNotice(String(localized: "Password saved"), symbol: "checkmark")
                } else {
                    model?.showNotice(String(localized: "The password couldn\u{2019}t be saved. Try again."), symbol: "exclamationmark.triangle")
                }
            }
        case .save:
            model.showNotice(
                String(localized: "Save password for \(site)?"),
                symbol: "key.fill",
                actionTitle: String(localized: "Save")
            ) { [weak model] in
                if store.save(host: host, username: username, password: password) {
                    model?.showNotice(String(localized: "Password saved"), symbol: "checkmark")
                } else {
                    model?.showNotice(String(localized: "The password couldn\u{2019}t be saved. Try again."), symbol: "exclamationmark.triangle")
                }
            }
        case .update:
            let name = username.isEmpty ? site : username
            model.showNotice(
                String(localized: "Update the password for \(name)?"),
                symbol: "key.fill",
                actionTitle: String(localized: "Update")
            ) { [weak model] in
                if store.save(host: host, username: username, password: password) {
                    model?.showNotice(String(localized: "Password updated"), symbol: "checkmark")
                } else {
                    model?.showNotice(String(localized: "The password couldn\u{2019}t be saved. Try again."), symbol: "exclamationmark.triangle")
                }
            }
        }
    }

    /// Hybrid mode: a username not kept yet for this site. Saving keeps only
    /// the username; keeping it for export also holds the password, in the
    /// "To move" list, until it's moved to another password app.
    private func usernameSent(_ username: String, password: String, host: String) {
        guard let model, !username.isEmpty,
              !UsernameStore.shared.contains(username, host: host) else { return }
        let site = BrowsingData.site(of: host) ?? host
        model.showNotice(
            String(localized: "Save the username for \(site)?"),
            symbol: "person.crop.circle.badge.plus",
            actionTitle: String(localized: "Save"),
            action: { [weak model] in
                UsernameStore.shared.save(host: host, username: username)
                model?.showNotice(String(localized: "Username saved"), symbol: "checkmark")
            },
            secondTitle: String(localized: "Keep for export"),
            secondAction: { [weak model] in
                UsernameStore.shared.save(host: host, username: username)
                LoginStore.toMove.save(host: host, username: username, password: password)
                model?.showNotice(String(localized: "Kept in Autofill \u{2192} To move"), symbol: "tray.and.arrow.up")
            }
        )
    }
}
