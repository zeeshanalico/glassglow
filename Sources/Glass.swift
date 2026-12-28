// The script injected into every page. It finds elements that paint an opaque
// background and swaps the colour for a see-through version of the same colour,
// so the blurred desktop behind the window shows through.
//
// ChatGPT's class names and CSS variables are machine-generated and change with
// every release, so this works from computed styles instead of selectors.

let glassScript = #"""
(() => {
  if (window.__glass) return;
  // Only ChatGPT itself is restyled; sign-in pages and other sites are left alone.
  const SITE = /(^|\.)chatgpt\.com$/.test(location.hostname) ? 'chatgpt'
    : /^(www\.)?google\.com$/.test(location.hostname) && !location.pathname.startsWith('/sorry') ? 'google' : '';
  if (!SITE) return;
  // On Google, zen belongs to AI Mode alone; an ordinary results page keeps
  // its search box and tabs.
  const zenHere = () => SITE !== 'google' || /[?&]udm=50(&|$)/.test(location.search);
  const G = (window.__glass = { site: SITE, alpha: __ALPHA__, zen: __ZEN__, hideSidebar: __HIDESB__, topInset: __TOP__, text: '__TEXT__' });

  const ELEVATED =
    '[role="dialog"],[role="menu"],[role="listbox"],[role="tooltip"],[popover],' +
    '[data-radix-popper-content-wrapper],[data-radix-menu-content]';
  // The input box is the one thing that keeps a faint tint, so it can be found.
  const COMPOSER = 'form, #thread-bottom-container, [data-testid*="composer"]';
  const USER_BUBBLE =
    '[data-user-message-bubble], [data-message-role="user"] *, [data-message-author-role="user"] *, [data-glass-bubble]';
  const INTERACTIVE = 'button, a, input, select, label';
  const SIDEBAR =
    '#ds-sidebar, #stage-slideover-sidebar, #browser-sidebar-popover, [id$="sidebar-popover"], ' +
    'nav[aria-label="Chat history"], [role="complementary"][aria-label="Sidebar"], ' +
    '[role="navigation"][aria-label="AI Mode history"]';
  // Inside the conversation itself (message bubbles, code blocks and the like).
  function inThread(el) {
    // Only real controls are left alone, and only the element itself is
    // checked: on narrow layouts a message bubble is a tappable role="button"
    // div that sits inside a button.
    if (!el.closest('main') || el.closest(COMPOSER)) return false;
    // The user's own bubble is cleared even when the page builds it as a button.
    return el.matches(USER_BUBBLE) || !el.matches(INTERACTIVE);
  }
  const SKIP = new Set(['IMG', 'VIDEO', 'CANVAS', 'IFRAME', 'PICTURE', 'SVG']);
  const BLUR = 'blur(24px) saturate(1.5)';

  const original = new WeakMap(); // element -> its own opaque background
  const treated = new Set();
  const style = document.createElement('style');

  // One text colour for the page, the input box and the sidebar. Coloured code
  // and pop-up menus (which keep their own tint) are left as the page made them.
  function textRule() {
    const colour = { white: '#fff', black: '#000', outline: '#fff' }[G.text];
    if (!colour) return '';
    const spots = SITE === 'google' ? ['body']
      : ['main', 'header', 'form', '#thread-bottom-container', '[data-glass-fine]'].concat(SIDEBAR.split(', '));
    const all = spots.map((s) => s + ',' + s + ' *:not(pre *):not(code *)').join(',');
    const holders = spots.map((s) => s + ' ::placeholder').join(',');
    let rule = all + '{color:' + colour + ' !important;-webkit-text-fill-color:' + colour + ' !important}' +
      holders + '{color:' + colour + ' !important;-webkit-text-fill-color:' + colour + ' !important;opacity:.6}';
    if (G.text === 'outline') {
      // A dark edge keeps white text readable over light and busy backgrounds.
      const edge = '0 0 2px #000,0 0 2px #000,0 0 3px rgba(0,0,0,.9),0 1px 4px rgba(0,0,0,.8)';
      rule += spots.join(',') + '{text-shadow:' + edge + ' !important}' +
        spots.map((s) => s + ' svg').join(',') + '{filter:drop-shadow(0 0 1px #000) drop-shadow(0 0 1px #000)}';
    }
    return rule;
  }

  // The buttons zen hides in ChatGPT's input box (compact() marks the same
  // ones): everything named below except Dictate and Stop.
  const ZEN_DROP = '[data-glass-strip] :is(button,[role="button"]):is(' +
    ['add files', 'attach', 'model', 'send', 'voice'].map((w) => '[aria-label*="' + w + '" i]').join(',') + ',' +
    ['composer-plus', 'model', 'send', 'voice'].map((w) => '[data-testid*="' + w + '" i]').join(',') + ')' +
    ['aria-label', 'data-testid'].map((a) => ':not([' + a + '*="dictat" i]):not([' + a + '*="stop" i])').join('');

  const G_DROP = '[role="main"] :is(button,[role="button"]):is(' +
    ['="Copy text"', '="Share"', '="Good response"', '="Bad response"', '="Personalized for you"', '^="More options for response"',
      '$=" sites"', '$=" site"', '$="Related results"', '="About this result"', '="Show all related results"']
      .map((m) => '[aria-label' + m + ']').join(',') + '),' +
    '[role="button"][aria-label="AI Mode history"],a[aria-label^="Google Account"],' +
    ':is(button,[role="button"])[aria-label^="Add files"]';

  // Classes Google gives the bubble behind your own message. Once one bubble
  // has been recognised, the stylesheet clears every later one the instant it
  // appears. Remembered between launches.
  const BUBBLE_KEY = 'glassglow-bubble-classes';
  const BUBBLE_DAYS = 14;
  // Only plain class selectors are accepted back from storage (the page's own
  // scripts can write there too), and only for two weeks: Google renames its
  // classes, and a stale name must not outlive what it once meant.
  const CLASS_SELECTOR = /^(\.(?:[-\w]|\\[^\s{}])+){1,8}$/;
  let bubbleClasses = [];
  function loadBubbles() {
    try {
      const saved = JSON.parse(localStorage.getItem(BUBBLE_KEY));
      if (!saved || Array.isArray(saved) || !Array.isArray(saved.list)) return [];
      if (!(Date.now() - saved.at < BUBBLE_DAYS * 864e5)) return [];
      return saved.list.filter((c) => typeof c === 'string' && c.length < 200 && CLASS_SELECTOR.test(c)).slice(-24);
    } catch (e) { return []; }
  }
  bubbleClasses = loadBubbles();
  function learnBubble(el) {
    const names = typeof el.className === 'string' ? el.className.trim().split(/\s+/).filter(Boolean) : [];
    if (!names.length) return;
    const sel = names.map((n) => '.' + CSS.escape(n)).join('');
    if (bubbleClasses.includes(sel) || !CLASS_SELECTOR.test(sel)) return;
    // A name shared by many things on the page is not a bubble's own.
    try {
      const main = document.querySelector('[role="main"]');
      if (main && main.querySelectorAll(sel).length > 40) return;
    } catch (e) { return; }
    bubbleClasses = bubbleClasses.concat(sel).slice(-24);
    try { localStorage.setItem(BUBBLE_KEY, JSON.stringify({ at: Date.now(), list: bubbleClasses })); } catch (e) {}
    writeStyle();
  }
  G.learned = () => bubbleClasses.slice();

  function writeStyle() {
    const a = Math.max(0, Math.min(100, G.alpha));
    // A header holding the Log in button stays, or there is no way to sign in.
    // (Headers inside articles and dialogs are content, not the page's top bar.)
    const HEADER = 'body header:not(article header):not([role="dialog"] header):not([data-glass-keep])';
    style.textContent =
      ':root{--glass-a:' + a + '%;--glass-p:' + a / 2 + '%;--glass-g:' + Math.max(30, a) + '%;--glass-c:' +
      '12%;--glass-e:35%}' + // panels keep their own light tint whatever the slider says
      'html{background:transparent !important}' +
      // A page that is still being put into its zen layout stays unseen, so
      // it appears already arranged instead of changing in front of you.
      'html[data-glass-veil] body{opacity:0 !important}' +
      // The page fades in when it is shown; hiding it stays instant.
      '@media (prefers-reduced-motion: no-preference){html:not([data-glass-veil]) body{transition:opacity .16s ease-out}}' +
      // Your own message on Google: no bubble, no outline.
      ['[data-glass-bubble]'].concat(SITE === 'google' ? bubbleClasses.map((c) => '[role="main"] ' + c + ':not(button):not(a)') : []).join(',') +
      '{background:transparent !important;border-color:transparent !important;box-shadow:none !important}' +
      '[data-glass-pseudo]::before,[data-glass-pseudo]::after{background:transparent !important}' +
      // The open sidebar lies over the conversation; blur what is under it.
      SIDEBAR + '{-webkit-backdrop-filter:blur(22px) saturate(1.3) !important;backdrop-filter:blur(22px) saturate(1.3) !important}' +
      textRule() +
      // The input hint carries the app's name instead of the site's.
      'form [data-placeholder^="Ask"]::before{content:"Ask Glassglow" !important}' +
      (G.zen && SITE === 'chatgpt'
        // Zen: the page's own header is gone, and when the page runs up under
        // the window's title bar, text fades out before it reaches the buttons.
        // The bar keeps its place in the layout but must not answer the mouse:
        // it lies under the window's own buttons, and its tooltips ("Temporary
        // chat") would pop up when those are hovered.
        ? HEADER + '{opacity:0 !important;visibility:hidden !important;pointer-events:none !important}' +
          HEADER + ' *{pointer-events:none !important}' +
          '[data-glass-fine],[data-glass-actions],[data-glass-zenhide],[data-glass-noafter]::after{display:none !important}' +
          // Buttons zen leaves out of the input box. The page adds and removes
          // some as you type (Send on the first letter, Voice when the box is
          // emptied), so the stylesheet hides them the instant they exist;
          // waiting for the next check would let them flash.
          ZEN_DROP + '{display:none !important}' +
          // The input box as a plain strip: no border, no rounded corners.
          '[data-glass-strip],[data-glass-strip] :not(button):not([role="button"]){border-radius:0 !important;' +
          'box-shadow:none !important;border-color:transparent !important;outline:none !important}' +
          // One line of text until more is typed.
          '[data-glass-cell="text"]{padding-top:5px !important;padding-bottom:5px !important}' +
          '[data-glass-cell="text"] *{min-height:0 !important;margin-top:0 !important;margin-bottom:0 !important;' +
          'padding-top:0 !important;padding-bottom:0 !important}' +
          (G.topInset > 0
            ? SIDEBAR + '{padding-top:' + Math.round(G.topInset) + 'px !important;box-sizing:border-box !important}' +
              'main{-webkit-mask-image:linear-gradient(to bottom,transparent ' + Math.round(G.topInset * 0.7) +
              'px,#000 ' + Math.round(G.topInset * 1.7) + 'px);mask-image:linear-gradient(to bottom,transparent ' +
              Math.round(G.topInset * 0.7) + 'px,#000 ' + Math.round(G.topInset * 1.7) + 'px)}'
            : '')
        : '') +
      (G.zen && SITE === 'google' && zenHere()
        // Zen on Google's AI Mode: no top bar, tabs or account picture, no icon
        // rows; the input box is one plain strip along the bottom edge.
        ? 'header,#sfooter,[data-glass-fine],[data-glass-actions],[data-glass-zenhide]{display:none !important}' +
          // Known buttons are hidden by name the instant the page creates them
          // (the reply's icons, the sources, the bar's buttons); finding and
          // marking their rows follows a moment later and only closes the gaps.
          G_DROP + '{display:none !important}' +
          // The row of search tabs (AI Mode, All, Images...) above the page.
          '[role="navigation"]:not([aria-label]):not([role="main"] *):has([role="list"]){display:none !important}' +
          '[data-glass-gdock]{left:0 !important;right:0 !important;bottom:0 !important;top:auto !important;width:auto !important;' +
          'height:auto !important;min-height:0 !important;padding:0 !important;margin:0 !important;display:block !important}' +
          '[data-glass-gflat],[data-glass-ggrid]{margin:0 !important;width:100% !important;max-width:none !important;min-height:0 !important;' +
          'height:auto !important;border-radius:0 !important;border:0 !important;box-shadow:none !important;outline:none !important}' +
          // Google animates its input box whenever it moves; here it would slide
          // into place for a third of a second each time zen is switched on.
          '[data-glass-gdock],[data-glass-gflat],[data-glass-ggrid],[data-glass-gcell]{transition:none !important;animation:none !important}' +
          // The answer scrolls underneath the strip; blurred, it does not
          // show through the words being typed.
          '[data-glass-gdock]{-webkit-backdrop-filter:blur(18px) saturate(1.3) !important;backdrop-filter:blur(18px) saturate(1.3) !important;' +
          'background-color:color-mix(in srgb, #202124 var(--glass-g), transparent) !important;z-index:1000 !important}' +
          '[data-glass-gflat]{padding:0 !important}' +
          '[data-glass-ggrid]{display:flex !important;align-items:center !important;gap:4px !important;padding:6px 8px !important;box-sizing:border-box !important}' +
          '[data-glass-gcell="text"]{flex:1 1 auto !important;min-width:0 !important;margin:0 !important;padding:0 6px !important;' +
          'display:block !important;height:auto !important;min-height:0 !important}' +
          '[data-glass-gcell="text"] *{margin:0 !important;min-height:0 !important;max-width:none !important;' +
          '-webkit-mask-image:none !important;mask-image:none !important}' +
          '[data-glass-gcell="text"] > :not(textarea):not(:has(textarea)){display:none !important}' +
          '[data-glass-gcell="text"] textarea{width:100% !important}' +
          // Google grows the box with the text. Past a few lines it scrolls
          // instead, or a long message would run off the bottom of the window.
          '[data-glass-gcell="text"]{max-height:min(40vh, 200px) !important;overflow-y:auto !important;overscroll-behavior:contain !important}' +
          '[data-glass-gcell="keep"]{flex:none !important;display:flex !important;align-items:center !important;margin:0 !important;padding:0 !important}' +
          // Google places these cells itself at times (absolute, shifted by a
          // transform), which lifts the microphone out of the strip. In the
          // strip they sit in the row like everything else.
          '[data-glass-gcell]{position:static !important;transform:none !important;inset:auto !important;float:none !important}' +
          (G.topInset > 0
            // Room for the window's own buttons. (A fade mask, as on ChatGPT,
            // would also fade the input strip, which lives inside the same box.)
            ? 'body{padding-top:' + Math.round(G.topInset) + 'px !important;box-sizing:border-box !important}' +
              // ...and what scrolls up under those buttons is blurred away.
              'body::before{content:"";position:fixed;top:0;left:0;right:0;height:' + Math.round(G.topInset * 1.2) + 'px;z-index:999;' +
              'pointer-events:none;-webkit-backdrop-filter:blur(14px);backdrop-filter:blur(14px);' +
              '-webkit-mask-image:linear-gradient(#000 65%,transparent);mask-image:linear-gradient(#000 65%,transparent)}'
            : '')
        : '');
  }

  function alphaOf(c) {
    if (!c || c === 'transparent') return 0;
    let m = c.match(/\/\s*([\d.]+)(%?)\s*\)$/);
    if (m) return m[2] ? parseFloat(m[1]) / 100 : parseFloat(m[1]);
    m = c.match(/^rgba\((?:[^,]+,){3}\s*([\d.]+)\s*\)$/);
    if (m) return parseFloat(m[1]);
    return 1;
  }

  function glassAncestor(el) {
    for (let p = el.parentElement; p; p = p.parentElement) {
      if (original.has(p)) return p;
    }
    return null;
  }

  function mix(color, variable) {
    return 'color-mix(in srgb, ' + color + ' var(' + variable + '), transparent)';
  }

  // Decide how one element should be painted, given its real background.
  function paint(el, bg) {
    const isBody = el === document.body;
    // The sidebar is a clear, blurred pane, even where the page builds it as a dialog.
    const side = !isBody && el.closest(SIDEBAR);
    const elevatedRoot = side ? null : el.closest(ELEVATED);
    const parent = glassAncestor(el);
    const sameAsParent =
      !isBody && parent && original.get(parent) === bg &&
      (!elevatedRoot || elevatedRoot.contains(parent));

    let value, blur = false;
    if (!isBody && !side && el.matches(USER_BUBBLE)) {
      // Your own message never gets a bubble, whatever the opacity is set to.
      value = 'transparent';
    } else if (sameAsParent) {
      // The ancestor already supplies this tint; painting again would stack.
      value = 'transparent';
      // Bars that content scrolls underneath get a blur so text stays readable.
      const cs = getComputedStyle(el);
      blur = cs.pointerEvents !== 'none' && el.offsetHeight < innerHeight * 0.6 &&
        (cs.position === 'sticky' || cs.position === 'fixed');
    } else if (side) {
      value = mix(bg, '--glass-c');
      blur = el.offsetHeight >= innerHeight * 0.6;
    } else if (elevatedRoot) {
      value = mix(bg, '--glass-e');
      blur = true;
    } else if (!isBody && el.offsetHeight >= innerHeight * 0.6) {
      value = mix(bg, '--glass-p'); // tall panel, such as the sidebar
    } else {
      // Everything follows the base opacity (clear by default) except the input box.
      value = mix(bg, !isBody && el.closest(COMPOSER) ? '--glass-c' : '--glass-a');
    }
    el.style.setProperty('background-color', value, 'important');
    // A plain colour gradient painted over the background would stay solid.
    const image = getComputedStyle(el).backgroundImage;
    if (image.includes('gradient') && !image.includes('url(')) {
      el.style.setProperty('background-image', 'none', 'important');
      el.setAttribute('data-glass-image', '');
    }
    if (blur) {
      el.style.setProperty('-webkit-backdrop-filter', BLUR, 'important');
      el.style.setProperty('backdrop-filter', BLUR, 'important');
    }
    el.setAttribute('data-glass', blur ? 'blur' : '1');
  }

  function unpaint(el) {
    el.style.removeProperty('background-color');
    if (el.getAttribute('data-glass-image') === '') {
      el.style.removeProperty('background-image');
      el.removeAttribute('data-glass-image');
    }
    if (el.getAttribute('data-glass') === 'blur') {
      el.style.removeProperty('-webkit-backdrop-filter');
      el.style.removeProperty('backdrop-filter');
    }
    el.removeAttribute('data-glass');
  }

  // A small hovered element may be showing a temporary highlight colour.
  function transient(el) {
    // The input box is exempt: the mouse usually rests on it.
    return el !== document.body && el.offsetHeight < 120 && el.matches(':hover') && !el.closest(COMPOSER);
  }

  function treat(el) {
    if (!(el instanceof HTMLElement) || treated.has(el)) return;
    if (SKIP.has(el.tagName.toUpperCase())) return;
    if (el !== document.body && inThread(el)) {
      // Bubbles can be tiny ("hi"), so the usual size floor does not apply.
      if (el.offsetWidth < 20 || el.offsetHeight < 16) return;
    } else if (el !== document.body) {
      const h = el.offsetHeight;
      if (el.offsetWidth < 150 || h < 2) return;
      // Thin strips only count when they are decorative overlays (fade edges).
      if (h < 28 && getComputedStyle(el).pointerEvents !== 'none') return;
    }
    markPseudo(el);
    if (transient(el)) return;
    const cs = getComputedStyle(el);
    const bg = cs.backgroundColor;
    if (alphaOf(bg) < 0.9) {
      // A see-through dark sheet over the whole page (the dimming behind an open
      // sidebar or dialog) would shade the glass.
      if (alphaOf(bg) > 0.05 && el !== document.body && !el.hasAttribute('data-glass-dim') &&
          (cs.position === 'fixed' || cs.position === 'absolute') &&
          el.offsetWidth >= innerWidth * 0.9 && el.offsetHeight >= innerHeight * 0.9) {
        el.style.setProperty('background-color', 'transparent', 'important');
        el.setAttribute('data-glass-dim', '');
      }
      // No solid colour, but a wide colour gradient (the fade bands above and
      // below the conversation) would still paint a dark strip.
      const image = cs.backgroundImage;
      if (el.offsetWidth >= 150 && image.includes('gradient') && !image.includes('url(') &&
          cs.webkitBackgroundClip !== 'text' && !el.hasAttribute('data-glass-image')) {
        el.style.setProperty('background-image', 'none', 'important');
        el.setAttribute('data-glass-image', 'only');
      }
      return;
    }
    original.set(el, bg);
    treated.add(el);
    paint(el, bg);
  }

  // Wide elements whose ::before or ::after paints a solid colour (the strip
  // behind the input box) are tagged so the stylesheet can clear it.
  function markPseudo(el) {
    if (el.hasAttribute('data-glass-pseudo') || el.offsetWidth < 150) return;
    for (const which of ['::before', '::after']) {
      const cs = getComputedStyle(el, which);
      if (cs.content === 'none') continue;
      const solidImage = cs.backgroundImage.includes('gradient') && !cs.backgroundImage.includes('url(');
      if (alphaOf(cs.backgroundColor) >= 0.9 || solidImage) {
        const r = el.getBoundingClientRect();
        if (r.width >= 150 && r.height >= 20) { el.setAttribute('data-glass-pseudo', ''); return; }
      }
    }
  }

  function scan(rootNode) {
    if (!document.body) return;
    if (!rootNode || rootNode === document.body) {
      treat(document.body);
      rootNode = document.body;
    } else {
      treat(rootNode);
    }
    rootNode.querySelectorAll('*').forEach(treat);
  }

  // The same check over the whole page, in short slices so a long conversation
  // never holds the page up: a few milliseconds of work, then a pause.
  let sweeping = false;
  // What a sweep found clear is left alone for a minute; new elements are
  // looked at as they arrive, so only a late change of colour waits that long.
  let swept = new WeakMap();
  function sweep(fresh) {
    if (sweeping || !document.body) return;
    if (fresh) swept = new WeakMap();
    const started = performance.now();
    sweeping = true;
    treat(document.body);
    const list = document.body.querySelectorAll('*');
    let i = 0;
    const step = () => {
      const t0 = performance.now();
      try {
        while (i < list.length) {
          const el = list[i++];
          if (el.isConnected && !treated.has(el) && !(started - swept.get(el) < 60000)) { swept.set(el, started); treat(el); }
          if (i % 25 === 0 && performance.now() - t0 > 5) break;
        }
      } catch (e) { G.lastError = 'sweep: ' + e; i = list.length; }
      if (i < list.length) setTimeout(step, 40); else sweeping = false;
    };
    step();
  }

  // Re-read the real background of everything already treated, in case a
  // class change (theme switch, selection state) gave it a new colour.
  function revalidate() {
    const list = [];
    for (const el of treated) {
      if (!el.isConnected) { treated.delete(el); original.delete(el); continue; }
      if (!transient(el)) list.push(el);
    }
    for (const el of list) {
      el.style.setProperty('transition', 'none', 'important');
      unpaint(el);
    }
    const now = list.map((el) => getComputedStyle(el).backgroundColor);
    list.forEach((el, i) => {
      if (alphaOf(now[i]) < 0.9) { treated.delete(el); original.delete(el); }
      else original.set(el, now[i]);
    });
    list.forEach((el, i) => { if (treated.has(el)) paint(el, now[i]); });
    if (list.length) void getComputedStyle(list[0]).backgroundColor;
    for (const el of list) el.style.removeProperty('transition');
  }

  // The sidebar's right edge, so the app can slide the page left to hide it.
  let lastSidebar = -1;
  let lastOpen = null;
  let lastKeep = null;
  function findSidebar() {
    if (SITE === 'google') return document.querySelector('[role="navigation"][aria-label="AI Mode history"]');
    let el = document.querySelector(SIDEBAR);
    if (!el) return null;
    while (el.parentElement && el.parentElement !== document.body) {
      const w = el.parentElement.getBoundingClientRect().width;
      if (w === 0 || w > 420) break;
      el = el.parentElement;
    }
    return el;
  }
  // ChatGPT's own open/close sidebar button, if one is showing.
  // The page words it differently by layout and sign-in state ("Open sidebar",
  // "Show sidebar", a toggle with aria-expanded), so match loosely.
  const SIDEBAR_WORDS = { Open: /^(open|show|expand)\b.*sidebar/i, Close: /^(close|hide|collapse)\b.*sidebar/i };
  function sidebarButton(kind) {
    // Google's history drawer has one button for both directions. It still
    // answers a click while zen hides the bar it sits in.
    if (SITE === 'google') {
      const close = kind === 'Close' && [...document.querySelectorAll('button[aria-label="Close sidebar"]')].find((b) => b.offsetWidth > 0);
      return close || document.querySelector('a[role="button"][aria-label="AI Mode history"], [role="button"][aria-label="AI Mode history"]');
    }
    const list = document.querySelectorAll(
      'button[aria-label*="sidebar" i], button[data-testid*="sidebar"], button[aria-controls*="sidebar"]');
    for (const b of list) {
      const label = b.getAttribute('aria-label') || '';
      const id = b.getAttribute('data-testid') || '';
      const expanded = b.getAttribute('aria-expanded');
      const fits = SIDEBAR_WORDS[kind].test(label) || id === kind.toLowerCase() + '-sidebar-button' ||
        (b.hasAttribute('aria-controls') && expanded === (kind === 'Close' ? 'true' : 'false'));
      if (!fits) continue;
      const r = b.getBoundingClientRect();
      if (r.width > 0 && r.height > 0 && !b.closest('[inert]')) return b;
    }
    return null;
  }
  function sidebarOpen() {
    const sb = findSidebar();
    if (sb) {
      const r = sb.getBoundingClientRect();
      // Mostly on screen: a closed drawer can leave a sliver inside the window.
      if (r.width > 120 && r.left > -r.width / 2 && getComputedStyle(sb).visibility !== 'hidden') return true;
    }
    return !!document.querySelector('button[aria-controls*="sidebar"][aria-expanded="true"]');
  }
  let lastSidebarClick = 0;
  function pressSidebar(kind) {
    const b = sidebarButton(kind);
    if (!b || Date.now() - lastSidebarClick < 1500) return false;
    lastSidebarClick = Date.now();
    b.click();
    return true;
  }
  // The sidebar is closed automatically once per request (page load, or the
  // app's toggle). After that the page's own sidebar button is left to work.
  let hideDone = false, hideTries = 0;
  function reportSidebar() {
    let px = 0;
    const sb = findSidebar();
    const open = sidebarOpen();
    if (G.hideSidebar && open) {
      if (!hideDone) {
        // A few tries, then stop: never click away at a page that won't close it.
        if (sidebarButton('Close') && hideTries < 5) { if (pressSidebar('Close')) hideTries++; return; }
        hideDone = true;
      } else {
        G.hideSidebar = false; // opened from the page itself
      }
    }
    if (G.hideSidebar && !open) hideDone = true;
    if (sb && !open) {
      // What a closed sidebar leaves behind on wide layouts is a slim icon
      // rail; the app slides the page left by its width to hide it.
      const r = sb.getBoundingClientRect();
      if (Math.abs(r.left) <= 1 && r.width > 0 && r.right <= 120 && r.height >= innerHeight * 0.6) {
        px = Math.round(r.right);
      }
    }
    const keep = !!document.querySelector('header[data-glass-keep]');
    if (px === lastSidebar && open === lastOpen && keep === lastKeep) return;
    lastSidebar = px;
    lastOpen = open;
    lastKeep = keep;
    try { webkit.messageHandlers.glass.postMessage({ sidebar: px, open: open, header: keep }); } catch (e) {}
  }

  // Panels (sidebar, input box, menus and dialogs) get a fixed light blur of
  // their own, drawn by the app behind the page. This tells it where they are.
  let lastPanels = '';
  function reportPanels() {
    const found = [];
    const add = (el) => {
      if (!el || found.length >= 8) return;
      const cs = getComputedStyle(el);
      if (cs.visibility === 'hidden' || cs.display === 'none' || +cs.opacity < 0.5) return;
      const r = el.getBoundingClientRect();
      const x = Math.max(0, r.left), y = Math.max(0, r.top);
      const w = Math.min(innerWidth, r.right) - x, h = Math.min(innerHeight, r.bottom) - y;
      if (w < 40 || h < 24) return;
      found.push([Math.round(x), Math.round(y), Math.round(w), Math.round(h), Math.round(parseFloat(cs.borderTopLeftRadius) || 0)]);
    };
    const veiled = document.documentElement.hasAttribute('data-glass-veil');
    const sb = !veiled && sidebarOpen() ? findSidebar() : null;
    add(sb);
    // The input box is whichever tinted element inside the form is largest
    // (the form itself is often just an unrounded wrapper).
    let box = null, area = 0;
    for (const el of veiled ? [] : document.querySelectorAll(
        'form[data-glass], form [data-glass], [data-glass-strip][data-glass], [data-glass-strip] [data-glass]')) {
      const size = el.offsetWidth * el.offsetHeight;
      if (size > area) { box = el; area = size; }
    }
    add(box);
    for (const el of veiled ? [] : document.querySelectorAll(ELEVATED)) {
      if (sb && (sb === el || sb.contains(el) || el.contains(sb))) continue;
      if (el.parentElement && el.parentElement.closest(ELEVATED)) continue;
      if (!el.hasAttribute('data-glass') && !el.querySelector('[data-glass]')) continue;
      add(el.hasAttribute('data-glass') ? el : el.querySelector('[data-glass]'));
    }
    const text = JSON.stringify(found);
    if (text === lastPanels) return;
    lastPanels = text;
    try { webkit.messageHandlers.glass.postMessage({ panels: found }); } catch (e) {}
  }

  // Zen keeps the conversation as large as possible: the row of icons under
  // each reply is hidden, and the input box becomes a single line sitting on
  // the bottom edge of the window.
  // The input box on screen. The page can keep more than one form around (an
  // old one fading out, an edit box), so take the visible one, largest first.
  function composerForm() {
    let best = null, area = 0;
    for (const f of document.querySelectorAll('form')) {
      if (!f.querySelector('textarea, [contenteditable]')) continue;
      const r = f.getBoundingClientRect();
      const cs = getComputedStyle(f);
      if (r.width < 40 || r.height < 10 || cs.visibility === 'hidden' || cs.display === 'none') continue;
      const size = r.width * r.height + (f.closest('#thread-bottom-container') ? 1e7 : 0);
      if (size > area) { best = f; area = size; }
    }
    return best || earlyBox();
  }
  // While the page is still starting up there is no form yet, only a stand-in
  // input box built the same way. Zen arranges that one too, so the layout is
  // right from the first moment instead of changing seconds later.
  function earlyBox() {
    if (document.querySelector('form')) return null;
    const t = [...document.querySelectorAll('main textarea, [role="main"] textarea')].find((x) => x.offsetWidth > 0);
    if (!t || t.closest(ELEVATED)) return null;
    for (let p = t.parentElement; p && p !== document.body; p = p.parentElement) {
      if (parseFloat(getComputedStyle(p).borderTopLeftRadius) >= 12) return p;
    }
    return null;
  }
  let afterChecked = new WeakSet();
  // Takes a mark off every element carrying it, along with the inline styles
  // that were set with it.
  function clearMark(name, props) {
    for (const el of document.querySelectorAll('[' + name + ']')) {
      for (const prop of props || []) el.style.removeProperty(prop);
      el.removeAttribute(name);
    }
  }
  // What zen sets on ChatGPT's input box, by mark.
  const ZEN_MARKS = {
    'data-glass-strip': ['width', 'max-width', 'align-self', 'margin-left', 'margin-right', 'transform'],
    'data-glass-drop': [],
    'data-glass-row': ['grid-template-columns', 'grid-template-rows', 'grid-template-areas', 'align-items', 'padding-bottom', 'padding-top'],
    'data-glass-cell': ['grid-area', 'min-height'],
    'data-glass-flat': ['padding-bottom', 'margin-bottom'],
    'data-glass-noafter': [], 'data-glass-zenhide': [], 'data-glass-actions': [],
  };
  // Puts back everything zen rearranged.
  function undoZen() {
    for (const name in ZEN_MARKS) clearMark(name, ZEN_MARKS[name]);
    afterChecked = new WeakSet();
  }
  // Google's layout is done by the stylesheet alone, so its marks carry no styles.
  const G_BOX_MARKS = ['data-glass-gdock', 'data-glass-gflat', 'data-glass-ggrid', 'data-glass-gcell', 'data-glass-zenhide'];
  const G_MARKS = G_BOX_MARKS.concat('data-glass-actions');
  function undoGoogle() { G_MARKS.forEach((name) => clearMark(name)); }
  // Zen for Google's AI Mode. Google's class names are scrambled and change, so
  // everything is found by role, label and layout instead.
  function compactGoogle() {
    if (!G.zen || !zenHere()) {
      if (document.querySelector(G_MARKS.map((a) => '[' + a + ']').join(','))) undoGoogle();
      return;
    }
    try {
      for (const b of document.querySelectorAll(
          'button[aria-label="Copy text"], button[aria-label="Good response"], button[aria-label^="Copy "], button[aria-label^="Edit "], ' +
          '[role="main"] button[aria-label="Share"], [role="main"] [aria-label="Personalized for you"], ' +
          '[role="main"] [aria-label^="More options for response"], [role="main"] [role="button"][aria-label$=" sites"], ' +
          '[role="main"] [role="button"][aria-label$=" site"]')) {
        if (b.closest('[data-glass-actions]') || b.closest('pre')) continue;
        let e = b;
        // Up through wrappers that hold nothing but icons (and a count such as "+3").
        for (let p = e.parentElement; p && p.offsetHeight <= 60 && !p.matches('[role="main"], body') &&
             !p.querySelector('textarea') && p.innerText.trim().length <= 4; p = e.parentElement) e = p;
        e.setAttribute('data-glass-actions', '');
      }
    } catch (e) { G.lastError = 'google actions: ' + e; }
    try {
      // The sources: the small site chips inside the answer, and the cards of
      // related results under it. Zen shows the answer alone.
      for (const chip of document.querySelectorAll('[role="main"] button[aria-label$="Related results"]')) {
        if (chip.closest('[data-glass-zenhide]')) continue;
        const own = chip.innerText.trim().length;
        let e = chip;
        for (let p = e.parentElement; p && p.tagName === 'SPAN' && p.offsetHeight <= 28 &&
             p.innerText.trim().length <= own + 2; p = e.parentElement) e = p;
        e.setAttribute('data-glass-zenhide', '');
      }
      for (const b of document.querySelectorAll(
          '[role="main"] [aria-label="About this result"], [role="main"] [aria-label="Show all related results"]')) {
        if (b.closest('[data-glass-zenhide]')) continue;
        for (let p = b.parentElement; p && !p.matches('[role="main"], body'); p = p.parentElement) {
          // The card is the rounded, outlined box around the list of results.
          const cs = getComputedStyle(p);
          if (parseFloat(cs.borderTopLeftRadius) >= 16 && p.offsetHeight > 80 && parseFloat(cs.borderTopWidth) > 0) {
            p.setAttribute('data-glass-zenhide', '');
            break;
          }
        }
      }
    } catch (e) { G.lastError = 'google sources: ' + e; }
    try {
      // The row of search tabs and the history button can sit outside <header>.
      const drawer = findSidebar();
      for (const nav of document.querySelectorAll('[role="navigation"]')) {
        if (nav === drawer || nav.offsetWidth === 0 || nav.querySelector('textarea') || (drawer && drawer.contains(nav))) continue;
        if (nav.querySelector('a[href*="udm="], a[href*="tbm="], [role="link"]')) nav.setAttribute('data-glass-zenhide', '');
      }
      for (const b of document.querySelectorAll('[role="button"][aria-label="AI Mode history"], a[aria-label^="Google Account"]')) {
        if (b.offsetWidth > 0 && !(drawer && drawer.contains(b))) b.setAttribute('data-glass-zenhide', '');
      }
    } catch (e) { G.lastError = 'google bar: ' + e; }
    const t = [...document.querySelectorAll('textarea')].find((x) => x.offsetWidth > 0);
    if (!t) return;
    // Marks left on an input box the page has since replaced or rebuilt.
    const stale = [...document.querySelectorAll('[data-glass-ggrid],[data-glass-gdock]')].some((el) => !el.contains(t));
    if (stale) G_BOX_MARKS.forEach((name) => clearMark(name));
    const label = (b) => b.getAttribute('aria-label') || '';
    // The input box: the nearest rounded ancestor; its dock: the fixed bar holding it.
    let box = null, dock = null;
    for (let p = t.parentElement; p && p !== document.body; p = p.parentElement) {
      const cs = getComputedStyle(p);
      if (!box && parseFloat(cs.borderTopLeftRadius) >= 12) box = p;
      if (cs.position === 'fixed') { dock = p; break; }
    }
    const scope = dock || box;
    if (!scope) return;
    // The dictate button nearest the text: the one sharing the smallest box with it.
    const near = (b) => { let n = 0; for (let p = t; p && !p.contains(b); p = p.parentElement) n++; return n; };
    const mic = [...scope.querySelectorAll('button, [role="button"]')]
      // (One that arrived inside a cell this script had already hidden counts too.)
      .filter((b) => (b.offsetWidth > 0 || b.closest('[data-glass-gcell],[data-glass-zenhide]')) && /microphone|dictat|listening/i.test(label(b)))
      .sort((a, b) => near(a) - near(b))[0];
    let grid = t.parentElement;
    if (mic) while (grid && grid !== scope && !grid.contains(mic)) grid = grid.parentElement;
    else grid = box;
    if (!grid) return;
    // An earlier pass may have settled on another grid (before the microphone
    // button existed); its marks would hide the wrong cells.
    const old = document.querySelector('[data-glass-ggrid]');
    if (old && old !== grid) G_BOX_MARKS.forEach((name) => clearMark(name));
    const stops = (b) => /^stop/i.test(label(b));
    grid.setAttribute('data-glass-ggrid', '');
    for (const c of grid.children) {
      if (c.contains(t)) {
        c.setAttribute('data-glass-gcell', 'text');
        for (const b of c.querySelectorAll('button, [role="button"]')) if (!stops(b)) b.setAttribute('data-glass-zenhide', '');
      } else if (mic && c.contains(mic)) {
        c.setAttribute('data-glass-gcell', 'keep');
        for (const b of c.querySelectorAll('button, [role="button"]')) {
          if (b !== mic && !b.contains(mic) && !mic.contains(b) && !stops(b)) b.setAttribute('data-glass-zenhide', '');
        }
      } else c.setAttribute('data-glass-zenhide', '');
    }
    // Thin fades laid over the text.
    for (const el of grid.querySelectorAll('*')) {
      if (!el.contains(t) && el.offsetHeight > 0 && el.offsetHeight <= 12 && !el.textContent.trim() &&
          getComputedStyle(el).position === 'absolute') el.setAttribute('data-glass-zenhide', '');
    }
    // The empty space the hidden top bar leaves above the conversation.
    try {
      const drawer = findSidebar();
      for (let p = document.querySelector('[role="main"]'); p && p !== document.body && p.parentElement; p = p.parentElement) {
        for (const sib of p.parentElement.children) {
          if (sib === p) break;
          if (sib.offsetHeight > 0 && !sib.innerText.trim() && !sib.contains(t) && !(drawer && (sib.contains(drawer) || drawer.contains(sib))) &&
              getComputedStyle(sib).position !== 'fixed') sib.setAttribute('data-glass-zenhide', '');
        }
      }
    } catch (e) { G.lastError = 'google gap: ' + e; }
    if (!dock) return; // not docked (the start page): the box stays where the page put it
    for (let p = grid; p && p !== dock; p = p.parentElement) {
      if (p !== grid) p.setAttribute('data-glass-gflat', '');
      for (const sib of p.parentElement.children) {
        if (sib !== p && !sib.contains(t)) sib.setAttribute('data-glass-zenhide', '');
      }
    }
    dock.setAttribute('data-glass-gdock', '');
  }

  // The strip is placed by measuring, so it has to be measured again whenever
  // the page moves it without adding anything: sending the first message of a
  // new chat takes the box from mid-window to the bottom, which would leave
  // the strip pushed below the window edge. Leaving the window's view, or the
  // page around it changing size, is the cue.
  let stripWatched = null, stripSeen = null, stripSized = null, stripFrame = 0;
  function stripMoved() {
    if (!G.zen || stripFrame) return;
    stripFrame = requestAnimationFrame(() => {
      stripFrame = 0;
      try { compact(); } catch (e) { G.lastError = 'strip moved: ' + e; }
    });
  }
  function watchStrip(el) {
    if (el === stripWatched) return;
    stripWatched = el;
    try {
      if (stripSeen) stripSeen.disconnect();
      if (stripSized) stripSized.disconnect();
      stripSeen = new IntersectionObserver(stripMoved, { threshold: [0, 0.25, 0.5, 0.75, 0.98, 1] });
      stripSeen.observe(el);
      stripSized = new ResizeObserver(stripMoved);
      for (const part of [el.parentElement, el.closest('main'), document.querySelector('#thread-bottom-container')]) {
        if (part) stripSized.observe(part);
      }
    } catch (e) { G.lastError = 'watch strip: ' + e; }
  }

  function compact() {
    // ChatGPT and Google build their input boxes differently.
    if (SITE === 'google') return compactGoogle();
    // Outside zen there is nothing to arrange, only (once) something to undo.
    if (!G.zen && !document.querySelector('[data-glass-row],[data-glass-strip],[data-glass-flat],[data-glass-zenhide]')) return;
    // The icon rows and the input box are separate jobs: a surprise in one
    // must not stop the other.
    try {
      for (const b of document.querySelectorAll(
          'main button[aria-label="Copy"], main button[aria-label="Good response"], main button[aria-label="Read aloud"], ' +
          'main button[aria-label="Edit message"], main [data-testid="copy-turn-action-button"]')) {
        if (b.closest('[data-glass-actions]') || b.closest('pre') || b.closest(COMPOSER)) continue;
        let e = b;
        for (let p = e.parentElement; p && p.offsetHeight <= 60 &&
             !p.matches('article, main, [data-message-author-role]') && !p.querySelector('[data-message-author-role], pre');
             p = e.parentElement) e = p;
        if (e !== b) e.setAttribute('data-glass-actions', '');
      }
    } catch (e) { G.lastError = 'actions: ' + e; }
    const form = composerForm();
    if (!form) { if (!G.zen) undoZen(); return; }
    // A form that was arranged earlier but is no longer the one on screen.
    for (const old of document.querySelectorAll('[data-glass-strip]')) {
      if (old !== form) { undoZen(); break; }
    }
    // The input box is a grid: text on the first row, buttons on the second.
    let grid = form.querySelector('[data-glass-row]');
    if (!grid) {
      for (const el of form.querySelectorAll('*')) {
        const cs = getComputedStyle(el);
        if (cs.display === 'grid' && cs.gridTemplateColumns.split(' ').length >= 3 &&
            el.querySelector('textarea, [contenteditable]')) { grid = el; break; }
      }
    }
    // Buttons that zen leaves out of the input box; anything else (Dictate,
    // its own confirm and cancel buttons, Stop) stays.
    for (const b of form.querySelectorAll('button, [role="button"]')) {
      const label = (b.getAttribute('aria-label') || '') + ' ' + (b.getAttribute('data-testid') || '');
      const drop = /add files|attach|composer-plus|model|\bsend\b|send-button|voice/i.test(label) && !/dictat|stop/i.test(label);
      if (drop) b.setAttribute('data-glass-zenhide', ''); else b.removeAttribute('data-glass-zenhide');
    }
    if (G.zen) {
      if (grid) {
        grid.style.setProperty('grid-template-areas', 'none', 'important');
        grid.style.setProperty('grid-template-columns', 'auto minmax(0, 1fr) auto', 'important');
        grid.style.setProperty('grid-template-rows', 'auto', 'important');
        grid.style.setProperty('align-items', 'center', 'important');
        grid.style.setProperty('padding-top', '4px', 'important');
        grid.style.setProperty('padding-bottom', '4px', 'important');
        grid.setAttribute('data-glass-row', '');
        let seenText = false;
        for (const cell of grid.children) {
          const text = !!cell.querySelector('textarea, [contenteditable]');
          if (!text && cell.offsetHeight === 0 && !cell.hasAttribute('data-glass-cell')) continue; // overlays
          const col = text ? '2' : seenText ? '3' : '1';
          if (text) seenText = true;
          cell.style.setProperty('grid-area', '1 / ' + col + ' / 2 / ' + (+col + 1), 'important');
          cell.style.setProperty('min-height', '0px', 'important');
          cell.setAttribute('data-glass-cell', text ? 'text' : '');
        }
      }
      // Nothing below the input box: it rests on the window's bottom edge.
      for (let p = form; p && p !== document.body; p = p.parentElement) {
        if (!p.hasAttribute('data-glass-flat')) {
          p.style.setProperty('padding-bottom', '0px', 'important');
          p.style.setProperty('margin-bottom', '0px', 'important');
          p.setAttribute('data-glass-flat', '');
        }
        // The page also pads below the box with an empty ::after block.
        if (p === form) continue;
        if (!p.hasAttribute('data-glass-noafter') && !afterChecked.has(p)) {
          afterChecked.add(p);
          const after = getComputedStyle(p, '::after');
          const h = parseFloat(after.height);
          if (after.content !== 'none' && after.display === 'block' && h > 0 && h < 80) p.setAttribute('data-glass-noafter', '');
        }
      }
      // A borderless strip from one side of the window to the other: pull the
      // form out to both edges by however far it currently falls short.
      form.setAttribute('data-glass-strip', '');
      form.style.setProperty('width', 'auto', 'important');
      form.style.setProperty('max-width', 'none', 'important');
      form.style.setProperty('align-self', 'stretch', 'important');
      // "The window" here is the chat area: beside a docked sidebar in a wide
      // window, the strip stops at the sidebar's edge.
      const r = form.getBoundingClientRect();
      const mainEl = form.closest('main, [role="main"]');
      const area = mainEl ? mainEl.getBoundingClientRect()
        : { left: 0, right: document.documentElement.clientWidth, bottom: innerHeight };
      const pull = (side, gap) => {
        if (Math.abs(gap) < 0.5) return;
        const now = parseFloat(form.style.getPropertyValue(side)) || 0;
        form.style.setProperty(side, Math.max(-4000, Math.min(0, now - gap)) + 'px', 'important');
      };
      pull('margin-left', r.left - area.left);
      pull('margin-right', area.right - r.right);
      watchStrip(form);
      // Where the page centres the box (a new chat in a wide window), slide it
      // down to the bottom edge.
      const drop = Math.min(area.bottom, innerHeight) - r.bottom;
      if (Math.abs(drop) >= 0.5) {
        const y = Math.max(0, Math.min(3000, (parseFloat(form.getAttribute('data-glass-drop')) || 0) + drop));
        form.setAttribute('data-glass-drop', y);
        if (y) form.style.setProperty('transform', 'translateY(' + y + 'px)', 'important');
        else form.style.removeProperty('transform');
      }
    } else {
      undoZen();
    }
  }

  // Signed out, the page's header is the way to sign in, so zen leaves it alone.
  function markHeaders() {
    for (const h of document.querySelectorAll('body header')) {
      if (h.closest('article')) continue;
      let login = false;
      for (const b of h.querySelectorAll('button, a')) {
        if (/^\s*(log in|sign in|sign up)/i.test(b.textContent || '')) { login = true; break; }
      }
      if (login) h.setAttribute('data-glass-keep', '');
      else h.removeAttribute('data-glass-keep');
    }
  }

  // The small disclaimer line under the input box, hidden in zen mode.
  let fine = null;
  let fineMisses = 0, fineNext = 0;
  function markFinePrint() {
    if ((fine && fine.isConnected) || !document.body) return;
    // The search reads every line of text on the page, so a page that turns
    // out not to have the line is asked less and less often.
    const nowFine = performance.now();
    if (nowFine < fineNext) return;
    fineMisses++;
    fineNext = nowFine + Math.min(30000, 500 * fineMisses * fineMisses);
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let n;
    while ((n = walker.nextNode())) {
      if (!/can make mistakes|By using it, you agree|ChatGPT is AI/.test(n.nodeValue)) continue;
      let e = n.parentElement;
      if (!e || e.closest('article,[data-message-author-role],form,[contenteditable],textarea')) continue;
      while (e.parentElement && e.parentElement !== document.body) {
        const h = e.parentElement.offsetHeight;
        if (h === 0 || h > 60) break;
        e = e.parentElement;
      }
      e.setAttribute('data-glass-fine', '');
      fine = e;
      fineMisses = 0; fineNext = 0;
      return;
    }
  }

  let queued = new Set(), timer = 0, lastFlush = 0, lastMark = 0, markTimer = 0;
  // Your own message never gets a bubble on Google either. Google marks it
  // for screen readers with a hidden "You said:" heading.
  const shapeSeen = new WeakMap(), bubbleSeen = new WeakMap(), headingSeen = new WeakMap();
  function markGoogle() {
    // By shape: a tinted, rounded box sitting at the right that is not a
    // control and holds no link or text field. (A message just sent carries no
    // label at all, and the tint is an empty layer behind the words.)
    try {
      const main = document.querySelector('[role="main"]');
      const area = main && main.getBoundingClientRect();
      const now = performance.now();
      for (const el of main ? main.querySelectorAll('div, span, p') : []) {
        if (el.hasAttribute('data-glass-bubble')) continue;
        // An element is looked at for its first few seconds only (the tint can
        // arrive a little after the element), so long chats stay cheap.
        const first = shapeSeen.get(el);
        if (first === undefined) shapeSeen.set(el, now); else if (now - first > 4000) continue;
        if (!el.offsetWidth || el.offsetHeight > 400) continue;
        if (el.closest('[data-glass-gdock], [data-glass-ggrid], button, a, [role="button"], [role="dialog"], pre, table')) continue;
        const cs = getComputedStyle(el);
        if (alphaOf(cs.backgroundColor) <= 0.05) continue;
        // The "thinking" loader: a small wordless box in the page's colour
        // behind three dots, which shows as a grey patch on glass.
        if (el.offsetWidth >= 40 && el.offsetWidth <= 320 && el.offsetHeight >= 20 && el.offsetHeight <= 80 &&
            !(el.innerText || '').trim() && !el.querySelector('a[href], textarea, input, img, video, canvas')) {
          el.setAttribute('data-glass-bubble', 'loader');
          learnBubble(el);
          // The box masks a spinning colour wheel, leaving a thin ring of it
          // showing. Without the box the whole wheel would show, so it goes too.
          let host = el;
          while (host.parentElement && host.parentElement !== main && host.parentElement.offsetHeight <= 120) host = host.parentElement;
          for (const g of host.querySelectorAll('div, span')) {
            if (g === el || g.hasAttribute('data-glass-bubble') || (g.textContent || '').trim()) continue;
            if (/gradient/.test(getComputedStyle(g).backgroundImage)) { g.setAttribute('data-glass-bubble', 'glow'); learnBubble(g); }
          }
          continue;
        }
        if (parseFloat(cs.borderTopLeftRadius) < 14) continue;
        if (el.querySelector('a[href], textarea, input')) continue;
        const r = el.getBoundingClientRect();
        const gap = area.right - r.right;
        if (r.height >= 20 && r.width < area.width * 0.85 && gap < 60 && r.left - area.left > gap + 20) {
          el.setAttribute('data-glass-bubble', 'shape');
          learnBubble(el);
        }
      }
      // Anything tinted that later appears in a bubble's place (Google plays a
      // coloured chip over a greeting for half a second) goes the same way.
      for (const b of main ? main.querySelectorAll('[data-glass-bubble]') : []) {
        // (Each bubble is watched for its first seconds only.)
        const since = bubbleSeen.get(b);
        if (since === undefined) bubbleSeen.set(b, now); else if (now - since > 8000) continue;
        const box = b.parentElement;
        if (!box || box === main || box.offsetHeight > 200) continue;
        for (const el of box.querySelectorAll('div, span')) {
          if (el.hasAttribute('data-glass-bubble') || !el.offsetWidth || el.closest('button, a, [role="button"]')) continue;
          if (alphaOf(getComputedStyle(el).backgroundColor) > 0.05) el.setAttribute('data-glass-bubble', 'near');
        }
      }
    } catch (e) { G.lastError = 'google bubble shape: ' + e; }
    // By Google's own label, where there is one (a hidden "You said:" heading).
    try {
      for (const h of document.querySelectorAll('[role="main"] h2, [role="main"] h3')) {
        if (!/^You said/.test(h.textContent) || !h.parentElement) continue;
        const since = headingSeen.get(h), now = performance.now();
        if (since === undefined) headingSeen.set(h, now); else if (now - since > 8000) continue;
        for (const el of h.parentElement.querySelectorAll('*')) {
          if (el.hasAttribute('data-glass-bubble') || el.closest('[data-glass-actions]') || !el.offsetWidth || el.matches('button, [role="button"]')) continue;
          const cs = getComputedStyle(el);
          if (alphaOf(cs.backgroundColor) > 0.05 || (parseFloat(cs.borderTopWidth) > 0 && alphaOf(cs.borderTopColor) > 0.05) || cs.boxShadow !== 'none') {
            el.setAttribute('data-glass-bubble', '');
            if (alphaOf(cs.backgroundColor) > 0.05 && parseFloat(cs.borderTopLeftRadius) >= 14) learnBubble(el);
          }
        }
      }
      // A colour the page forces on the element itself outranks the stylesheet.
      for (const el of document.querySelectorAll('[data-glass-bubble]')) {
        if (el.style.getPropertyPriority('background-color') === 'important' && el.style.backgroundColor !== 'transparent') {
          el.style.setProperty('background-color', 'transparent', 'important');
        }
      }
    } catch (e) { G.lastError = 'google bubble: ' + e; }
  }
  // The input hint carries the app's name. (ChatGPT's real input box takes its
  // hint from the stylesheet; this covers Google's and ChatGPT's early stand-in.)
  function nameHint() {
    for (const t of document.querySelectorAll(SITE === 'google' ? 'textarea[placeholder^="Ask"]' : 'textarea[placeholder="Ask ChatGPT"]')) {
      if (t.placeholder !== 'Ask Glassglow') t.placeholder = 'Ask Glassglow';
    }
  }
  function mark() {
    clearTimeout(markTimer);
    markTimer = 0;
    lastMark = performance.now();
    for (const step of [nameHint, SITE === 'google' ? markGoogle : markHeaders, markFinePrint, compact]) {
      try { step(); } catch (e) { G.lastError = step.name + ': ' + e; }
    }
  }

  // Zen's layout is in place once the input box carries its mark.
  const ARRANGED = SITE === 'google' ? '[data-glass-ggrid]' : '[data-glass-strip]';
  const arranged = () => !!document.querySelector(ARRANGED);
  // ...and it is the final one once the real form (not the early stand-in) carries it.
  const settled = () => {
    const el = document.querySelector(ARRANGED);
    if (!el) return false;
    if (SITE === 'google') {
      // Google rebuilds its input box when a message is sent.
      const t = [...document.querySelectorAll('textarea')].find((x) => x.offsetWidth > 0);
      return !t || el.contains(t);
    }
    return el.tagName === 'FORM' || !document.querySelector('form');
  };
  // The moment the page builds (or rebuilds) its input box, zen arranges it:
  // on the next frame, not at the next routine check.
  let arrangeTimer = 0, lastSyncArrange = -1000;
  function arrangeSoon() {
    if (!G.zen || arrangeTimer) return;
    arrangeTimer = setTimeout(() => {
      arrangeTimer = 0;
      if (settled()) return;
      try { compact(); nameHint(); } catch (e) { G.lastError = 'arrange: ' + e; }
      if (arranged()) { unveil(); scan(document.querySelector(ARRANGED)); try { reportPanels(); } catch (e) {} }
    }, 16);
  }
  // A freshly loaded page stays unseen until zen has arranged it. It is shown
  // anyway when it turns out to have no input box, or after a few seconds.
  let veilTimer = 0, noInputSince = 0;
  function unveil() {
    clearInterval(veilTimer);
    veilTimer = 0;
    document.documentElement.removeAttribute('data-glass-veil');
    if (G.timeline.zen == null && arranged()) G.timeline.zen = Math.round(performance.now());
  }
  function veil() {
    if (!G.zen || !zenHere()) return;
    document.documentElement.setAttribute('data-glass-veil', '');
    veilTimer = setInterval(() => {
      const now = performance.now();
      if (arranged() || now > 4000) return unveil();
      const input = [...document.querySelectorAll('textarea, [contenteditable="true"]')].some((x) => x.offsetWidth > 0);
      if (input && G.timeline.input == null) G.timeline.input = Math.round(now);
      if (input || document.readyState !== 'complete') { noInputSince = 0; arrangeSoon(); }
      else if (!noInputSince) noInputSince = now;
      else if (now - noInputSince > 400) unveil();
    }, 30);
  }

  function flush() {
    timer = 0;
    lastFlush = performance.now();
    const nodes = queued; queued = new Set();
    for (const n of nodes) {
      if (!n.isConnected) continue;
      // Scanning a node covers everything inside it, so one that sits inside
      // another queued node is skipped.
      let inside = false;
      for (let p = n.parentNode; p && !inside; p = p.parentNode) inside = nodes.has(p);
      if (!inside) scan(n);
    }
    nameHint();
    // While a reply streams in this runs many times a second; the layout
    // checks only need to keep up roughly, so they run at most twice a second.
    if (performance.now() - lastMark > 500) mark();
    else if (!markTimer) markTimer = setTimeout(mark, 500);
  }

  function start() {
    writeStyle();
    document.documentElement.appendChild(style);
    veil();
    scan();
    if (document.body) { mark(); if (arranged()) unveil(); }
    // Panels that slide in over the page (the sidebar, its dimming sheet,
    // menus) arrive with a solid colour. They are cleared here, before the
    // browser draws them even once, so they never flash dark.
    const SUDDEN = SIDEBAR + ',' + ELEVATED + ',[class*="overlay"],[class*="backdrop"]';
    new MutationObserver((records) => {
      let sudden = false;
      for (const r of records) {
        for (const n of r.addedNodes) {
          if (n.nodeType !== 1) continue;
          queued.add(n);
          try {
            if (n.matches(SUDDEN) || n.querySelector(SUDDEN) || n.closest(SUDDEN)) { scan(n); sudden = true; }
          } catch (e) { G.lastError = 'sudden: ' + e; }
        }
      }
      if (sudden) {
        setTimeout(() => { try { reportSidebar(); reportPanels(); } catch (e) {} }, 0);
        setTimeout(() => { try { reportPanels(); } catch (e) {} }, 120);
      }
      if (queued.size && !timer) timer = setTimeout(flush, 120);
      // An input box the page has just built or rebuilt is arranged right
      // here, before the browser draws, so it is never seen un-arranged.
      if (G.zen && queued.size && zenHere() && !settled()) {
        if (performance.now() - lastSyncArrange > 80) {
          try { compact(); nameHint(); } catch (e) { G.lastError = 'arrange now: ' + e; }
          if (settled()) unveil(); else lastSyncArrange = performance.now();
        }
        if (!settled()) arrangeSoon();
      }
    }).observe(document.documentElement, { childList: true, subtree: true });

    let cycle = 0;
    setInterval(() => {
      if (document.hidden) return;
      // New content is handled as it arrives; this is the safety net for what
      // changed without adding anything. It waits while a reply is streaming.
      if (performance.now() - lastFlush < 1500) return;
      cycle++;
      if (cycle % 3 === 0) { try { revalidate(); } catch (e) { G.lastError = 'revalidate: ' + e; } }
      sweep();
      mark();
    }, 4000);
    setInterval(() => { if (!document.hidden) reportSidebar(); }, 400);
    setInterval(() => {
      if (document.hidden) return;
      try { reportPanels(); } catch (e) { G.lastError = 'panels: ' + e; }
    }, 250);
    matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
      setTimeout(() => { revalidate(); sweep(true); }, 200);
    });
    let resizeTimer = 0;
    addEventListener('resize', () => {
      clearTimeout(resizeTimer);
      resizeTimer = setTimeout(() => { sweep(true); mark(); }, 300);
    });
    addEventListener('load', () => sweep(true));

    // Tell the app which cursor the page wants under the mouse.
    let cursorTimer = 0, cursorAt = 0, lastCursor = '', mouseX = 0, mouseY = 0;
    const sendCursor = (name) => {
      if (name === lastCursor) return;
      lastCursor = name;
      G.cursorSeen = name;
      try { webkit.messageHandlers.glass.postMessage({ cursor: name }); } catch (e) {}
    };
    const readCursor = () => {
      cursorTimer = 0;
      cursorAt = performance.now();
      const el = document.elementFromPoint(mouseX, mouseY);
      if (!el) return sendCursor('auto');
      let name = getComputedStyle(el).cursor.split(',').pop().trim();
      if (name === 'auto') {
        name = el.closest('input:not([type="button"]):not([type="submit"]):not([type="checkbox"]):not([type="radio"]), textarea, [contenteditable="true"]') ? 'text'
          : el.closest('a[href]') ? 'pointer' : 'auto';
      }
      sendCursor(name);
    };
    addEventListener('mousemove', (e) => {
      mouseX = e.clientX; mouseY = e.clientY;
      // At once when the mouse has been still, otherwise at most 25 times a second.
      if (performance.now() - cursorAt > 40) readCursor();
      else if (!cursorTimer) cursorTimer = setTimeout(readCursor, 40);
    }, { passive: true, capture: true });
    document.addEventListener('mouseleave', () => sendCursor('auto'));
  }

  G.rescan = () => { revalidate(); scan(); mark(); };
  // The slider fires many times a second: move two variables, not the stylesheet.
  G.setAlpha = (v) => {
    G.alpha = v;
    const a = Math.max(0, Math.min(100, v));
    document.documentElement.style.setProperty('--glass-a', a + '%');
    document.documentElement.style.setProperty('--glass-p', a / 2 + '%');
    document.documentElement.style.setProperty('--glass-g', Math.max(30, a) + '%'); // Google's input strip
  };
  G.setZen = (v) => {
    G.zen = !!v;
    if (!G.zen) unveil();
    writeStyle();
    try { compact(); } catch (e) { G.lastError = 'compact: ' + e; }
  };
  G.setText = (v) => { G.text = String(v); writeStyle(); };
  // Height of the window's title bar over the page, in page pixels (0 = none).
  G.setTopInset = (px) => { G.topInset = Math.max(0, +px || 0); writeStyle(); };
  // Opens the sidebar if it is closed and closes it if it is open, going by
  // what the page is actually showing. Returns true when it ends up hidden.
  G.toggleSidebar = () => {
    const open = sidebarOpen();
    G.hideSidebar = open;
    hideDone = false;
    hideTries = 0;
    lastSidebarClick = 0;
    if (!pressSidebar(open ? 'Close' : 'Open') && open) {
      // No close button showing: the sidebar is a popover, which Escape closes.
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', keyCode: 27, bubbles: true }));
    }
    return G.hideSidebar;
  };
  // Dictate, then send, on one shortcut. The first call presses the page's own
  // dictate (microphone) button; the next one finishes the dictation and sends
  // what was said. Returns what happened, for the app's status line.
  let dictating = false, micLabel = '';
  const DICTATE = {
    start: /^dictate|microphone/i,
    stop: /stop dictation|stop listening|stop recording/i,
    finishAndSend: /send dictated message|finish dictation and submit/i,
  };
  const SEND = '[data-testid="send-button"], #composer-submit-button, button[aria-label="Send prompt"], button[aria-label="Send"]';
  const usable = (b) => !b.disabled && b.getAttribute('aria-disabled') !== 'true';
  function labelled(re) {
    return [...document.querySelectorAll('button, [role="button"]')].find(
      (b) => re.test(b.getAttribute('aria-label') || '') && b.offsetWidth > 0 && usable(b));
  }
  function inputBox() {
    return document.querySelector('#prompt-textarea, form [contenteditable="true"]') ||
      [...document.querySelectorAll('textarea')].find((t) => t.offsetWidth > 0) || null;
  }
  function inputText() {
    const el = inputBox();
    return el ? (el.isContentEditable ? el.innerText : el.value).trim() : '';
  }
  // Presses send once there is text and the page allows it. (Zen hides the
  // send button; it still works.) The nearest send button to the input wins.
  // Only one wait runs at a time, and it gives up the moment you press a key
  // or the shortcut again: text you type yourself is never sent for you.
  let sendWait = 0;
  addEventListener('keydown', (e) => { if (e.isTrusted) sendWait++; }, true);
  function sendButton() {
    let b = null;
    for (let p = inputBox(); p && !b; p = p.parentElement) b = [...p.querySelectorAll(SEND)].find(usable) || null;
    return b;
  }
  async function sendWhenReady(limit) {
    const mine = ++sendWait;
    for (const t0 = performance.now(); performance.now() - t0 < limit;) {
      if (mine !== sendWait) return false;
      if (inputText()) {
        const b = sendButton();
        if (b) { b.click(); return true; }
      }
      await new Promise((r) => setTimeout(r, 150));
    }
    return false;
  }
  G.dictate = async () => {
    sendWait++; // a second press ends any wait the first one left behind
    const outcome = async (limit) => (await sendWhenReady(limit)) ? 'sent' : inputText() ? 'typed' : 'empty';
    // ChatGPT offers one button that finishes the dictation and sends it.
    const both = labelled(DICTATE.finishAndSend);
    if (both) { both.click(); dictating = false; return 'sent'; }
    const stop = labelled(DICTATE.stop);
    if (stop) { stop.click(); dictating = false; return outcome(8000); }
    if (dictating) {
      dictating = false;
      // A microphone button that changed since it was pressed is still listening.
      const mic = labelled(DICTATE.start) || labelled(/listening|^stop (?!stream|generat|respon)/i);
      const on = mic && ((mic.getAttribute('aria-label') || '') !== micLabel || mic.getAttribute('aria-pressed') === 'true');
      if (on) mic.click();
      if (on || inputText()) return outcome(on ? 8000 : 2000);
    }
    const mic = labelled(DICTATE.start);
    if (!mic) return 'no-mic';
    const el = inputBox();
    if (el) el.focus();
    micLabel = mic.getAttribute('aria-label') || '';
    mic.click();
    dictating = true;
    return 'started';
  };

  // Live Assist: a question heard on a call is typed into the input box and
  // sent. Text you are writing yourself is never sent or written over; a
  // question that could not be sent earlier is replaced by the newer one.
  let asked = '';
  G.ask = async (text, limit) => {
    const el = inputBox();
    if (!el || !el.offsetWidth) return 'no-input';
    const there = inputText();
    if (there && there !== asked) return 'draft';
    // With a picture attached the page will send before any text is typed, and
    // it takes a moment to notice new text: pressing send at once would send
    // the picture alone and leave the text behind.
    const early = !!sendButton();
    el.focus();
    if (el.isContentEditable) getSelection().selectAllChildren(el);
    else el.setSelectionRange(0, el.value.length);
    if (!document.execCommand('insertText', false, text)) return 'failed';
    asked = inputText();
    if (early) await new Promise((r) => setTimeout(r, 400));
    if (!(await sendWhenReady(limit || 20000))) return 'typed';
    asked = '';
    return 'sent';
  };

  // Attaches a picture to the message being written, the way choosing a file
  // does: through the page's own file chooser, or failing that as a paste.
  G.attach = async (base64, name, type) => {
    const el = inputBox();
    if (!el || !el.offsetWidth) return 'no-input';
    const bytes = Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
    const data = new DataTransfer();
    data.items.add(new File([bytes], name, { type }));
    const takes = (i) => !i.accept || /image|\*\/\*|\.jpe?g|\.png/i.test(i.accept);
    const chooser = [...document.querySelectorAll('input[type="file"]')].filter(takes)
      .sort((a, b) => (a.accept ? 1 : 0) - (b.accept ? 1 : 0))[0];
    if (chooser) {
      chooser.files = data.files;
      chooser.dispatchEvent(new Event('input', { bubbles: true }));
      chooser.dispatchEvent(new Event('change', { bubbles: true }));
      return 'attached';
    }
    let taken = false;
    try {
      el.focus();
      const paste = new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true });
      taken = !el.dispatchEvent(paste); // a page that handles the paste cancels it
    } catch (e) { taken = false; }
    return taken ? 'attached' : 'no-file';
  };

  // Is the page still the one this script was written for? ChatGPT and Google
  // change without notice; when a piece this script leans on is gone, the app
  // says so instead of quietly looking wrong. Only a chat page that has had
  // time to settle is judged ("checked"); sign-in and other pages are not.
  G.health = () => {
    const chat = SITE === 'google' ? /[?&]udm=50(&|$)/.test(location.search)
      : /^\/($|c\/|g\/)/.test(location.pathname);
    const veiled = document.documentElement.hasAttribute('data-glass-veil');
    const missing = [];
    if (chat && !document.hidden) {
      const input = inputBox();
      if (!input || !input.offsetWidth) missing.push('input box');
      else {
        if (!labelled(DICTATE.start) && !labelled(DICTATE.stop) && !labelled(DICTATE.finishAndSend) && !inputText()) missing.push('microphone button');
        if (G.zen && zenHere()) {
          const strip = document.querySelector(SITE === 'google' ? '[data-glass-gdock]' : 'form[data-glass-strip]');
          if (veiled || !strip || strip.getBoundingClientRect().bottom < innerHeight - 12) missing.push('zen layout');
        }
      }
      if (!treated.size) missing.push('glass styling');
      if (G.lastError) missing.push('page script');
    }
    return JSON.stringify({ site: SITE, checked: chat && !document.hidden, missing, error: G.lastError || null });
  };
  G.stats = () => JSON.stringify({
    health: JSON.parse(G.health()),
    treated: treated.size,
    body: document.body && document.body.style.backgroundColor,
    html: getComputedStyle(document.documentElement).backgroundColor,
    alpha: G.alpha, zen: G.zen, error: G.lastError || null, hidden: document.hidden,
    url: location.href, sidebarOpen: sidebarOpen(), topInset: G.topInset,
    oneRow: !!document.querySelector('[data-glass-row]'), actionsHidden: document.querySelectorAll('[data-glass-actions]').length,
    forms: [...document.querySelectorAll('form')].map((f) => {
      const r = f.getBoundingClientRect();
      return (f.querySelector('textarea, [contenteditable]') ? 'input ' : 'other ') + Math.round(r.width) + 'x' + Math.round(r.height) +
        (f.hasAttribute('data-glass-strip') ? ' strip' : '');
    }),
    composer: !!composerForm(), cursor: G.cursorSeen || null, size: innerWidth + 'x' + innerHeight,
    work: G.workReport ? G.workReport() : null, timeline: G.timeline,
  });

  // How long the script's own jobs take, for Copy Diagnostics: per job,
  // [calls, total ms, longest ms].
  G.work = {};
  const timed = (name, fn) => function () {
    const t = performance.now();
    try { return fn.apply(this, arguments); }
    finally {
      const d = performance.now() - t, w = G.work[name] || (G.work[name] = [0, 0, 0]);
      w[0]++; w[1] += d; if (d > w[2]) w[2] = d;
    }
  };
  flush = timed('flush', flush); mark = timed('mark', mark); compact = timed('compact', compact);
  revalidate = timed('revalidate', revalidate); sweep = timed('sweep', sweep);
  reportPanels = timed('panels', reportPanels); reportSidebar = timed('sidebar', reportSidebar);
  G.workReport = () => Object.keys(G.work).map((k) =>
    k + ' ' + G.work[k][0] + 'x ' + Math.round(G.work[k][1]) + 'ms max ' + Math.round(G.work[k][2]) + 'ms').join(', ');

  // When the input box first showed and when zen had it arranged, in
  // milliseconds since the page started (for Copy Diagnostics).
  G.timeline = {};

  if (document.documentElement) start();
  else document.addEventListener('readystatechange', start, { once: true });
})();
"""#
