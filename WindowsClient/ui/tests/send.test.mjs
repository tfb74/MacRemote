// Files to the Mac, offers from it, and mouse presses outside the picture (session.js).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Session } from '../session.js';
import { files } from '../protocol.js';

const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

function channel(state = 'open') {
  const sent = [];
  const listeners = {};
  return {
    readyState: state,
    bufferedAmount: 0,
    sent,
    text: () => sent.filter((m) => typeof m === 'string').map((m) => JSON.parse(m)),
    addEventListener: (type, fn) => { listeners[type] = fn; },
    send: (m) => sent.push(m),
  };
}

function session(filesChannel) {
  const s = Object.create(Session.prototype);
  const toasts = [];
  const calls = [];
  Object.assign(s, {
    outgoing: [],
    sending: null,
    finished: [],
    ended: false,
    incoming: new Map(),
    incomingChain: Promise.resolve(),
    pendingIn: 0,
    settings: { syncClipboard: true },
    filesChannel,
    toast: (text, options = {}) => toasts.push({ text, ...options }),
    invoke: async (name, args) => { calls.push({ name, args }); },
  });
  return { s, toasts, calls };
}

test('a file waits until the files channel is open', async () => {
  const { s } = session(null);
  s.sendFile(new Uint8Array([1, 2, 3]), 'a.bin');
  await settle();
  assert.equal(s.outgoing.length, 1, 'kept, not dropped');
  const ch = channel('connecting');
  s.filesChannel = ch;
  s.pumpFiles();
  await settle();
  assert.equal(s.outgoing.length, 1);
  ch.readyState = 'open';
  s.pumpFiles();
  await settle();
  assert.equal(ch.text()[0].offer.name, 'a.bin');
  assert.equal(s.outgoing.length, 0);
});

test('a file for a closed channel is reported, not dropped silently', async () => {
  const { s, toasts } = session(channel('closed'));
  s.sendFile(new Uint8Array([1]), 'a.bin');
  await settle();
  assert.equal(s.outgoing.length, 0);
  assert.ok(toasts.some((t) => t.error && t.text.includes('a.bin')));
});

test('"sent" shows only once the data has left the buffer', async () => {
  const ch = channel();
  ch.bufferedAmount = 100;
  const { s, toasts } = session(ch);
  s.sendFile(new Uint8Array([1, 2, 3]), 'a.bin');
  await settle();
  assert.ok(ch.text().some((m) => m.complete));
  assert.ok(!toasts.some((t) => t.text.includes('sent')), 'not yet');
  ch.bufferedAmount = 0;
  await new Promise((resolve) => setTimeout(resolve, 250));
  assert.ok(toasts.some((t) => !t.error && t.text.includes('sent')));
});

test('a refusal after the last chunk is still reported', async () => {
  const ch = channel();
  const { s, toasts } = session(ch);
  s.sendFile(new Uint8Array([1, 2, 3]), 'a.bin');
  await settle();
  const id = ch.text()[0].offer.id;
  assert.equal(s.sending, null, 'the job moved on');
  s.fileCancel(id);
  await new Promise((resolve) => setTimeout(resolve, 150));
  const last = toasts.filter((t) => t.id === `out-${id}`).at(-1);
  assert.ok(last.error, 'refused, not sent');
  assert.ok(last.text.includes('a.bin'));
});

test('a fifth offer at once is refused before anything is queued', async () => {
  const ch = channel();
  const { s, calls } = session(ch);
  const ids = [1, 2, 3, 4, 5].map((n) => `5B9C6B1E-3C1A-4E59-9B7E-0E3B7A1C2D3${n}`);
  for (const id of ids) s.fileOffer({ id, name: `${id}.bin`, size: 10 });
  await s.incomingChain;
  assert.equal(s.incoming.size, 4);
  assert.equal(calls.filter((c) => c.name === 'file_begin').length, 4);
  assert.deepEqual(ch.text(), [files.cancel(ids[4])]);
});

test('a press in the black margin sends neither press nor release', () => {
  const { s } = session(null);
  const sent = [];
  Object.assign(s, {
    heldButtons: new Set(),
    multiClick: new Map(),
    pointer: null,
    el: { stage: { focus() {} }, video: {} },
    point: () => null,
    send: (m) => sent.push(m),
  });
  const event = { button: 0, detail: 1, preventDefault() {}, target: s.el.video };
  s.mouseDown(event);
  s.mouseUp(event);
  s.mouseDown({ ...event, detail: 2 });
  s.mouseUp(event);
  assert.deepEqual(sent, []);
});
