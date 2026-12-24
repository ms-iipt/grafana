// A test panel for every bundled panel plugin, filled from the PostgreSQL server that e2e-plugins.sh starts.
// shows: what the panel must display, as util.js's seen() reads it. option: an option of the plugin's own that its
// editor must list.
const PG = { type: 'grafana-postgresql-datasource', uid: 'postgresql' };
const pg = (format, rawSql) => ({ datasource: PG, targets: [{ refId: 'A', datasource: PG, rawQuery: true, editorMode: 'code', format, rawSql }] });
const SQL_TABLE = 'SELECT host, AVG(value) AS value FROM cpu GROUP BY host ORDER BY host';
const hosts = pg('table', SQL_TABLE);
const srv1 = pg('time_series', "SELECT $__time(ts), value AS srv1 FROM cpu WHERE host = 'srv1' AND $__timeFilter(ts) ORDER BY 1");
const ROWS = /srv0 10 .*srv1 20 .*srv2 30/;

const text = (fixed, field = '') => ({ mode: field ? 'field' : 'fixed', fixed, field });
const canvasText = (name, type, top, t) => ({
  name,
  type,
  config: { align: 'center', valign: 'middle', size: 20, color: { fixed: 'text' }, text: t },
  constraint: { horizontal: 'left', vertical: 'top' },
  placement: { top, left: 10, width: 220, height: 40, rotation: 0 },
});

const panels = [
  {
    ...srv1,
    type: 'vonage-status-panel',
    options: { clusterName: 'cluster-ok' },
    fieldConfig: {
      defaults: {
        displayName: 'srv1-status',
        custom: {
          aggregation: 'last',
          displayAliasType: 'Always',
          displayType: 'Regular',
          displayValueWithAlias: 'When Alias Displayed',
          fontFormat: 'Regular',
          thresholds: { valueHandler: 'Number Threshold', warn: 70, crit: 90 },
          valueDisplayRegex: '',
        },
      },
      overrides: [],
    },
    shows: /cluster-ok.*srv1-status - 20/,
    option: 'Cluster Name',
  },
  {
    ...hosts,
    type: 'marcusolsson-dynamictext-panel',
    options: { content: '<b>{{host}}={{value}}</b>', renderMode: 'everyRow' },
    shows: /srv0=10.*srv1=20.*srv2=30/,
    option: 'Render template',
  },
  {
    ...hosts,
    type: 'volkovlabs-echarts-panel',
    options: {
      renderer: 'svg',
      editorMode: 'code',
      getOption:
        "const [host, value] = context.panel.data.series[0].fields;\nreturn { title: { text: 'echarts-ok' }, xAxis: { type: 'category', data: [...host.values] }, yAxis: { type: 'value' }, series: [{ type: 'bar', data: [...value.values], label: { show: true } }] };",
    },
    shows: /echarts-ok.*srv1|srv1.*echarts-ok/,
    option: 'Renderer',
  },
  { type: 'volkovlabs-variable-panel', options: { variable: 'srv', displayMode: 'table' }, shows: /opt-a.*opt-b.*opt-c/, option: 'Display mode' },
  {
    ...srv1,
    type: 'andrewbmchugh-flow-panel',
    options: {
      svg: '<svg xmlns="http://www.w3.org/2000/svg" width="200px" height="60px" viewBox="0 0 200 60"><text x="10" y="35" fill="#eee">flow-ok</text><g id="cell-srv1"><rect x="90" y="10" width="100" height="40" fill="#456"/><text x="125" y="35" fill="#eee">no-data</text></g></svg>',
      panelConfig: '---\ncellIdPreamble: "cell-"\ncells:\n  srv1:\n    dataRef: "srv1"\n    label:\n      separator: "replace"\n      units: "none"\n',
      siteConfig: '',
      testDataEnabled: false,
    },
    shows: /flow-ok\s*20/,
    option: 'Site Config',
  },
  { type: 'grafana-clock-panel', options: {}, shows: /\d{1,2}:\d{2}:\d{2}/, option: 'Font monospace' },
  {
    ...hosts,
    type: 'marcusolsson-treemap-panel',
    options: { tiling: 'treemapSquarify', textField: 'host', sizeField: 'value', colorByField: 'value' },
    shows: /srv2/,
    option: 'Tiling algorithm',
  },
  {
    ...srv1,
    type: 'canvas',
    options: {
      inlineEditing: false,
      root: {
        name: 'root',
        type: 'frame',
        elements: [canvasText('fixed', 'text', 10, text('canvas-ok')), canvasText('bound', 'metric-value', 60, text('', 'srv1'))],
      },
    },
    shows: /canvas-ok\s*20/,
    option: 'Inline editing',
  },
  { ...srv1, type: 'grafana-polystat-panel', options: { globalUnitFormat: 'short', globalDecimals: 0 }, shows: /srv1 20/, option: 'Auto Size Polygons' },
  { ...srv1, type: 'briangann-gauge-panel', options: {}, shows: /90 100 20$/, option: 'Show Tick Labels' },
  { ...hosts, type: 'briangann-datatable-panel', options: { transformation: 'table', rowsPerPage: 10 }, shows: /(?=.*srv0 10)(?=.*srv1 20)(?=.*srv2 30)(?=.*3 of 3)/, option: 'Enable Row Numbers' },
  {
    ...hosts,
    type: 'gapit-htmlgraphics-panel',
    options: {
      html: '<div id="list">-</div>',
      css: '',
      onRender:
        "const [host, value] = data.series[0].fields; htmlNode.getElementById('list').textContent = 'html-ok ' + [...host.values].map((h, i) => h + ' ' + [...value.values][i]).join(' ');",
    },
    shows: /html-ok srv0 10 srv1 20 srv2 30/,
    option: 'SVG base fix',
  },
];

module.exports = { PG, SQL_TABLE, ROWS, panels };
