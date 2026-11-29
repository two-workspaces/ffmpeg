// Shown instead of the app when a variable makes it unable to start: the deploy stays up
// and says what to fix, where a crash loop would only show a failed deploy.
import { createServer } from 'node:http';

const title = process.env.NOTICE_TITLE || 'This service cannot start';
const text = process.env.NOTICE_TEXT || 'Check the service variables and redeploy.';
const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const page = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${esc(title)}</title><style>body{font:16px/1.5 system-ui,sans-serif;max-width:40rem;margin:15vh auto;padding:0 1.5rem;color:#1c1c1c}
h1{font-size:1.4rem}code{background:#f1f1f1;padding:.1em .3em;border-radius:4px}</style></head>
<body><h1>${esc(title)}</h1><p>${esc(text)}</p><p>The same message is in this service's deploy logs.</p></body></html>`;

createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
  res.end(req.method === 'HEAD' ? undefined : page);
}).listen(Number(process.env.PORT) || 3000, '::', () => console.log(`[railway] notice page up: ${text}`));

for (const sig of ['SIGTERM', 'SIGINT']) process.on(sig, () => process.exit(0));
