// One remote session: WebRTC (video + data channels `control` and `files`), mouse, keyboard,
// clipboard and files. Signaling goes through Rust (`send_signal`), docs/PROTOCOL.md §5.

import {
  control, files, parse, macKeyCode, modifierMask, normalizedPoint, scrollDelta, uuidBytes, uuidString, MAC,
  CLIPBOARD_LIMIT, CHUNK_SIZE, MAX_FILE, MAX_CLIPBOARD_FILE,
} from './protocol.js';
import { Sha256 } from './sha256.js';
import { t, noticeText } from './i18n.js';

const DEFAULT_ICE = [{ urls: ['stun:stun.l.google.com:19302', 'stun:stun.cloudflare.com:3478'] }];
const FULL = { maxFramesPerSecond: 30, maxPixelDimension: 3840, maxBitrateKbps: 20000, isPaused: false };
const HIGH_WATER = 4 * 1024 * 1024;
const RELAY_GATHER_MS = 3000;
/** Received bytes waiting for the disk. WebRTC has no flow control towards us, so past this the transfer stops. */
const MAX_PENDING_IN = 128 * 1024 * 1024;
/** Chunks waiting together go to Rust in one call of at most this size. */
const MAX_WRITE = 8 * 1024 * 1024;
/** Files from the Mac at once; the same limit as in Rust (files.rs) and on the Mac. */
const MAX_INCOMING = 4;
/** Finished outgoing files whose late refusal is still reported (`finished` in FileTransfer.swift). */
const MAX_FINISHED = 16;
const DRAIN_POLL_MS = 100;
const encoder = new TextEncoder();
const decoder = new TextDecoder();

export class Session {
  /**
   * @param {object} options
   *   mac {id, name}, route 'lan'|'relay', settings, invoke, toast(text, {error, action}), onEnd(reason)
   */
  constructor(options) {
    Object.assign(this, options);
    this.iceServers = DEFAULT_ICE;
    this.relayOnly = false;
    this.pc = null;
    this.control = null;
    this.filesChannel = null;
    this.pendingCandidates = [];
    this.heldKeys = new Map(); // KeyboardEvent.code → Mac key code
    this.suppressedUps = new Set();
    this.heldButtons = new Set();
    this.multiClick = new Map(); // button → click count, for double clicks
    this.pointer = null;
    this.scroll = { dx: 0, dy: 0 };
    this.frame = 0;
    this.incoming = new Map();
    this.incomingChain = Promise.resolve();
    this.pendingIn = 0; // bytes received but not yet written, all transfers
    this.outgoing = [];
    this.sending = null;
    this.finished = [];
    this.ended = false;
    this.listeners = [];
    this.el = {
      root: document.getElementById('session'),
      stage: document.getElementById('stage'),
      video: document.getElementById('video'),
      wait: document.getElementById('video-wait'),
      displays: document.getElementById('display-select'),
      locked: document.getElementById('locked-banner'),
      toolbar: document.getElementById('toolbar'),
      drop: document.getElementById('drop-hint'),
    };
    this.attach();
  }

  // MARK: Signaling

  async handleSignal(message) {
    const m = parse(message);
    if (!m || this.ended) return;
    try {
      if (m.type === 'iceConfig') {
        // Rust already kept only Cloudflare's servers (D27); they apply before the offer.
        this.iceServers = DEFAULT_ICE.concat(m.servers || []);
        this.relayOnly = !!m.relayOnly;
      } else if (m.type === 'offer') {
        await this.answer(m.sdp);
      } else if (m.type === 'candidate') {
        const candidate = { candidate: m.sdp, sdpMLineIndex: m.sdpMLineIndex, sdpMid: m.sdpMid ?? null };
        if (this.pc?.remoteDescription) await this.pc.addIceCandidate(candidate);
        else this.pendingCandidates.push(candidate);
      }
    } catch (error) {
      console.error('signal', error);
      this.end('videoFailed');
    }
  }

  async answer(sdp) {
    if (this.pc) return; // one offer per session
    const pc = new RTCPeerConnection({ iceServers: this.iceServers, iceTransportPolicy: this.relayOnly ? 'relay' : 'all' });
    this.pc = pc;
    pc.ontrack = (event) => {
      this.el.video.srcObject = event.streams[0] || new MediaStream([event.track]);
    };
    pc.ondatachannel = ({ channel }) => {
      channel.binaryType = 'arraybuffer';
      if (channel.label === 'control') {
        this.control = channel;
        channel.onmessage = (e) => this.onControl(e.data);
        channel.onopen = () => this.onControlOpen();
        if (channel.readyState === 'open') this.onControlOpen();
      } else if (channel.label === 'files') {
        this.filesChannel = channel;
        channel.bufferedAmountLowThreshold = 1024 * 1024;
        channel.onmessage = (e) => this.onFiles(e.data);
        // Files dropped before the channel was up go out now.
        channel.onopen = () => this.pumpFiles();
        channel.onclose = () => { if (!this.ended) this.failQueued(); };
        if (channel.readyState === 'open') this.pumpFiles();
      }
    };
    pc.onconnectionstatechange = () => {
      if (pc.connectionState === 'failed') this.end(this.control ? 'connectionLost' : 'videoFailed');
    };
    const trickle = this.route === 'lan';
    // Candidates found before the answer went out wait for it, so the Mac sees them in order.
    let early = [];
    const sendCandidate = (c) =>
      this.signal({ candidate: { sdp: c.candidate, sdpMLineIndex: c.sdpMLineIndex ?? 0, sdpMid: c.sdpMid ?? undefined } });
    if (trickle) {
      pc.onicecandidate = ({ candidate }) => {
        if (!candidate || !candidate.candidate) return;
        if (early) early.push(candidate);
        else sendCandidate(candidate);
      };
    }
    await pc.setRemoteDescription({ type: 'offer', sdp });
    for (const candidate of this.pendingCandidates.splice(0)) await pc.addIceCandidate(candidate).catch(() => {});
    await pc.setLocalDescription(await pc.createAnswer());
    if (!trickle) {
      // Over the relay every message costs a round trip: all candidates go into the SDP.
      await new Promise((resolve) => {
        if (pc.iceGatheringState === 'complete') return resolve();
        const timer = setTimeout(resolve, RELAY_GATHER_MS);
        pc.addEventListener('icegatheringstatechange', () => {
          if (pc.iceGatheringState === 'complete') { clearTimeout(timer); resolve(); }
        });
      });
    }
    await this.signal({ answer: { sdp: pc.localDescription.sdp } });
    const queued = early;
    early = null;
    for (const candidate of queued) await sendCandidate(candidate);
  }

  signal(message) {
    return this.invoke('send_signal', { message }).catch((error) => console.warn('send_signal', error));
  }

  // MARK: Control channel

  send(message) {
    if (this.control?.readyState !== 'open') return;
    this.control.send(encoder.encode(JSON.stringify(message)));
  }

  onControlOpen() {
    this.sendLimits();
    this.startClipboard();
    this.el.stage.focus();
  }

  sendLimits() {
    this.send(control.videoLimits({ ...FULL, isPaused: document.hidden }));
  }

  onControl(data) {
    let message;
    try {
      message = parse(JSON.parse(typeof data === 'string' ? data : decoder.decode(data)));
    } catch {
      return;
    }
    if (!message) return;
    switch (message.type) {
      case 'displays': this.showDisplays(message.value || [], message.activeID); break;
      case 'notice': this.toast(noticeText(message.key, message.value), { error: true }); break;
      case 'info': this.toast(noticeText(message.key, message.value)); break;
      case 'screenLocked': this.el.locked.hidden = !message.value; break;
      case 'wakeInfo': this.invoke('store_wake_info', { macId: this.mac.id, info: message.value }).catch(() => {}); break;
      case 'clipboard':
        if (this.settings.syncClipboard && typeof message.value === 'string') {
          this.invoke('clipboard_set_text', { text: message.value.slice(0, CLIPBOARD_LIMIT) });
        }
        break;
      default: break; // cursorPosition (the Mac draws its cursor into the video), textFocus, newer cases
    }
  }

  showDisplays(displays, activeID) {
    const select = this.el.displays;
    select.replaceChildren(...displays.map((d) => {
      const option = document.createElement('option');
      option.value = d.id;
      option.textContent = d.name;
      option.selected = d.id === activeID;
      return option;
    }));
    select.hidden = displays.length < 2;
  }

  // MARK: Input

  attach() {
    const { stage, video, displays } = this.el;
    const on = (target, type, handler, options) => {
      target.addEventListener(type, handler, options);
      this.listeners.push(() => target.removeEventListener(type, handler, options));
    };
    on(video, 'playing', () => { this.el.wait.hidden = true; });
    on(video, 'mousemove', (e) => this.queuePointer(e));
    on(video, 'mousedown', (e) => this.mouseDown(e));
    on(window, 'mouseup', (e) => this.mouseUp(e));
    on(stage, 'contextmenu', (e) => e.preventDefault());
    on(stage, 'wheel', (e) => this.wheel(e), { passive: false });
    on(window, 'keydown', (e) => this.key(e, true), true);
    on(window, 'keyup', (e) => this.key(e, false), true);
    on(window, 'blur', () => this.releaseAll());
    on(document, 'visibilitychange', () => { this.releaseAll(); this.sendLimits(); });
    on(displays, 'change', () => this.send(control.selectDisplay(Number(displays.value))));
    on(stage, 'dragover', (e) => { e.preventDefault(); this.el.drop.hidden = false; });
    on(stage, 'dragleave', () => { this.el.drop.hidden = true; });
    on(stage, 'drop', (e) => {
      e.preventDefault();
      this.el.drop.hidden = true;
      for (const file of e.dataTransfer?.files || []) this.sendFile(file, file.name);
    });
    on(this.el.toolbar.parentElement, 'mousemove', (e) => {
      this.el.toolbar.classList.toggle('peek', e.clientY < 6);
    });
    this.el.wait.hidden = false;
    this.el.locked.hidden = true;
    this.el.displays.hidden = true;
  }

  point(e) {
    return normalizedPoint(e.clientX, e.clientY, this.el.video.getBoundingClientRect(), this.el.video.videoWidth, this.el.video.videoHeight);
  }

  queuePointer(e) {
    const p = this.point(e);
    if (!p) return;
    this.pointer = p;
    this.schedule();
  }

  schedule() {
    if (this.frame) return;
    this.frame = requestAnimationFrame(() => {
      this.frame = 0;
      if (this.pointer) {
        this.send(control.pointerMove(this.pointer.x, this.pointer.y));
        this.pointer = null;
      }
      if (this.scroll.dx || this.scroll.dy) {
        this.send(control.scroll(this.scroll.dx, this.scroll.dy));
        this.scroll = { dx: 0, dy: 0 };
      }
    });
  }

  flushPointer(e) {
    const p = this.point(e);
    if (p) this.send(control.pointerMove(p.x, p.y));
    this.pointer = null;
  }

  mouseDown(e) {
    const button = e.button === 0 ? 'left' : e.button === 2 ? 'right' : null;
    this.el.stage.focus();
    if (!button) return;
    e.preventDefault();
    const p = this.point(e);
    // In the black margin around the picture: no press, so the Mac doesn't click wherever its
    // cursor last was. Without a press there is no release either (`heldButtons`).
    if (!p) return;
    this.send(control.pointerMove(p.x, p.y));
    this.pointer = null;
    if (e.detail >= 2) {
      // The Mac needs the click count on the event for double and triple clicks.
      this.multiClick.set(button, Math.min(e.detail, 3));
      return;
    }
    this.heldButtons.add(button);
    this.send(control.mouseButton(button, true));
  }

  mouseUp(e) {
    const button = e.button === 0 ? 'left' : e.button === 2 ? 'right' : null;
    if (!button) return;
    if (this.multiClick.has(button)) {
      this.send(control.click(button, this.multiClick.get(button)));
      this.multiClick.delete(button);
      return;
    }
    if (!this.heldButtons.delete(button)) return;
    if (e.target === this.el.video) this.flushPointer(e);
    this.send(control.mouseButton(button, false));
  }

  wheel(e) {
    e.preventDefault();
    const { dx, dy } = scrollDelta(e);
    this.scroll.dx += dx;
    this.scroll.dy += dy;
    this.schedule();
  }

  sendKey(code, macCode, down) {
    if (down) this.heldKeys.set(code, macCode);
    else this.heldKeys.delete(code);
    this.send(control.key(macCode, down, modifierMask(this.heldKeys.values())));
  }

  key(e, down) {
    if (this.ended || this.el.root.hidden) return;
    // Let the toolbar's own controls keep their keys.
    if (e.target instanceof HTMLSelectElement || e.target instanceof HTMLInputElement) return;
    e.preventDefault();
    e.stopPropagation();
    this.keyCode(e.code, down, e);
  }

  /** `e` is a KeyboardEvent, or null for keys from the Windows hook (`syskey`). */
  keyCode(code, down, e) {
    if (!down && this.suppressedUps.delete(code)) return;
    // AltGr on Windows arrives as a fake left Ctrl plus right Alt; the Mac layout puts those
    // characters elsewhere, so AltGr combinations are sent as text.
    if (e && down && code === 'AltRight' && this.heldKeys.has('ControlLeft') && e.getModifierState('AltGraph')) {
      this.sendKey('ControlLeft', this.heldKeys.get('ControlLeft'), false);
      this.suppressedUps.add('ControlLeft');
    }
    if (e && down && e.getModifierState('AltGraph') && e.key.length >= 1 && [...e.key].length === 1 && code !== 'AltRight') {
      if (this.heldKeys.has('AltRight')) {
        this.sendKey('AltRight', this.heldKeys.get('AltRight'), false);
        this.suppressedUps.add('AltRight');
      }
      this.send(control.text(e.key));
      this.suppressedUps.add(code);
      return;
    }
    const macCode = macKeyCode(code, this.settings.ctrlAsCommand);
    if (macCode === undefined) return;
    if (!down && !this.heldKeys.has(code)) return;
    this.sendKey(code, macCode, down);
  }

  releaseAll() {
    for (const [code, macCode] of [...this.heldKeys]) this.sendKey(code, macCode, false);
    for (const button of this.heldButtons) this.send(control.mouseButton(button, false));
    this.heldButtons.clear();
    this.multiClick.clear();
    this.suppressedUps.clear();
  }

  /** Windows key, Alt+Tab, Ctrl/Alt+Esc taken by the hook in Rust while we are in front. */
  systemKey({ code, down }) {
    if (!this.ended) this.keyCode(code, down, null);
  }

  /** Shortcuts from the toolbar menu, as Mac key codes. */
  combo(name) {
    const combos = {
      cmdTab: [MAC.command, 48],
      cmdSpace: [MAC.command, 49],
      missionControl: [MAC.control, 126],
      lock: [MAC.control, MAC.command, 12],
      // Windows host (D32): command = Win, control = Ctrl, option = Alt on the host.
      altTab: [MAC.option, 48],
      startMenu: [MAC.command],
      taskManager: [MAC.control, MAC.shift, 53],
      winLock: [MAC.command, 37],
    };
    const keys = combos[name];
    if (!keys) return;
    let mask = 0;
    for (const code of keys) {
      mask = modifierMask([...keys.slice(0, keys.indexOf(code) + 1)]);
      this.send(control.key(code, true, mask));
    }
    for (const code of [...keys].reverse()) {
      mask = modifierMask(keys.slice(0, keys.indexOf(code)));
      this.send(control.key(code, false, mask));
    }
    this.el.stage.focus();
  }

  // MARK: Clipboard

  startClipboard() {
    if (!this.settings.syncClipboard || this.clipboardTimer) return;
    const poll = async () => {
      if (this.ended || document.hidden) return;
      try {
        const change = await this.invoke('clipboard_poll');
        if (change.text != null && change.text.length <= CLIPBOARD_LIMIT) this.send(control.clipboard(change.text));
        if (change.image) {
          const png = new Uint8Array(await this.invoke('clipboard_image'));
          if (png.length && png.length <= MAX_CLIPBOARD_FILE) this.sendFile(png, 'clipboard.png', 'clipboard');
        }
      } catch (error) {
        console.warn('clipboard', error);
      }
    };
    this.clipboardTimer = setInterval(poll, 1000);
    poll();
  }

  // MARK: Files to the Mac

  /** `source` is a File or bytes. Files go one after the other. */
  sendFile(source, name, purpose) {
    const size = source.size ?? source.length;
    if (size > MAX_FILE) return this.toast(t('tooLarge'), { error: true });
    this.outgoing.push({ source, name, purpose, size });
    this.pumpFiles();
  }

  pumpFiles() {
    if (!this.sending) this.nextFile();
  }

  /** The files channel closed: what still waits can't go anymore. */
  failQueued() {
    for (const job of this.outgoing.splice(0)) {
      if (job.purpose !== 'clipboard') this.toast(t('sendFailed', { name: job.name }), { error: true });
    }
  }

  async nextFile() {
    if (this.ended) { this.outgoing = []; this.sending = null; return; }
    const channel = this.filesChannel;
    if (channel?.readyState !== 'open') {
      this.sending = null;
      // Not up yet: the jobs wait for `open`. Closed: they are reported.
      if (channel && (channel.readyState === 'closing' || channel.readyState === 'closed')) this.failQueued();
      return;
    }
    const job = this.outgoing.shift();
    if (!job) { this.sending = null; return; }
    const id = crypto.randomUUID().toUpperCase();
    const current = { id, cancelled: false, ...job };
    this.sending = current;
    const quiet = job.purpose === 'clipboard';
    const prefix = uuidBytes(id);
    const hash = new Sha256();
    try {
      channel.send(JSON.stringify(files.offer(id, job.name, job.size, job.purpose)));
      let lastPercent = -1;
      for (let offset = 0; offset < job.size; offset += CHUNK_SIZE) {
        if (current.cancelled || this.ended) throw new Error('cancelled');
        const end = Math.min(offset + CHUNK_SIZE, job.size);
        const bytes = job.source instanceof Uint8Array
          ? job.source.subarray(offset, end)
          : new Uint8Array(await job.source.slice(offset, end).arrayBuffer());
        hash.update(bytes);
        const frame = new Uint8Array(16 + bytes.length);
        frame.set(prefix, 0);
        frame.set(bytes, 16);
        while (channel.bufferedAmount > HIGH_WATER) {
          await new Promise((resolve) => channel.addEventListener('bufferedamountlow', resolve, { once: true }));
          if (channel.readyState !== 'open') throw new Error('closed');
        }
        channel.send(frame);
        const percent = Math.floor((end / job.size) * 100);
        if (!quiet && percent !== lastPercent && percent % 5 === 0) {
          lastPercent = percent;
          this.toast(t('sending', { name: job.name, percent }), { id: `out-${id}` });
        }
      }
      if (current.cancelled || this.ended) throw new Error('cancelled');
      channel.send(JSON.stringify(files.complete(id, hash.hex())));
      // The Mac only answers a refusal (`cancel`), even after `complete`: remember the file.
      const done = { id, name: job.name, quiet, refused: false };
      this.finished.push(done);
      if (this.finished.length > MAX_FINISHED) this.finished.shift();
      this.sending = null;
      this.confirmSent(channel, done);
    } catch {
      this.sending = null;
      if (channel.readyState === 'open' && !current.cancelled) channel.send(JSON.stringify(files.cancel(id)));
      if (!quiet && !this.ended) {
        this.toast(t(current.cancelled ? 'sendRefused' : 'sendFailed', { name: job.name }), { id: `out-${id}`, error: true });
      }
    }
    this.nextFile();
  }

  /** "Sent" once every byte has left this side and no refusal came; the next file goes meanwhile. */
  async confirmSent(channel, done) {
    while (channel.readyState === 'open' && channel.bufferedAmount > 0 && !done.refused) {
      await new Promise((resolve) => setTimeout(resolve, DRAIN_POLL_MS));
    }
    if (done.refused || done.quiet || this.ended) return;
    if (channel.bufferedAmount > 0) {
      this.toast(t('sendFailed', { name: done.name }), { id: `out-${done.id}`, error: true });
    } else {
      this.toast(t('sent', { name: done.name }), { id: `out-${done.id}` });
    }
  }

  // MARK: Files from the Mac

  onFiles(data) {
    if (typeof data === 'string') {
      let message;
      try { message = parse(JSON.parse(data)); } catch { return; }
      if (!message) return;
      if (message.type === 'offer') this.fileOffer(message);
      else if (message.type === 'complete') this.fileComplete(message);
      else if (message.type === 'cancel') this.fileCancel(message.id);
      return;
    }
    const bytes = new Uint8Array(data);
    if (bytes.length < 16) return;
    const id = uuidString(bytes.subarray(0, 16));
    const transfer = this.incoming.get(id);
    if (!transfer) return;
    const chunk = bytes.slice(16);
    if (this.pendingIn + chunk.length > MAX_PENDING_IN) {
      // The disk can't keep up and memory would run out: stop rather than crash the window.
      this.rejectIncoming(id);
      return;
    }
    transfer.pending.push(chunk);
    transfer.pendingBytes += chunk.length;
    this.pendingIn += chunk.length;
    this.queueWrite(id, transfer);
  }

  queueWrite(id, transfer) {
    if (transfer.writeQueued) return;
    transfer.writeQueued = true;
    this.incomingChain = this.incomingChain.then(() => this.writePending(id, transfer));
  }

  /** Writes what has arrived so far in one call; whatever arrives meanwhile goes in the next. */
  async writePending(id, transfer) {
    transfer.writeQueued = false;
    if (this.incoming.get(id) !== transfer) return;
    const parts = [];
    let length = 0;
    while (transfer.pending.length && (length === 0 || length + transfer.pending[0].length <= MAX_WRITE)) {
      const part = transfer.pending.shift();
      parts.push(part);
      length += part.length;
    }
    transfer.pendingBytes -= length;
    this.pendingIn -= length;
    if (transfer.pending.length) this.queueWrite(id, transfer);
    if (!length) return;
    const body = parts.length === 1 ? parts[0] : new Uint8Array(length);
    if (parts.length > 1) {
      let offset = 0;
      for (const part of parts) {
        body.set(part, offset);
        offset += part.length;
      }
    }
    try {
      const received = await this.invoke('file_chunk', body, { headers: { 'x-id': id } });
      transfer.received = received;
      const percent = Math.floor((received / Math.max(transfer.size, 1)) * 100);
      if (!transfer.clipboard && percent !== transfer.percent && percent % 5 === 0) {
        transfer.percent = percent;
        this.toast(t('receiving', { name: transfer.name, percent }), { id: `in-${id}` });
      }
    } catch {
      this.rejectIncoming(id);
    }
  }

  /** Forgets a transfer here, with whatever of it still waits for the disk. */
  dropIncoming(id) {
    const transfer = this.incoming.get(id);
    if (!transfer) return undefined;
    this.incoming.delete(id);
    this.pendingIn -= transfer.pendingBytes;
    transfer.pending = [];
    transfer.pendingBytes = 0;
    return transfer;
  }

  fileOffer({ id, name, size, purpose }) {
    if (typeof id !== 'string' || typeof name !== 'string' || typeof size !== 'number') return;
    // A repeated offer is ignored, as on the Mac: it must not touch the running transfer.
    if (this.incoming.has(id)) return;
    const clipboard = purpose === 'clipboard';
    const refuse = () => this.filesChannel?.send(JSON.stringify(files.cancel(id)));
    if (clipboard && !this.settings.syncClipboard) return refuse();
    if (!Number.isFinite(size) || size < 0) return refuse();
    // Refused here, before it is queued: Rust allows no more either.
    if (this.incoming.size >= MAX_INCOMING) {
      refuse();
      if (!clipboard) this.toast(t('receiveTooMany', { name }), { id: `in-${id}`, error: true });
      return;
    }
    const transfer = { name, size, clipboard, received: 0, percent: -1, pending: [], pendingBytes: 0, writeQueued: false };
    this.incoming.set(id, transfer);
    this.incomingChain = this.incomingChain.then(() =>
      this.invoke('file_begin', { id, name, size, purpose: purpose ?? null }).catch(() => {
        if (this.incoming.get(id) === transfer) this.rejectIncoming(id);
      }));
  }

  fileComplete({ id, sha256 }) {
    this.incomingChain = this.incomingChain.then(async () => {
      const transfer = this.incoming.get(id);
      if (!transfer) return;
      // Everything received goes to disk before the check.
      while (transfer.pending.length && this.incoming.get(id) === transfer) await this.writePending(id, transfer);
      if (this.incoming.get(id) !== transfer) return; // failed meanwhile
      this.dropIncoming(id);
      try {
        const result = await this.invoke('file_finish', { id, sha256 });
        if (result.clipboard) {
          this.toast(t('clipboardImage'));
        } else {
          this.toast(t('received', { name: transfer.name }), {
            id: `in-${id}`,
            action: { label: t('show'), run: () => this.invoke('reveal_file', { path: result.path }) },
          });
        }
      } catch {
        if (!transfer.clipboard) this.toast(t('receiveFailed', { name: transfer.name }), { id: `in-${id}`, error: true });
      }
    });
  }

  fileCancel(id) {
    if (this.sending?.id === id) {
      this.sending.cancelled = true;
      return;
    }
    // Refused after our `complete` went out (bad checksum, no space on the Mac).
    const index = this.finished.findIndex((f) => f.id === id);
    if (index >= 0) {
      const [done] = this.finished.splice(index, 1);
      done.refused = true;
      if (!done.quiet) this.toast(t('sendRefused', { name: done.name }), { id: `out-${id}`, error: true });
      return;
    }
    const transfer = this.dropIncoming(id);
    if (!transfer) return;
    this.invoke('file_abort', { id });
    if (!transfer.clipboard) this.toast(t('receiveFailed', { name: transfer.name }), { id: `in-${id}`, error: true });
  }

  rejectIncoming(id) {
    const transfer = this.dropIncoming(id);
    this.invoke('file_abort', { id });
    if (this.filesChannel?.readyState === 'open') this.filesChannel.send(JSON.stringify(files.cancel(id)));
    if (transfer && !transfer.clipboard) this.toast(t('receiveFailed', { name: transfer.name }), { id: `in-${id}`, error: true });
  }

  // MARK: End

  /** Closes everything here; `reason` is passed on to the app unless the app ended it. */
  end(reason) {
    if (this.ended) return;
    this.ended = true;
    this.releaseAll();
    clearInterval(this.clipboardTimer);
    cancelAnimationFrame(this.frame);
    this.listeners.forEach((remove) => remove());
    for (const id of [...this.incoming.keys()]) {
      this.dropIncoming(id);
      this.invoke('file_abort', { id });
    }
    try { this.pc?.close(); } catch { /* already closed */ }
    this.el.video.srcObject = null;
    if (reason) this.onEnd(reason);
  }
}
