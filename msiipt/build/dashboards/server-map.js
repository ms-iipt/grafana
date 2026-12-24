// 한 칸이 서버 1대입니다. 경고 기준이 있는 지표 중 가장 높은 값으로 색을 정합니다.
const { data, chart } = context.panel;
const { theme, locationService } = context.grafana;
const rows = (refId) => {
  const frame = data.series.find((s) => s.refId === refId);
  return frame ? Array.from({ length: frame.length }, (_, i) => Object.fromEntries(frame.fields.map((f) => [f.name, f.values[i]]))) : [];
};

const metrics = new Map(rows('look').map((m) => [m['이름'], m]));
const servers = new Map();
for (const row of rows('A')) {
  const server = servers.get(row['서버']) ?? { name: row['서버'], values: [], worst: null, limit: null, age: null, missing: false };
  servers.set(server.name, server);
  const value = row['값'];
  const flagged = row['내용'] != null;
  if (row['지표'] === '마지막 수집') {
    Object.assign(server, { age: value, missing: flagged });
    continue;
  }
  const { unit, warn } = metrics.get(row['지표']) ?? {};
  server.values.push({ name: row['지표'], value, unit, flagged });
  if (warn != null && value != null && (server.worst == null || value > server.worst)) {
    Object.assign(server, { worst: value, limit: warn });
  }
}
// Names in parentheses are notes, such as how many more servers there are.
const isNote = (s) => s.name.startsWith('(');
const list = [...servers.values()].sort((a, b) => isNote(a) - isNote(b) || a.name.localeCompare(b.name, 'en', { numeric: true }));

const RED = theme.visualization.getColorByName('semi-dark-red');
const ORANGE = theme.visualization.getColorByName(theme.isDark ? 'orange' : 'dark-orange');
const BLUE = theme.isDark ? '87,148,242' : '50,116,217';
const TEXT = theme.colors.text.primary;
const font = (size, weight) => `${weight} ${size}px ${theme.typography.fontFamily}`;
const show = ({ value, unit }, digits) =>
  value == null ? '-' : unit === 'percent' ? `${value.toFixed(digits)}%` : value.toLocaleString('ko-KR', { maximumFractionDigits: 1 });
const looks = (s) => {
  if (s.missing) {
    return { fill: 'transparent', stroke: ORANGE, text: theme.isDark ? ORANGE : theme.colors.warning.text };
  }
  if (s.worst != null && s.worst >= s.limit) {
    return { fill: RED, stroke: 'transparent', text: '#fff' };
  }
  // Squared, so that servers close to the limit stand out from the many in the middle.
  const strength = s.worst == null ? 0 : (Math.max(0, s.worst) / s.limit) ** 2;
  return { fill: `rgba(${BLUE},${(0.1 + 0.5 * strength).toFixed(3)})`, stroke: 'transparent', text: theme.isDark ? '#fff' : TEXT };
};
// A value just below the limit must not read like one that has reached it.
const percent = ({ worst, limit }) => `${worst < limit && Math.round(worst) >= limit ? Math.floor(worst) : Math.round(worst)}%`;

const pen = document.createElement('canvas').getContext('2d');
const width = (text, f) => {
  pen.font = f;
  return pen.measureText(text).width;
};
// The end of a server name tells servers apart, so long names lose their beginning.
const fit = (name, room, f) => {
  if (width(name, f) <= room) {
    return name;
  }
  const more = name.match(/^\((\d+대)/);
  if (more) {
    return `+${more[1]}`;
  }
  let short = name;
  while (short.length > 1 && width('…' + short, f) > room) {
    short = short.slice(1);
  }
  return '…' + short;
};

const GAP = 3;
const LINE = 17;
const [NAME, NOW] = [font(11, 400), font(11, 600)];
// The width of a small cell with a name, which may lose its beginning, and a value.
const needs = (names, value) => 19 + width(value, NOW) + Math.min(42, Math.max(...names.map((name) => width(name, NAME))));
// The same for all servers, so that their cells show the value all or none.
const enough = needs(['', ...list.filter((s) => s.worst != null).map((s) => s.name)], '100%');
const card = 37 + LINE * Math.max(1, ...list.map((s) => s.values.length));
const tile = (params, api) => {
  const s = list[params.dataIndex];
  const [W, H] = [api.getWidth(), api.getHeight()];
  // Few servers get cards with all their metrics, many get small cells.
  const across = Math.max(1, Math.floor(W / 250));
  const cards = list.length <= across * Math.floor((H + GAP) / card);
  let wanted = cards ? across : Math.round(Math.sqrt((list.length * W) / H / 3));
  const wider = Math.floor(W / (enough + GAP));
  if (!cards && wider > 0 && wider < wanted && H / Math.ceil(list.length / wider) >= 14 + GAP) {
    wanted = wider;
  }
  const lines = Math.ceil(list.length / Math.max(1, Math.min(list.length, wanted)));
  const columns = Math.ceil(list.length / lines);
  const w = Math.min(W / columns, 420) - GAP;
  const h = Math.min(H / lines, card) - GAP;
  const x = (params.dataIndex % columns) * (w + GAP);
  const y = Math.floor(params.dataIndex / columns) * (h + GAP);
  const { fill, stroke, text } = looks(s);
  const write = (t, tx, ty, f, align, color = text) => ({
    type: 'text',
    silent: true,
    style: { text: t, x: x + tx, y: y + ty, font: f, fill: color, align, verticalAlign: 'middle' },
  });
  const now = s.missing ? (s.age == null ? '값 없음' : `${s.age}분째`) : s.worst == null ? '' : percent(s);
  const texts = [];
  if (w >= 170 && h >= 70) {
    // Room for a card with the metrics.
    texts.push(write(fit(s.name, w - 90, font(14, 600)), 10, 16, font(14, 600), 'left'), write(now, w - 10, 16, font(14, 600), 'right'));
    s.values.slice(0, Math.floor((h - 32) / LINE)).forEach((v, i) => {
      const value = show(v, 1);
      const line = 39 + i * LINE;
      texts.push(write(fit(v.name, w - 30 - width(value, font(12, 500)), font(12, 400)), 10, line, font(12, 400), 'left'));
      texts.push(write(value, w - 10, line, font(12, 500), 'right'));
    });
  } else {
    if (now && w >= (s.missing ? needs([s.name], now) : enough)) {
      texts.push(write(fit(s.name, w - 19 - width(now, NOW), NAME), 7, h / 2, NAME, 'left'), write(now, w - 7, h / 2, NOW, 'right'));
    } else {
      texts.push(write(fit(s.name, w - 6, NAME), w / 2, h / 2, NAME, 'center'));
    }
  }
  const inset = s.missing ? 0.5 : 0;
  return {
    type: 'group',
    children: [
      {
        type: 'rect',
        shape: { x: x + inset, y: y + inset, width: w - 2 * inset, height: h - 2 * inset, r: 3 },
        style: { fill, stroke, lineWidth: 1 },
        emphasis: { style: { fill: 'inherit', stroke: TEXT, lineWidth: 2 } },
      },
      ...texts,
    ],
  };
};

const html = context.echarts.format.encodeHTML;
const row = (label, value, color) =>
  `<tr><td style="padding:1px 20px 1px 0">${html(label)}</td><td style="text-align:right;font-weight:500;${color ? `color:${color}` : ''}">${html(value)}</td></tr>`;
const details = ({ dataIndex }) => {
  const s = list[dataIndex];
  const age = s.age == null ? '1시간 넘게 값이 없음' : s.age === 0 ? '방금' : `${s.age}분 전`;
  const values = s.values.map((v) => row(v.name, show(v, 1), v.flagged && theme.colors.error.text)).join('');
  return `<b>${html(s.name)}</b><table style="margin-top:4px">${values}${row('마지막 수집', age, s.missing && theme.colors.warning.text)}</table>`;
};

chart.off('click');
chart.on('click', ({ dataIndex }) => {
  const { name } = list[dataIndex];
  if (isNote(list[dataIndex])) {
    return;
  }
  if (list.length === 1) {
    locationService.partial({ 'var-hosts': chart.hostsBefore ?? '$__all' });
  } else {
    chart.hostsBefore = locationService.getSearch().getAll('var-hosts');
    locationService.partial({ 'var-hosts': name });
  }
});

return {
  animation: false,
  tooltip: {
    formatter: details,
    appendTo: 'body',
    backgroundColor: theme.colors.background.elevated,
    borderColor: theme.colors.border.medium,
    textStyle: { color: TEXT, fontSize: 12, fontFamily: theme.typography.fontFamily },
  },
  series: [{ type: 'custom', coordinateSystem: 'none', data: list.map((s, i) => ({ name: s.name, value: i })), renderItem: tile }],
};
