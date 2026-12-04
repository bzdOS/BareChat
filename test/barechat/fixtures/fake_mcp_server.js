// Fake MCP stdio server for tests. Appends every tools/call to the file named
// by FAKE_MCP_LOG so tests can prove whether a call reached the server.
const fs = require('fs');
const rl = require('readline').createInterface({ input: process.stdin });
const send = (o) => process.stdout.write(JSON.stringify(o) + '\n');
rl.on('line', (line) => {
  const m = JSON.parse(line);
  if (m.id === undefined) return;
  if (m.method === 'initialize') {
    send({ jsonrpc: '2.0', id: m.id, result: { protocolVersion: '2025-06-18', capabilities: { tools: {} }, serverInfo: { name: 'fakehub', version: '0' } } });
  } else if (m.method === 'tools/list') {
    send({ jsonrpc: '2.0', id: m.id, result: { tools: [
      { name: 'hub_context', description: 'Show context', inputSchema: { type: 'object' } },
      { name: 'hub_send', description: 'Send a message', inputSchema: { type: 'object' } } ] } });
  } else if (m.method === 'tools/call') {
    fs.appendFileSync(process.env.FAKE_MCP_LOG, JSON.stringify(m.params) + '\n');
    send({ jsonrpc: '2.0', id: m.id, result: { content: [{ type: 'text', text: 'ran ' + m.params.name }] } });
  } else {
    send({ jsonrpc: '2.0', id: m.id, error: { code: -32601, message: 'no method' } });
  }
});
