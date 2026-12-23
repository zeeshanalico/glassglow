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
  if (!/(^|\.)chatgpt\.com$/.test(location.hostname)) return;
  const G = (window.__glass = { alpha: __ALPHA__, zen: __ZEN__, hideSidebar: __HIDESB__ });

  const ELEVATED =
    '[role="dialog"],[role="menu"],[role="listbox"],[role="tooltip"],[popover],' +
    '[data-radix-popper-content-wrapper],[data-radix-menu-content]';
  // The input box is the one thing that keeps a faint tint, so it can be found.
  const COMPOSER = 'form, #thread-bottom-container, [data-testid*="composer"]';
  const USER_BUBBLE =
    '[data-user-message-bubble], [data-message-role="user"] *, [data-message-author-role="user"] *';
  const INTERACTIVE = 'button, a, input, select, label';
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

  function writeStyle() {
    const a = Math.max(0, Math.min(100, G.alpha));
    const HEADER = 'body header:not(article header)';
    style.textContent =
      ':root{--glass-a:' + a + '%;--glass-p:' + a / 2 + '%;--glass-c:' +
      Math.max(16, a) + '%;--glass-e:' + Math.max(84, a) + '%}' +
      'html{background:transparent !important}' +
      '[data-glass-pseudo]::before,[data-glass-pseudo]::after{background:transparent !important}' +
      (G.zen
        ? HEADER + '{opacity:0 !important;transition:opacity .2s}' +
          HEADER + ':hover,' + HEADER + ':focus-within{opacity:1 !important}' +
          '[data-glass-fine]{opacity:0 !important;pointer-events:none !important}'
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
    const elevatedRoot = el.closest(ELEVATED);
    const parent = glassAncestor(el);
    const sameAsParent =
      !isBody && parent && original.get(parent) === bg &&
      (!elevatedRoot || elevatedRoot.contains(parent));

    let value, blur = false;
    if (sameAsParent) {
      // The ancestor already supplies this tint; painting again would stack.
      value = 'transparent';
      // Bars that content scrolls underneath get a blur so text stays readable.
      const cs = getComputedStyle(el);
      blur = cs.pointerEvents !== 'none' && el.offsetHeight < innerHeight * 0.6 &&
        (cs.position === 'sticky' || cs.position === 'fixed');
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
    if (el.hasAttribute('data-glass-image')) {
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
    const bg = getComputedStyle(el).backgroundColor;
    if (alphaOf(bg) < 0.9) return;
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
  function findSidebar() {
    let el = document.querySelector(
      '#ds-sidebar, #stage-slideover-sidebar, nav[aria-label="Chat history"], [role="complementary"][aria-label="Sidebar"]');
    if (!el) return null;
    while (el.parentElement && el.parentElement !== document.body) {
      const w = el.parentElement.getBoundingClientRect().width;
      if (w === 0 || w > 420) break;
      el = el.parentElement;
    }
    return el;
  }
  // ChatGPT's own open/close sidebar button, if one is showing.
  function sidebarButton(kind) {
    const list = document.querySelectorAll(
      'button[aria-label="' + kind + ' sidebar"], [data-testid="' + kind.toLowerCase() + '-sidebar-button"]');
    for (const b of list) {
      const r = b.getBoundingClientRect();
      if (r.width > 0 && r.height > 0 && !b.closest('[inert]')) return b;
    }
    return null;
  }
  let lastSidebarClick = 0;
  function pressSidebar(kind) {
    const b = sidebarButton(kind);
    if (!b || Date.now() - lastSidebarClick < 1500) return false;
    lastSidebarClick = Date.now();
    b.click();
    return true;
  }
  function reportSidebar() {
    let px = 0;
    const sb = findSidebar();
    if (sb) {
      const r = sb.getBoundingClientRect();
      // While the sidebar should be hidden, close it with the page's own
      // button so the layout reflows properly at any window size. What is
      // left (a slim icon rail on wide layouts) is slid out of the window.
      if (G.hideSidebar && r.width > 120 && r.right > 0) {
        if (sidebarButton('Close')) { pressSidebar('Close'); return; }
      }
      if (Math.abs(r.left) <= 1 && r.width > 0 && r.right <= 420 && r.height >= innerHeight * 0.6) {
        px = Math.round(r.right);
      }
    }
    if (px === lastSidebar) return;
    lastSidebar = px;
    try { webkit.messageHandlers.glass.postMessage({ sidebar: px }); } catch (e) {}
  }

  // The small disclaimer line under the input box, hidden in zen mode.
  let fine = null;
  function markFinePrint() {
    if ((fine && fine.isConnected) || !document.body) return;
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
      return;
    }
  }

  let queued = new Set(), timer = 0;
  function flush() {
    timer = 0;
    const nodes = queued; queued = new Set();
    for (const n of nodes) if (n.isConnected) scan(n);
  }

  function start() {
    writeStyle();
    document.documentElement.appendChild(style);
    scan();
    new MutationObserver((records) => {
      for (const r of records) {
        for (const n of r.addedNodes) if (n.nodeType === 1) queued.add(n);
      }
      if (queued.size && !timer) timer = setTimeout(flush, 120);
    }).observe(document.documentElement, { childList: true, subtree: true });

    setInterval(() => {
      if (document.hidden) return;
      // Each step is independent: a failure in one must not stop the others.
      for (const step of [revalidate, scan, markFinePrint]) {
        try { step(); } catch (e) { G.lastError = step.name + ': ' + e; }
      }
    }, 3000);
    setInterval(reportSidebar, 400);
    matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
      setTimeout(() => { revalidate(); scan(); }, 200);
    });
    addEventListener('resize', () => { if (!timer) { queued.add(document.body); timer = setTimeout(flush, 300); } });
    addEventListener('load', () => scan());
  }

  G.rescan = () => { revalidate(); scan(); };
  G.setAlpha = (v) => { G.alpha = v; writeStyle(); };
  G.setZen = (v) => { G.zen = !!v; writeStyle(); };
  // Opens the sidebar if it is closed and closes it if it is open, going by
  // what the page is actually showing. Returns true when it ends up hidden.
  G.toggleSidebar = () => {
    const sb = findSidebar();
    const r = sb ? sb.getBoundingClientRect() : null;
    const open = !!r && r.width > 120 && r.right > 0;
    G.hideSidebar = open;
    lastSidebarClick = 0;
    pressSidebar(open ? 'Close' : 'Open');
    return G.hideSidebar;
  };
  G.stats = () => JSON.stringify({
    treated: treated.size,
    body: document.body && document.body.style.backgroundColor,
    html: getComputedStyle(document.documentElement).backgroundColor,
    alpha: G.alpha, zen: G.zen, error: G.lastError || null, hidden: document.hidden,
    url: location.href,
  });

  if (document.documentElement) start();
  else document.addEventListener('readystatechange', start, { once: true });
})();
"""#
