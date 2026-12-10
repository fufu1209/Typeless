'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { evaluate, pickTarget } = require('../../scripts/probe-quota-cdp.js');

function socketFixture(t, onSend) {
  const original = global.WebSocket;
  let socket;
  class Socket {
    constructor() { socket = this; this.closed = false; queueMicrotask(() => this.onopen()); }
    send(payload) { onSend(this, JSON.parse(payload)); }
    close() { this.closed = true; }
  }
  global.WebSocket = Socket;
  t.after(() => { global.WebSocket = original; });
  return () => socket;
}

test('CDP evaluation ignores events and returns the matching response, closing the socket', async (t) => {
  const current = socketFixture(t, (socket, request) => {
    assert.equal(request.method, 'Runtime.evaluate');
    assert.equal(request.params.awaitPromise, true);
    socket.onmessage({ data: JSON.stringify({ method: 'Network.event' }) });
    socket.onmessage({ data: JSON.stringify({ id: request.id, result: { result: { value: 'quota' } } }) });
  });
  assert.equal(await evaluate('ws://fixture', 'expression', 100), 'quota');
  assert.equal(current().closed, true);
});

test('CDP evaluation rejects remote exceptions and closes the socket', async (t) => {
  const current = socketFixture(t, (socket, request) => {
    socket.onmessage({ data: JSON.stringify({ id: request.id, result: { exceptionDetails: { text: 'fixture error' } } }) });
  });
  await assert.rejects(evaluate('ws://fixture', 'expression', 100), /fixture error/);
  assert.equal(current().closed, true);
});

test('CDP evaluation deadline closes a silent socket', async (t) => {
  const current = socketFixture(t, () => {});
  await assert.rejects(evaluate('ws://fixture', 'expression', 10), /超时/);
  assert.equal(current().closed, true);
});

test('CDP target selection excludes browser pages and prefers the floating bar', () => {
  const hub = { type: 'page', url: 'file:///app.asar/hub.html', webSocketDebuggerUrl: 'ws://local/hub' };
  const floating = { ...hub, url: 'file:///app.asar/floating-bar.html' };
  assert.equal(pickTarget([{ ...hub, url: 'https://example.test' }]), null);
  assert.equal(pickTarget([hub, floating]), floating);
});
