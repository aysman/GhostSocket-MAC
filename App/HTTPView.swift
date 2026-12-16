// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import WebKit
import AppKit
import CryptoKit
import Security
import MRNGCore

/// Certificates the user has chosen to trust for a host despite the system rejecting them.
/// Stored in macOS Keychain to prevent unprivileged tampering via UserDefaults plist.
enum TrustedCertificates {
    private static let service = "pl.aysman.GhostSocket.trusted-certs"
    private static let legacyKey = "trustedCertificates"

    private static func storageKey(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    static func fingerprint(for host: String, port: Int = 443) -> String? {
        migrateLegacyIfNeeded()
        if let scoped = readKeychain(account: storageKey(host: host, port: port)) {
            return scoped
        }
        if port == 443, let legacy = readKeychain(account: host.lowercased()) {
            return legacy
        }
        return nil
    }

    static func trust(host: String, port: Int = 443, fingerprint: String) {
        writeKeychain(account: storageKey(host: host, port: port), value: fingerprint)
    }

    static func allEntries() -> [(endpoint: String, fingerprint: String)] {
        migrateLegacyIfNeeded()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String,
                  let data = item[kSecValueData as String] as? Data,
                  let fp = String(data: data, encoding: .utf8) else { return nil }
            return (endpoint: account, fingerprint: fp)
        }
        .sorted { $0.endpoint < $1.endpoint }
    }

    static func remove(endpoint: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpoint
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func removeAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func migrateLegacyIfNeeded() {
        guard let legacy = UserDefaults.standard.dictionary(forKey: legacyKey) as? [String: String] else {
            return
        }
        for (k, v) in legacy {
            writeKeychain(account: k.lowercased(), value: v)
        }
        UserDefaults.standard.removeObject(forKey: legacyKey)
    }

    private static func readKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeKeychain(account: String, value: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }


/// Cross-platform `CertificateTrustStore` adapter backed by `TrustedCertificates`.
final class MacOSTrustedCertificatesStore: CertificateTrustStore {
    static let shared = MacOSTrustedCertificatesStore()

    func trustedFingerprint(forHost host: String, port: Int) -> String? {
        TrustedCertificates.fingerprint(for: host, port: port)
    }

    func trustFingerprint(_ fingerprint: String, forHost host: String, port: Int) {
        TrustedCertificates.trust(host: host, port: port, fingerprint: fingerprint)
    }

    func removeTrustedFingerprint(forHost host: String, port: Int) {
        TrustedCertificates.remove(endpoint: "\(host.lowercased()):\(port)")
        if port == 443 {
            TrustedCertificates.remove(endpoint: host.lowercased())
        }
    }
}

    /// SHA-256 of the leaf certificate in DER form — what every other tool shows as "the
    /// fingerprint", so the value in the dialog can be compared against openssl or a browser.
    static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

/// WKWebView for one connection: it knows which host that connection is for, and treats
/// everything else on the page as somebody else's business.
final class HTTPSWebView: WKWebView, WKNavigationDelegate {
    var autofillUser: String = ""
    var autofillPass: String = ""

    deinit {
        stopLoading()
        autofillUser = ""
        autofillPass = ""
    }
    /// The hostname, scheme, and port from confCons.xml. Credentials go to this origin only.
    var expectedHost: String = ""
    var expectedScheme: String = "https"
    var expectedPort: Int = 443

    private func isExpectedOrigin(scheme: String?, host: String?, port: Int?) -> Bool {
        guard let host, !expectedHost.isEmpty,
              host.caseInsensitiveCompare(expectedHost) == .orderedSame else { return false }
        let normScheme = (scheme ?? expectedScheme).lowercased()
        guard normScheme == expectedScheme.lowercased() else { return false }
        let defaultPort = (normScheme == "https") ? 443 : 80
        let effectivePort = (port ?? 0) > 0 ? port! : defaultPort
        return effectivePort == expectedPort
    }

    func webView(_ webView: WKWebView,
                 didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace

        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = space.serverTrust {
            let effectivePort = space.port > 0 ? space.port : 443
            guard expectedScheme.lowercased() == "https",
                  isExpectedOrigin(scheme: "https", host: space.host, port: effectivePort) else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            if SecTrustEvaluateWithError(trust, nil) {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            guard let fingerprint = TrustedCertificates.fingerprint(of: trust) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            if TrustedCertificates.fingerprint(for: space.host, port: effectivePort) == fingerprint {
                completionHandler(.useCredential, URLCredential(trust: trust))
                return
            }
            let displayEndpoint = effectivePort == 443 ? space.host : "\(space.host):\(effectivePort)"
            askAboutCertificate(host: displayEndpoint, fingerprint: fingerprint) { accepted in
                if accepted {
                    TrustedCertificates.trust(host: space.host, port: effectivePort, fingerprint: fingerprint)
                    completionHandler(.useCredential, URLCredential(trust: trust))
                } else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }
            }
            return
        }

        // HTTP Basic / Digest / NTLM -> the node's credentials, but only to the node's host.
        // A redirect to somewhere else does not inherit them.
        if challenge.previousFailureCount == 0,
           !autofillUser.isEmpty,
           isExpectedOrigin(scheme: space.protocol, host: space.host, port: space.port),
           (space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic
            || space.authenticationMethod == NSURLAuthenticationMethodHTTPDigest
            || space.authenticationMethod == NSURLAuthenticationMethodNTLM) {
            let cred = URLCredential(user: autofillUser, password: autofillPass, persistence: .forSession)
            completionHandler(.useCredential, cred)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    /// Sheet if we have a window to hang it off, modal dialog otherwise. Either way the
    /// answer arrives once, on the main thread, and the caller resumes the challenge with it.
    private func askAboutCertificate(host: String, fingerprint: String,
                                     decision: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(format: t("Cert.Title"), host)
        alert.informativeText = String(format: t("Cert.Body"), fingerprint)
        alert.addButton(withTitle: t("Delete.Cancel"))          // first = default = safe
        alert.addButton(withTitle: t("Cert.Trust"))
        if let window {
            alert.beginSheetModal(for: window) { decision($0 == .alertSecondButtonReturn) }
        } else {
            decision(alert.runModal() == .alertSecondButtonReturn)
        }
    }

    private var didAttemptInitialAutofill = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !didAttemptInitialAutofill,
              let url = webView.url,
              isExpectedOrigin(scheme: url.scheme, host: url.host, port: url.port) else { return }
        didAttemptInitialAutofill = true
        injectAutofill()
    }

    /// Detects the first <input type="password"> and the nearest user field;
    /// fills the values and dispatches input/change events so JS frameworks
    /// (React/Vue) "see" the change. Does NOT auto-submit.
    private func injectAutofill() {
        guard !autofillUser.isEmpty || !autofillPass.isEmpty else { return }
        let u = jsString(autofillUser)
        let p = jsString(autofillPass)
        let hasUser = autofillUser.isEmpty ? "false" : "true"
        let hasPass = autofillPass.isEmpty ? "false" : "true"
        let js = """
        (function(){
          if (window.__mrngAutofillInstalled) return;
          window.__mrngAutofillInstalled = true;
          var USER = \(u), PASS = \(p);
          var hasUser = \(hasUser), hasPass = \(hasPass);
          var filledPw = false, filledUser = false;
          var attempts = 0, maxAttempts = 60; // ~18s at 300ms

          function visible(el){
            if (!el) return false;
            if (el.disabled || el.readOnly) return false;
            if (el.offsetParent === null && el.type !== 'hidden') {
              // some inputs are position:fixed -> offsetParent is null but they are visible
              var r = el.getBoundingClientRect();
              if (r.width === 0 || r.height === 0) return false;
            }
            return true;
          }
          function setVal(el, v){
            if (!el) return;
            try {
              var proto = Object.getPrototypeOf(el);
              var setter = Object.getOwnPropertyDescriptor(proto, 'value');
              if (setter && setter.set) setter.set.call(el, v); else el.value = v;
            } catch(e){ el.value = v; }
            el.dispatchEvent(new Event('input', {bubbles:true}));
            el.dispatchEvent(new Event('change', {bubbles:true}));
            el.dispatchEvent(new KeyboardEvent('keyup', {bubbles:true}));
          }
          function findUserField(pw){
            // Strategy 1: visible input before pw (in the form, or in the document)
            var scope = pw.form || document;
            var inputs = Array.prototype.slice.call(scope.querySelectorAll('input'));
            var before = null;
            for (var i = 0; i < inputs.length; i++) {
              if (inputs[i] === pw) break;
              var t = (inputs[i].type || 'text').toLowerCase();
              if (t === 'password' || t === 'hidden' || t === 'submit' || t === 'button' || t === 'checkbox' || t === 'radio') continue;
              if (visible(inputs[i])) before = inputs[i];
            }
            if (before) return before;
            // Strategy 2: visible input AFTER pw (rare, but it happens)
            var idx = inputs.indexOf(pw);
            for (var j = idx + 1; j < inputs.length; j++) {
              var t2 = (inputs[j].type || 'text').toLowerCase();
              if (t2 === 'password' || t2 === 'hidden' || t2 === 'submit' || t2 === 'button' || t2 === 'checkbox' || t2 === 'radio') continue;
              if (visible(inputs[j])) return inputs[j];
            }
            // Strategy 3: match by attributes (name/id/autocomplete/placeholder)
            var hints = ['username','user','login','email','account','userid','uid'];
            for (var k = 0; k < inputs.length; k++) {
              var el = inputs[k];
              if (!visible(el)) continue;
              var attrs = ((el.name||'')+' '+(el.id||'')+' '+(el.autocomplete||'')+' '+(el.placeholder||'')).toLowerCase();
              for (var h = 0; h < hints.length; h++) {
                if (attrs.indexOf(hints[h]) >= 0) return el;
              }
            }
            return null;
          }
          function tryFill(){
            attempts++;
            var pw = null;
            var allPw = document.querySelectorAll('input[type="password"]');
            for (var i = 0; i < allPw.length; i++) { if (visible(allPw[i])) { pw = allPw[i]; break; } }
            if (!pw) return false;
            if (hasPass && !filledPw) { setVal(pw, PASS); filledPw = true; }
            if (hasUser && !filledUser) {
              var uf = findUserField(pw);
              if (uf) { setVal(uf, USER); filledUser = true; }
            }
            return filledPw && (!hasUser || filledUser);
          }
          if (tryFill()) return;
          var iv = setInterval(function(){
            if (tryFill() || attempts >= maxAttempts) clearInterval(iv);
          }, 300);
          // MutationObserver for SPAs that mount the form lazily
          try {
            var mo = new MutationObserver(function(){ if (tryFill()) mo.disconnect(); });
            mo.observe(document.documentElement, {childList:true, subtree:true});
            setTimeout(function(){ mo.disconnect(); }, 20000);
          } catch(e){}
        })();
        """
        evaluateJavaScript(js, completionHandler: nil)
    }

    private func jsString(_ s: String) -> String {
        // JSON-encode so quotes, backslashes and unicode are properly escaped.
        if let data = try? JSONSerialization.data(withJSONObject: [s], options: []),
           let str = String(data: data, encoding: .utf8) {
            // [\"...\"] -> \"...\"
            let trimmed = str.dropFirst().dropLast()
            return String(trimmed)
        }
        return "\"\""
    }
}

struct HTTPContainer: NSViewRepresentable {
    let session: Session

    private func applyOriginAndCredentials(to webView: HTTPSWebView) {
        let resolvedURL = Self.url(for: session.node)
        let scheme = (resolvedURL?.scheme ?? session.node.protocolType).lowercased()
        let defaultPort = (scheme == "https") ? 443 : 80
        let effectivePort = resolvedURL?.port ?? (session.node.port > 0 ? session.node.port : defaultPort)
        let resolvedHost = resolvedURL?.host ?? session.node.hostname
        webView.autofillUser = session.node.username
        webView.autofillPass = session.password
        webView.expectedHost = resolvedHost
        webView.expectedScheme = scheme
        webView.expectedPort = effectivePort
    }

    func makeNSView(context: Context) -> HTTPSWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = HTTPSWebView(frame: .zero, configuration: config)
        applyOriginAndCredentials(to: webView)
        webView.navigationDelegate = webView
        if let url = Self.url(for: session.node) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: HTTPSWebView, context: Context) {
        applyOriginAndCredentials(to: nsView)
    }

    static func url(for node: MRNGNode) -> URL? {
        let scheme = node.protocolType.lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        let rawHost = node.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawHost.isEmpty else { return nil }
        if rawHost.lowercased().hasPrefix("http://") || rawHost.lowercased().hasPrefix("https://"),
           let parsed = URL(string: rawHost) {
            return parsed
        }
        let defaultPort = (scheme == "https") ? 443 : 80
        var components = URLComponents()
        components.scheme = scheme
        if let slashIdx = rawHost.firstIndex(of: "/") {
            components.host = String(rawHost[..<slashIdx])
            components.path = String(rawHost[slashIdx...])
        } else {
            components.host = rawHost
        }
        if node.port > 0 && node.port != defaultPort {
            components.port = node.port
        }
        return components.url
    }
}
