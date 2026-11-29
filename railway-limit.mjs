// Loaded into the API process with `node --import`. Upstream reads MAX_FILE_SIZE but never
// applies it, and it holds each upload in memory, so one oversized request could get the
// API killed on a small plan. This refuses a request by its declared size before any of the
// body is read. A request sent without a Content-Length (chunked) is not measured.
import http from 'node:http';

const max = Number(process.env.MAX_FILE_SIZE) || 0;

if (max > 0) {
  const emit = http.Server.prototype.emit;
  http.Server.prototype.emit = function (event, req, res) {
    if (event === 'request' && Number(req.headers['content-length'] || 0) > max) {
      const mb = Math.floor(max / 1048576);
      res.writeHead(413, { 'content-type': 'application/json', connection: 'close' });
      res.end(
        JSON.stringify({
          error: 'File too large',
          message: `Uploads are limited to ${mb} MB on this server. Raise MAX_FILE_SIZE (in bytes) on the FFmpeg service if it has the memory for more.`
        })
      );
      return true;
    }
    return emit.apply(this, arguments);
  };
}
