// Helpers shared by the browser tests.
const totals = { passed: 0, failed: 0 };
const oneLine = (s) => String(s ?? '').replace(/\s+/g, ' ').trim();
// Prints one "PASS|FAIL  name  detail" line, which the shell scripts count.
const check = (name, ok, detail = '') => {
  ok ? totals.passed++ : totals.failed++;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}  ${oneLine(detail).slice(0, 260)}`);
};
// Polls read() until test() accepts its result; returns the last result either way.
const until = async (read, test, timeout = 60000) => {
  const end = Date.now() + timeout;
  let value;
  do {
    value = await read().catch(() => undefined);
    if (value !== undefined && test(value)) {
      return { ok: true, value };
    }
    await new Promise((r) => setTimeout(r, 500));
  } while (Date.now() < end);
  return { ok: false, value };
};
// Browsers open Grafana as http://grafana.e2e, the way users open http://<server>: without HTTPS they leave out
// some functions (crypto.randomUUID, the clipboard) that they do offer on localhost.
const HOST = 'grafana.e2e';
const site = (base) => base.replace('127.0.0.1', HOST);
const launchOptions = {
  executablePath: process.env.PW_EXE || undefined,
  headless: true,
  args: [`--host-resolver-rules=MAP ${HOST} 127.0.0.1`],
};
// Logs in inside the browser, so that the session cookie belongs to that name.
const signIn = async (page, base, user, password) => {
  await page.goto(`${site(base)}/login`, { timeout: 90000 });
  const body = JSON.stringify({ user, password });
  const status = await page.evaluate(
    async (b) => (await fetch('/login', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: b })).status,
    body
  );
  if (status !== 200) {
    throw new Error(`login HTTP ${status}`);
  }
};
// Collects the requests a page sends to any other host. What the CSP blocks never leaves the browser, so it is
// not in the list.
const watchOutside = (page) => {
  const outside = [];
  const note = (request, result) => {
    const { protocol, hostname, origin, pathname } = new URL(request.url());
    if (/^(https?|wss?):$/.test(protocol) && hostname !== HOST && !/csp/i.test(result)) {
      outside.push(`${origin}${pathname} (${result})`);
    }
  };
  page.on('requestfinished', (r) => note(r, 'loaded'));
  page.on('requestfailed', (r) => note(r, r.failure()?.errorText ?? 'failed'));
  page.on('websocket', (ws) => new URL(ws.url()).hostname !== HOST && outside.push(ws.url()));
  return outside;
};
// Runs in the browser. An SVG <image> does not say whether it loaded, but the browser's list of requests does.
const contents = (panel) => {
  const parts = [panel.innerText];
  const add = (root) => {
    for (const e of root.querySelectorAll('*')) {
      if (e.shadowRoot) {
        parts.push(e.shadowRoot.textContent);
        add(e.shadowRoot);
      }
      const url = e.localName === 'img' ? e.currentSrc : e.localName === 'image' ? e.href.baseVal : '';
      if (url && !url.startsWith('data:')) {
        const { href, pathname } = new URL(url, location.href);
        const loaded = performance.getEntriesByName(href).some((r) => r.responseStatus === 200);
        parts.push(`[img ${pathname.split('/').pop()} ${loaded || e.naturalWidth ? 'loaded' : 'broken'}]`);
      }
    }
  };
  add(panel);
  return parts.join(' ');
};
// What a panel shows, on one line: its text, also in shadow roots, which innerText leaves out, and its pictures as
// "[img <file> loaded]" or "[img <file> broken]".
const seen = async (locator) => oneLine(await locator.evaluate(contents, undefined, { timeout: 1000 }));
module.exports = { totals, oneLine, check, until, seen, site, launchOptions, signIn, watchOutside };
