// Loads the real script out of Sources/Glass.swift and serves stand-in pages
// at https://chatgpt.com/ and https://www.google.com/ (the script only runs there). Nothing
// here talks to the real site.
const fs = require('fs');
const path = require('path');

function glassSource({ alpha = 0, zen = true, hideSidebar = true, topInset = 0, text = 'default' } = {}) {
  const swift = fs.readFileSync(path.join(__dirname, '..', 'Sources', 'Glass.swift'), 'utf8');
  const start = swift.indexOf('#"""') + 4;
  const end = swift.lastIndexOf('"""#');
  if (start < 4 || end < 0) throw new Error('could not find the script in Glass.swift');
  return swift
    .slice(start, end)
    .replace('__ALPHA__', String(alpha))
    .replace('__ZEN__', String(zen))
    .replace('__HIDESB__', String(hideSidebar))
    .replace('__TOP__', String(topInset))
    .replace('__TEXT__', text);
}

const BASE_CSS = `
  html, body { margin: 0; height: 100%; background: rgb(33, 33, 33); color: #eee; font: 14px sans-serif; }
  body { display: flex; }
  .column { flex: 1; min-width: 0; display: flex; flex-direction: column; height: 100%; }
  header { position: sticky; top: 0; height: 52px; background: rgb(33, 33, 33); display: flex; align-items: center; gap: 8px; padding: 0 8px; }
  main { flex: 1; overflow: auto; position: relative; }
  .fade-top { position: sticky; top: 0; height: 40px; width: 100%; pointer-events: none;
    background-image: linear-gradient(rgb(0, 0, 0), rgba(0, 0, 0, 0)); }
  article { padding: 8px 16px; }
  .row { all: unset; display: flex; justify-content: flex-end; width: 100%; }
  [data-user-message-bubble] { background: rgb(10, 20, 110); border-radius: 18px; padding: 12px 16px; min-width: 14px; }
  pre { background: rgb(23, 23, 23); padding: 12px; }
  .pill { background: rgb(0, 100, 200); color: #fff; border: 0; padding: 6px 12px; }
  #thread-bottom-container { position: relative; padding: 12px; }
  #thread-bottom-container::before { content: ''; position: absolute; inset: 0; background: rgb(0, 0, 0); z-index: -1; }
  form { background-color: rgb(48, 48, 48); background-image: linear-gradient(rgb(48, 48, 48), rgb(40, 40, 40));
    border-radius: 24px; padding: 12px; }
  /* Like the real page: text on row 1 across all columns, buttons on row 2. */
  .grid { display: grid; grid-template-columns: 36px 0px 1fr; grid-template-rows: 60px 36px; }
  #thread-bottom-container::after { content: ''; display: block; height: 24px; }
  .lead { grid-row: 2; grid-column: 1; } .text { grid-row: 1; grid-column: 1 / -1; padding: 15px; }
  .trail { grid-row: 2; grid-column: 3; justify-self: end; display: flex; gap: 6px; }
  textarea { background: transparent; color: inherit; border: 0; height: 24px; width: 100%; }
  .actions { display: flex; gap: 4px; height: 32px; }
  .send { background: rgb(0, 100, 255); width: 32px; height: 32px; border-radius: 50%; border: 0; }
  .fine { font-size: 11px; text-align: center; padding: 4px; }
  .sidebar { background: rgb(23, 23, 23); height: 100%; }
`;

const THREAD = `
  <main>
    <div class="fade-top"></div>
    <article><button class="row"><div data-user-message-bubble role="button" tabindex="0">hi</div></button></article>
    <article>
      <p>Hello! How can I help?</p>
      <pre>print("code block")</pre>
      <button class="pill">Copy</button>
      <div class="actions"><button aria-label="Copy">c</button><button aria-label="Good response">g</button><button aria-label="Read aloud">r</button></div>
    </article>
  </main>
  <div id="thread-bottom-container">
    <form><div class="grid"><div class="lead"><button type="button" class="plus" aria-label="Add files and more">+</button></div><div class="text"><textarea placeholder="Ask ChatGPT"></textarea></div><div class="trail"><button type="button" class="model" aria-label="Select ChatGPT model">Instant</button><button type="button" class="mic" aria-label="Dictate">m</button><button type="button" class="voice" aria-label="Start Voice">v</button><button type="button" class="send" aria-label="Send"></button></div></div></form>
  </div>
  <div class="fine"><span>ChatGPT can make mistakes. Check important info.</span></div>
`;

// Signed in, narrow window: the sidebar is a popover behind a "Show sidebar" toggle.
const SIGNED_IN = `<!doctype html><html><head><style>${BASE_CSS}
  #browser-sidebar-popover { position: fixed; left: 0; top: 0; width: 260px; height: 90vh; z-index: 5; }
  .backdrop { position: fixed; inset: 0; background: rgba(0, 0, 0, 0.5); z-index: 4; }
</style></head><body><div class="column">
  <header><button id="toggle" aria-label="Show sidebar" aria-controls="browser-sidebar-popover" aria-expanded="false">≡</button><span>Chat title</span></header>
  ${THREAD}
</div><script>
  const toggle = document.getElementById('toggle');
  function setOpen(open) {
    const old = document.getElementById('browser-sidebar-popover');
    if (old) old.remove();
    document.querySelectorAll('.backdrop').forEach((b) => b.remove());
    if (open) {
      const shade = document.createElement('div');
      shade.className = 'backdrop';
      document.body.appendChild(shade);
      const d = document.createElement('div');
      d.id = 'browser-sidebar-popover'; d.setAttribute('role', 'dialog'); d.className = 'sidebar';
      d.innerHTML = '<nav aria-label="Chat history"><a href="#">A chat</a></nav>';
      document.body.appendChild(d);
    }
    toggle.setAttribute('aria-expanded', String(open));
    toggle.setAttribute('aria-label', open ? 'Hide sidebar' : 'Show sidebar');
  }
  toggle.addEventListener('click', () => setOpen(toggle.getAttribute('aria-expanded') !== 'true'));
</script></body></html>`;

// Signed out: a slide-over sidebar with "Open sidebar" / "Close sidebar", and a
// header that holds the Log in button.
const SIGNED_OUT = `<!doctype html><html><head><style>${BASE_CSS}
  #stage-slideover-sidebar { position: fixed; left: -330px; top: 0; width: 330px; z-index: 5; }
  #stage-slideover-sidebar.open { left: 0; }
</style></head><body>
  <div id="stage-slideover-sidebar" class="sidebar" inert><button aria-label="Close sidebar" id="close">×</button></div>
  <div class="column">
  <header><button aria-label="Open sidebar" id="open">≡</button><button id="login">Log in</button></header>
  ${THREAD}
</div><script>
  const sb = document.getElementById('stage-slideover-sidebar');
  document.getElementById('open').addEventListener('click', () => { sb.classList.add('open'); sb.removeAttribute('inert'); });
  document.getElementById('close').addEventListener('click', () => { sb.classList.remove('open'); sb.setAttribute('inert', ''); });
</script></body></html>`;

// Wide window: the sidebar is part of the layout and starts open. Closing it
// leaves a slim icon rail with the button that opens it again.
const WIDE = `<!doctype html><html><head><style>${BASE_CSS}
  #stage-slideover-sidebar { width: 260px; flex: none; }
  #stage-slideover-sidebar.rail { width: 52px; }
  #stage-slideover-sidebar.rail #close, #stage-slideover-sidebar:not(.rail) #open { display: none; }
</style></head><body>
  <div id="stage-slideover-sidebar" class="sidebar">
    <button aria-label="Close sidebar" id="close">×</button><button aria-label="Open sidebar" id="open">≡</button>
  </div>
  <div class="column"><header><span>Chat title</span></header>${THREAD}</div>
<script>
  const sb = document.getElementById('stage-slideover-sidebar');
  document.getElementById('close').addEventListener('click', () => sb.classList.add('rail'));
  document.getElementById('open').addEventListener('click', () => sb.classList.remove('rail'));
</script></body></html>`;

// Like the real page while it loads: first a stand-in input box built like the
// real one but with no form, and the real form only after the page's scripts ran.
const LATE = `<!doctype html><html><head><style>${BASE_CSS}</style></head><body><div class="column">
  <header><span>Chat title</span></header>
  <main><p>What's on your mind?</p>
  <div id="shell"><div class="body" style="border-radius:24px;background:rgb(48,48,48);padding:12px"><div class="grid">
    <div class="lead"><button type="button" aria-label="Add files and more">+</button></div>
    <div class="text"><textarea placeholder="Ask ChatGPT"></textarea></div>
    <div class="trail"><button type="button" aria-label="Dictate">m</button><button type="button" aria-label="Loading voice">v</button></div>
  </div></div></div>
  </main>
</div><script>
  setTimeout(() => {
    document.getElementById('shell').outerHTML = '<div id="thread-bottom-container"><form><div class="grid">' +
      '<div class="lead"><button type="button" aria-label="Add files and more">+</button></div>' +
      '<div class="text"><textarea placeholder="Ask ChatGPT"></textarea></div>' +
      '<div class="trail"><button type="button" aria-label="Dictate">m</button><button type="button" class="send" aria-label="Send"></button></div>' +
      '</div></form></div>';
  }, 700);
</script></body></html>`;

// A page with no input box at all.
const NO_INPUT = `<!doctype html><html><head><style>${BASE_CSS}</style></head><body><div class="column">
  <header><span>Library</span></header><main><p>Nothing to type into here.</p></main>
</div></body></html>`;

// Google's AI Mode, as far as the script cares: a top bar, a conversation with
// icon rows, and an input box in a bar fixed to the bottom. The input box is
// built a moment after the page, as on the real site.
const GOOGLE = `<!doctype html><html><head><style>
  html, body { margin: 0; height: 100%; background: rgb(31, 31, 31); color: #eee; font: 14px sans-serif; }
  header { height: 116px; background: rgb(31, 31, 31); }
  .dock { position: fixed; left: 0; right: 0; bottom: 0; padding: 16px 40px 24px; }
  .box { border-radius: 28px; background: rgb(48, 49, 52); padding: 12px; }
  .grid { display: flex; flex-wrap: wrap; }
  .text { flex: 1 0 100%; } textarea { width: 100%; background: transparent; color: inherit; border: 0; }
  .ring { position: relative; width: 61px; height: 50px; overflow: hidden; }
  .glow { position: absolute; inset: -40px; background-image: conic-gradient(red, blue, red); }
  .tabs { height: 40px; }
  .loader { position: relative; width: 57px; height: 46px; background: rgb(34, 36, 42); border-radius: 4px; }
  .loader i { display: inline-block; width: 4px; height: 4px; border-radius: 3px; background: rgb(232, 234, 242); margin: 20px 2px; }
  .fresh { position: relative; width: 90px; height: 40px; margin-left: auto; margin-right: 16px; }
  .fresh .layer { position: absolute; inset: 0; background: rgb(43, 45, 49); border-radius: 24px; }
  .fresh span { position: relative; }
  .icons2 { display: flex; height: 36px; } .icons2 > div { display: flex; }
  .cards { border: 1px solid rgb(60, 64, 67); border-radius: 24px; min-height: 120px; padding: 12px; }
  .said { background: rgb(60, 64, 67); border: 1px solid rgb(90, 94, 97); border-radius: 18px; padding: 8px 12px; display: inline-block; }
</style></head><body>
  <header><div role="navigation"><a href="/search?udm=2">Images</a></div>
    <a role="button" aria-label="AI Mode history" href="#">h</a><a aria-label="Google Account: Test" href="#">T</a></header>
  <div class="tabs" role="navigation"><div role="list"><div role="listitem"><a href="/search?q=x">All</a></div><div role="listitem"><a href="/search?udm=2">Images</a></div></div></div>
  <div role="main">
    <div><h2 style="position:absolute;clip:rect(0 0 0 0)">You said:</h2><div class="said" id="said">hi</div></div>
    <p>Hello there. <span class="chipwrap"><span><a href="https://example.com/" aria-label="Example"></a><button aria-label="Example (+5) - Related results">Example +5</button></span></span></p>
    <div class="icons"><button aria-label="Copy text">c</button><button aria-label="Good response">g</button></div>
    <div class="fresh"><div class="layer"></div><span>just sent</span></div>
    <div class="ring"><div class="glow"></div><div class="loader"><i></i><i></i><i></i></div></div>
    <div class="icons2"><div><button aria-label="Share">s</button><div role="button" aria-label="More options for response: hi">m</div></div><div role="button" aria-label="6 sites">+3</div></div>
    <div class="cards"><ul><li><a href="https://example.com/a" aria-label="A result">A result</a><button aria-label="About this result">i</button></li></ul>
      <div role="button" aria-label="Show all related results">Show all</div></div>
  </div>
  <div id="sfooter">footer</div>
<script>
  setTimeout(() => {
    const dock = document.createElement('div');
    dock.className = 'dock';
    dock.innerHTML = '<div class="box"><div class="grid"><div class="text"><textarea placeholder="Ask anything"></textarea></div>' +
      '<div class="tools"><button aria-label="Add files, tools, and more">+</button></div>' +
      '<div class="end"><button aria-label="Microphone">m</button><button aria-label="Send">s</button></div></div></div>';
    document.body.appendChild(dock);
    // The real page sets the bubble's colour on the element itself, after the fact.
    document.getElementById('said').style.backgroundColor = 'rgb(43, 45, 49)';
  }, 300);
</script></body></html>`;

const PAGES = { signedIn: SIGNED_IN, signedOut: SIGNED_OUT, wide: WIDE, late: LATE, noInput: NO_INPUT, google: GOOGLE };

// Opens a stand-in page with the glass script installed the way the app does it
// (before the page's own scripts). Messages to the app land in window.__sent.
async function open(page, { fixture = 'signedIn', url = 'https://chatgpt.com/', ...options } = {}) {
  await page.route('**/*', (route) =>
    route.fulfill({ contentType: 'text/html', body: PAGES[fixture] }));
  await page.addInitScript(() => {
    window.__sent = [];
    window.webkit = { messageHandlers: { glass: { postMessage: (m) => window.__sent.push(m) } } };
  });
  await page.addInitScript(glassSource(options));
  await page.goto(url);
}

// Opacity of an element's (or its pseudo-element's) background colour, 0 to 1.
async function backgroundAlpha(page, selector, pseudo = null) {
  return page.evaluate(([sel, ps]) => {
    const c = getComputedStyle(document.querySelector(sel), ps).backgroundColor;
    if (c === 'transparent') return 0;
    let m = c.match(/\/\s*([\d.]+)(%?)\s*\)$/);
    if (m) return m[2] ? parseFloat(m[1]) / 100 : parseFloat(m[1]);
    m = c.match(/^rgba\((?:[^,]+,){3}\s*([\d.]+)\s*\)$/);
    return m ? parseFloat(m[1]) : 1;
  }, [selector, pseudo]);
}

module.exports = { open, backgroundAlpha, glassSource };
