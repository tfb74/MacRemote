// Files from the Mac: order, batching, duplicate offers and the memory limit (session.js).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Session } from '../session.js';
import { files, uuidBytes } from '../protocol.js';

const ID = '5B9C6B1E-3C1A-4E59-9B7E-0E3B7A1C2D3F';

/** A Session with only what receiving needs; `invoke` is the fake Rust side. */
function receiver({ slowWrites = false } = {}) {
  const session = Object.create(Session.prototype);
  const calls = [];
  const sent = [];
  let release;
  const gate = () => (slowWrites ? new Promise((resolve) => { release = resolve; }) : Promise.resolve());
  let written = 0;
  Object.assign(session, {
    incoming: new Map(),
    incomingChain: Promise.resolve(),
    pendingIn: 0,
    settings: { syncClipboard: true },
    filesChannel: { readyState: 'open', send: (text) => sent.push(JSON.parse(text)) },
    toast: () => {},
    invoke: async (name, args) => {
      calls.push({ name, args });
      if (name === 'file_chunk') {
        await gate();
        written += args.length;
        return written;
      }
      if (name === 'file_finish') return { clipboard: false, path: 'C:\\x' };
      return undefined;
    },
  });
  return { session, calls, sent, release: () => release?.(), written: () => written };
}

function chunk(size, fill) {
  const bytes = new Uint8Array(16 + size);
  bytes.set(uuidBytes(ID), 0);
  bytes.fill(fill, 16);
  return bytes.buffer;
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

test('chunks are written in order before the file is finished', async () => {
  const { session, calls } = receiver();
  session.fileOffer({ id: ID, name: 'a.bin', size: 3 });
  session.onFiles(chunk(1, 1));
  session.onFiles(chunk(1, 2));
  session.onFiles(chunk(1, 3));
  session.fileComplete({ id: ID, sha256: 'x' });
  await session.incomingChain;
  await settle();
  const names = calls.map((c) => c.name);
  assert.equal(names[0], 'file_begin');
  assert.equal(names.at(-1), 'file_finish');
  const bytes = calls.filter((c) => c.name === 'file_chunk').flatMap((c) => [...c.args]);
  assert.deepEqual(bytes, [1, 2, 3]);
  assert.equal(session.pendingIn, 0);
});

test('chunks waiting together go out in one call', async () => {
  const { session, calls, release } = receiver({ slowWrites: true });
  session.fileOffer({ id: ID, name: 'a.bin', size: 10 });
  session.onFiles(chunk(1, 1));
  await settle();
  for (let i = 0; i < 5; i += 1) session.onFiles(chunk(1, 9));
  release();
  await settle();
  release();
  await settle();
  const writes = calls.filter((c) => c.name === 'file_chunk').map((c) => c.args.length);
  assert.deepEqual(writes, [1, 5]);
});

test('a repeated offer leaves the running transfer alone', async () => {
  const { session, calls, sent } = receiver();
  session.fileOffer({ id: ID, name: 'a.bin', size: 2 });
  session.onFiles(chunk(1, 1));
  session.fileOffer({ id: ID, name: 'other.bin', size: 99 });
  session.onFiles(chunk(1, 2));
  session.fileComplete({ id: ID, sha256: 'x' });
  await session.incomingChain;
  await settle();
  assert.equal(calls.filter((c) => c.name === 'file_begin').length, 1);
  assert.equal(calls.filter((c) => c.name === 'file_abort').length, 0);
  assert.equal(sent.length, 0);
  assert.equal(calls.at(-1).name, 'file_finish');
});

test('too much waiting for the disk stops the transfer instead of the window', async () => {
  const { session, calls, sent, release } = receiver({ slowWrites: true });
  session.fileOffer({ id: ID, name: 'big.bin', size: 1e9 });
  session.onFiles(chunk(1, 1));
  await settle();
  const block = 4 * 1024 * 1024;
  for (let i = 0; i < 40 && session.incoming.has(ID); i += 1) session.onFiles(chunk(block, 0));
  assert.equal(session.incoming.has(ID), false);
  assert.equal(session.pendingIn, 0);
  assert.ok(calls.some((c) => c.name === 'file_abort'));
  assert.equal(sent.length, 1);
  assert.deepEqual(sent[0], files.cancel(ID));
  release();
});
