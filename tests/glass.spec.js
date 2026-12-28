const { test, expect } = require('@playwright/test');
const { open, backgroundAlpha } = require('./harness');

const BUBBLE = '[data-user-message-bubble]';
const painted = (page) => page.waitForFunction(() => document.querySelector('[data-user-message-bubble][data-glass]'));
const sent = (page) => page.evaluate(() => window.__sent);

test.describe('glass', () => {
  test('page background is fully clear at 0% opacity', async ({ page }) => {
    await open(page);
    await painted(page);
    expect(await backgroundAlpha(page, 'html')).toBe(0);
    expect(await backgroundAlpha(page, 'body')).toBe(0);
  });

  test("the user's bubble stays clear when the opacity is raised", async ({ page }) => {
    await open(page);
    await painted(page);
    await page.evaluate(() => window.__glass.setAlpha(80));
    expect(await backgroundAlpha(page, BUBBLE)).toBe(0);
  });

  test("the user's bubble has no background, even when the page builds it as a button", async ({ page }) => {
    await open(page);
    await painted(page);
    expect(await backgroundAlpha(page, BUBBLE)).toBe(0);
  });

  test('code blocks in the conversation are cleared', async ({ page }) => {
    await open(page);
    await painted(page);
    expect(await backgroundAlpha(page, 'pre')).toBe(0);
  });

  test('real controls keep their colour', async ({ page }) => {
    await open(page);
    await painted(page);
    expect(await backgroundAlpha(page, '.pill')).toBe(1);
    expect(await backgroundAlpha(page, '.send')).toBe(1);
  });

  test('the input box keeps only a faint tint and loses its gradient', async ({ page }) => {
    await open(page);
    await painted(page);
    expect(await backgroundAlpha(page, 'form')).toBeCloseTo(0.12, 2);
    expect(await page.evaluate(() => getComputedStyle(document.querySelector('form')).backgroundImage)).toBe('none');
  });

  test('the input box is cleared while the mouse rests on it', async ({ page }) => {
    await open(page);
    await painted(page);
    await page.hover('form');
    await page.evaluate(() => window.__glass.rescan());
    expect(await backgroundAlpha(page, 'form')).toBeCloseTo(0.12, 2);
  });

  test('the solid strip behind the input box is removed', async ({ page }) => {
    await open(page);
    await painted(page);
    await expect(page.locator('#thread-bottom-container')).toHaveAttribute('data-glass-pseudo', '');
    expect(await backgroundAlpha(page, '#thread-bottom-container', '::before')).toBe(0);
  });

  test('the dark fade band at the top of the conversation is removed', async ({ page }) => {
    await open(page);
    await painted(page);
    expect(await page.evaluate(() => getComputedStyle(document.querySelector('.fade-top')).backgroundImage)).toBe('none');
  });

  test('messages added later are cleared too', async ({ page }) => {
    await open(page);
    await painted(page);
    await page.evaluate(() => {
      const a = document.createElement('article');
      a.innerHTML = '<button class="row"><div data-user-message-bubble id="later" role="button">a second message</div></button>';
      document.querySelector('main').appendChild(a);
    });
    await page.waitForFunction(() => document.querySelector('#later[data-glass]'));
    expect(await backgroundAlpha(page, '#later')).toBe(0);
  });

  test('background opacity follows the slider', async ({ page }) => {
    await open(page);
    await painted(page);
    await page.evaluate(() => window.__glass.setAlpha(60));
    expect(await backgroundAlpha(page, 'body')).toBeCloseTo(0.6, 2);
    // The input box is a panel: it keeps its own light tint whatever the slider says.
    expect(await backgroundAlpha(page, 'form')).toBeCloseTo(0.12, 2);
    await page.evaluate(() => window.__glass.setAlpha(0));
    expect(await backgroundAlpha(page, 'body')).toBe(0);
  });

  test('other sites, such as the Google sign-in page, are left alone', async ({ page }) => {
    await open(page, { url: 'https://accounts.google.com/' });
    await page.waitForLoadState('load');
    expect(await page.evaluate(() => typeof window.__glass)).toBe('undefined');
    expect(await backgroundAlpha(page, 'body')).toBe(1);
  });
});

test.describe('zen mode', () => {
  const header = (page) => page.evaluate(() => {
    const cs = getComputedStyle(document.querySelector('header'));
    return { opacity: cs.opacity, pointerEvents: cs.pointerEvents };
  });
  const mask = (page) => page.evaluate(() => {
    const cs = getComputedStyle(document.querySelector('main'));
    return cs.maskImage || cs.webkitMaskImage;
  });

  test('hides the page header and the disclaimer line', async ({ page }) => {
    await open(page, { zen: true });
    await painted(page);
    expect(await header(page)).toEqual({ opacity: '0', pointerEvents: 'none' });
    await page.waitForFunction(() => document.querySelector('[data-glass-fine]'));
    await expect(page.locator('.fine')).toBeHidden();
  });

  test('the hidden header cannot be hovered, so its tooltips never show', async ({ page }) => {
    await open(page, { zen: true });
    await painted(page);
    const state = await page.evaluate(() => {
      const h = document.querySelector('header');
      return { header: getComputedStyle(h).visibility, button: getComputedStyle(h.querySelector('button')).pointerEvents,
        hit: h.contains(document.elementFromPoint(20, 20)) };
    });
    expect(state).toEqual({ header: 'hidden', button: 'none', hit: false });
  });

  test('turning it off brings the header back', async ({ page }) => {
    await open(page, { zen: true });
    await painted(page);
    await page.evaluate(() => window.__glass.setZen(false));
    expect((await header(page)).opacity).toBe('1');
    await page.evaluate(() => window.__glass.setZen(true));
    expect((await header(page)).opacity).toBe('0');
  });

  test('fades text out under the title bar when the page fills the window', async ({ page }) => {
    await open(page, { zen: true, topInset: 43 });
    await painted(page);
    expect(await mask(page)).toContain('linear-gradient');
    await page.evaluate(() => window.__glass.setTopInset(0));
    expect(await mask(page)).toBe('none');
  });

  test('no fade outside zen mode', async ({ page }) => {
    await open(page, { zen: false, topInset: 43 });
    await painted(page);
    expect(await mask(page)).toBe('none');
  });

  test('signed out, the header with Log in stays so you can sign in', async ({ page }) => {
    await open(page, { fixture: 'signedOut', zen: true });
    await painted(page);
    await expect(page.locator('header')).toHaveAttribute('data-glass-keep', '');
    expect(await header(page)).toEqual({ opacity: '1', pointerEvents: 'auto' });
    await expect.poll(async () => (await sent(page)).some((m) => m.header === true)).toBe(true);
  });
});

test.describe('sidebar', () => {
  const popover = '#browser-sidebar-popover';

  test('signed in: the toggle opens and closes the sidebar', async ({ page }) => {
    await open(page);
    await painted(page);
    expect(await page.evaluate(() => window.__glass.toggleSidebar())).toBe(false);
    await expect(page.locator(popover)).toBeVisible();
    expect(await page.evaluate(() => window.__glass.toggleSidebar())).toBe(true);
    await expect(page.locator(popover)).toHaveCount(0);
  });

  test('signed in: the open sidebar is a clear pane with no dark sheet behind it', async ({ page }) => {
    await open(page);
    await painted(page);
    await page.evaluate(() => window.__glass.toggleSidebar());
    await page.waitForFunction(() => document.querySelector('#browser-sidebar-popover[data-glass]') &&
      document.querySelector('.backdrop[data-glass-dim]'));
    expect(await backgroundAlpha(page, popover)).toBeCloseTo(0.12, 2);
    expect(await backgroundAlpha(page, '.backdrop')).toBe(0);
  });

  test('signed in: an opened sidebar is not closed again behind your back', async ({ page }) => {
    await open(page);
    await painted(page);
    await page.evaluate(() => window.__glass.toggleSidebar());
    await page.waitForTimeout(2500);
    await expect(page.locator(popover)).toBeVisible();
    await expect.poll(async () => (await sent(page)).some((m) => m.open === true)).toBe(true);
  });

  test("signed in: the page's own sidebar button still works", async ({ page }) => {
    await open(page, { zen: false });
    await painted(page);
    await page.waitForTimeout(600); // let the hide-on-load settle
    await page.click('#toggle');
    await page.waitForTimeout(2500);
    await expect(page.locator(popover)).toBeVisible();
  });

  test('signed out: the toggle opens and closes the sidebar', async ({ page }) => {
    await open(page, { fixture: 'signedOut' });
    await painted(page);
    const sidebar = page.locator('#stage-slideover-sidebar');
    expect(await page.evaluate(() => window.__glass.toggleSidebar())).toBe(false);
    await expect(sidebar).toHaveClass(/open/);
    expect(await page.evaluate(() => window.__glass.toggleSidebar())).toBe(true);
    await expect(sidebar).not.toHaveClass(/open/);
  });

  test('wide window: the sidebar is closed on load and its icon rail is reported', async ({ page }) => {
    await page.setViewportSize({ width: 1200, height: 700 });
    await open(page, { fixture: 'wide' });
    await painted(page);
    await expect(page.locator('#stage-slideover-sidebar')).toHaveClass(/rail/);
    await expect.poll(async () => (await sent(page)).at(-1)).toMatchObject({ sidebar: 52, open: false });
  });

  test('wide window: left open when the app is told not to hide it', async ({ page }) => {
    await page.setViewportSize({ width: 1200, height: 700 });
    await open(page, { fixture: 'wide', hideSidebar: false });
    await painted(page);
    await page.waitForTimeout(1200);
    await expect(page.locator('#stage-slideover-sidebar')).not.toHaveClass(/rail/);
    await expect.poll(async () => (await sent(page)).at(-1)).toMatchObject({ sidebar: 0, open: true });
  });
});

test.describe('text colour', () => {
  const colour = (page, selector) => page.evaluate((sel) => getComputedStyle(document.querySelector(sel)).color, selector);
  const shadow = (page, selector) => page.evaluate((sel) => getComputedStyle(document.querySelector(sel)).textShadow, selector);
  const WHITE = 'rgb(255, 255, 255)', BLACK = 'rgb(0, 0, 0)';

  test("by default the page's own colours are kept", async ({ page }) => {
    await open(page);
    await painted(page);
    expect(await colour(page, 'article p')).toBe('rgb(238, 238, 238)');
  });

  test('white and black apply to messages, the input box and the header', async ({ page }) => {
    await open(page, { text: 'black', zen: false });
    await painted(page);
    for (const sel of ['article p', BUBBLE, 'textarea', 'header span']) expect(await colour(page, sel)).toBe(BLACK);
    await page.evaluate(() => window.__glass.setText('white'));
    for (const sel of ['article p', BUBBLE, 'textarea', 'header span']) expect(await colour(page, sel)).toBe(WHITE);
    await page.evaluate(() => window.__glass.setText('default'));
    expect(await colour(page, 'article p')).toBe('rgb(238, 238, 238)');
  });

  test('outline is white text with a dark edge', async ({ page }) => {
    await open(page, { text: 'outline' });
    await painted(page);
    expect(await colour(page, 'article p')).toBe(WHITE);
    expect(await shadow(page, 'article p')).toContain('rgb(0, 0, 0)');
    await page.evaluate(() => window.__glass.setText('white'));
    expect(await shadow(page, 'article p')).toBe('none');
  });

  test('coloured code is left alone', async ({ page }) => {
    await open(page, { text: 'black' });
    await painted(page);
    await page.evaluate(() => {
      document.querySelector('pre').innerHTML = '<span id="token" style="color: rgb(255, 120, 0)">print</span>';
    });
    expect(await colour(page, '#token')).toBe('rgb(255, 120, 0)');
  });

  test('the open sidebar follows the chosen colour', async ({ page }) => {
    await open(page, { text: 'black' });
    await painted(page);
    await page.evaluate(() => window.__glass.toggleSidebar());
    await page.waitForSelector('#browser-sidebar-popover a');
    expect(await colour(page, '#browser-sidebar-popover a')).toBe(BLACK);
  });
});

test.describe('panels', () => {
  const panels = async (page) => (await sent(page)).filter((m) => m.panels).at(-1)?.panels;

  test('the input box is reported so the app can blur behind it', async ({ page }) => {
    await open(page);
    await painted(page);
    const box = await page.locator('form').boundingBox();
    const radius = await page.evaluate(() => Math.round(parseFloat(getComputedStyle(document.querySelector('form')).borderTopLeftRadius)));
    await expect.poll(() => panels(page)).toEqual([[Math.round(box.x), Math.round(box.y), Math.round(box.width), Math.round(box.height), radius]]);
  });

  test('the open sidebar is reported, and dropped again when it closes', async ({ page }) => {
    await open(page);
    await painted(page);
    await page.evaluate(() => window.__glass.toggleSidebar());
    await expect.poll(async () => (await panels(page))?.[0]).toEqual([0, 0, 260, Math.round(720 * 0.9), 0]);
    await page.evaluate(() => window.__glass.toggleSidebar());
    await expect.poll(async () => (await panels(page))?.length).toBe(1);
  });

  test('the sidebar keeps its tint when the main opacity changes', async ({ page }) => {
    await open(page);
    await painted(page);
    await page.evaluate(() => window.__glass.toggleSidebar());
    await page.waitForFunction(() => document.querySelector('#browser-sidebar-popover[data-glass]'));
    await page.evaluate(() => window.__glass.setAlpha(70));
    expect(await backgroundAlpha(page, '#browser-sidebar-popover')).toBeCloseTo(0.12, 2);
    expect(await backgroundAlpha(page, 'body')).toBeCloseTo(0.7, 2);
  });
});

test.describe('compact zen layout', () => {
  const top = async (page, sel) => (await page.locator(sel).boundingBox()).y;

  test('the icons under a reply are hidden in zen and back outside it', async ({ page }) => {
    await open(page, { zen: true });
    await painted(page);
    await expect(page.locator('.actions')).toBeHidden();
    await expect(page.locator('.pill')).toBeVisible(); // an ordinary button in the reply stays
    await page.evaluate(() => window.__glass.setZen(false));
    await expect(page.locator('.actions')).toBeVisible();
  });

  test('the input box is a single row in zen, with only the dictate button', async ({ page }) => {
    await open(page, { zen: true });
    await painted(page);
    await page.waitForSelector('[data-glass-row]');
    for (const sel of ['.plus', '.model', '.voice', '.send']) await expect(page.locator(sel)).toBeHidden();
    await expect(page.locator('.mic')).toBeVisible();
    const mid = async (sel) => { const b = await page.locator(sel).boundingBox(); return b.y + b.height / 2; };
    expect(Math.abs((await mid('textarea')) - (await mid('.mic')))).toBeLessThan(6);
    expect((await page.locator('form').boundingBox()).height).toBeLessThan(80);
    await page.evaluate(() => window.__glass.setZen(false));
    for (const sel of ['.plus', '.model', '.voice', '.send']) await expect(page.locator(sel)).toBeVisible();
    expect(await top(page, '.mic')).toBeGreaterThan((await top(page, 'textarea')) + 20);
  });

  test('the input box rests on the bottom edge in zen', async ({ page }) => {
    await open(page, { zen: true });
    await painted(page);
    await page.waitForSelector('[data-glass-row]');
    const form = await page.locator('form').boundingBox();
    expect(Math.round(form.y + form.height)).toBe(page.viewportSize().height);
    // ...and runs from one side of the window to the other, with square corners.
    await expect.poll(async () => Math.round((await page.locator('form').boundingBox()).x)).toBe(0);
    expect(Math.round((await page.locator('form').boundingBox()).width)).toBe(page.viewportSize().width);
    expect(await page.evaluate(() => getComputedStyle(document.querySelector('form')).borderTopLeftRadius)).toBe('0px');
    await page.evaluate(() => window.__glass.setZen(false));
    const after = await page.locator('form').boundingBox();
    expect(after.y + after.height).toBeLessThan(page.viewportSize().height - 10);
  });
});

test('zen: an input box the page leaves mid-window is moved to the bottom edge', async ({ page }) => {
  await open(page, { zen: true });
  await page.addStyleTag({ content: '#thread-bottom-container { margin-bottom: 200px; }' });
  await painted(page);
  await page.evaluate(() => window.__glass.rescan());
  await expect.poll(async () => {
    const b = await page.locator('form').boundingBox();
    return Math.round(b.y + b.height);
  }).toBe(page.viewportSize().height);
  await page.evaluate(() => window.__glass.setZen(false));
  expect(await page.evaluate(() => document.querySelector('form').style.transform)).toBe('');
});

test('the page tells the app which cursor it wants under the mouse', async ({ page }) => {
  await open(page);
  await painted(page);
  await page.addStyleTag({ content: '.pill { cursor: pointer; }' });
  const cursors = async () => (await sent(page)).filter((m) => m.cursor).map((m) => m.cursor);
  await page.locator('.pill').hover();
  await expect.poll(async () => (await cursors()).at(-1)).toBe('pointer');
  await page.locator('textarea').hover();
  await expect.poll(async () => (await cursors()).at(-1)).toBe('text');
  await page.mouse.move(5, 300);
  await expect.poll(async () => (await cursors()).at(-1)).toBe('auto');
});

test('a sidebar that slides in is cleared before it is ever drawn', async ({ page }) => {
  await open(page);
  await painted(page);
  const state = await page.evaluate(async () => {
    const d = document.createElement('div');
    d.id = 'browser-sidebar-popover';
    d.setAttribute('role', 'dialog');
    d.style.cssText = 'position:fixed;left:0;top:0;width:260px;height:300px;background:rgb(23,23,23)';
    d.innerHTML = '<nav aria-label="Chat history"><a href="#">A chat</a></nav>';
    document.body.appendChild(d);
    // One microtask later, still before the browser draws the next frame.
    await Promise.resolve();
    return { marked: d.hasAttribute('data-glass'), colour: getComputedStyle(d).backgroundColor };
  });
  expect(state.marked).toBe(true);
  expect(state.colour).not.toBe('rgb(23, 23, 23)');
});

test('zen: the page keeps its place when the sidebar opens', async ({ page }) => {
  await open(page, { zen: true, topInset: 40 });
  await painted(page);
  const before = await page.locator('main').boundingBox();
  await page.evaluate(() => {
    const d = document.createElement('div');
    d.id = 'browser-sidebar-popover';
    d.setAttribute('role', 'dialog');
    d.style.cssText = 'position:fixed;left:0;top:0;width:260px;height:300px';
    document.body.appendChild(d);
  });
  await expect.poll(() => page.evaluate(() => getComputedStyle(document.getElementById('browser-sidebar-popover')).paddingTop)).toBe('40px');
  const after = await page.locator('main').boundingBox();
  expect(after.y).toBe(before.y);
});

test('the input hint carries the app name, other hints are left alone', async ({ page }) => {
  await open(page);
  await painted(page);
  await page.addStyleTag({ content: 'p.placeholder::before { content: attr(data-placeholder); }' });
  const hints = await page.evaluate(() => {
    const form = document.querySelector('form');
    const read = (text) => {
      const p = document.createElement('p');
      p.className = 'placeholder';
      p.setAttribute('data-placeholder', text);
      form.appendChild(p);
      return getComputedStyle(p, '::before').content;
    };
    return [read('Ask ChatGPT'), read('Describe an image')];
  });
  expect(hints[0]).toContain('Ask Glassglow');
  expect(hints[1]).toContain('Describe an image');
});

test('zen: a button the page adds while you type never shows, not even for a moment', async ({ page }) => {
  await open(page, { zen: true });
  await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
  // Measured in the same breath as the button is added, before any timer can run.
  const widths = await page.evaluate(() => {
    const add = (label, testid) => {
      const b = document.createElement('button');
      b.type = 'button';
      b.textContent = 'x';
      if (label) b.setAttribute('aria-label', label);
      if (testid) b.setAttribute('data-testid', testid);
      document.querySelector('form .trail').appendChild(b);
      return b.offsetWidth;
    };
    return {
      send: add('Send prompt', 'send-button'), voice: add('Start Voice'), model: add(null, 'model-switcher'),
      stop: add('Stop streaming', 'stop-button'), dictate: add('Dictate button'),
    };
  });
  expect(widths.send).toBe(0);
  expect(widths.voice).toBe(0);
  expect(widths.model).toBe(0);
  expect(widths.stop).toBeGreaterThan(0);
  expect(widths.dictate).toBeGreaterThan(0);
  // Outside zen they are all back.
  await page.evaluate(() => window.__glass.setZen(false));
  await expect(page.locator('form button[aria-label="Send prompt"]')).toBeVisible();
});

test.describe('switching and loading', () => {
  const veiled = (page) => page.evaluate(() => document.documentElement.hasAttribute('data-glass-veil'));

  test('zen: the stand-in input box of a loading page is arranged straight away', async ({ page }) => {
    await open(page, { fixture: 'late', zen: true });
    await page.waitForSelector('#shell .body[data-glass-strip]', { state: 'attached', timeout: 400 });
    expect(await veiled(page)).toBe(false);
    const box = await page.locator('#shell .body').boundingBox();
    expect(Math.round(box.y + box.height)).toBe(page.viewportSize().height);
    expect(Math.round(box.width)).toBe(page.viewportSize().width);
    await expect(page.locator('#shell button[aria-label="Dictate"]')).toBeVisible();
    await expect(page.locator('#shell button[aria-label="Add files and more"]')).toBeHidden();
    await expect(page.locator('#shell button[aria-label="Loading voice"]')).toBeHidden();
    await expect(page.locator('#shell textarea')).toHaveAttribute('placeholder', 'Ask Glassglow');
    // The real form takes over when it arrives, and sits in the same place.
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    expect(await page.locator('[data-glass-strip]').count()).toBe(1);
    await expect.poll(async () => {
      const f = await page.locator('form').boundingBox();
      return Math.round(f.y + f.height);
    }).toBe(page.viewportSize().height);
  });

  test('zen: a page whose input box comes later stays unseen until it is arranged', async ({ page }) => {
    await open(page, { fixture: 'google', url: 'https://www.google.com/search?udm=50', zen: true });
    expect(await veiled(page)).toBe(true);
    expect(await page.evaluate(() => getComputedStyle(document.body).opacity)).toBe('0');
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-glass-veil'));
    expect(await page.locator('[data-glass-gdock]').count()).toBe(1);
  });

  test('zen: the real input box is arranged as soon as the page builds it', async ({ page }) => {
    await open(page, { fixture: 'late', zen: true });
    await page.waitForSelector('form', { state: 'attached' });
    const t0 = Date.now();
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    expect(Date.now() - t0).toBeLessThan(250);
  });

  test('zen: a page with no input box is shown anyway', async ({ page }) => {
    await open(page, { fixture: 'noInput', zen: true });
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-glass-veil'), null, { timeout: 2000 });
    await expect.poll(() => page.evaluate(() => getComputedStyle(document.body).opacity)).toBe('1'); // it fades in
  });

  test('outside zen nothing is hidden while the page loads', async ({ page }) => {
    await open(page, { fixture: 'late', zen: false });
    expect(await veiled(page)).toBe(false);
  });
});

test.describe('Google AI Mode', () => {
  const GOOGLE = { fixture: 'google', url: 'https://www.google.com/search?udm=50' };
  const shown = (page, sel) => page.evaluate((s) => {
    const el = document.querySelector(s);
    return !!el && el.offsetWidth > 0 && el.offsetHeight > 0;
  }, sel);

  test('zen: only the conversation and a one-line input strip with the microphone', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await page.waitForSelector('[data-glass-gdock]', { state: 'attached' });
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-glass-veil'));
    for (const gone of ['header', '#sfooter', 'button[aria-label="Copy text"]', 'button[aria-label^="Add files"]', 'button[aria-label="Send"]',
      'button[aria-label="Share"]', '[aria-label="6 sites"]', '[aria-label^="More options for response"]',
      'button[aria-label$="Related results"]', '.cards', '.cards a']) {
      expect(await shown(page, gone), gone).toBe(false);
    }
    expect(await shown(page, 'button[aria-label="Microphone"]')).toBe(true);
    const dock = await page.locator('.dock').boundingBox();
    const view = page.viewportSize();
    expect(Math.round(dock.x)).toBe(0);
    expect(Math.round(dock.width)).toBe(view.width);
    expect(Math.round(dock.y + dock.height)).toBe(view.height);
    expect(dock.height).toBeLessThan(60);
    await expect(page.locator('textarea')).toHaveAttribute('placeholder', 'Ask Glassglow');
  });

  test('zen off puts everything back', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await page.waitForSelector('[data-glass-gdock]', { state: 'attached' });
    await page.evaluate(() => window.__glass.setZen(false));
    expect(await page.locator('[data-glass-gdock],[data-glass-ggrid],[data-glass-gcell],[data-glass-zenhide],[data-glass-actions]').count()).toBe(0);
    for (const back of ['header', 'button[aria-label="Copy text"]', 'button[aria-label="Send"]', 'button[aria-label="Share"]', '.cards', 'button[aria-label$="Related results"]']) {
      expect(await shown(page, back), back).toBe(true);
    }
  });

  test('zen keeps the answer itself', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await page.waitForSelector('[data-glass-gdock]', { state: 'attached' });
    await expect(page.getByText('Hello there.')).toBeVisible();
  });

  test('a message just sent, which the page has not labelled yet, has no bubble either', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: false });
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    expect(await backgroundAlpha(page, '.fresh .layer')).toBe(0);
    // Tinted things that are not a message keep their colour.
    expect(await page.locator('.cards[data-glass-bubble], .icons2 [data-glass-bubble]').count()).toBe(0);
  });

  test('a coloured chip that later plays in the bubble\'s place is cleared too', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: false });
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    await page.evaluate(() => {
      const chip = document.createElement('div');
      chip.className = 'chip';
      chip.style.cssText = 'position:absolute;inset:0;border-radius:4px';
      chip.style.setProperty('background-color', 'rgb(68, 45, 176)', 'important');
      document.querySelector('.fresh').appendChild(chip);
    });
    await expect.poll(() => backgroundAlpha(page, '.fresh .chip')).toBe(0);
  });

  test('the three-dot loader has no grey box behind it, and the dots stay', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await page.waitForSelector('.loader[data-glass-bubble]');
    expect(await backgroundAlpha(page, '.loader')).toBe(0);
    expect(await backgroundAlpha(page, '.loader i')).toBe(1);
  });

  test("your own message has no bubble or outline", async ({ page }) => {
    await open(page, { ...GOOGLE, zen: false });
    await page.waitForSelector('.said[data-glass-bubble]');
    // Also after the page sets the colour again on the element itself.
    await page.waitForFunction(() => document.getElementById('said').style.backgroundColor !== '');
    expect(await backgroundAlpha(page, '.said')).toBe(0);
    expect(await page.evaluate(() => getComputedStyle(document.getElementById('said')).borderTopColor)).toBe('rgba(0, 0, 0, 0)');
  });
});

test.describe('dictate, then send, on one shortcut', () => {
  // A stand-in for the page's dictation: pressing Dictate swaps in the buttons
  // the real page shows while it listens.
  const fakeDictation = (page, { oneStep }) => page.evaluate((oneStep) => {
    window.__events = [];
    const trail = document.querySelector('form .trail');
    const box = document.querySelector('form textarea');
    const button = (label, onClick) => {
      const b = document.createElement('button');
      b.type = 'button'; b.textContent = 'x'; b.setAttribute('aria-label', label);
      b.addEventListener('click', onClick);
      trail.appendChild(b);
      return b;
    };
    document.querySelector('form .send').addEventListener('click', () => window.__events.push('send:' + box.value));
    document.querySelector('form .mic').addEventListener('click', (e) => {
      window.__events.push('dictate');
      e.currentTarget.remove();
      button('Cancel dictation', () => {});
      if (oneStep) button('Send dictated message', () => window.__events.push('send-dictated'));
      // Like the real page: the words only arrive a moment after stopping.
      else button('Stop dictation', (ev) => { ev.currentTarget.remove(); setTimeout(() => { box.value = 'spoken words'; }, 400); });
    });
  }, oneStep);

  test('first press starts dictation, second finishes and sends in one step', async ({ page }) => {
    await open(page, { zen: true });
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    await fakeDictation(page, { oneStep: true });
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('started');
    expect(await page.evaluate(() => document.activeElement.tagName)).toBe('TEXTAREA');
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('sent');
    expect(await page.evaluate(() => window.__events)).toEqual(['dictate', 'send-dictated']);
  });

  test('where the page only offers Stop, it waits for the words and then presses send', async ({ page }) => {
    await open(page, { zen: true });
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    await fakeDictation(page, { oneStep: false });
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('started');
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('sent');
    expect(await page.evaluate(() => window.__events)).toEqual(['dictate', 'send:spoken words']);
  });

  test('a page with no dictate button says so and presses nothing', async ({ page }) => {
    await open(page, { fixture: 'noInput', zen: true });
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('no-mic');
  });
});

// Each of these failed once in the real app. They are kept apart so a failure
// names the thing that came back.
test.describe('regressions: Google', () => {
  const GOOGLE = { fixture: 'google', url: 'https://www.google.com/search?udm=50' };
  const docked = (page) => page.waitForSelector('[data-glass-gdock]', { state: 'attached' });
  const dockHTML = '<div class="box"><div class="grid"><div class="text"><textarea placeholder="Ask anything"></textarea></div>' +
    '<div class="tools"><button aria-label="Add files, tools, and more">+</button></div>' +
    '<div class="end"><button aria-label="Microphone">m</button><button aria-label="Send">s</button></div></div></div>';

  test('zen hides the row of search tabs, and only that navigation', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await docked(page);
    await expect(page.locator('.tabs')).toBeHidden();
    await page.evaluate(() => {
      const nav = document.createElement('div');
      nav.setAttribute('role', 'navigation'); nav.setAttribute('aria-label', 'AI Mode history'); nav.className = 'drawer';
      nav.innerHTML = '<div role="list"><div role="listitem">An old chat</div></div>';
      nav.style.cssText = 'position:fixed;left:0;top:0;width:120px;height:200px';
      document.body.appendChild(nav);
    });
    await expect(page.locator('.drawer')).toBeVisible();
    await page.evaluate(() => window.__glass.setZen(false));
    await expect(page.locator('.tabs')).toBeVisible();
  });

  test('the tabs are hidden by the stylesheet alone, before anything is marked', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    // Straight after the page arrives; the input box (and so the marking) comes 300 ms later.
    expect(await page.evaluate(() => getComputedStyle(document.querySelector('.tabs')).display)).toBe('none');
    expect(await page.evaluate(() => document.querySelector('.tabs').hasAttribute('data-glass-zenhide'))).toBe(false);
  });

  test('icons under a reply are hidden by the stylesheet alone', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await docked(page);
    const shown = await page.evaluate(() => {
      const row = document.createElement('div');
      row.innerHTML = '<button aria-label="Copy text">c</button><button aria-label="Share">s</button><button aria-label="Bad response">b</button>';
      document.querySelector('[role="main"]').appendChild(row);
      // Read in the same task that added them: no marking pass has run yet.
      return [...row.children].map((b) => getComputedStyle(b).display);
    });
    expect(shown).toEqual(['none', 'none', 'none']);
  });

  test('an ordinary Google results page keeps its top bar and tabs in zen', async ({ page }) => {
    await open(page, { fixture: 'google', url: 'https://www.google.com/search?q=weather', zen: true });
    await page.waitForSelector('.dock');
    await page.waitForTimeout(400);
    await expect(page.locator('header')).toBeVisible();
    await expect(page.locator('.tabs')).toBeVisible();
    await expect(page.locator('button[aria-label="Send"]')).toBeVisible();
    expect(await page.locator('[data-glass-gdock], [data-glass-ggrid]').count()).toBe(0);
    expect(await page.evaluate(() => document.documentElement.hasAttribute('data-glass-veil'))).toBe(false);
  });

  test('the loader loses the colour wheel behind it as well as its grey box', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await page.waitForSelector('.loader[data-glass-bubble]');
    await page.waitForSelector('.glow[data-glass-bubble]');
    expect(await page.evaluate(() => getComputedStyle(document.querySelector('.glow')).backgroundImage)).toBe('none');
    expect(await backgroundAlpha(page, '.loader')).toBe(0);
    expect(await backgroundAlpha(page, '.loader i')).toBe(1);
  });

  test('a loader that appears later is cleared at once by what was learned', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await page.waitForSelector('.glow[data-glass-bubble]');
    const seen = await page.evaluate(() => {
      const ring = document.querySelector('.ring').cloneNode(true);
      ring.querySelectorAll('[data-glass-bubble]').forEach((e) => e.removeAttribute('data-glass-bubble'));
      document.querySelector('[role="main"]').appendChild(ring);
      const css = (sel) => getComputedStyle(ring.querySelector(sel));
      return { box: css('.loader').backgroundColor, wheel: css('.glow').backgroundImage };
    });
    expect(seen.wheel).toBe('none');
    expect(seen.box).toMatch(/rgba\(0, 0, 0, 0\)|transparent/);
  });

  test('the input strip tint follows the opacity slider, and never drops below its floor', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true, alpha: 0 });
    await docked(page);
    expect(await backgroundAlpha(page, '.dock')).toBeCloseTo(0.3, 2);
    await page.evaluate(() => window.__glass.setAlpha(70));
    await expect.poll(() => backgroundAlpha(page, '.dock')).toBeCloseTo(0.7, 2);
  });

  test('an input box the page rebuilds is arranged again straight away', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await docked(page);
    await page.evaluate((html) => {
      document.querySelector('.dock').remove();
      const dock = document.createElement('div');
      dock.className = 'dock rebuilt';
      dock.innerHTML = html;
      document.body.appendChild(dock);
    }, dockHTML);
    await page.waitForSelector('.rebuilt[data-glass-gdock]', { state: 'attached', timeout: 300 });
    await expect(page.locator('.rebuilt button[aria-label="Send"]')).toBeHidden();
    await expect(page.locator('.rebuilt button[aria-label="Microphone"]')).toBeVisible();
    await expect(page.locator('.rebuilt textarea')).toHaveAttribute('placeholder', 'Ask Glassglow');
    expect(await page.locator('[data-glass-gdock]').count()).toBe(1);
  });

  test('a microphone button that arrives after the first arrangement still shows', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await docked(page);
    await page.evaluate(() => {
      document.querySelector('.dock').remove();
      const dock = document.createElement('div');
      dock.className = 'dock late';
      dock.innerHTML = '<div class="box"><div class="grid"><div class="text"><textarea placeholder="Ask anything"></textarea>' +
        '<button aria-label="Add files, tools, and more">+</button></div></div></div>';
      document.body.appendChild(dock);
    });
    await page.waitForSelector('.late [data-glass-ggrid]', { state: 'attached' });
    await page.evaluate(() => {
      const end = document.createElement('div');
      end.className = 'end';
      end.innerHTML = '<button aria-label="Microphone">m</button><button aria-label="Send">s</button>';
      document.querySelector('.late .grid').appendChild(end);
    });
    await expect(page.locator('.late button[aria-label="Microphone"]')).toBeVisible();
    await expect(page.locator('.late button[aria-label="Send"]')).toBeHidden();
    await expect.poll(() => page.locator('[data-glass-ggrid]').count()).toBe(1);
  });

  test('a Stop button stays within reach while an answer streams', async ({ page }) => {
    await open(page, { ...GOOGLE, zen: true });
    await docked(page);
    await page.evaluate(() => {
      const b = document.createElement('button');
      b.setAttribute('aria-label', 'Stop'); b.textContent = 'x';
      document.querySelector('.end').appendChild(b);
      window.__glass.rescan();
    });
    await page.waitForTimeout(700);
    await expect(page.locator('.end button[aria-label="Stop"]')).toBeVisible();
    await expect(page.locator('.end button[aria-label="Send"]')).toBeHidden();
  });
});

test.describe('regressions: remembered bubble styles', () => {
  const GOOGLE = { fixture: 'google', url: 'https://www.google.com/search?udm=50' };
  const KEY = 'glassglow-bubble-classes';
  const store = (page, value) => page.addInitScript(([k, v]) => {
    if (location.hostname === 'www.google.com') localStorage.setItem(k, typeof v === 'string' ? v : JSON.stringify(v));
  }, [KEY, value]);

  test('what is learned is saved with a date', async ({ page }) => {
    await open(page, GOOGLE);
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    const saved = await page.evaluate((k) => JSON.parse(localStorage.getItem(k)), KEY);
    expect(saved.list).toContain('.layer');
    expect(Date.now() - saved.at).toBeLessThan(60000);
    expect(await page.evaluate(() => window.__glass.learned())).toContain('.layer');
  });

  test('stored entries that are not plain class names are thrown away', async ({ page }) => {
    await store(page, { at: Date.now(), list: ['.fine', '.a}body{display:none', 'div', '*', '.x, body', 42, null, '.ok.two'] });
    await open(page, GOOGLE);
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    const learned = await page.evaluate(() => window.__glass.learned());
    expect(learned).toEqual(expect.arrayContaining(['.fine', '.ok.two']));
    for (const bad of learned) expect(bad).toMatch(/^(\.[-\w\\]+)+$/);
    // ...and the page is intact, with the bubble rule still working.
    await expect(page.locator('[role="main"]')).toBeVisible();
    expect(await backgroundAlpha(page, '.fresh .layer')).toBe(0);
  });

  test('entries older than two weeks are forgotten', async ({ page }) => {
    await store(page, { at: Date.now() - 20 * 864e5, list: ['.stale'] });
    await open(page, GOOGLE);
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    expect(await page.evaluate(() => window.__glass.learned())).not.toContain('.stale');
  });

  test('the old undated list and broken data are ignored without harm', async ({ page }) => {
    await store(page, ['.old']);
    await open(page, GOOGLE);
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    expect(await page.evaluate(() => window.__glass.learned())).not.toContain('.old');
    expect(await page.evaluate(() => window.__glass.lastError || null)).toBeNull();
  });

  test('broken JSON in storage is ignored without harm', async ({ page }) => {
    await store(page, '{not json');
    await open(page, GOOGLE);
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    expect(await backgroundAlpha(page, '.fresh .layer')).toBe(0);
  });

  test('a class shared by many things on the page is never learned', async ({ page }) => {
    await open(page, GOOGLE);
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    await page.evaluate(() => {
      const main = document.querySelector('[role="main"]');
      for (let i = 0; i < 45; i++) { const d = document.createElement('div'); d.className = 'common'; main.appendChild(d); }
      const b = document.createElement('div');
      b.className = 'common';
      b.style.cssText = 'width:90px;height:40px;margin-left:auto;margin-right:16px;background:rgb(43,45,49);border-radius:24px';
      b.id = 'shared';
      main.appendChild(b);
    });
    await page.waitForSelector('#shared[data-glass-bubble]');
    expect(await page.evaluate(() => window.__glass.learned())).not.toContain('.common');
  });

  test('a stored class never clears a button or a link', async ({ page }) => {
    await store(page, { at: Date.now(), list: ['.cta'] });
    await open(page, GOOGLE);
    await page.waitForSelector('.fresh .layer[data-glass-bubble]');
    const alpha = await page.evaluate(() => {
      const b = document.createElement('button');
      b.className = 'cta'; b.textContent = 'Go'; b.style.background = 'rgb(10, 90, 200)';
      document.querySelector('[role="main"]').appendChild(b);
      return getComputedStyle(b).backgroundColor;
    });
    expect(alpha).toBe('rgb(10, 90, 200)');
  });
});

test.describe('regressions: dictate shortcut', () => {
  const ready = async (page) => {
    await open(page, { zen: true });
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    await page.evaluate(() => {
      window.__events = [];
      document.querySelector('form .send').addEventListener('click', () =>
        window.__events.push('send:' + document.querySelector('form textarea').value));
    });
  };
  const button = (page, label, event) => page.evaluate(([label, event]) => {
    const b = document.createElement('button');
    b.type = 'button'; b.textContent = 'x'; b.setAttribute('aria-label', label);
    b.addEventListener('click', () => window.__events.push(event));
    document.querySelector('form .trail').appendChild(b);
  }, [label, event]);

  test('what you type yourself after an empty dictation is not sent for you', async ({ page }) => {
    await ready(page);
    // Dictation that hears nothing: Stop leaves the box empty.
    await page.evaluate(() => {
      document.querySelector('form .mic').addEventListener('click', (e) => {
        e.currentTarget.remove();
        const b = document.createElement('button');
        b.type = 'button'; b.setAttribute('aria-label', 'Stop dictation'); b.textContent = 'x';
        b.addEventListener('click', (ev) => ev.currentTarget.remove());
        document.querySelector('form .trail').appendChild(b);
      });
    });
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('started');
    const second = page.evaluate(() => window.__glass.dictate());
    await page.waitForTimeout(300);
    await page.locator('form textarea').focus();
    await page.keyboard.type('my own words');
    expect(await second).toBe('typed');
    await page.waitForTimeout(500);
    expect(await page.evaluate(() => window.__events)).toEqual([]);
    expect(await page.locator('form textarea').inputValue()).toBe('my own words');
  });

  test('it never presses the button that stops an answer', async ({ page }) => {
    await ready(page);
    await page.evaluate(() => {
      document.querySelector('form .mic').addEventListener('click', (e) => e.currentTarget.remove());
    });
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('started');
    await button(page, 'Stop streaming', 'stop-stream');
    await button(page, 'Stop generating', 'stop-generating');
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('no-mic');
    expect(await page.evaluate(() => window.__events)).toEqual([]);
  });

  test('a second press ends the wait the first one left behind', async ({ page }) => {
    await ready(page);
    await page.evaluate(() => {
      document.querySelector('form .mic').addEventListener('click', (e) => {
        const mic = e.currentTarget;
        mic.style.display = 'none';
        const b = document.createElement('button');
        b.type = 'button'; b.setAttribute('aria-label', 'Stop dictation'); b.textContent = 'x';
        b.addEventListener('click', (ev) => { ev.currentTarget.remove(); mic.style.display = ''; });
        document.querySelector('form .trail').appendChild(b);
      });
    });
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('started');
    const waiting = page.evaluate(() => window.__glass.dictate()); // stops; waits for words that never come
    await page.waitForTimeout(300);
    expect(await page.evaluate(() => window.__glass.dictate())).toBe('started'); // pressed again
    expect(await waiting).toBe('empty');
  });
});

test.describe('regressions: Google input box', () => {
  test('on Google in zen a long message scrolls inside the box and stays in the window', async ({ page }) => {
    await open(page, { fixture: 'google', url: 'https://www.google.com/search?udm=50', zen: true });
    await page.waitForSelector('[data-glass-gcell="text"]', { state: 'attached' });
    const box = await page.evaluate(() => {
      // Like Google, which makes the box as tall as its text.
      const t = document.querySelector('[data-glass-gcell="text"] textarea');
      t.style.height = '900px';
      const cell = t.closest('[data-glass-gcell="text"]');
      cell.scrollTop = 9999;
      const r = cell.getBoundingClientRect();
      return { height: r.height, top: r.top, bottom: r.bottom, scrolled: cell.scrollTop, window: innerHeight };
    });
    expect(box.height).toBeLessThanOrEqual(200);
    expect(box.top).toBeGreaterThanOrEqual(0);
    expect(box.bottom).toBeLessThanOrEqual(box.window);
    expect(box.scrolled).toBeGreaterThan(500);
  });
});

test.describe('regressions: ChatGPT zen', () => {
  test('the hidden top bar takes no clicks, so the window can be dragged there', async ({ page }) => {
    await open(page, { zen: true });
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    const hits = await page.evaluate(() => {
      const h = document.querySelector('header');
      const r = h.getBoundingClientRect();
      const points = [[r.left + 10, r.top + 10], [r.left + r.width / 2, r.top + r.height / 2], [r.right - 10, r.bottom - 5]];
      return points.map(([x, y]) => { const e = document.elementFromPoint(x, y); return !!e && h.contains(e); });
    });
    expect(hits).toEqual([false, false, false]);
  });

  test('zen off and on again leaves no marks behind and loses none', async ({ page }) => {
    await open(page, { zen: true });
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    const marks = () => page.evaluate(() => document.querySelectorAll(
      '[data-glass-strip],[data-glass-row],[data-glass-cell],[data-glass-flat],[data-glass-zenhide],[data-glass-drop]').length);
    const first = await marks();
    for (let i = 0; i < 3; i++) {
      await page.evaluate(() => window.__glass.setZen(false));
      expect(await marks()).toBe(0);
      await page.evaluate(() => window.__glass.setZen(true));
      await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    }
    expect(await marks()).toBe(first);
  });

  test('the page is shown again even when zen can find nothing to arrange', async ({ page }) => {
    await open(page, { fixture: 'noInput', zen: true });
    await expect.poll(() => page.evaluate(() => document.documentElement.hasAttribute('data-glass-veil')), { timeout: 5000 }).toBe(false);
    // The page fades back in, so full opacity arrives a moment later.
    await expect.poll(() => page.evaluate(() => getComputedStyle(document.body).opacity), { timeout: 3000 }).toBe('1');
  });
});

test.describe('regressions: ChatGPT strip after the first message', () => {
  // A new chat centres its input box and zen slides it down. When the first
  // message is sent the page itself moves the box to the bottom, and the slide
  // must be taken back at once or the strip sits below the window edge.
  const offBy = (page) => page.evaluate(() => Math.round(document.querySelector('form').getBoundingClientRect().bottom - innerHeight));

  const centredThenSent = async (page) => {
    await open(page, { zen: true });
    await page.addStyleTag({ content: '#thread-bottom-container.centred { position: relative; top: -200px; }' });
    await page.evaluate(() => document.querySelector('#thread-bottom-container').classList.add('centred'));
    await painted(page);
    await page.evaluate(() => window.__glass.rescan());
    await expect.poll(() => offBy(page)).toBe(0);
    expect(await page.evaluate(() => document.querySelector('form').style.transform)).toContain('translateY');
    // The page moves the box down: nothing is added to the document.
    return page.evaluate(() => new Promise((resolve) => {
      document.querySelector('#thread-bottom-container').classList.remove('centred');
      const t0 = performance.now();
      let worst = 0;
      const look = () => {
        const off = Math.round(document.querySelector('form').getBoundingClientRect().bottom - innerHeight);
        worst = Math.max(worst, off);
        if (off === 0) return resolve({ ms: Math.round(performance.now() - t0), worst });
        if (performance.now() - t0 > 3000) return resolve({ ms: -1, worst });
        requestAnimationFrame(look);
      };
      requestAnimationFrame(look);
    }));
  };

  test('the strip is back on the bottom edge within a few frames', async ({ page }) => {
    const { ms, worst } = await centredThenSent(page);
    expect(worst).toBeGreaterThan(0); // the page really did push it off the edge
    expect(ms).toBeGreaterThanOrEqual(0);
    expect(ms).toBeLessThan(120);
  });

  test('afterwards the slide is gone, and zen off leaves nothing behind', async ({ page }) => {
    await centredThenSent(page);
    expect(await page.evaluate(() => document.querySelector('form').style.transform)).toBe('');
    await page.evaluate(() => window.__glass.setZen(false));
    expect(await page.evaluate(() => document.querySelector('form').hasAttribute('data-glass-drop'))).toBe(false);
  });
});

test.describe('animations', () => {
  const opacity = (page) => page.evaluate(() => parseFloat(getComputedStyle(document.body).opacity));

  test('a page that was held back fades in rather than popping', async ({ page }) => {
    await open(page, { fixture: 'google', url: 'https://www.google.com/search?udm=50', zen: true });
    expect(await opacity(page)).toBe(0);
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-glass-veil'));
    // Caught part-way: neither hidden nor fully shown.
    const seen = await page.evaluate(() => new Promise((resolve) => {
      const values = [];
      const look = () => {
        values.push(parseFloat(getComputedStyle(document.body).opacity));
        if (values[values.length - 1] === 1 || values.length > 120) resolve(values); else requestAnimationFrame(look);
      };
      look();
    }));
    expect(seen[seen.length - 1]).toBe(1);
    expect(seen.some((v) => v > 0 && v < 1)).toBe(true);
  });

  test('hiding the page is instant, so nothing un-arranged shows on the way', async ({ page }) => {
    await open(page, { zen: true });
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    await expect.poll(() => opacity(page)).toBe(1);
    const after = await page.evaluate(() => {
      document.documentElement.setAttribute('data-glass-veil', '');
      return parseFloat(getComputedStyle(document.body).opacity);
    });
    expect(after).toBe(0);
  });

  test('with Reduce Motion on, the page appears at once', async ({ page }) => {
    await page.emulateMedia({ reducedMotion: 'reduce' });
    await open(page, { fixture: 'noInput', zen: true });
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-glass-veil'), null, { timeout: 2000 });
    expect(await opacity(page)).toBe(1);
  });

  test('the fade never touches the glass itself: backgrounds change without a transition', async ({ page }) => {
    await open(page);
    await page.waitForFunction(() => document.querySelector('[data-user-message-bubble][data-glass]'));
    const durations = await page.evaluate(() => [...document.querySelectorAll('[data-glass]')]
      .map((e) => getComputedStyle(e).transitionProperty + ':' + getComputedStyle(e).transitionDuration)
      .filter((t) => /background|all/.test(t.split(':')[0]) && !/^[^:]*:0s/.test(t)));
    expect(durations).toEqual([]);
  });
});

test.describe('self-check: has the page changed?', () => {
  const health = (page) => page.evaluate(() => JSON.parse(window.__glass.health()));
  const settle = (page) => page.waitForFunction(() => !document.documentElement.hasAttribute('data-glass-veil'), null, { timeout: 4000 });

  for (const fixture of ['signedIn', 'signedOut', 'wide', 'late']) {
    for (const zen of [false, true]) {
      test(`a normal ChatGPT page passes (${fixture}, zen ${zen})`, async ({ page }) => {
        await open(page, { fixture, zen });
        await settle(page);
        await expect.poll(() => health(page), { timeout: 5000 }).toMatchObject({ checked: true, missing: [] });
      });
    }
  }

  for (const zen of [false, true]) {
    test(`a normal Google AI Mode page passes (zen ${zen})`, async ({ page }) => {
      await open(page, { fixture: 'google', url: 'https://www.google.com/search?udm=50', zen });
      await settle(page);
      await expect.poll(() => health(page), { timeout: 5000 }).toMatchObject({ checked: true, missing: [] });
    });
  }

  test('a page whose input box is gone is reported', async ({ page }) => {
    await open(page, { fixture: 'noInput', zen: true });
    await settle(page);
    expect((await health(page)).missing).toContain('input box');
  });

  test('a missing microphone button is reported', async ({ page }) => {
    await open(page, { zen: true });
    await settle(page);
    await page.evaluate(() => document.querySelectorAll('[aria-label="Dictate"]').forEach((b) => b.remove()));
    expect((await health(page)).missing).toEqual(['microphone button']);
  });

  test('a microphone that is only busy (dictating) is not reported', async ({ page }) => {
    await open(page, { zen: true });
    await settle(page);
    await page.evaluate(() => document.querySelector('[aria-label="Dictate"]').setAttribute('aria-label', 'Stop dictation'));
    expect((await health(page)).missing).toEqual([]);
  });

  test('zen that could not arrange the input is reported', async ({ page }) => {
    await open(page, { zen: true });
    await settle(page);
    await page.evaluate(() => {
      const form = document.querySelector('form[data-glass-strip]');
      form.removeAttribute('data-glass-strip');
    });
    expect((await health(page)).missing).toContain('zen layout');
  });

  test('pages that are not a chat are not judged', async ({ page }) => {
    await open(page, { fixture: 'noInput', url: 'https://chatgpt.com/auth/login' });
    expect(await health(page)).toMatchObject({ checked: false, missing: [] });
    await open(page, { fixture: 'google', url: 'https://www.google.com/search?q=cats' });
    expect(await health(page)).toMatchObject({ checked: false, missing: [] });
  });

  test('the report is part of Copy Diagnostics', async ({ page }) => {
    await open(page);
    const stats = await page.evaluate(() => JSON.parse(window.__glass.stats()));
    expect(stats.health).toMatchObject({ site: 'chatgpt', checked: true });
  });
});

test.describe('regressions: Google microphone stays inside the strip', () => {
  test('a microphone holder that Google positions and shifts itself is kept in the row', async ({ page }) => {
    await open(page, { fixture: 'google', url: 'https://www.google.com/search?udm=50', zen: true });
    await page.waitForSelector('[data-glass-gdock]', { state: 'attached' });
    // What Google does at times: out of the flow, moved up and left.
    await page.addStyleTag({ content: '.end{position:absolute;top:0;right:0;transform:translate(-12px,-12px)}' });
    await page.waitForTimeout(300);
    const box = await page.evaluate(() => {
      const r = (e) => { const b = e.getBoundingClientRect(); return { top: b.top, bottom: b.bottom, left: b.left, right: b.right }; };
      return { dock: r(document.querySelector('[data-glass-gdock]')), mic: r(document.querySelector('[aria-label="Microphone"]')),
        text: r(document.querySelector('textarea')) };
    });
    expect(box.mic.top).toBeGreaterThanOrEqual(box.dock.top - 0.5);
    expect(box.mic.bottom).toBeLessThanOrEqual(box.dock.bottom + 0.5);
    expect(box.mic.right).toBeLessThanOrEqual(box.dock.right + 0.5);
    // and the typing area ends where the microphone begins, not under it
    expect(box.text.right).toBeLessThanOrEqual(box.mic.left + 0.5);
  });
});

test.describe('Ask About the Screen: attaching a picture', () => {
  const picture = 'aGVsbG8='; // five bytes standing in for a JPEG

  test('the picture goes into the page\'s own file chooser', async ({ page }) => {
    await open(page);
    await page.evaluate(() => {
      const chooser = document.createElement('input');
      chooser.type = 'file'; chooser.accept = 'image/*'; chooser.style.display = 'none';
      chooser.addEventListener('change', () => { window.__files = [...chooser.files].map((f) => [f.name, f.type, f.size]); });
      document.body.appendChild(chooser);
    });
    expect(await page.evaluate((p) => window.__glass.attach(p, 'screen.jpg', 'image/jpeg'), picture)).toBe('attached');
    expect(await page.evaluate(() => window.__files)).toEqual([['screen.jpg', 'image/jpeg', 5]]);
  });

  test('a chooser that takes no pictures is left alone', async ({ page }) => {
    await open(page);
    await page.evaluate(() => {
      const chooser = document.createElement('input');
      chooser.type = 'file'; chooser.accept = '.pdf'; chooser.id = 'pdf-only';
      document.body.appendChild(chooser);
    });
    expect(await page.evaluate((p) => window.__glass.attach(p, 'screen.jpg', 'image/jpeg'), picture)).toBe('no-file');
    expect(await page.evaluate(() => document.querySelector('#pdf-only').files.length)).toBe(0);
  });

  test('without a chooser the picture is pasted into the box', async ({ page }) => {
    await open(page);
    await page.evaluate(() => {
      document.querySelector('form textarea').addEventListener('paste', (e) => {
        window.__pasted = [...e.clipboardData.files].map((f) => f.name);
        e.preventDefault();
      });
    });
    expect(await page.evaluate((p) => window.__glass.attach(p, 'screen.jpg', 'image/jpeg'), picture)).toBe('attached');
    expect(await page.evaluate(() => window.__pasted)).toEqual(['screen.jpg']);
  });

  test('with a picture attached, the text is given time to register before send is pressed', async ({ page }) => {
    await open(page);
    // Like ChatGPT with a picture attached: send is usable while the box is
    // still empty, and the page learns of typed text a moment after it lands.
    await page.evaluate(() => {
      const box = document.querySelector('form textarea'), send = document.querySelector('form .send');
      send.disabled = false;
      let known = '';
      box.addEventListener('input', () => setTimeout(() => { known = box.value; }, 150));
      window.__asked = [];
      send.addEventListener('click', () => window.__asked.push(known));
    });
    expect(await page.evaluate(() => window.__glass.ask('What does this show?', 3000))).toBe('sent');
    expect(await page.evaluate(() => window.__asked)).toEqual(['What does this show?']);
  });

  test('a page with nowhere to put a picture says so', async ({ page }) => {
    await open(page);
    expect(await page.evaluate((p) => window.__glass.attach(p, 'screen.jpg', 'image/jpeg'), picture)).toBe('no-file');
  });

  test('no input box, nothing attached', async ({ page }) => {
    await open(page);
    await page.evaluate(() => document.querySelector('form').remove());
    expect(await page.evaluate((p) => window.__glass.attach(p, 'screen.jpg', 'image/jpeg'), picture)).toBe('no-input');
  });
});

test.describe('Live Assist: putting a heard question to the assistant', () => {
  // Records what the page's send button was pressed with.
  const watchSend = (page, selector) => page.evaluate((selector) => {
    window.__asked = [];
    const box = document.querySelector('textarea');
    document.querySelector(selector).addEventListener('click', () => { window.__asked.push(box.value); box.value = ''; });
  }, selector);

  test('the question is typed into the empty box and sent', async ({ page }) => {
    await open(page, { zen: true });
    await page.waitForSelector('form[data-glass-strip]', { state: 'attached' });
    await watchSend(page, 'form .send');
    expect(await page.evaluate(() => window.__glass.ask('What is a mutex?', 3000))).toBe('sent');
    expect(await page.evaluate(() => window.__asked)).toEqual(['What is a mutex?']);
  });

  test('text you are writing yourself is neither sent nor written over', async ({ page }) => {
    await open(page);
    await watchSend(page, 'form .send');
    await page.fill('form textarea', 'my own half-written message');
    expect(await page.evaluate(() => window.__glass.ask('What is a mutex?', 1000))).toBe('draft');
    expect(await page.evaluate(() => window.__asked)).toEqual([]);
    expect(await page.inputValue('form textarea')).toBe('my own half-written message');
  });

  test('while the page will not send, the question waits in the box, and a newer one replaces it', async ({ page }) => {
    await open(page);
    await watchSend(page, 'form .send');
    // Like the page while an answer is still streaming: no usable send button.
    await page.evaluate(() => { document.querySelector('form .send').disabled = true; });
    expect(await page.evaluate(() => window.__glass.ask('First question?', 600))).toBe('typed');
    expect(await page.inputValue('form textarea')).toBe('First question?');
    await page.evaluate(() => { document.querySelector('form .send').disabled = false; });
    expect(await page.evaluate(() => window.__glass.ask('Second question?', 3000))).toBe('sent');
    expect(await page.evaluate(() => window.__asked)).toEqual(['Second question?']);
  });

  test('it sends as soon as a streaming answer ends', async ({ page }) => {
    await open(page);
    await watchSend(page, 'form .send');
    await page.evaluate(() => {
      const send = document.querySelector('form .send');
      send.disabled = true;
      setTimeout(() => { send.disabled = false; }, 700);
    });
    expect(await page.evaluate(() => window.__glass.ask('Why is the sky blue?', 5000))).toBe('sent');
    expect(await page.evaluate(() => window.__asked)).toEqual(['Why is the sky blue?']);
  });

  test('a key you press while it waits calls the send off', async ({ page }) => {
    await open(page);
    await watchSend(page, 'form .send');
    await page.evaluate(() => { document.querySelector('form .send').disabled = true; });
    const asking = page.evaluate(() => window.__glass.ask('Why is the sky blue?', 5000));
    await page.waitForTimeout(300);
    await page.keyboard.press('Shift');
    expect(await asking).toBe('typed');
    expect(await page.evaluate(() => window.__asked)).toEqual([]);
  });

  test('on Google it goes through the same box and Send button', async ({ page }) => {
    await open(page, { fixture: 'google', url: 'https://www.google.com/search?udm=50', zen: true });
    await page.waitForSelector('[data-glass-gdock]', { state: 'attached' });
    await watchSend(page, '[aria-label="Send"]');
    expect(await page.evaluate(() => window.__glass.ask('What is a mutex?', 3000))).toBe('sent');
    expect(await page.evaluate(() => window.__asked)).toEqual(['What is a mutex?']);
  });

  test('a page with no input box says so', async ({ page }) => {
    await open(page, { fixture: 'noInput' });
    expect(await page.evaluate(() => window.__glass.ask('What is a mutex?', 500))).toBe('no-input');
  });
});
