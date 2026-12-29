import UIKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit


@objc(ShareExtensionViewController)
class ShareViewController: UIViewController {
    
    var text = ""

    // iOS 26 forces the share extension's sheet chrome to opaque white (FB20934974).
    // Walking up the host view chain and clearing each backgroundColor restores the
    // transparent presentation that lets our bottom card show as a card.
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        var ancestor: UIView? = self.view
        while ancestor != nil {
            ancestor?.backgroundColor = .clear
            ancestor = ancestor?.superview
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        
        Task {
            var strings = [String]()
            
            guard let items = self.extensionContext?.inputItems as? [NSExtensionItem] else { return }
            
            for item in items {
                guard let attachments = item.attachments else { continue }
                
                strings = (try? await attachments.concurrentMap({ itemProvider in
                    
                    var type = UTType.plainText
                    
                    if itemProvider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                        type = UTType.url
                    }
                    
                    let data = try? await itemProvider.loadItemAsync(forTypeIdentifier: type.identifier)
                    
                    if let url = data as? URL {
                        return url.absoluteString
                    } else if let data = data as? String {
                        return data.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    
                    return ""
                })) ?? []
            }
            
            var text = ""
            
            for string in strings {
                text.append(string)
            }
            
            self.text = text
            
            // WebView
            
            let contentController = WKUserContentController()
            contentController.add(self, name: "onAdded")
            // MARK: Inject API Key into IndexedDB (keyval-store/keyval used by idb-keyval)
            let authSource: String
            if let token = Storage.getToken() {
                let escapedToken = escapeForJavaScript(token)
                authSource = idbScript(action: "put({apiKey:'\(escapedToken)'},'user')")
            } else {
                authSource = idbScript(action: "delete('user')")
            }
            contentController.addUserScript(
                WKUserScript(source: authSource, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
            
            // MARK: Inject Shared Text
            contentController.addUserScript(
                WKUserScript(
                    source: "window.sharedCardName = '\(escapeForJavaScript(text))';",
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true
                )
            )
            
            // Custom JS Scripts
            guard let scriptPathStart = Bundle.main.path(forResource: "web-start", ofType: "js"),
                  let scriptSourceStart = try? String(contentsOfFile: scriptPathStart) else {
                fatalError("Couldn't load web-start.js")
            }
            contentController.addUserScript(
                WKUserScript(source: scriptSourceStart, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
            
            let config = WKWebViewConfiguration()
            config.userContentController = contentController
            
            let webView = WKWebView(frame: .zero, configuration: config)
#if DEBUG
            if #available(iOS 16.4, *) {
                webView.isInspectable = true
            }
#endif
            webView.navigationDelegate = self
            webView.underPageBackgroundColor = .white
            webView.backgroundColor = .white
            webView.allowsBackForwardNavigationGestures = false
            webView.layer.cornerRadius = 10
            webView.layer.masksToBounds = true
            webView.scrollView.contentInset.top = 24 // Add inset for DragIndicator
            
            let request = URLRequest(url: Configuration.addURL)
            webView.load(request)
            
            self.view.addSubview(webView)
            
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.translatesAutoresizingMaskIntoConstraints = false
            webView.heightAnchor.constraint(equalToConstant: 240).isActive = true
            if UIDevice.current.userInterfaceIdiom == .pad {
                webView.leftAnchor.constraint(equalTo: view.leftAnchor).isActive = true
                webView.rightAnchor.constraint(equalTo: view.rightAnchor).isActive = true
            } else {
                webView.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 1).isActive = true
            }
            
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.translatesAutoresizingMaskIntoConstraints = false
            view.backgroundColor = .clear
            
            view.bottomAnchor.constraint(equalTo: view.superview!.bottomAnchor).isActive = true
            view.topAnchor.constraint(equalTo: view.superview!.topAnchor).isActive = true
            view.widthAnchor.constraint(equalTo: view.superview!.widthAnchor, multiplier: 1).isActive = true
            if UIDevice.current.userInterfaceIdiom == .pad {
                view.leftAnchor.constraint(equalTo: view.superview!.leftAnchor).isActive = true
                view.rightAnchor.constraint(equalTo: view.superview!.rightAnchor).isActive = true
            }
            // Make the keyboard layout guide track the screen bottom (not the safe area)
            // so the webView extends through the home indicator area on iOS 26+ and covers
            // any leftover sheet chrome. The guide still tracks the keyboard top when shown.
            if #available(iOS 17.0, *) {
                view.keyboardLayoutGuide.usesBottomSafeArea = false
            }
            webView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor).isActive = true
            
            //MARK: CloseButton
            let closeButton = CloseButton(action: {
                self.extensionContext?.completeRequest(returningItems: nil)
            })
            let hostingController = UIHostingController(rootView: closeButton)
            if let buttonView = hostingController.view {
                buttonView.backgroundColor = .clear
                webView.addSubview(buttonView)
                buttonView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                buttonView.translatesAutoresizingMaskIntoConstraints = false
                buttonView.rightAnchor.constraint(equalTo: webView.rightAnchor).isActive = true
                buttonView.topAnchor.constraint(equalTo: webView.topAnchor).isActive = true
            }
            
        }
        
    }
    
}

extension ShareViewController: WKScriptMessageHandler {
    
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "onAdded" {
            extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        }
    }
    
}

extension ShareViewController: WKNavigationDelegate {
    
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        
        let escapedText = escapeForJavaScript(text)
        let script = "window.postMessage('\(escapedText)', '*');navigator.isSecureAppContext = true;"
        
        webView.evaluateJavaScript(script)
    }
    
    
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let url = navigationAction.request.url, navigationAction.navigationType == .linkActivated {
            let _ = self.openURL(url)
            return .cancel
        }
        
        return .allow
    }
    
    @objc func openURL(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while responder != nil {
            if let application = responder as? UIApplication {
                return application.perform(#selector(openURL(_:)), with: url) != nil
            }
            responder = responder?.next
        }
        return false
    }
    
    private func escapeForJavaScript(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
    
    /// Generates JS that opens the idb-keyval IndexedDB store and runs an action on it.
    private func idbScript(action: String) -> String {
        """
        (function(){
          var r=indexedDB.open('keyval-store');
          r.onupgradeneeded=function(e){e.target.result.createObjectStore('keyval')};
          r.onsuccess=function(e){
            var d=e.target.result;
            if(!d.objectStoreNames.contains('keyval'))return;
            d.transaction('keyval','readwrite').objectStore('keyval').\(action);
          };
        })();
        """
    }
    
}
