// Home screen, dialogs and the session flow. Rust sends `session` events (docs/WINDOWS.md),
// this file decides what the user sees.

import { t, setLanguage, currentLanguage, translate, denialText, endText, has } from './i18n.js';
import { Session } from './session.js';
import { initHost, refreshHost } from './host.js';

const tauri = window.__TAURI__;
const invoke = (command, args, options) => tauri.core.invoke(command, args, options);
const listen = (event, handler) => tauri.event.listen(event, (e) => handler(e.payload));
const appWindow = tauri.window.getCurrentWindow();
const $ = (id) => document.getElementById(id);

let info = null;
let settings = null;
let session = null;
let earlySignals = [];
/** What the user started: { mac: {id, name}, kind: 'connect'|'pairLan'|'pairRelay' }. */
let pending = null;

// MARK: Toasts

const toastTimers = new Map();

function toast(text, { error = false, id, action, sticky = false } = {}) {
  if (!text) return;
  let el = id ? document.querySelector(`.toast[data-id="${CSS.escape(id)}"]`) : null;
  if (!el) {
    el = document.createElement('div');
    el.className = 'toast';
    if (id) el.dataset.id = id;
    $('toasts').append(el);
  }
  el.classList.toggle('error', error);
  const span = document.createElement('span');
  span.textContent = text;
  const children = [span];
  if (action) {
    const button = document.createElement('button');
    button.textContent = action.label;
    button.onclick = () => { action.run(); el.remove(); };
    children.push(button);
  }
  const close = document.createElement('button');
  close.textContent = '×';
  close.title = t('close');
  close.onclick = () => el.remove();
  children.push(close);
  el.replaceChildren(...children);
  clearTimeout(toastTimers.get(el));
  if (!sticky) toastTimers.set(el, setTimeout(() => el.remove(), action ? 12000 : error ? 9000 : 5000));
}

// MARK: Modal

let modalResolve = null;

/**
 * One dialog at a time; a new one replaces the old (the old one resolves with null).
 * options: title, text, code (big number), legal (bool), input ('code'|'pairRelay'), error,
 * spinner, actions [{label, value, primary, danger}]
 */
function modal(options) {
  closeModal(null);
  $('modal-title').textContent = options.title ?? '';
  $('modal-text').textContent = options.text ?? '';
  $('modal-text').classList.toggle('legal', !!options.legal);
  $('modal-code').hidden = !options.code;
  $('modal-code').textContent = options.code ?? '';
  const form = $('modal-form');
  form.hidden = !options.input;
  $('modal-field-macid').hidden = options.input !== 'pairRelay';
  $('modal-input').value = '';
  $('modal-macid').value = options.macId ?? '';
  $('modal-error').hidden = !options.error;
  $('modal-error').textContent = options.error ?? '';
  $('modal-spinner').hidden = !options.spinner;
  const actions = (options.actions ?? []).map((action) => {
    const button = document.createElement('button');
    button.textContent = action.label;
    button.className = action.primary ? 'primary' : action.danger ? 'secondary danger' : 'secondary';
    button.type = 'button';
    button.onclick = () => closeModal(action.value);
    return button;
  });
  $('modal-actions').replaceChildren(...actions);
  $('modal').hidden = false;
  if (options.input === 'pairRelay') $('modal-macid').focus();
  else if (options.input) $('modal-input').focus();
  else actions.at(-1)?.focus();
  return new Promise((resolve) => { modalResolve = resolve; });
}

function closeModal(value) {
  if (!modalResolve && $('modal').hidden) return;
  const resolve = modalResolve;
  modalResolve = null;
  $('modal').hidden = true;
  resolve?.(value === undefined ? null : value);
}

$('modal-form').addEventListener('submit', (e) => {
  e.preventDefault();
  closeModal('submit');
});
// Two fields: the browser does not submit on Enter by itself.
$('modal-form').addEventListener('keydown', (e) => {
  if (e.key !== 'Enter') return;
  e.preventDefault();
  if (e.target === $('modal-macid')) $('modal-input').focus();
  else closeModal('submit');
});

function digits(value) {
  return value.replace(/\D/g, '');
}

/** Asks for the authenticator code; null when cancelled. */
async function askCode(name, error, extra = {}) {
  for (;;) {
    const choice = await modal({
      title: extra.title ?? t('codeTitle'),
      text: extra.text ?? t('codeHint', { name }),
      input: extra.input ?? 'code',
      macId: extra.macId,
      error,
      actions: [{ label: t('cancel'), value: null }, { label: extra.ok ?? t('connect'), value: 'submit', primary: true }],
    });
    if (choice !== 'submit') return null;
    const code = digits($('modal-input').value);
    const macId = $('modal-macid').value.trim();
    if (code.length === 6 && (extra.input !== 'pairRelay' || macId)) return { code, macId };
    extra.macId = macId;
    error = t('deny_wrongCode');
  }
}

function progress(text) {
  modal({
    title: text,
    spinner: true,
    actions: [{ label: t('cancel'), value: 'cancel' }],
  }).then((value) => {
    if (value === 'cancel') cancelPending();
  });
}

function cancelPending() {
  pending = null;
  invoke('disconnect').catch(() => {});
}

function showError(text) {
  modal({ title: text, actions: [{ label: t('ok'), value: 'ok', primary: true }] });
}

// MARK: Start

async function start() {
  info = await invoke('app_info');
  settings = info.settings;
  setLanguage(settings.language);
  translate();
  $('device-name').textContent = info.deviceName;
  $('version').textContent = t('version', { version: info.version }) + (info.portable ? ` (${t('portable')})` : '');
  initHost({ modal, toast, closeModal: () => closeModal(null) }).catch((error) => console.warn('host', error));
  if (!info.consentAccepted) return showConsent();
  showHome();
}

async function showLegal(target, documentName) {
  target.textContent = await invoke('legal_text', { document: documentName, language: currentLanguage() });
  target.scrollTop = 0;
}

function showConsent() {
  $('consent').hidden = false;
  $('home').hidden = true;
  const tabs = document.querySelectorAll('#consent .tab');
  tabs.forEach((tab) => {
    tab.onclick = () => {
      tabs.forEach((other) => other.classList.toggle('active', other === tab));
      showLegal($('legal-text'), tab.dataset.doc);
    };
  });
  showLegal($('legal-text'), 'terms');
  $('consent-accept').onclick = async () => {
    await invoke('accept_terms');
    $('consent').hidden = true;
    showHome();
  };
  $('consent-quit').onclick = () => appWindow.close();
}

function showHome() {
  $('home').hidden = false;
  $('session').hidden = true;
  document.body.classList.remove('fs');
  appWindow.setTitle('MacRemote').catch(() => {});
  showSettings();
  refresh();
}

// MARK: Mac list

let refreshTimer = 0;

async function refresh() {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(refresh, 5000);
  if ($('home').hidden) return;
  const data = await invoke('macs');
  renderPaired(data.paired);
  renderDiscovered(data.discovered);
  renderRelay(data.relay);
}

function badge(text, kind) {
  const el = document.createElement('span');
  el.className = `badge ${kind}`;
  el.textContent = text;
  return el;
}

function button(text, onClick, className = 'secondary') {
  const el = document.createElement('button');
  el.textContent = text;
  el.className = className;
  el.onclick = onClick;
  return el;
}

function renderPaired(macs) {
  $('paired-empty').hidden = macs.length > 0;
  $('paired').replaceChildren(...macs.map((mac) => {
    const li = document.createElement('li');
    const text = document.createElement('div');
    text.className = 'grow';
    const name = document.createElement('div');
    name.className = 'name';
    name.textContent = mac.name;
    const sub = document.createElement('div');
    sub.className = 'sub';
    if (mac.lan) sub.append(badge(t('badgeLan'), 'lan'));
    if (mac.online) sub.append(badge(t('badgeOnline'), 'online'));
    if (!mac.lan && !mac.online) sub.append(badge(t('badgeOffline'), 'offline'));
    text.append(name, sub);
    li.append(text);
    if (mac.canWake && !mac.lan) li.append(button(t('wake'), () => wake(mac)));
    li.append(button(t('remove'), () => removeMac(mac), 'secondary danger'));
    li.append(button(t('connect'), () => connect(mac), 'primary'));
    li.ondblclick = (e) => { if (e.target === li || text.contains(e.target)) connect(mac); };
    return li;
  }));
}

function renderDiscovered(macs) {
  $('discovered-empty').hidden = macs.length > 0;
  $('discovered').replaceChildren(...macs.map((mac) => {
    const li = document.createElement('li');
    const name = document.createElement('div');
    name.className = 'grow name';
    name.textContent = mac.name;
    li.append(name, button(t('pair'), () => pairLan(mac), 'primary'));
    return li;
  }));
}

function renderRelay(relay) {
  const status = relay?.status ?? 'unconfigured';
  const text = {
    unconfigured: t('icloudUnconfigured'),
    signedOut: t('icloudSignedOut'),
    ready: t('icloudReady'),
    error: t('icloudError', { message: relay?.message ?? '' }),
  }[status];
  $('icloud-text').textContent = text;
  $('icloud-sign-in').hidden = !(status === 'signedOut' || status === 'error');
  $('icloud-sign-out').hidden = status !== 'ready';
  $('pair-internet').hidden = status === 'unconfigured';
}

async function wake(mac) {
  try {
    await invoke('wake_mac', { macId: mac.id });
    toast(t('wakeSent'));
  } catch (error) {
    toast(String(error), { error: true });
  }
}

async function removeMac(mac) {
  const choice = await modal({
    title: t('removeConfirm', { name: mac.name }),
    actions: [{ label: t('cancel'), value: null }, { label: t('remove'), value: 'remove', danger: true }],
  });
  if (choice === 'remove') {
    await invoke('remove_mac', { id: mac.id });
    refresh();
  }
}

// MARK: Pairing and connecting

async function connect(mac, code = null) {
  pending = { mac: { id: mac.id, name: mac.name }, kind: 'connect' };
  progress(t('connecting', { name: mac.name }));
  await invoke('connect', { macId: mac.id, code });
}

async function pairLan(discovered) {
  const answer = await askCode(discovered.name, null, { ok: t('pair') });
  if (!answer) return;
  pending = { mac: { id: discovered.id, name: discovered.name }, kind: 'pairLan' };
  progress(t('connectingPair'));
  try {
    await invoke('pair_lan', { service: discovered.service, code: answer.code });
  } catch (error) {
    pending = null;
    showError(endText({ reason: String(error) }));
  }
}

async function pairRelay(error = null, macId = '') {
  const answer = await askCode('', error, {
    title: t('pairInternetTitle'), text: t('pairInternetHint'), input: 'pairRelay', ok: t('pair'), macId,
  });
  if (!answer) return;
  pending = { mac: { id: null, name: answer.macId }, kind: 'pairRelay' };
  progress(t('connectingPair'));
  try {
    await invoke('pair_relay', { macId: answer.macId, code: answer.code });
  } catch (reason) {
    pending = null;
    const key = String(reason);
    pairRelay(has(`end_${key}`) ? t(`end_${key}`) : key, answer.macId);
  }
}

async function onSessionEvent(event) {
  switch (event.type) {
    case 'connecting':
      if (event.mac && pending) pending.mac = { id: event.mac.id, name: event.mac.name };
      break;
    case 'comparing': {
      const here = event.confirmHere;
      const choice = await modal({
        title: t('compareTitle'),
        text: here ? t('compareHereHint') : t('compareThereHint'),
        code: event.code,
        actions: here
          ? [{ label: t('differs'), value: false, danger: true }, { label: t('matches'), value: true, primary: true }]
          : [{ label: t('cancel'), value: 'cancel' }],
      });
      if (choice === true || choice === false) {
        if (choice) progress(t('waitingForMac'));
        invoke('confirm_comparison', { matches: choice });
      } else if (choice === 'cancel') {
        here ? invoke('confirm_comparison', { matches: false }) : cancelPending();
      }
      break;
    }
    case 'waitingForMac':
      progress(t('waitingForMac'));
      break;
    case 'paired':
      toast(t('pairedWith', { name: event.mac.name }));
      refresh();
      if (event.route === 'relay') {
        // Over the relay the pairing does not sign in; the Mac asks for a fresh code.
        connect(event.mac);
      } else {
        pending = { mac: { id: event.mac.id, name: event.mac.name }, kind: 'connect' };
        progress(t('connecting', { name: event.mac.name }));
      }
      break;
    case 'needsCode': {
      const mac = pending?.mac;
      if (!mac?.id) return closeModal(null);
      const error = event.key || event.reason ? denialText(event.key, event.reason) : null;
      const answer = await askCode(mac.name, error);
      if (answer) connect(mac, answer.code);
      else pending = null;
      break;
    }
    case 'accepted':
      startSession(event);
      break;
    case 'signal':
      if (session) session.handleSignal(event.message);
      else earlySignals.push(event.message);
      break;
    case 'ended':
      endSession(null);
      pending = null;
      if (event.reason === 'pairingCancelled' && $('modal').hidden) break;
      showError(endText(event));
      break;
    default:
      break;
  }
}

// MARK: Session

function startSession(event) {
  closeModal(null);
  const mac = event.mac ?? pending?.mac ?? { id: '', name: 'Mac' };
  pending = null;
  $('home').hidden = true;
  $('session').hidden = false;
  $('session-name').textContent = mac.name;
  $('session-route').textContent = t(`route_${event.route}`);
  appWindow.setTitle(`MacRemote – ${mac.name}`).catch(() => {});
  // Windows host (D32): Ctrl stays Ctrl and Win stays Win, no swap to ⌘.
  const platform = event.platform ?? 'mac';
  $('keys-menu').dataset.platform = platform;
  session = new Session({
    mac, route: event.route, platform,
    settings: { ...settings, ctrlAsCommand: settings.ctrlAsCommand && platform !== 'windows' }, invoke,
    toast,
    onEnd: (reason) => {
      invoke('disconnect').catch(() => {});
      endSession(reason);
    },
  });
  for (const message of earlySignals.splice(0)) session.handleSignal(message);
  invoke('set_key_capture', { enabled: !!settings.captureSystemKeys });
}

/** Leaves the session view; `reason` (from the session itself) is shown. */
function endSession(reason) {
  earlySignals = [];
  if (!session) return;
  const current = session;
  session = null;
  current.end(null);
  invoke('set_key_capture', { enabled: false });
  if (document.body.classList.contains('fs')) toggleFullscreen();
  showHome();
  if (reason) showError(endText({ reason }));
}

async function toggleFullscreen() {
  const on = !document.body.classList.contains('fs');
  await appWindow.setFullscreen(on).catch(() => {});
  document.body.classList.toggle('fs', on);
  $('stage').focus();
}

$('disconnect').onclick = () => {
  invoke('disconnect').catch(() => {});
  endSession(null);
};
$('fullscreen').onclick = toggleFullscreen;
$('send-file').onclick = () => $('file-input').click();
$('file-input').onchange = () => {
  for (const file of $('file-input').files) session?.sendFile(file, file.name);
  $('file-input').value = '';
};
$('keys-button').onclick = (e) => {
  e.stopPropagation();
  $('keys-menu').hidden = !$('keys-menu').hidden;
};
document.addEventListener('click', () => { $('keys-menu').hidden = true; });
document.querySelectorAll('#keys-menu [data-combo]').forEach((el) => {
  el.onclick = () => { session?.combo(el.dataset.combo); $('keys-menu').hidden = true; };
});

// MARK: Settings and iCloud

function showSettings() {
  $('set-ctrl').checked = settings.ctrlAsCommand;
  $('set-syskeys').checked = settings.captureSystemKeys;
  $('set-clipboard').checked = settings.syncClipboard;
  $('set-language').value = settings.language ?? '';
}

function saveSettings() {
  settings = {
    ctrlAsCommand: $('set-ctrl').checked,
    captureSystemKeys: $('set-syskeys').checked,
    syncClipboard: $('set-clipboard').checked,
    language: $('set-language').value || null,
  };
  invoke('save_settings', { settings });
}

['set-ctrl', 'set-syskeys', 'set-clipboard'].forEach((id) => { $(id).onchange = saveSettings; });
$('set-language').onchange = () => {
  saveSettings();
  setLanguage(settings.language);
  translate();
  $('version').textContent = t('version', { version: info.version }) + (info.portable ? ` (${t('portable')})` : '');
  refresh();
  refreshHost();
};
$('pair-internet').onclick = () => pairRelay();
$('icloud-sign-in').onclick = () => invoke('relay_sign_in').catch((error) => toast(String(error), { error: true }));
$('icloud-sign-out').onclick = () => { invoke('relay_sign_out'); refresh(); };
document.querySelectorAll('[data-show-doc]').forEach((el) => {
  el.onclick = async () => {
    const text = await invoke('legal_text', { document: el.dataset.showDoc, language: currentLanguage() });
    modal({ title: t(el.dataset.showDoc), text, legal: true, actions: [{ label: t('close'), value: 'ok', primary: true }] });
  };
});

// MARK: Events from Rust

listen('session', onSessionEvent);
listen('macs-changed', () => refresh());
listen('relay', (relay) => renderRelay(relay));
listen('syskey', (key) => session?.systemKey(key));

start().catch((error) => {
  document.body.textContent = `MacRemote could not start: ${error}`;
});
