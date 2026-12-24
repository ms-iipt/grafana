// Keeps what Grafana sends out during e2e-basics.sh: webhooks on :8080 and mail on :2525.
// GET :8080/ returns all of it as {hooks: [{path, body}], mails: [{to, raw}]}.
const http = require('http');
const net = require('net');

const received = { hooks: [], mails: [] };

http
  .createServer((req, res) => {
    if (req.method === 'GET') {
      return res.setHeader('Content-Type', 'application/json').end(JSON.stringify(received));
    }
    let body = '';
    req.setEncoding('utf8').on('data', (d) => (body += d));
    req.on('end', () => {
      received.hooks.push({ path: req.url, body: JSON.parse(body) });
      res.end('ok');
    });
  })
  .listen(8080);

net
  .createServer((socket) => {
    const say = (line) => socket.write(`${line}\r\n`);
    let pending = '';
    let to = [];
    let data; // lines of the message while one is being sent
    socket.setEncoding('latin1').on('error', () => {});
    socket.on('data', (chunk) => {
      const lines = (pending + chunk).split('\r\n');
      pending = lines.pop();
      for (const line of lines) {
        if (data && line === '.') {
          received.mails.push({ to, raw: data.join('\n') });
          to = [];
          data = undefined;
          say('250 ok');
        } else if (data) {
          data.push(line.replace(/^\.\./, '.'));
        } else if (/^DATA/i.test(line)) {
          data = [];
          say('354 go ahead');
        } else if (/^QUIT/i.test(line)) {
          say('221 bye');
          socket.end();
        } else {
          if (/^RCPT TO:/i.test(line)) {
            to.push(line.slice(8).replace(/[<> ]/g, ''));
          }
          say('250 ok');
        }
      }
    });
    say('220 e2e');
  })
  .listen(2525);
