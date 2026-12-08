// "This PC" card: let other devices control this PC (Windows host, D32). The Rust plugin `host`
// does the network, pairing, picture and input; this file shows its state and asks the user.

import { t } from './i18n.js';

const tauri = window.__TAURI__;
const invoke = (command, args) => tauri.core.invoke(`plugin:host|${command}`, args);
const listen = (event, handler) => tauri.event.listen(event, (e) => handler(e.payload));
const $ = (id) => document.getElementById(id);

let ui = null;
let state = null;
/** The connection whose number comparison is open, so only that dialog is closed. */
let asking = null;

/** `helpers`: { modal, toast } from app.js. */
export async function initHost(helpers) {
  ui = helpers;
  $('host-enabled').addEventListener('change', async (e) => {
    const enabled = e.target.checked;
    if (enabled && !state?.authenticatorSet) {
      e.target.checked = false;
      ui.toast(t('hostNeedsAuthenticator'), { error: true });
      startSetup();
      return;
    }
    try {
      render(await invoke('set_enabled', { enabled }));
    } catch (error) {
      e.target.checked = false;
      ui.toast(t('hostStartFailed', { detail: String(error) }), { error: true });
    }
  });
  $('host-requires-code').addEventListener('change', async (e) => {
    await invoke('set_requires_code', { requires: e.target.checked });
    refresh();
  });
  $('host-setup').addEventListener('click', startSetup);
  $('host-setup-cancel').addEventListener('click', () => { $('host-setup-panel').hidden = true; });
  $('host-setup-form').addEventListener('submit', confirmSetup);
  $('host-end-session').addEventListener('click', () => invoke('end_session'));
  $('host-unlock').addEventListener('click', async () => { await invoke('unlock_pairing'); refresh(); });

  await listen('host-pairing', askPairing);
  await listen('host-pairing-ended', (e) => {
    if (asking === e.connection) ui.closeModal();
  });
  await listen('host-session-started', (e) => {
    ui.toast(t('hostSessionStarted', { name: e.name }), { id: 'host-session' });
    refresh();
  });
  await listen('host-session-ended', () => {
    ui.toast(t('hostSessionEnded'), { id: 'host-session' });
    refresh();
  });
  await listen('host-devices-changed', refresh);
  await listen('host-log', (e) => {
    if (e.event === 'lockedOut') ui.toast(t('hostLockedOut'), { error: true });
    refresh();
  });
  refresh();
}

export function refreshHost() {
  return refresh();
}

async function refresh() {
  try {
    render(await invoke('status'));
  } catch (error) {
    console.warn('host status', error);
  }
}

function render(s) {
  state = s;
  $('host-enabled').checked = s.enabled;
  $('host-requires-code').checked = s.requiresCode;
  $('host-setup').textContent = s.authenticatorSet ? t('hostResetAuthenticator') : t('hostSetupAuthenticator');
  let status;
  if (!s.enabled) status = t('hostOff');
  else if (s.session) status = t('hostInSession', { name: s.session.name });
  else if (s.listening) status = t('hostReady', { name: s.name });
  else status = t('hostStarting');
  $('host-status').textContent = status;
  $('host-session-row').hidden = !s.session;
  $('host-unlock').hidden = !(s.pairingLockedSeconds > 0);
  const list = $('host-devices');
  list.replaceChildren(...s.devices.map((device) => {
    const li = document.createElement('li');
    const name = document.createElement('span');
    name.className = 'name grow';
    name.textContent = device.name;
    const remove = document.createElement('button');
    remove.className = 'secondary';
    remove.textContent = t('remove');
    remove.onclick = async () => {
      const choice = await ui.modal({
        title: device.name,
        text: t('hostRemoveConfirm', { name: device.name }),
        actions: [{ label: t('cancel'), value: null }, { label: t('remove'), value: 'remove', danger: true }],
      });
      if (choice === 'remove') await invoke('remove_device', { id: device.id });
    };
    li.append(name, remove);
    return li;
  }));
  $('host-devices-empty').hidden = s.devices.length > 0;
}

async function startSetup() {
  try {
    const setup = await invoke('setup_authenticator');
    // The SVG comes from our own QR encoder in Rust, not from the network.
    $('host-qr').innerHTML = setup.qrSvg;
    $('host-secret').textContent = setup.secret.replace(/(.{4})/g, '$1 ').trim();
    $('host-setup-code').value = '';
    $('host-setup-error').hidden = true;
    $('host-setup-panel').hidden = false;
    $('host-setup-code').focus();
  } catch (error) {
    ui.toast(String(error), { error: true });
  }
}

async function confirmSetup(e) {
  e.preventDefault();
  const code = $('host-setup-code').value.replace(/\D/g, '');
  try {
    await invoke('confirm_authenticator', { code });
    $('host-setup-panel').hidden = true;
    ui.toast(t('hostAuthenticatorSet'));
    refresh();
  } catch {
    $('host-setup-error').textContent = t('hostWrongCode');
    $('host-setup-error').hidden = false;
  }
}

/** A device paired with the right code; both sides show the same number, the user compares. */
async function askPairing(e) {
  asking = e.connection;
  const choice = await ui.modal({
    title: t('hostPairTitle'),
    text: t('hostPairHint', { name: e.name }),
    code: e.code,
    actions: [{ label: t('differs'), value: 'no', danger: true }, { label: t('matches'), value: 'yes', primary: true }],
  });
  if (asking === e.connection) asking = null;
  if (choice === null) return; // replaced or the device gave up
  await invoke('confirm_pairing', { connection: e.connection, matches: choice === 'yes' });
  refresh();
}
