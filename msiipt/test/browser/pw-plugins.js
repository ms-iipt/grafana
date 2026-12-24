// Checks that the bundled plugins work: adds a datasource for every datasource plugin and queries it through
// Grafana's API, then reads in headless Chromium what dashboards, editors, settings pages and apps show, and
// whether Grafana's own pages keep the user's language after each plugin.
// e2e-plugins.sh starts the servers and puts the same rows in each: srv0, srv1 and srv2, averaging 10, 20 and 30.
// Prints one "PASS|FAIL  name  detail" line per check.
// Usage: node pw-plugins.js <playwright-core dir> <base url> <screenshot dir>   (PW_EXE = browser binary)
const [pwPath, base, outDir] = process.argv.slice(2);
const { chromium, request } = require(pwPath);
const { totals, oneLine, check, until, seen, site, launchOptions, signIn, watchOutside } = require('./util');
const { SQL_TABLE, ROWS, panels } = require('./panels');

const SQL_SERIES = 'SELECT $__time(ts), host AS metric, value FROM cpu WHERE $__timeFilter(ts) ORDER BY 1';
const FLUX =
  'from(bucket: "metrics") |> range(start: v.timeRangeStart, stop: v.timeRangeStop) ' +
  '|> filter(fn: (r) => r._measurement == "cpu") |> group(columns: ["host"])';
const promRow = (host, value) => `label_replace(vector(${value}), "host", "${host}", "", "")`;

// table: a query returning the three averages. series: a time series query returning at least `points` points.
// rows: how a table panel shows the averages, if not as three rows.
const sources = [
  {
    uid: 'prometheus',
    type: 'prometheus',
    url: 'http://gf-plug-prom:9090',
    table: { expr: [promRow('srv0', 10), promRow('srv1', 20), promRow('srv2', 30)].join(' or '), instant: true, range: false, format: 'table' },
    series: { expr: 'vector(20)', instant: false, range: true, format: 'time_series' },
    points: 60,
  },
  {
    uid: 'loki',
    type: 'loki',
    url: 'http://gf-plug-loki:3100',
    // Loki has no table queries: this one averages what the log lines say.
    table: { expr: 'avg by (host) (avg_over_time({job="e2e"} | logfmt | unwrap value [2h]))', queryType: 'instant' },
    series: { expr: 'sum by (host) (count_over_time({job="e2e"} [1m]))', queryType: 'range', step: '1m' },
    points: 60,
  },
  {
    uid: 'postgresql',
    type: 'grafana-postgresql-datasource',
    url: 'gf-plug-pg:5432',
    user: 'e2e',
    jsonData: { database: 'metrics', sslmode: 'disable', postgresVersion: 1700 },
    secureJsonData: { password: 'e2e-pass' },
    table: { rawSql: SQL_TABLE, rawQuery: true, editorMode: 'code', format: 'table' },
    series: { rawSql: SQL_SERIES, rawQuery: true, editorMode: 'code', format: 'time_series' },
    points: 60,
  },
  {
    uid: 'influxql',
    type: 'influxdb',
    url: 'http://gf-plug-influx:8086',
    jsonData: { dbName: 'metrics', httpMode: 'GET', httpHeaderName1: 'Authorization' },
    secureJsonData: { httpHeaderValue1: 'Token e2e-token' },
    table: { query: 'SELECT mean("value") AS "value" FROM "cpu" WHERE $timeFilter GROUP BY "host"', rawQuery: true, resultFormat: 'table' },
    series: { query: 'SELECT "value" FROM "cpu" WHERE $timeFilter GROUP BY "host"', rawQuery: true, resultFormat: 'time_series' },
    points: 60,
  },
  {
    uid: 'influx-flux',
    type: 'influxdb',
    url: 'http://gf-plug-influx:8086',
    jsonData: { version: 'Flux', organization: 'e2e', defaultBucket: 'metrics', httpMode: 'POST' },
    secureJsonData: { token: 'e2e-token' },
    table: { query: `${FLUX} |> mean() |> group()` },
    series: { query: FLUX },
    points: 60,
  },
  {
    uid: 'elasticsearch',
    type: 'elasticsearch',
    url: 'http://gf-plug-es:9200',
    jsonData: { index: 'e2e', timeField: '@timestamp' },
    table: {
      query: '*',
      timeField: '@timestamp',
      metrics: [{ id: '1', type: 'avg', field: 'value' }],
      bucketAggs: [{ id: '2', type: 'terms', field: 'host', settings: { size: '10', order: 'asc', orderBy: '_term', min_doc_count: '1' } }],
    },
    series: {
      query: '*',
      timeField: '@timestamp',
      metrics: [{ id: '1', type: 'count' }],
      bucketAggs: [{ id: '2', type: 'date_histogram', field: '@timestamp', settings: { interval: '1m', min_doc_count: '0' } }],
    },
    points: 59,
  },
  {
    uid: 'csv',
    type: 'marcusolsson-csv-datasource',
    url: 'http://gf-plug-csv/e2e.csv',
    jsonData: { storage: 'http' },
    table: { delimiter: ',', header: true, decimalSeparator: '.', ignoreUnknown: false, skipRows: 0, schema: [{ name: 'value', type: 'number' }] },
  },
  {
    uid: 'e2e-redis', // The image brings a datasource with the uid redis.
    type: 'redis-datasource',
    url: 'redis://gf-plug-redis:6379',
    jsonData: { client: 'standalone', poolSize: 5, timeout: 10, pingInterval: 0, pipelineWindow: 0 },
    table: { type: 'command', command: 'hgetall', keyName: 'e2e-hash' },
    rows: /srv0 srv1 srv2 10 20 30/, // one row, a column per hash field
  },
  {
    uid: 'sqlite',
    type: 'frser-sqlite-datasource',
    jsonData: { path: '/var/lib/grafana/e2e.db', pathPrefix: 'file:' },
    table: { queryText: 'SELECT host, value FROM cpu', rawQueryText: 'SELECT host, value FROM cpu', queryType: 'table', timeColumns: ['time', 'ts'] },
  },
];

const ROW = 12;
const PER_DASHBOARD = 9;
const dashboard = (uid, title, list, columns = 1) => ({
  overwrite: true,
  dashboard: {
    uid,
    title,
    schemaVersion: 41,
    time: { from: 'now-1h', to: 'now' },
    templating: { list: [{ type: 'custom', name: 'srv', query: 'opt-a,opt-b,opt-c', current: { text: 'opt-a', value: 'opt-a' } }] },
    panels: list.map((p, i) => {
      const w = 24 / columns;
      return { id: i + 1, gridPos: { x: (i % columns) * w, y: Math.floor(i / columns) * ROW, w, h: ROW }, ...p };
    }),
  },
});
const PLUGIN_ERRORS =
  /(Panel plugin not found|Error loading plugin|Error loading panel|Failed to load plugin|Unable to load plugin|Plugin unavailable|Plugin failed|An unexpected error happened|Something went wrong|Angular plugin)[^\n]*/gi;
// What these show at first comes from the internet, so here they start with an error or without a background.
const NEEDS_INTERNET = ['Flow', 'Geomap', 'News'];

(async () => {
  const browser = await chromium.launch(launchOptions);
  const ctx = await browser.newContext({ viewport: { width: 1600, height: 1500 } });
  await ctx.addInitScript(() => {
    window.__csp = [];
    document.addEventListener('securitypolicyviolation', (e) => window.__csp.push(`${e.effectiveDirective} ${e.blockedURI}`));
  });
  const admin = await request.newContext({ extraHTTPHeaders: { Authorization: `Basic ${btoa('admin:admin')}` } });
  const api = async (method, path, data) => {
    const r = await admin.fetch(base + path, { method, data, timeout: 90000 });
    return r.json().catch(() => ({ status: r.status() }));
  };

  console.log('== datasource backends, through the API');
  for (const { uid, type, url, user, jsonData, secureJsonData, table, series, points } of sources) {
    await api('POST', '/api/datasources', { uid, name: uid, type, access: 'proxy', url, user, jsonData, secureJsonData });
    const health = await api('GET', `/api/datasources/uid/${uid}/health`);
    check(`${uid}: health`, health.status === 'OK', health.message);
    const query = async (q) => {
      const queries = [{ refId: 'A', datasource: { type, uid }, intervalMs: 60000, maxDataPoints: 100, ...q }];
      // The rows cover the hour before the servers started: two hours still hold them all on a slow run.
      const r = await api('POST', '/api/ds/query', { from: 'now-2h', to: 'now', queries });
      return { frames: r.results?.A?.frames ?? [], error: r.results?.A?.error ?? r.message ?? '' };
    };
    const t = await query(table);
    const cells = t.frames
      .flatMap((f) => [...f.schema.fields.flatMap((x) => [x.name, ...Object.values(x.labels ?? {})]), ...f.data.values.flat()])
      .map(String);
    const missing = ['srv0', 'srv1', 'srv2', '10', '20', '30'].filter((v) => !cells.includes(v));
    check(`${uid}: query returns the three rows`, missing.length === 0, t.error || (missing.length ? `missing ${missing} in ${cells.slice(0, 20)}` : ''));
    if (series) {
      const s = await query(series);
      const n = s.frames.reduce((sum, f) => sum + (f.data.values[0]?.length ?? 0), 0);
      check(`${uid}: time series query`, n >= points, s.error || `points=${n}`);
    }
  }

  // Four browser tabs share the work. Each notes on which page it is, for the messages of the last checks.
  const pageErrors = [];
  const csp = [];
  const pluginErrors = [];
  const newTab = async () => {
    const page = await ctx.newPage();
    const outside = watchOutside(page);
    let where = '';
    page.on('pageerror', (e) => pageErrors.push(`${where}: ${oneLine(e.message).slice(0, 160)}`));
    const panel = (title) => page.locator(`[data-testid="data-testid Panel header ${title}"]`).first();
    return {
      page,
      outside,
      panel,
      open: async (name, path) => {
        where = name;
        await page.goto(site(base) + path, { waitUntil: 'load', timeout: 90000 }).catch((e) => pageErrors.push(`${name}: navigation ${e.message}`));
      },
      leave: async () => {
        const body = await page.evaluate(() => document.body.innerText).catch(() => '');
        pluginErrors.push(...(body.match(PLUGIN_ERRORS) ?? []).map((m) => `${where}: ${m}`));
        csp.push(...(await page.evaluate(() => window.__csp.splice(0)).catch(() => [])).map((v) => `${where}: ${v}`));
        await page.waitForTimeout(1500); // chart animations
        await page.screenshot({ path: `${outDir}/${where}.png` }).catch(() => {});
      },
      body: () => page.locator('body').innerText({ timeout: 1000 }),
      main: () => page.locator('main').first().innerText({ timeout: 1000 }),
      // Grafana draws a panel only once it is in view.
      panelShows: async (title, re) => {
        await panel(title).scrollIntoViewIfNeeded({ timeout: 60000 }).catch(() => {});
        return until(() => seen(panel(title)), (v) => re.test(v));
      },
    };
  };
  const first = await newTab();
  await signIn(first.page, base, 'admin', 'admin');
  check('Grafana is opened the way users do, without HTTPS', !(await first.page.evaluate(() => window.isSecureContext)), first.page.url());
  const tabs = [first, await newTab(), await newTab(), await newTab()];
  const share = async (list, visit) => {
    const queue = [...list.entries()];
    await Promise.all(
      tabs.map(async (tab) => {
        for (let next; (next = queue.shift()); ) {
          await visit(tab, next[1], next[0]);
          await tab.leave();
        }
      })
    );
  };

  console.log('== datasources on a dashboard');
  const dsPanels = sources.map((s) => {
    const datasource = { type: s.type, uid: s.uid };
    return { title: s.uid, type: 'table', datasource, targets: [{ refId: 'A', datasource, ...s.table }] };
  });
  await api('POST', '/api/dashboards/db', dashboard('e2e-ds', 'Datasources', dsPanels, 3));
  await share(['dashboard-datasources'], async ({ open, panelShows }, name) => {
    await open(name, '/d/e2e-ds');
    for (const { uid, rows = ROWS } of sources) {
      const r = await panelShows(uid, rows);
      check(`${uid}: table panel shows the rows`, r.ok, r.value);
    }
  });

  console.log('== panel plugins on dashboards');
  const boards = [];
  for (let i = 0; i < panels.length; i += PER_DASHBOARD) {
    boards.push(panels.slice(i, i + PER_DASHBOARD));
  }
  const settings = ({ shows, option, ...p }) => ({ title: p.type, ...p });
  for (const [i, list] of boards.entries()) {
    await api('POST', '/api/dashboards/db', dashboard(`e2e-panels-${i}`, `Panels ${i + 1}`, list.map(settings), 3));
  }
  await share(boards, async ({ open, panelShows }, list, i) => {
    await open(`dashboard-panels-${i + 1}`, `/d/e2e-panels-${i}`);
    for (const { type, shows } of list) {
      const r = await panelShows(type, shows);
      check(`${type}: shows its data`, r.ok, r.value);
    }
  });

  console.log('== panel plugins in the editor');
  // One dashboard per panel plugin: opening a dashboard loads the plugins of all its panels.
  for (const [i, p] of panels.entries()) {
    await api('POST', '/api/dashboards/db', dashboard(`e2e-panel-${i}`, p.type, [settings(p)]));
  }
  await share(panels, async ({ open, body }, { type, option }, i) => {
    await open(`edit-${type}`, `/d/e2e-panel-${i}?editPanel=1`);
    const r = await until(body, (v) => v.toLowerCase().includes(option.toLowerCase()));
    check(`${type}: editor lists its options`, r.ok, `"${option}"`);
  });

  // A panel can fail only when it replaces another one, which opening a dashboard does not show.
  console.log('== every visualization, picked in the editor of a time series panel');
  const { uid, type, series } = sources.find((s) => s.uid === 'postgresql');
  const datasource = { type, uid };
  const graph = { title: 'graph', type: 'timeseries', datasource, targets: [{ refId: 'A', datasource, ...series }] };
  await api('POST', '/api/dashboards/db', dashboard('e2e-pick', 'Pick', [graph]));
  const names = await first.page.evaluate(() =>
    Object.values(window.grafanaBootData.settings.panels)
      .filter((p) => !p.hideFromList && p.state !== 'deprecated')
      .map((p) => p.name)
  );
  await share(names, async ({ page, open, panel }, name) => {
    await open(`pick-${name}`, '/d/e2e-pick?editPanel=1');
    const part = (id) => page.locator(`[data-testid="data-testid ${id}"]`);
    await part('toggle-viz-picker').click({ timeout: 60000 }).catch(() => {});
    await page.getByRole('tab', { name: 'All visualizations' }).click({ timeout: 10000 }).catch(() => {});
    await part(`Plugin visualization item ${name}`).click({ timeout: 10000 }).catch(() => {});
    const picked = await until(() => part('Panel editor OptionsPane header').textContent({ timeout: 1000 }), (v) => v === name, 15000);
    await page.waitForTimeout(2000);
    const shown = await seen(panel('graph')).catch(() => 'no panel');
    const failed = !NEEDS_INTERNET.includes(name) && /\berror|cannot read|no panel/i.test(shown);
    check(`${name}: can be picked`, picked.ok && !failed, picked.ok ? shown : `still ${picked.value}`);
  });

  console.log('== datasource query editors and settings pages');
  await share(sources, async ({ page, open, panelShows }, { uid, rows = ROWS }, i) => {
    await open(`query-${uid}`, `/d/e2e-ds?editPanel=${i + 1}`);
    const row = page.locator('[data-testid="data-testid Query editor row"]').first();
    const q = await until(async () => oneLine(await row.innerText({ timeout: 1000 })), (v) => v.length > 20 && !v.includes('Loading editor'));
    const shown = await panelShows(uid, rows);
    check(`${uid}: query editor opens and runs the query`, q.ok && shown.ok, q.value);
  });
  await share(sources, async ({ page, open, body }, { uid }) => {
    await open(`settings-${uid}`, `/connections/datasources/edit/${uid}`);
    const button = page.locator('[data-testid="data-testid Data source settings page Save and Test button"]');
    await button.click({ timeout: 60000 }).catch(() => {});
    // The page links to dashboards and Explore only after a successful test.
    const r = await until(body, (v) => /start to visualize data by/.test(v), 45000);
    const line = String(r.value ?? '').split('\n').findIndex((l) => /start to visualize data by/.test(l));
    check(`${uid}: Save & test on the settings page`, r.ok, r.ok ? String(r.value).split('\n').slice(0, line).filter(Boolean).pop() : 'no success message');
  });

  console.log('== SQL query builder');
  await share(sources.filter(({ table: { rawSql } }) => rawSql), async ({ page, open, main }, { uid, type }) => {
    const select = (id) => page.locator(`[data-testid="data-testid ${id}"]`).first();
    const options = () => page.getByRole('option').allInnerTexts();
    // A list clicked while it is still loading closes when the answer arrives, so click again as a user would.
    const list = (id, names) =>
      until(
        async () => {
          if (!(await options()).length) {
            await select(id).click({ timeout: 20000 });
            await page.waitForTimeout(1000);
          }
          return options();
        },
        (v) => names.every((name) => v.includes(name))
      );
    const pick = (name) => page.getByRole('option', { name, exact: true }).click({ timeout: 5000 }).catch(() => {});
    const queries = [{ refId: 'A', datasource: { type, uid }, editorMode: 'builder', format: 'table' }];
    const panes = { a: { datasource: uid, queries, range: { from: 'now-1h', to: 'now' } } };
    await open(`builder-${uid}`, `/explore?schemaVersion=1&orgId=1&panes=${encodeURIComponent(JSON.stringify(panes))}`);
    const tables = await list('header-table-selector', ['cpu']);
    await pick('cpu');
    const columns = await list('select-column', ['host', 'ts', 'value']);
    check(`${uid}: query builder lists tables and columns`, tables.ok && columns.ok, `tables=${tables.value} columns=${columns.value}`);
    await pick('host');
    await page.getByRole('button', { name: 'Run query' }).first().click({ timeout: 5000 }).catch(() => {});
    const rows = await until(async () => oneLine(await main()), (v) => /srv0 .*srv1 .*srv2/.test(v), 20000);
    check(`${uid}: a query made with the builder returns rows`, rows.ok, rows.ok ? '' : rows.value?.slice(-200));
  });

  console.log('== apps');
  const METRIC = /\b(go|process|prometheus|net|scrape)_[a-z_]{4,}/g;
  const LOGS = '/a/grafana-lokiexplore-app/explore';
  const RANGE = 'var-ds=loki&from=now-2h&to=now';
  const apps = [
    async ({ open, body }) => {
      await open('app-metrics-drilldown', '/a/grafana-metricsdrilldown-app/drilldown?var-ds=prometheus&from=now-15m&to=now');
      const r = await until(body, (v) => v.match(METRIC), 90000);
      check('grafana-metricsdrilldown-app: lists metrics from Prometheus', r.ok, (r.value?.match(METRIC) ?? []).slice(0, 4).join(', '));
    },
    async ({ open, body }) => {
      await open('app-logs-drilldown', `${LOGS}?${RANGE}`);
      const r = await until(body, (v) => /\be2e\b/.test(v) && /cpu of srv1/.test(v), 90000);
      check('grafana-lokiexplore-app: lists services from Loki with their logs', r.ok, r.ok ? '' : r.value?.slice(-250));
    },
    async ({ open, body }) => {
      await open('app-logs-service', `${LOGS}/service/e2e/logs?${RANGE}&var-filters=${encodeURIComponent('service_name|=|e2e')}`);
      const r = await until(body, (v) => /cpu of srv0/.test(v) && /cpu of srv2/.test(v), 90000);
      check('grafana-lokiexplore-app: shows the logs of a service', r.ok, r.ok ? '' : r.value?.slice(-250));
    },
    async ({ page, open, main }) => {
      await open('app-advisor', '/a/grafana-advisor-app');
      await page.getByRole('button', { name: 'Generate report' }).click({ timeout: 90000 }).catch(() => {});
      const r = await until(main, (v) => /last checked:\s*20/i.test(v) && !/report in progress/i.test(v), 120000);
      const reports = (await api('GET', '/apis/advisor.grafana.app/v0alpha1/namespaces/default/checks')).items ?? [];
      const status = reports.map(({ metadata: m }) => `${m.labels['advisor.grafana.app/type']}=${m.annotations?.['advisor.grafana.app/status'] ?? 'unfinished'}`);
      check('grafana-advisor-app: finishes its report', r.ok && status.length === 5 && status.every((v) => v.endsWith('=processed')), status.join(' '));
    },
  ];
  await share(apps, (tab, app) => app(tab));

  // Plugins share Grafana's i18next instance: one that sets it up for itself changes the language of every
  // page opened after it, until a reload.
  console.log("== Grafana's own pages stay Korean after each plugin");
  await api('PATCH', '/api/user/preferences', { language: 'ko-KR' });
  const korean = async ({ main }) => ((await main()).match(/[가-힣]/g) ?? []).length;
  await first.open('korean', '/dashboards');
  await until(first.main, (v) => v.includes('Datasources'));
  await first.page.waitForTimeout(2000);
  const expected = await korean(first);
  check('Korean UI', expected > 30, `${expected} Korean letters on the dashboards page`);
  const header = ({ page }) => page.locator('[data-testid^="data-testid Panel header"]').first().innerText({ timeout: 1000 });
  const visits = [
    ...panels.map(({ type }, i) => [type, `/d/e2e-panel-${i}?editPanel=1`, header]),
    ...sources.map(({ uid }, i) => [uid, `/d/e2e-ds?editPanel=${i + 1}`, header]),
    ['grafana-metricsdrilldown-app', '/a/grafana-metricsdrilldown-app/drilldown?var-ds=prometheus', ({ main }) => main()],
    ['grafana-lokiexplore-app', `${LOGS}?${RANGE}`, ({ main }) => main()],
    ['grafana-advisor-app', '/a/grafana-advisor-app', ({ main }) => main()],
  ];
  await share(visits, async (tab, [name, path, loaded]) => {
    const { page, open } = tab;
    await open(`korean-${name}`, path);
    await until(() => loaded(tab), (v) => v.trim().length > 0);
    await page.waitForTimeout(2000);
    // The menu link changes page without a reload, which would restore the language. Editors that fill in
    // defaults count as changed, so Grafana may ask before leaving.
    await page.locator('nav a[href="/dashboards"]').first().click({ timeout: 10000 }).catch(() => {});
    await page.getByRole('dialog').getByRole('button', { name: /^(Discard|삭제)$/ }).click({ timeout: 3000 }).catch(() => {});
    const r = await until(async () => ({ at: new URL(page.url()).pathname, letters: await korean(tab) }), (v) => v.at === '/dashboards' && v.letters >= expected, 15000);
    check(`${name}: Grafana stays Korean`, r.ok, `${r.value?.letters}/${expected} Korean letters on ${r.value?.at}`);
  });
  await api('PATCH', '/api/user/preferences', { language: '' });

  const outside = tabs.flatMap((tab) => tab.outside);
  check('no plugin error message on any page', pluginErrors.length === 0, pluginErrors.join(' | '));
  const blocked = csp.filter((v) => !NEEDS_INTERNET.some((name) => v.startsWith(`pick-${name}: `)));
  check('nothing blocked by the CSP', blocked.length === 0, [...new Set(blocked)].join(' | '));
  check('no request to another host', outside.length === 0, [...new Set(outside)].join(' | '));
  check('no uncaught JavaScript error', pageErrors.length === 0, [...new Set(pageErrors)].join(' | '));
  await browser.close();
  console.log(`DONE  pass=${totals.passed} fail=${totals.failed}`);
})().catch((e) => {
  console.log(`FAIL  browser run  ${oneLine(e.stack).slice(0, 400)}`);
  process.exit(1);
});
