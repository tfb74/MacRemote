// Stand-in for window.__TAURI__ so the UI can be looked at in a normal browser:
// python3 -m http.server 8765 (in ui/), then open http://localhost:8765/tests/preview.html
(() => {
  const listeners = {};
  const params = new URLSearchParams(location.search);
  const state = {
    consent: params.has('consent') ? false : true,
    settings: { ctrlAsCommand: true, captureSystemKeys: true, syncClipboard: true, language: params.get('lang') },
    relay: { status: params.get('relay') || 'signedOut' },
  };
  const emit = (event, payload) => (listeners[event] || []).forEach((h) => h({ payload }));
  window.mockEmit = emit;
  const commands = {
    app_info: () => ({ version: '0.1.0', deviceName: 'Büro-PC', deviceId: 'X', portable: true, consentAccepted: state.consent, settings: state.settings, platform: 'windows' }),
    accept_terms: () => { state.consent = true; },
    legal_text: ({ document }) => `# ${document}\n\nLorem ipsum dolor sit amet.\n\n`.repeat(8),
    save_settings: ({ settings }) => { state.settings = settings; },
    macs: () => ({
      paired: [
        { id: 'A', name: 'MacBook Pro von Felix', macId: 'ABCD-EFGH', lan: true, online: true, canWake: true },
        { id: 'B', name: 'Mac mini Büro', macId: 'JKLM-NPQR', lan: false, online: false, canWake: true },
      ],
      discovered: [{ service: 'iMac._macremote._tcp.local.', name: 'iMac Wohnzimmer', id: 'C' }],
      relay: state.relay,
    }),
    connect: () => setTimeout(() => emit('session', { type: 'needsCode' }), 600),
    pair_lan: () => setTimeout(() => emit('session', { type: 'comparing', code: '117 819', confirmHere: true, name: 'iMac' }), 600),
  };
  window.__TAURI__ = {
    core: { invoke: async (cmd, args) => { console.log('invoke', cmd, args); return commands[cmd]?.(args ?? {}) ?? null; } },
    event: { listen: async (event, handler) => { (listeners[event] ||= []).push(handler); } },
    window: { getCurrentWindow: () => ({ setTitle: async () => {}, setFullscreen: async () => {}, close: () => {} }) },
  };
})();
