import Cocoa
import WebKit
import ServiceManagement
import Carbon.HIToolbox

// Window-server calls that set how strongly a see-through window blurs what is
// behind it. AppKit has no public control for the blur amount; terminal apps
// use these same calls for their adjustable background blur.
@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> Int32
@_silgen_name("CGSSetWindowBackgroundBlurRadius")
func CGSSetWindowBackgroundBlurRadius(_ connection: Int32, _ window: Int, _ radius: Int) -> Int32

let appName = "Glassglow"
let debugLog = ProcessInfo.processInfo.environment["GLASS_DEBUG_LOG"] != nil
func dlog(_ items: Any...) {
    guard debugLog else { return }
    print("GLASS_LOG", items.map { "\($0)" }.joined(separator: " "))
    fflush(stdout)
}
func short(_ url: URL?) -> String {
    guard let url = url else { return "nil" }
    return (url.scheme ?? "") + "://" + (url.host ?? "") + url.path
}
let chatGPTHome = URL(string: "https://chatgpt.com/")!
/// Google Search's AI Mode (udm=50 is the AI Mode tab).
let googleAIHome = URL(string: "https://www.google.com/search?udm=50")!
/// The assistant the window shows; chosen with the switch in the title bar.
var usingGoogle: Bool { UserDefaults.standard.string(forKey: "provider") == "google" }
var homeURL: URL { usingGoogle ? googleAIHome : chatGPTHome }
var providerName: String { usingGoogle ? "Google" : "ChatGPT" }
let environment = ProcessInfo.processInfo.environment

/// Pages that are shown as glass: ChatGPT, and Google's search pages (AI Mode).
/// Sign-in pages and Google's "unusual traffic" check stay solid and readable.
func isGlassPage(_ url: URL?) -> Bool {
    guard let host = url?.host?.lowercased() else { return false }
    if host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") { return true }
    if host == "www.google.com" || host == "google.com" { return !(url?.path.hasPrefix("/sorry") ?? false) }
    return false
}

/// Hosts that stay inside the window when a link or popup points at them.
/// Everything else opens in the default browser.
let inAppHostSuffixes = [
    "chatgpt.com", "openai.com", "oaistatic.com", "oaiusercontent.com", "auth0.com",
    "accounts.google.com", "www.google.com", "ogs.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
]

func staysInApp(_ url: URL?) -> Bool {
    guard let url = url, let host = url.host?.lowercased() else { return true }
    if url.scheme != "https" && url.scheme != "http" { return true }
    return inAppHostSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
