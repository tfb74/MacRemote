// node --test WindowsClient/ui/tests — the UI's messages and key table against the kit's vectors.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createHash, randomBytes } from 'node:crypto';
import { control, files, parse, HID_TO_MAC, macKeyCode, modifierMask, normalizedPoint, scrollDelta, uuidBytes, uuidString } from '../protocol.js';
import { Sha256 } from '../sha256.js';

const vectors = JSON.parse(readFileSync(new URL('../../../Packages/MacRemoteKit/TestVectors/protocol-v1.json', import.meta.url)));
const json = (name) => JSON.parse(vectors.messages.find((m) => m.name === name).json);

test('client → Mac control messages equal the vectors', () => {
  assert.deepEqual(control.selectDisplay(2), json('control/selectDisplay'));
  assert.deepEqual(control.pointerMove(0.25, 0.75), json('control/pointerMove'));
  assert.deepEqual(control.mouseButton('left', true), json('control/mouseButton'));
  assert.deepEqual(control.click('right', 2), json('control/click'));
  assert.deepEqual(control.scroll(0, -12.5), json('control/scroll'));
  assert.deepEqual(control.key(36, true, 9), json('control/key'));
  assert.deepEqual(control.text('Grüße 👋'), json('control/text'));
  assert.deepEqual(control.clipboard('Zeile 1\nZeile 2 – €'), json('control/clipboard'));
  assert.deepEqual(control.videoLimits({ maxFramesPerSecond: 30, maxPixelDimension: 3840, maxBitrateKbps: 20000, isPaused: false }), json('control/videoLimits'));
});

test('file messages equal the vectors', () => {
  const id = '0F1E2D3C-4B5A-4978-8796-A5B4C3D2E1F0';
  assert.deepEqual(files.offer(id, 'Bericht.pdf', 123456), json('files/file-offer'));
  assert.deepEqual(files.offer(id, 'clipboard.png', 2048, 'clipboard'), json('files/file-offer-clipboard'));
  assert.deepEqual(files.complete(id, 'ab'.repeat(32)), json('files/file-complete'));
  assert.deepEqual(files.cancel(id), json('files/file-cancel'));
  assert.equal(uuidString(uuidBytes(id)), id);
});

test('Mac → client messages parse', () => {
  const displays = parse(json('control/displays'));
  assert.equal(displays.type, 'displays');
  assert.equal(displays.activeID, 1);
  assert.equal(displays.value[0].name, 'Built-in Retina Display');
  assert.deepEqual(parse(json('control/cursorPosition')), { type: 'cursorPosition', x: 0.5, y: 0.25 });
  assert.equal(parse(json('control/notice')).key.id, 'captureFailed');
  assert.equal(parse(json('control/wakeInfo')).value.interfaces[0].ipv4, '192.168.1.20');
  assert.equal(parse(json('control/screenLocked')).value, false);
  assert.equal(parse({ futureCase: {} }).type, 'futureCase');
  assert.equal(parse('nonsense'), null);
});

test('key table equals the kit', () => {
  const ours = Object.fromEntries(Object.entries(HID_TO_MAC).map(([k, v]) => [`0x${Number(k).toString(16).toUpperCase().padStart(2, '0')}`, v]));
  assert.deepEqual(ours, vectors.hidToMacKeyCode);
  assert.equal(macKeyCode('KeyA', false), 0);
  assert.equal(macKeyCode('Enter', false), 36);
  assert.equal(macKeyCode('IntlBackslash', false), 10);
  assert.equal(macKeyCode('ControlLeft', false), 59);
  assert.equal(macKeyCode('ControlLeft', true), 55);
  assert.equal(macKeyCode('MetaLeft', true), 59);
  assert.equal(macKeyCode('AltLeft', true), 58);
  assert.equal(macKeyCode('Numpad5', true), 87);
  assert.equal(macKeyCode('ContextMenu', true), undefined);
  assert.equal(modifierMask([55, 56]), 9);
  assert.equal(modifierMask([62, 61]), 6);
});

test('pointer inside the letterboxed picture', () => {
  const box = { left: 0, top: 0, width: 1000, height: 1000 };
  // 2:1 picture in a square: bars above and below.
  assert.deepEqual(normalizedPoint(500, 500, box, 2000, 1000), { x: 0.5, y: 0.5 });
  assert.deepEqual(normalizedPoint(0, 250, box, 2000, 1000), { x: 0, y: 0 });
  assert.equal(normalizedPoint(500, 100, box, 2000, 1000), null);
  assert.equal(normalizedPoint(1, 1, box, 0, 0), null);
  assert.deepEqual(scrollDelta({ deltaX: 0, deltaY: 3, deltaMode: 1 }), { dx: 0, dy: -120 });
});

test('incremental SHA-256 equals node', () => {
  for (const size of [0, 1, 55, 56, 63, 64, 65, 1000, 200_000]) {
    const data = randomBytes(size);
    const ours = new Sha256();
    for (let i = 0; i < size; i += 777) ours.update(data.subarray(i, i + 777));
    assert.equal(ours.hex(), createHash('sha256').update(data).digest('hex'), `size ${size}`);
  }
});
