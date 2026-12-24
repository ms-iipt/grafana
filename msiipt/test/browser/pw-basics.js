// Checks everyday features of Grafana itself that depend on how the image is built and set up, and that
// Grafana's own suites (e2e-official.sh) do not cover: roles and folder permissions, expressions, alert
// notifications that really arrive, and snapshots and downloads under the image's Content Security Policy.
// e2e-basics.sh starts Grafana and the receiver for webhooks and mail.
// Prints one "PASS|FAIL  name  detail" line per check.
// Usage: node pw-basics.js <playwright-core dir> <base url> <receiver url> <screenshot dir>   (PW_EXE = browser binary)
const fs = require('fs');
const [pwPath, base, receiver, outDir] = process.argv.slice(2);
const { chromium, request } = require(pwPath);
const { totals, oneLine, check, until, site, launchOptions, signIn, watchOutside } = require('./util');

const TESTDATA = { type: 'grafana-testdata-datasource', uid: 'testdata' };
const EXPR = { type: '__expr__', uid: '__expr__' };
const CSV = 'host,value\nsrv0,10\nsrv1,20\nsrv2,30';
const table = (title, csvContent = CSV) => ({
  id: 1,
  type: 'table',
  title,
  datasource: TESTDATA,
  gridPos: { x: 0, y: 0, w: 24, h: 9 },
  targets: [{ refId: 'A', datasource: TESTDATA, scenarioId: 'csv_content', csvContent }],
});
const dashboard = (uid, title, folderUid, panel = table('서버 목록')) => ({
  folderUid,
  overwrite: true,
  dashboard: { uid, title, schemaVersion: 41, time: { from: 'now-1h', to: 'now' }, panels: [panel] },
});

// One session per account, or per token.
const session = async (options) => {
  const ctx = await request.newContext({ baseURL: base, ...options });
  const call = async (method, path, data, headers) => {
    const r = await ctx.fetch(path, { method, data, headers, timeout: 60000 });
    return { status: r.status(), body: await r.json().catch(() => null) };
  };
  return { ctx, call };
};
const login = async (user, password) => {
  const s = await session();
  s.login = (await s.call('POST', '/login', { user, password })).status;
  return s;
};

async function accounts(admin) {
  console.log('== accounts and permissions');
  check('wrong password is refused', (await login('admin', 'wrong')).login === 401);
  for (const [name, role] of [['viewer', 'Viewer'], ['editor', 'Editor']]) {
    const { body } = await admin.call('POST', '/api/admin/users', { login: name, name, password: `${name}-pass` });
    await admin.call('PATCH', `/api/org/users/${body.id}`, { role });
  }
  const viewer = await login('viewer', 'viewer-pass');
  const editor = await login('editor', 'editor-pass');
  check('new users can log in', viewer.login === 200 && editor.login === 200, `${viewer.login} ${editor.login}`);

  await admin.call('POST', '/api/folders', { uid: 'open', title: '공용' });
  await admin.call('POST', '/api/folders', { uid: 'closed', title: '관리자 전용' });
  await admin.call('POST', '/api/folders/closed/permissions', { items: [] });
  await admin.call('POST', '/api/dashboards/db', dashboard('basic', '기본 대시보드', 'open'));
  await admin.call('POST', '/api/dashboards/db', dashboard('secret', '비공개 대시보드', 'closed'));

  const { body: account } = await admin.call('POST', '/api/serviceaccounts', { name: 'reader', role: 'Viewer' });
  const { body: token } = await admin.call('POST', `/api/serviceaccounts/${account.id}/tokens`, { name: 'reader' });
  const robot = await session({ extraHTTPHeaders: { Authorization: `Bearer ${token.key}` } });

  for (const [name, who, canSave] of [['viewer', viewer, false], ['editor', editor, true], ['viewer token', robot, false]]) {
    // Grafana caches the permissions of a role for a minute, so accounts already in use see a new folder after that.
    const { value: read } = await until(async () => (await who.call('GET', '/api/dashboards/uid/basic')).status, (s) => s === 200, 90000);
    const save = (await who.call('POST', '/api/dashboards/db', dashboard('basic', `${name} 수정`, 'open', table('수정됨')))).status;
    const secret = (await who.call('GET', '/api/dashboards/uid/secret')).status;
    const ok = read === 200 && save === (canSave ? 200 : 403) && secret === 403;
    check(`${name}: reads, ${canSave ? 'saves' : 'cannot save'}, is kept out of the closed folder`, ok, `read=${read} save=${save} closed=${secret}`);
  }

  const { body: history } = await admin.call('GET', '/api/dashboards/uid/basic/versions');
  const versions = (history.versions ?? history).map((v) => v.version);
  await admin.call('POST', '/api/dashboards/uid/basic/restore', { version: Math.min(...versions) });
  const { body: restored } = await admin.call('GET', '/api/dashboards/uid/basic');
  check('an earlier dashboard version can be restored', versions.length > 1 && restored.dashboard.title === '기본 대시보드', `versions=${versions} title=${restored.dashboard.title}`);
}

async function expressions(admin) {
  console.log('== expressions');
  const { body } = await admin.call('POST', '/api/ds/query', {
    from: 'now-1h',
    to: 'now',
    queries: [
      { refId: 'A', datasource: TESTDATA, scenarioId: 'csv_metric_values', stringInput: '10,20,30' },
      { refId: 'T', datasource: TESTDATA, scenarioId: 'csv_content', csvContent: CSV },
      { refId: 'mean', datasource: EXPR, type: 'reduce', expression: 'A', reducer: 'mean' },
      { refId: 'math', datasource: EXPR, type: 'math', expression: '$mean * 2 + 1' },
      { refId: 'threshold', datasource: EXPR, type: 'threshold', expression: 'math', conditions: [{ evaluator: { type: 'gt', params: [40] } }] },
      { refId: 'sql', datasource: EXPR, type: 'sql', expression: 'SELECT host, value * 2 AS doubled FROM T WHERE value > 10 ORDER BY host' },
    ],
  });
  const expected = { mean: [[20]], math: [[41]], threshold: [[1]], sql: [['srv1', 'srv2'], [40, 60]] };
  for (const [refId, values] of Object.entries(expected)) {
    const r = body.results?.[refId];
    const got = JSON.stringify(r?.frames?.[0]?.data.values);
    check(`${refId} expression`, got === JSON.stringify(values), r?.error ?? got);
  }
}

// Alerts fire for 30 seconds and stop for 30, so that both kinds of notification are sent.
async function alerting(admin) {
  console.log('== alert notifications');
  const provision = async (method, path, data) => {
    const r = await admin.call(method, `/api/v1/provisioning/${path}`, data, { 'X-Disable-Provenance': 'true' });
    if (r.status >= 300) {
      check(`set up ${path}`, false, `HTTP ${r.status} ${JSON.stringify(r.body)}`);
    }
  };
  const text = { title: '{{ template "ko.title" . }}', message: '{{ template "ko.message" . }}' };
  const webhook = (path) => ({ name: path, type: 'webhook', settings: { url: `http://gfb-recv:8080/${path}`, ...text } });
  await provision('PUT', 'templates/ko', {
    template:
      '{{ define "ko.title" }}[{{ if eq .Status "firing" }}발생{{ else }}해소{{ end }}] {{ .CommonLabels.alertname }}{{ end }}' +
      '{{ define "ko.message" }}{{ range .Alerts }}{{ .Annotations.summary }} ({{ (.StartsAt | tz "Asia/Seoul").Format "2006-01-02 15:04 MST" }}){{ end }}{{ end }}',
  });
  for (const point of [webhook('all'), webhook('seoul'), webhook('utc')]) {
    await provision('POST', 'contact-points', point);
  }
  await provision('POST', 'contact-points', {
    name: 'mail',
    type: 'email',
    settings: { addresses: 'ops@example.com', subject: text.title, message: text.message },
  });
  // The same clock times in two time zones: in Seoul they include the present, in UTC they are nine hours off.
  const seoul = (hours) => new Date(Date.now() + hours * 3600e3).toLocaleTimeString('en-GB', { timeZone: 'Asia/Seoul', hour: '2-digit', minute: '2-digit' });
  const [from, till] = [seoul(-1), seoul(2)];
  const times = from < till ? [{ start_time: from, end_time: till }] : [{ start_time: from, end_time: '24:00' }, { start_time: '00:00', end_time: till }];
  await provision('POST', 'mute-timings', { name: 'now-in-seoul', time_intervals: [{ times, location: 'Asia/Seoul' }] });
  await provision('POST', 'mute-timings', { name: 'same-times-in-utc', time_intervals: [{ times, location: 'UTC' }] });
  const route = (receiver, mute) => ({ receiver, object_matchers: [['to', '=', receiver]], mute_time_intervals: mute });
  await provision('PUT', 'policies', {
    receiver: 'all',
    group_by: ['alertname'],
    group_wait: '1s',
    group_interval: '10s',
    repeat_interval: '1h',
    routes: [route('mail'), route('seoul', ['now-in-seoul']), route('utc', ['same-times-in-utc'])],
  });
  const expr = (model) => ({ refId: model.refId, datasourceUid: '__expr__', relativeTimeRange: { from: 0, to: 0 }, model });
  const data = [
    {
      refId: 'A',
      datasourceUid: 'testdata',
      relativeTimeRange: { from: 60, to: 0 },
      model: { refId: 'A', scenarioId: 'predictable_pulse', pulseWave: { timeStep: 10, onCount: 3, offCount: 3, onValue: 95, offValue: 5 } },
    },
    expr({ refId: 'B', type: 'reduce', expression: 'A', reducer: 'last' }),
    expr({ refId: 'C', type: 'threshold', expression: 'B', conditions: [{ evaluator: { type: 'gt', params: [80] } }] }),
  ];
  await provision('PUT', 'folder/open/rule-groups/basic', {
    title: 'basic',
    folderUid: 'open',
    interval: 10,
    rules: ['all', 'mail', 'seoul', 'utc'].map((to) => ({
      uid: `rule-${to}`,
      title: `CPU 사용률 경고 (${to})`,
      ruleGroup: 'basic',
      folderUID: 'open',
      orgID: 1,
      for: '0s',
      condition: 'C',
      noDataState: 'OK',
      execErrState: 'Error',
      labels: { to },
      annotations: { summary: '웹 서버 CPU 80% 초과' },
      data,
    })),
  });

  const received = async () => (await fetch(receiver)).json();
  const hooks = (r, path, status) => r.hooks.filter((h) => h.path === `/${path}` && (!status || h.body.status === status));
  const done = (r) => hooks(r, 'all', 'firing').length && hooks(r, 'all', 'resolved').length && hooks(r, 'utc').length && r.mails.length > 1;
  const { value: got } = await until(received, done, 180000);
  const today = new Date().toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' });
  const wanted = `웹 서버 CPU 80% 초과 (${today}`;
  const [firing] = hooks(got, 'all', 'firing');
  const [resolved] = hooks(got, 'all', 'resolved');
  check('webhook: alert arrives', firing?.body.title === '[발생] CPU 사용률 경고 (all)', firing?.body.title);
  check('webhook: message uses the template and Seoul time', firing?.body.message.includes(wanted) && firing.body.message.includes('KST'), firing?.body.message);
  check('webhook: the end of the alert arrives', resolved?.body.title === '[해소] CPU 사용률 경고 (all)', resolved?.body.title);

  // Subject: =?UTF-8?q?...?= words. Body: quoted-printable.
  const bytes = (s, escape) => Buffer.from(s.replace(escape, (_, hex) => String.fromCharCode(parseInt(hex, 16))), 'latin1').toString();
  const mails = got.mails.map(({ to, raw }) => ({
    to: to.join(),
    subject: bytes((raw.match(/^Subject: (.*(?:\n[ \t].*)*)/m)?.[1] ?? '').replace(/\?=\s+=\?UTF-8\?q\?/gi, '').replace(/=\?UTF-8\?q\?|\?=/gi, '').replace(/_/g, ' '), /=([0-9A-F]{2})/g),
    body: bytes(raw.replace(/=\n/g, ''), /=([0-9A-F]{2})/g),
  }));
  const mail = mails.find((m) => m.subject.startsWith('[발생]'));
  check('mail: alert arrives', mail?.to === 'ops@example.com' && mail.subject === '[발생] CPU 사용률 경고 (mail)', `${mail?.to} ${mail?.subject ?? mails.map((m) => m.subject)}`);
  check('mail: body has the message', mail?.body.includes(wanted), mail?.body.match(/웹 서버[^<\n]*/)?.[0]);

  check('mute timing in Asia/Seoul holds notifications back', hooks(got, 'seoul').length === 0, `${times.map((t) => `${t.start_time}-${t.end_time}`)}: ${hooks(got, 'seoul').length} arrived`);
  check('the same times in UTC do not', hooks(got, 'utc').length > 0, `${hooks(got, 'utc').length} arrived`);

  const { body: log } = await admin.call('GET', '/api/v1/rules/history?ruleUID=rule-all&limit=100');
  const column = (name) => log?.data?.values?.[log.schema.fields.findIndex((f) => f.name === name)] ?? [];
  const states = column('prev').map((prev, i) => `${prev}>${column('next')[i]}`);
  check('state history is kept', states.some((s) => s.endsWith('>Alerting')) && states.some((s) => s.startsWith('Alerting>')), states.join(' ') || JSON.stringify(log));
}

async function pages() {
  console.log('== in the browser');
  const browser = await chromium.launch(launchOptions);
  const problems = [];
  const outside = [];
  const visit = async () => {
    const ctx = await browser.newContext({ viewport: { width: 1400, height: 900 }, acceptDownloads: true });
    await ctx.addInitScript(() => document.addEventListener('securitypolicyviolation', (e) => console.log(`CSP ${e.effectiveDirective} ${e.blockedURI}`)));
    const page = await ctx.newPage();
    page.on('console', (m) => m.text().startsWith('CSP ') && problems.push(m.text()));
    page.on('pageerror', (e) => problems.push(oneLine(e.message)));
    outside.push(watchOutside(page));
    return page;
  };
  const body = (page) => until(async () => oneLine(await page.locator('body').innerText({ timeout: 1000 })), (v) => /srv0 10 srv1 20 srv2 30/.test(v));
  const shot = (page, name) => page.screenshot({ path: `${outDir}/${name}.png` });

  const viewer = await visit();
  await viewer.goto(`${site(base)}/login`);
  await viewer.locator('input[name="user"]').fill('viewer');
  await viewer.locator('input[name="password"]').fill('viewer-pass');
  await viewer.locator('button[type="submit"]').click();
  await viewer.waitForURL((u) => u.pathname !== '/login', { timeout: 60000 }).catch(() => {});
  await viewer.goto(`${site(base)}/d/basic`);
  const seen = await body(viewer);
  check('a viewer logs in and sees the dashboard', seen.ok, seen.value);
  await shot(viewer, 'viewer');

  const page = await visit();
  await signIn(page, base, 'admin', 'admin');
  await page.goto(`${site(base)}/d/basic`);
  await body(page);
  const menuItem = (name) => page.getByTestId(`data-testid Panel menu item ${name}`);
  await page.getByTestId('data-testid Panel menu 서버 목록').click({ force: true, timeout: 30000 }).catch(() => {});
  await menuItem('Inspect').hover({ timeout: 10000 }).catch(() => {});
  await menuItem('Data').click({ timeout: 10000 }).catch(() => {});
  const button = page.getByRole('button', { name: 'Download CSV' });
  await button.waitFor({ timeout: 60000 }).catch(() => {});
  const [download] = await Promise.all([page.waitForEvent('download', { timeout: 30000 }).catch(() => null), button.click({ timeout: 5000 }).catch(() => {})]);
  const file = download ? fs.readFileSync(await download.path(), 'utf8') : '';
  check('panel data downloads as CSV', /srv0"?,"?10[\s\S]*srv2"?,"?30/.test(file), `${download?.suggestedFilename()}: ${file}`);
  await shot(page, 'download');

  await page.goto(`${site(base)}/d/basic?shareView=snapshot`);
  const publish = page.locator('[data-testid="data-testid share snapshot publish button"]');
  const [created] = await Promise.all([
    page.waitForResponse((r) => r.request().method() === 'POST' && /snapshots/.test(r.url()), { timeout: 60000 }).catch(() => null),
    publish.click({ timeout: 60000 }).catch(() => {}),
  ]);
  const key = (await created?.json().catch(() => null))?.key;
  await shot(page, 'snapshot-create');
  const stranger = await visit();
  await stranger.goto(`${site(base)}/dashboard/snapshot/${key}`);
  const opened = await body(stranger);
  check('a snapshot opens without logging in', !!key && opened.ok, opened.value);
  await shot(stranger, 'snapshot');
  await stranger.goto(`${site(base)}/d/basic`);
  await stranger.waitForURL('**/login', { timeout: 60000 }).catch(() => {});
  check('the dashboard itself does not', new URL(stranger.url()).pathname === '/login', stranger.url());

  check('no JavaScript error, nothing blocked by the CSP', problems.length === 0, [...new Set(problems)].join(' | '));
  check('no request to another host', outside.flat().length === 0, [...new Set(outside.flat())].join(' | '));
  await browser.close();
}

(async () => {
  const admin = await login('admin', 'admin');
  if (admin.login !== 200) {
    throw new Error(`login HTTP ${admin.login}`);
  }
  await admin.call('POST', '/api/datasources', { name: 'testdata', access: 'proxy', isDefault: true, ...TESTDATA });
  await accounts(admin);
  await expressions(admin);
  await alerting(admin);
  await pages();
  console.log(`DONE  pass=${totals.passed} fail=${totals.failed}`);
})().catch((e) => {
  console.log(`FAIL  basics run  ${oneLine(e.stack).slice(0, 400)}`);
  process.exit(1);
});
