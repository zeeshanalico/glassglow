import Cocoa
import WebKit

// Where a recording's words go: into the page's input box.

/// Finds the assistant's input box as `el`. Only ever on the assistants' own
/// pages, never on whatever other page is showing.
private let findInputJS = """
    if (!/(^|\\.)chatgpt\\.com$|^(www\\.)?google\\.com$/.test(location.hostname)) return 'no-input';
    const el = document.querySelector('#prompt-textarea')
      || document.querySelector('form [contenteditable="true"]')
      || document.querySelector('form textarea')
      || [...document.querySelectorAll('textarea')].find((t) => t.offsetWidth > 0);
    if (!el) return 'no-input';
    """
/// Presses the page's send button once it has taken the text in.
private let pressSendJS = """
    await new Promise((r) => setTimeout(r, 500));
    const button = document.querySelector(
      '[data-testid="send-button"], #composer-submit-button, button[aria-label="Send prompt"], button[aria-label="Send"]');
    if (button && !button.disabled) { button.click(); return 'sent'; }
    return 'inserted';
    """

extension AppDelegate {
    // MARK: Listening

    func setUpListener() {
        listener.stopOnVoice = stopOnVoice
        listener.onStatus = { [weak self] text, recording in
            guard let self = self else { return }
            self.statusLabel.stringValue = recording ? "● " + text : text
            self.statusLabel.textColor = recording ? .systemRed : .secondaryLabelColor
            self.listenItem.title = self.listener.state == .recording ? "Stop and Add to Chat"
                : self.listener.state == .processing ? "Cancel Transcription" : "Start Recording"
            // The icons change with the state, not with every tick of the clock.
            if self.listener.state != self.shownListenState {
                self.shownListenState = self.listener.state
                self.refreshButtons()
            }
        }
        listener.onResult = { [weak self] text, typedLive in
            guard let self = self else { return }
            if typedLive { self.showLive(text, session: self.liveSessionShown, final: true) } else { self.addToChat(text) }
        }
        listener.onLive = { [weak self] text, session in self?.showLive(text, session: session, final: false) }
        listener.isOwnSoundPlaying = { [weak self] in
            // WebKit's own flag for "this page is making sound".
            guard let web = self?.webView, web.responds(to: Selector(("_isPlayingAudio"))) else { return false }
            return (web.value(forKey: "_isPlayingAudio") as? Bool) ?? false
        }
        refreshListenMenu()
        listener.onAutoListenFailed = { [weak self] in
            self?.autoListen = false
            self?.refreshListenMenu()
        }
        if autoListen { listener.setAutoListen(true) }
    }

    func refreshListenMenu() {
        autoListenItem.state = autoListen ? .on : .off
        voiceStopItem.state = stopOnVoice ? .on : .off
        autoSendItem.state = autoSend ? .on : .off
    }

    @objc func toggleListening() {
        if assist.running { return flash("Live Assist is listening. Stop it to make a recording", seconds: 4) }
        listener.toggle()
    }
    @objc func cancelListening() { listener.cancel() }

    @objc func toggleAutoListen() {
        if assist.running { return flash("Live Assist is listening. Stop it to change this", seconds: 4) }
        autoListen.toggle()
        // If the Mac's sound can't be tapped, the setting goes back off.
        listener.setAutoListen(autoListen)
        refreshListenMenu()
    }

    @objc func toggleVoiceStop() {
        stopOnVoice.toggle()
        listener.stopOnVoice = stopOnVoice
        refreshListenMenu()
    }

    @objc func toggleAutoSend() {
        autoSend.toggle()
        refreshListenMenu()
    }

    // Live transcription: the words heard so far are kept up to date in the
    // input box. Only one update runs at a time; newer text replaces a waiting one.

    func showLive(_ text: String, session: Int, final: Bool) {
        liveSessionShown = session
        if liveBusy {
            // Never let a later partial update displace the final one.
            if liveWaiting?.2 != true || final { liveWaiting = (text, session, final) }
            return
        }
        liveBusy = true
        let script = """
            \(findInputJS)
            const read = () => (el.isContentEditable ? el.innerText : el.value).replace(/\\u00a0/g, ' ').replace(/\\n+$/, '');
            let cur = read();
            let st = window.__glassLive;
            // What was in the box before this recording stays in front of the new text.
            if (!st || st.session !== session) st = window.__glassLive = { session, base: cur };
            if (!cur.startsWith(st.base)) return 'edited';
            const want = st.base + (st.base && text ? ' ' : '') + text;
            if (cur !== want) {
              // While you are selecting text elsewhere on the page (to copy part
              // of a reply), the typing waits; the final text always goes in.
              const picked = getSelection();
              if (!final && picked && !picked.isCollapsed && !el.contains(picked.anchorNode)) return 'typed';
              el.focus();
              if (el.isContentEditable) {
                const sel = getSelection(); sel.selectAllChildren(el); sel.collapseToEnd();
              } else {
                el.setSelectionRange(el.value.length, el.value.length);
              }
              let same = 0;
              while (same < cur.length && same < want.length && cur[same] === want[same]) same++;
              // Take back only the part that changed, then type the rest.
              // ...as one selection and one edit, not a keystroke per character.
              const extra = Math.min(cur.length - same, 20000);
              if (extra > 0) {
                if (el.isContentEditable) {
                  const sel = getSelection();
                  for (let i = 0; i < extra; i++) sel.modify('extend', 'backward', 'character');
                } else {
                  el.setSelectionRange(el.value.length - extra, el.value.length);
                }
                document.execCommand('delete');
              }
              cur = read();
              same = 0;
              while (same < cur.length && same < want.length && cur[same] === want[same]) same++;
              if (want.length > same) document.execCommand('insertText', false, want.slice(same));
            }
            if (!final) return 'typed';
            window.__glassLive = null;
            if (!send || !text) return 'inserted';
            \(pressSendJS)
            """
        webView.callAsyncJavaScript(
            script, arguments: ["text": text, "session": session, "final": final, "send": autoSend],
            in: nil, in: .page) { result in
            var outcome = "failed"
            if case .success(let value) = result, let value = value as? String { outcome = value }
            if final || outcome != "typed" { dlog("live:", outcome, final ? "final" : "") }
            if final, !text.isEmpty, outcome == "no-input" || outcome == "failed" || outcome == "edited" {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.statusLabel.stringValue = "Copied to the clipboard; paste it with Cmd+V"
            }
            // A short pause keeps the typing smooth instead of frantic.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                self.liveBusy = false
                if let next = self.liveWaiting {
                    self.liveWaiting = nil
                    self.showLive(next.0, session: next.1, final: next.2)
                }
            }
        }
    }

    /// Types text into the input box, and optionally presses send.
    /// If the box can't be found the text goes to the clipboard instead.
    func addToChat(_ text: String, done: ((String) -> Void)? = nil) {
        let script = """
            \(findInputJS)
            el.focus();
            if (el.isContentEditable) {
              const sel = getSelection(); sel.selectAllChildren(el); sel.collapseToEnd();
            } else {
              el.setSelectionRange(el.value.length, el.value.length);
            }
            const existing = el.isContentEditable ? el.innerText.trim() : el.value.trim();
            if (!document.execCommand('insertText', false, (existing ? ' ' : '') + text)) return 'failed';
            if (!send) return 'inserted';
            \(pressSendJS)
            """
        webView.callAsyncJavaScript(script, arguments: ["text": text, "send": autoSend], in: nil, in: .page) { result in
            var outcome = "failed"
            if case .success(let value) = result, let value = value as? String { outcome = value }
            if outcome == "failed" || outcome == "no-input" {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.statusLabel.stringValue = "Copied to the clipboard; paste it with Cmd+V"
            }
            dlog("addToChat:", outcome)
            done?(outcome)
        }
    }
}
