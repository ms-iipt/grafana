// Opens every page in the navigation menu as an administrator and checks that none of them needs the internet:
// no request to another host, nothing for the CSP to block, no JavaScript error.
// Prints one "PASS|FAIL  name  detail" line per check.
// Usage: node pw-menu.js <playwright-core dir> <base url>   (PW_EXE = browser binary)
const [pwPath, base] = process.argv.slice(2);
const { chromium } = require(pwPath);
const { oneLine, check, site, launchOptions, signIn, watchOutside } = require('./util');

(async () => {
  const browser = await chromium.launch(launchOptions);
  const ctx = await browser.newContext({ viewport: { width: 1400, height: 900 } });
  await ctx.addInitScript(() => document.addEventListener('securitypolicyviolation', (e) => console.log(`CSP ${e.effectiveDirective} ${e.blockedURI}`)));
  const page = await ctx.newPage();
  const outside = watchOutside(page);
  let problems = [];
  let path = '/';
  page.on('console', (m) => m.text().startsWith('CSP ') && problems.push(`${path} ${m.text()}`));
  page.on('pageerror', (e) => problems.push(`${path} ${oneLine(e.message)}`));

  await signIn(page, base, 'admin', 'admin');
  await page.goto(`${site(base)}/`);
  const menu = await page.evaluate(() => {
    const links = (items) => (items ?? []).flatMap((i) => [i.url, ...links(i.children)]);
    return [...new Set(links(window.grafanaBootData.navTree))].filter(Boolean);
  });
  const missing = [];
  const pages = menu.filter((url) => url.startsWith('/'));
  for (path of pages) {
    await page.goto(site(base) + path, { timeout: 60000 });
    await page.waitForLoadState('networkidle', { timeout: 15000 }).catch(() => {});
    if (await page.getByText('Page not found').count()) {
      missing.push(path);
    }
    // The Logs app throws this on the way to its page for a Grafana without a Loki datasource.
    const expected = `${path} Invalid datasource!`;
    if (problems.includes(expected)) {
      await page.getByText('there is no Loki datasource configured').waitFor({ timeout: 20000 });
      problems = problems.filter((p) => p !== expected);
    }
  }
  const external = menu.filter((url) => !url.startsWith('/'));
  check('browser: every menu page opens', pages.length > 20 && missing.length === 0, missing.join(' ') || `${pages.length} pages`);
  check('browser: no menu link to another host', external.length === 0, external.join(' '));
  check('browser: menu pages have no JavaScript error and nothing blocked by the CSP', problems.length === 0, [...new Set(problems)].join(' | '));
  check('browser: menu pages send no request to another host', outside.length === 0, [...new Set(outside)].join(' | '));
  await browser.close();
})().catch((e) => {
  check('browser: menu pages', false, e.stack);
  process.exit(1);
});
