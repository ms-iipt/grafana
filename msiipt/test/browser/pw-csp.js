// Loads Grafana pages in headless Chromium and reports Content-Security-Policy violations,
// uncaught page errors, panels that failed to load their plugin, and requests to other hosts.
// Usage: node pw-csp.js <playwright-core dir> <base url> <screenshot dir>   (PW_EXE = browser binary)
const [pwPath, base, outDir] = process.argv.slice(2);
const { chromium } = require(pwPath);
const { site, launchOptions, signIn, watchOutside } = require('./util');

const pages = [
  ['home', '/'],
  ['plugins-dashboard', '/d/e2e-plugins'],
  ['upgraded-dashboard', '/d/e2e-dash'],
  ['explore', '/explore'],
  ['metrics-drilldown', '/a/grafana-metricsdrilldown-app/drilldown'],
  ['advisor', '/a/grafana-advisor-app'],
  ['plugins', '/plugins'],
  ['datasources', '/connections/datasources'],
  ['alerting', '/alerting/list'],
  ['admin', '/admin'],
  ['profile', '/profile'],
];

// Runs in the browser, before the page's own scripts.
const collectCsp = () => {
  window.__csp = [];
  document.addEventListener('securitypolicyviolation', (e) => {
    window.__csp.push({ directive: e.effectiveDirective, blocked: e.blockedURI, source: e.sourceFile, sample: e.sample });
  });
};

(async () => {
  const browser = await chromium.launch(launchOptions);
  const ctx = await browser.newContext({ viewport: { width: 1600, height: 1300 } });
  await ctx.addInitScript(collectCsp);
  const page = await ctx.newPage();
  const outside = watchOutside(page);
  const pageErrors = [];
  const consoleCsp = [];
  page.on('pageerror', (e) => pageErrors.push(String(e.message).slice(0, 200)));
  page.on('console', (m) => { const t = m.text(); if (/Content Security Policy/i.test(t)) consoleCsp.push(t.slice(0, 300)); });
  await signIn(page, base, 'admin', 'admin');
  const out = [{ name: 'login', path: '/login', status: 200, url: '/login', csp: await page.evaluate(() => window.__csp), consoleCsp: consoleCsp.splice(0), outside: outside.splice(0), pluginErrors: [], pageErrors: pageErrors.splice(0) }];
  for (const [name, path] of pages) {
    let status = null;
    try {
      const resp = await page.goto(site(base) + path, { waitUntil: 'load', timeout: 90000 });
      status = resp && resp.status();
      await page.waitForLoadState('networkidle', { timeout: 30000 }).catch(() => {});
      await page.waitForTimeout(5000);
    } catch (e) {
      pageErrors.push('navigation: ' + String(e.message).slice(0, 200));
    }
    const csp = await page.evaluate(() => window.__csp.splice(0)).catch(() => []);
    const body = await page.evaluate(() => document.body.innerText).catch(() => '');
    const pluginErrors = (body.match(/(Panel plugin not found[^\n]*|Error loading plugin[^\n]*|Failed to load plugin[^\n]*|Unable to load plugin[^\n]*|Plugin unavailable[^\n]*)/gi) || []).slice(0, 5);
    await page.screenshot({ path: `${outDir}/${name}.png` }).catch(() => {});
    out.push({ name, path, status, url: page.url().replace(site(base), ''), csp, consoleCsp: consoleCsp.splice(0), outside: outside.splice(0), pluginErrors, pageErrors: pageErrors.splice(0) });
  }

  // Some libraries report to their vendor on a small share of page loads, picked with Math.random (FingerprintJS on one
  // in a thousand). Here every load is picked.
  const rare = await browser.newContext();
  await rare.addInitScript(collectCsp);
  await rare.addInitScript(() => (Math.random = () => 0.0001));
  const picked = await rare.newPage();
  const pickedOutside = watchOutside(picked);
  const resp = await picked.goto(`${site(base)}/login`, { waitUntil: 'load', timeout: 90000 });
  await picked.waitForTimeout(5000);
  out.push({ name: 'login-sampled', path: '/login', status: resp.status(), url: '/login', csp: await picked.evaluate(() => window.__csp), consoleCsp: [], outside: pickedOutside, pluginErrors: [], pageErrors: [] });
  console.log(JSON.stringify(out));
  await browser.close();
})().catch((e) => { console.log(JSON.stringify({ fatal: String(e) })); process.exit(1); });
