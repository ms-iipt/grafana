// Reads the bundled dashboards in headless Chromium. e2e-dashboards.sh starts the servers they show, and describes the
// steps: first (everything configured), bare (nothing configured), again (a new container on the same volume, now with
// Sentinel) and failover (the Redis master is gone).
// Prints one "PASS|FAIL  name  detail" line per check.
// Usage: node pw-dashboards.js <playwright-core dir> <step> <base url> <screenshot dir>   (PW_EXE = browser binary)
const [pwPath, step, base, outDir] = process.argv.slice(2);
const { chromium, request } = require(pwPath);
const { totals, oneLine, check, until, seen, site, launchOptions, signIn, watchOutside } = require('./util');

const TITLES = ['JSON 데이터 조회', 'PostgreSQL 모니터링', 'Redis 모니터링', '서버 모니터링'];
const COPY = 'web 서버 모니터링';
const SERVERS = '/d/server-monitoring';
const POSTGRES = '/d/postgresql-monitoring?var-postgres=pg13';
const REDIS = '/d/redis-monitoring';
const JSONS = '/d/json-viewer?var-postgres=pg13';
const ONE_REPLICA = /slave0 10\.89\.80\.22 6379 online/;
// Panel title -> what it must show.
const running = (role, replicas) => ({
  버전: /7\.\d+\.\d+/,
  Role: role,
  'CPU 사용률': /CPU 사용률 [\d.]+%/,
  'Ops/sec': /Ops\/sec [\d.]+/,
  '메모리 사용량': /메모리 사용량 [\d.]+ [KM]iB/,
  Replica: replicas,
  'DB별 Key': /db0 1/,
  'Client 수': /Client 수 \d+$/,
  'IP별 Client 수': /10\.89\.80\.10 \d+/,
});

(async () => {
  const browser = await chromium.launch(launchOptions);
  const ctx = await browser.newContext({ viewport: { width: 1600, height: 3400 }, timezoneId: 'Asia/Seoul' });
  await ctx.addInitScript(() => {
    window.__csp = [];
    document.addEventListener('securitypolicyviolation', (e) => window.__csp.push(`${e.effectiveDirective} ${e.blockedURI}`));
  });
  const admin = await request.newContext({ extraHTTPHeaders: { Authorization: `Basic ${btoa('admin:admin')}` } });
  const api = async (method, path, data) => {
    const r = await admin.fetch(base + path, { method, data, timeout: 60000 });
    return r.json().catch(() => ({ status: r.status() }));
  };
  const page = await ctx.newPage();
  const outside = watchOutside(page);
  const problems = [];
  let where = '';
  page.on('pageerror', (e) => problems.push(`${where}: ${oneLine(e.message).slice(0, 160)}`));
  await signIn(page, base, 'admin', 'admin');

  const panel = (title) => page.locator(`[data-testid="data-testid Panel header ${title}"]`).first();
  const open = async (name, path) => {
    where = name;
    await page.goto(site(base) + path, { timeout: 90000 });
    await page.locator('[data-testid^="data-testid Panel header"]').first().waitFor({ timeout: 60000 });
  };
  const shows = async (name, panels, timeout = 60000) => {
    for (const [title, re] of Object.entries(panels)) {
      const r = await until(() => seen(panel(title)), (v) => re.test(v), timeout);
      check(`${name}: ${title}`, r.ok, r.value);
    }
  };
  const leave = async (name) => {
    problems.push(...(await page.evaluate(() => window.__csp.splice(0))).map((v) => `${name}: blocked by the CSP: ${v}`));
    await page.screenshot({ path: `${outDir}/${step}-${name}.png` });
  };
  const noErrors = async (name) => {
    // The mark that Grafana puts on a panel whose query failed.
    const marked = await page
      .locator('[data-testid^="data-testid Panel header"]:has([data-testid*="Panel status error"])')
      .evaluateAll((l) => l.map((e) => e.dataset.testid.replace('data-testid Panel header ', '')));
    check(`${name}: no panel shows an error`, marked.length === 0, marked.join(', '));
    await leave(name);
  };
  // On a laptop's screen with Grafana's menu open, which leaves the panels some 960 pixels.
  const fits = async (name) => {
    await page.setViewportSize({ width: 1366, height: 3400 });
    await page.waitForTimeout(1500);
    const titles = page.locator('[data-testid^="data-testid Panel header"] h2');
    const cut = await titles.evaluateAll((l) => l.filter((e) => e.scrollWidth > e.clientWidth).map((e) => e.textContent));
    check(`${name}: titles fit on a narrow screen`, cut.length === 0 && (await titles.count()) > 9, `${await titles.count()} titles, cut off: ${cut.join(', ') || 'none'}`);
    // Measured by the text itself: a right-aligned cell loses its beginning, which scrollWidth does not tell.
    const cells = page.locator('[role="columnheader"], [role="gridcell"]');
    const lost = await cells.evaluateAll((l) =>
      l.filter((e) => {
        const text = document.createTreeWalker(e, NodeFilter.SHOW_TEXT).nextNode();
        if (!text || (e.getAttribute('role') === 'gridcell' && !/^\d/.test(text.data))) {
          return false;
        }
        const range = document.createRange();
        range.selectNodeContents(text);
        const [shown, all] = [e.getBoundingClientRect(), range.getBoundingClientRect()];
        return all.left < shown.left || all.right > shown.right;
      }).map((e) => e.textContent)
    );
    check(`${name}: so do column names, numbers and times`, lost.length === 0 && (await cells.count()) > 9, `${await cells.count()} cells, cut off: ${lost.join(', ') || 'none'}`);
    await page.setViewportSize({ width: 1600, height: 3400 });
  };
  // The link at the top opens the text of the closed last row.
  const helpLink = () => page.getByRole('link', { name: '설정 방법' });
  const explains = async (name, word) => {
    await helpLink().click();
    const text = await until(() => page.locator('main').first().innerText(), (v) => v.includes(word), 20000);
    check(`${name}: the link at the top explains the setup`, text.ok, word);
  };
  const row = (title) => page.locator('[data-testid^="data-testid dashboard-row-title"]', { hasText: title }).first();
  const button = (name) => page.getByRole('button', { name, exact: true }).first();
  const find = async (text) => {
    const box = page.locator('[data-testid="data-testid template variable"]', { hasText: '서버 검색' }).locator('input');
    await box.fill(text);
    await box.press('Enter');
  };
  // How often Redis was asked for the list of its clients, by its own count.
  const clientLists = async () => {
    const query = { refId: 'A', datasource: { type: 'redis-datasource', uid: 'redis' }, type: 'command', command: 'info', section: 'commandstats' };
    const [frame] = (await api('POST', '/api/ds/query', { queries: [query], from: 'now-5m', to: 'now' })).results.A.frames;
    const column = (name) => frame.data.values[frame.schema.fields.findIndex((f) => f.name === name)];
    return column('Calls')[column('Command').indexOf('client|list')] ?? 0;
  };
  const folder = async (titles) => {
    const found = (await api('GET', '/api/search?type=dash-db&limit=100')).filter((d) => d.folderTitle === '기본 대시보드').map((d) => d.title);
    check(`folder "기본 대시보드" holds ${titles.length} dashboards`, found.sort().join() === [...titles].sort().join(), found.join(', '));
  };

  if (step === 'first') {
    await folder(TITLES);
    const add = (uid, url, user, password, database, version) =>
      api('POST', '/api/datasources', {
        uid,
        name: uid,
        type: 'grafana-postgresql-datasource',
        access: 'proxy',
        url,
        user,
        jsonData: { database, sslmode: 'disable', postgresVersion: version },
        secureJsonData: { password },
      });
    await add('pg13', 'gf-dash-pg13:5432', 'monitor', 'monitor-pass', 'shop', 1300);
    await add('servers', 'gf-dash-pg96:5432', 'reader', 'reader-pass', 'postgres', 906);

    await open('servers', `${SERVERS}?var-postgres=servers`);
    await shows('servers', {
      요약: /서버 125 경고 \d+ 값 없음 1/,
      '지표별 최고 서버': /CPU Usage · web007 97/,
      '서버별 현재 값': /web007 .*97/,
      '확인 필요': /web007 .*CPU Usage/,
      'Filesystem 사용률 상위': /was010 .*\/log.* 96/,
      'CPU Usage': /web007/,
      'CPU Usage: 기간 통계': /web007 .*97/,
    });
    // These two are drawings without text: this counts their colours.
    const colours = async (title) => {
      const canvas = panel(title).locator('canvas').first();
      await canvas.scrollIntoViewIfNeeded({ timeout: 5000 });
      return canvas.evaluate((c) => {
        const { data } = c.getContext('2d').getImageData(0, 0, c.width, c.height);
        return new Set(new Uint32Array(data.buffer).filter((v, i) => v && i % 7 === 0)).size;
      });
    };
    for (const title of ['서버 맵', 'CPU Usage: 서버 × 시간']) {
      const r = await until(() => colours(title), (v) => v > 20, 20000);
      check(`servers: ${title}`, r.ok, `${r.value} colours`);
    }
    await noErrors('servers');
    await fits('servers');
    const map = await panel('서버 맵').locator('canvas').first().boundingBox();
    await page.mouse.click(map.x + map.width / 2, map.y + map.height / 2);
    await shows('a click on the map picks one server', { 요약: /서버 1 / });
    const picked = new URL(page.url()).searchParams.getAll('var-hosts');
    check('the address names it', picked.length === 1 && /^(web|was)\d{3}$/.test(picked[0]), picked.join());

    await open('postgresql', POSTGRES);
    await shows('postgresql', {
      버전: /13\.\d+/,
      'Connection 사용률': /\d%/,
      TPS: /TPS [\d.]+/,
      '실행 중인 쿼리': /실행 중인 쿼리 2$/,
      'Lock 대기 쿼리': /UPDATE orders/,
      'DB별 크기': /shop/,
    });
    for (const title of ['Replication', 'Slow Query', '주요 설정', '설정 방법']) {
      await row(title).click();
    }
    await page.waitForTimeout(3000);
    const text = await until(() => page.locator('main').first().innerText(), (v) => /shared_buffers/.test(v) && /GRANT pg_monitor/.test(v) && /md5/.test(v), 20000);
    check('postgresql: rows that start closed', text.ok, 'Slow Query, 주요 설정, 설정 방법');
    await noErrors('postgresql');
    await fits('postgresql');

    await open('redis', REDIS);
    await shows('redis', running(/Master/, ONE_REPLICA));
    await page.waitForTimeout(6000); // three rounds of live values
    await shows('redis', { 'Client 목록': /10\.89\.80\.10:\d+ .*info/ });
    await noErrors('redis');
    await fits('redis');
    await row('Clients').click();
    await page.waitForTimeout(6000);
    const before = await clientLists();
    await page.waitForTimeout(11000);
    const after = await clientLists();
    check('redis: a closed row does not ask for the list of clients', before > 0 && after === before, `${before} times, then ${after}`);

    await open('json', JSONS);
    await shows('json, example data', {
      '조회 건수': /300$/,
      'Key - Value': /request\.path .*tags\[0\] web|tags\[0\] web .*request\.path/,
      'Key별 컬럼': /duration_ms/,
      'Key 목록': /user\.dept string 100%/,
      'level 값 분포': /INFO \d+/,
    });
    await noErrors('json');
    await fits('json');
    // A table with names that need quotes, and KST times without a time zone.
    await open('json-table', `${JSONS}&var-source=${encodeURIComponent('public.App Log.Detail')}`);
    await shows('json, a table', { '조회 건수': /200$/, '문서 목록': /"n": 1,/, 'level 값 분포': /INFO 150 .*ERROR 50/, 'n 추이': /평균 최고/ });
    check('json: picks the time column with an index', new URL(page.url()).searchParams.get('var-time') === 'created at', page.url().slice(-120));
    await panel('문서 목록').getByText('"n": 3,').first().click();
    await shows('json, a click on a row', { 'Key - Value': /n 3 number/ });
    await page.locator('[data-testid="data-testid template variable"]', { hasText: '검색' }).locator('input').fill('needle');
    await page.keyboard.press('Enter');
    await shows('json, search', { '조회 건수': /1$/, 'Key - Value': /note needle string/ });
    await noErrors('json-table');

    console.log('== changes that a user saves');
    await open('copy', `${SERVERS}?var-postgres=servers`);
    await find('web');
    await shows('search', { 요약: /서버 63 / });
    await button('Enter edit mode').click();
    await button('More save options').click();
    await page.getByRole('menuitem', { name: 'Save as copy' }).click();
    const drawer = page.getByRole('dialog').first();
    await drawer.locator('input').first().fill(COPY);
    await drawer.getByRole('button', { name: 'Save', exact: true }).click();
    const copied = await until(() => api('GET', `/api/search?query=${encodeURIComponent(COPY)}`), (v) => v.length === 1, 30000);
    check('a copy can be saved', copied.ok, copied.value?.[0]?.url);

    await open('change', `${SERVERS}?var-postgres=servers`);
    await find('was');
    await shows('search', { 요약: /서버 62 / });
    await button('Enter edit mode').click();
    await page.locator('[data-testid="data-testid Save dashboard button"]').click();
    await page.getByText('Update default variable values').click();
    await page.getByRole('dialog').first().getByRole('button', { name: 'Save', exact: true }).click();
    const value = async () => (await api('GET', '/api/dashboards/uid/server-monitoring')).dashboard.templating.list.find((v) => v.name === 'search').current.value;
    const saved = await until(value, (v) => v === 'was', 30000);
    check('the dashboard itself can be saved', saved.ok, `서버 검색 = ${saved.value}`);
  }

  if (step === 'bare') {
    await folder(TITLES);
    await open('redis', REDIS);
    await shows('redis', { 버전: /연결 안 됨/ });
    await leave('redis');
    await explains('redis', 'REDIS_URL');
    for (const [name, path, word] of [['servers', SERVERS, 'Save as copy'], ['postgresql', '/d/postgresql-monitoring', 'GRANT pg_monitor'], ['json', '/d/json-viewer', 'jsonb_each_text']]) {
      await open(name, path);
      await page.waitForTimeout(5000);
      const body = await page.locator('main').first().innerText();
      check(`${name}: opens without a PostgreSQL datasource`, body.includes('설정 방법') && !/unexpected error/i.test(body), '');
      await leave(name);
      await explains(name, word);
    }
  }

  if (step === 'again') {
    await folder([...TITLES, COPY]);
    await open('servers', SERVERS);
    await shows('servers, as saved before', { 요약: /서버 62 / });
    await noErrors('servers');
    const [copy] = await api('GET', `/api/search?query=${encodeURIComponent(COPY)}`);
    await open('copy', copy?.url ?? '/');
    await shows('the copy, as saved before', { 요약: /서버 63 / });
    const target = await helpLink().getAttribute('href');
    check('its help link stays in the copy', target.includes(`/d/${copy?.uid}?`), target.slice(0, 60));
    await noErrors('copy');
    await open('redis', REDIS);
    await shows('redis through Sentinel', running(/Master/, ONE_REPLICA));
    await noErrors('redis');
  }

  if (step === 'failover') {
    await open('redis', REDIS);
    // The replica takes over: it is the master then, without a replica of its own.
    await shows('redis after the master is gone', running(/Master/, /연결된 Replica가 없습니다/), 90000);
    await noErrors('redis');
  }

  check(`no JavaScript error, nothing blocked by the CSP (${step})`, problems.length === 0, [...new Set(problems)].join(' | '));
  check(`no request to another host (${step})`, outside.length === 0, [...new Set(outside)].join(' | '));
  await browser.close();
  console.log(`DONE  pass=${totals.passed} fail=${totals.failed}`);
})().catch((e) => {
  console.log(`FAIL  browser run  ${oneLine(e.stack).slice(0, 400)}`);
  process.exit(1);
});
