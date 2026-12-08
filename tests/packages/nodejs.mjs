import assert from 'node:assert/strict';
import { once } from 'node:events';
import { createServer } from 'node:http';

const server = createServer((request, response) => response.end('OpenBSD'));
try {
  server.listen(0);
  await once(server, 'listening');
  const response = await fetch(`http://127.0.0.1:${server.address().port}/`, {
    signal: AbortSignal.timeout(5000),
  });
  assert.equal(response.status, 200);
  assert.equal(await response.text(), 'OpenBSD');
  console.log('loopback fetch passed');
} finally {
  server.close();
  server.closeAllConnections();
}
const bytes = Uint8Array.from([
  0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 127,
  3, 2, 1, 0, 7, 5, 1, 1, 102, 0, 0, 10, 6, 1, 4, 0, 65, 42, 11,
]);
const { instance } = await WebAssembly.instantiate(bytes);
assert.equal(instance.exports.f(), 42);
console.log('WebAssembly execution passed');
