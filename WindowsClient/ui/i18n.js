// UI texts in English, German and Spanish (D23: English in code, translations alongside).

const TEXTS = {
  en: {
    appName: 'MacRemote',
    consentTitle: 'Before you start',
    consentBody: 'MacRemote controls your Mac from this PC. Please read and accept the terms of use and the privacy policy.',
    terms: 'Terms of use', privacy: 'Privacy policy', accept: 'Accept', quit: 'Quit',
    yourMacs: 'Your Macs', noMacs: 'No Mac paired yet. Macs with MacRemote in this network appear below.',
    nearby: 'In this network', noNearby: 'Searching for Macs with MacRemote…',
    connect: 'Connect', pair: 'Pair', remove: 'Remove', wake: 'Wake', cancel: 'Cancel', ok: 'OK', close: 'Close',
    removeConfirm: 'Remove “{name}”? You will have to pair again.',
    wakeSent: 'Wake-up packet sent. The Mac needs a moment.',
    badgeLan: 'Network', badgeOnline: 'Internet', badgeOffline: 'Offline',
    pairInternet: 'Pair over the internet…',
    pairInternetTitle: 'Pair over the internet',
    pairInternetHint: 'The MacRemote ID is shown on the Mac in the MacRemote menu under “Pair over the internet”.',
    macId: 'MacRemote ID',
    codeTitle: 'Authenticator code',
    codeHint: 'Enter the 6-digit code from the authenticator app you set up for “{name}”.',
    code: 'Code',
    compareTitle: 'Compare the number',
    compareHereHint: 'Does the Mac show the same number?',
    compareThereHint: 'Check that the Mac shows the same number and confirm it there.',
    matches: 'Same number', differs: 'Different',
    waitingForMac: 'Waiting for confirmation on the Mac…',
    connecting: 'Connecting to {name}…', connectingPair: 'Connecting…',
    pairedWith: 'Paired with “{name}”.',
    icloud: 'Internet access (iCloud)',
    icloudUnconfigured: 'This build has no internet access configured. Connections work in the local network.',
    icloudSignedOut: 'Sign in with your Apple ID to reach your Mac over the internet. Use the same Apple ID as on the Mac.',
    icloudReady: 'Signed in. Macs can be reached over the internet.',
    icloudError: 'iCloud problem: {message}',
    signIn: 'Sign in with Apple ID', signOut: 'Sign out',
    settings: 'Settings',
    ctrlAsCommand: 'Ctrl acts as ⌘ (Ctrl+C copies on the Mac)',
    captureSystemKeys: 'Send Windows key, Alt+Tab and Ctrl+Esc to the Mac',
    syncClipboard: 'Share the clipboard with the Mac',
    language: 'Language', languageSystem: 'Like Windows',
    portable: 'portable', version: 'Version {version}',
    // Session
    displays: 'Display', sendFile: 'Send file…', fullscreen: 'Full screen', disconnect: 'Disconnect',
    sendKeys: 'Keys', ctrlAltDel: 'Lock screen (⌃⌘Q)', cmdTab: '⌘ Tab', cmdSpace: '⌘ Space', missionControl: 'Mission Control',
    altTab: 'Alt Tab', startMenu: 'Start menu (Win)', taskManager: 'Task Manager (Ctrl+Shift+Esc)', winLock: 'Lock screen (Win+L)',
    screenLocked: 'The Mac’s screen is locked. Type your Mac password to unlock it.',
    route_lan: 'Local network', route_relay: 'Internet',
    sending: 'Sending “{name}” … {percent} %', sent: '“{name}” sent.', sendFailed: 'Sending “{name}” failed.',
    receiving: 'Receiving “{name}” … {percent} %', received: '“{name}” saved in Downloads.', show: 'Show',
    receiveFailed: 'Receiving “{name}” failed.', clipboardImage: 'Image from the Mac is on the clipboard.',
    tooLarge: 'The file is too large (at most 20 GB).',
    dropHint: 'Drop files to send them to the Mac',
    waitingVideo: 'Waiting for the picture…',
    // End reasons
    end_wrongHost: 'This is not the paired Mac. Connection aborted for safety.',
    end_handshake: 'The secure connection to the Mac failed.',
    end_unreachable: 'The Mac could not be reached.',
    end_connectionLost: 'The connection to the Mac was lost.',
    end_pairingAborted: 'Pairing was aborted.',
    end_macNotIdentified: 'The Mac could not be verified. Pairing aborted for safety.',
    end_macIdTaken: 'A different Mac with this ID is already paired. Remove it first.',
    end_pairingCancelled: 'Pairing cancelled.',
    end_rejected: 'The Mac declined the connection.',
    end_macEnded: 'The Mac ended the session.',
    end_noRoute: 'The Mac is neither in this network nor reachable over the internet.',
    end_notPaired: 'This Mac is not paired.',
    end_pairingTimedOut: 'The Mac did not answer in time.',
    end_invalidMacId: 'That MacRemote ID is not valid.',
    end_relayNotReady: 'Sign in with your Apple ID first.',
    end_unknownMac: 'No Mac with this MacRemote ID was found. Is internet pairing turned on at the Mac?',
    end_videoFailed: 'The picture connection to the Mac failed.',
    // Denial reasons (DenialReason in the kit)
    deny_pairingCodeMissing: 'Enter the code from your authenticator app to pair.',
    deny_wrongCode: 'Wrong code.',
    deny_codeReused: 'This code has already been used. Please wait for the next one.',
    deny_lockedOut: 'Too many failed attempts. Please wait {minutes} minutes.',
    deny_pairingBusy: 'Another pairing is already waiting on the Mac. Please try again in a moment.',
    deny_pairingTimedOut: 'Pairing timed out.',
    deny_rejectedOnMac: 'Declined on the Mac.',
    deny_deviceIDTaken: 'This device ID is already paired with a different device on the Mac.',
    deny_notPaired: 'This device is not (or no longer) paired with the Mac.',
    deny_sessionExpired: 'Session expired. Please enter the code again.',
    deny_macNotReady: 'Mac not ready.',
    // Notices (HostNotice in the kit)
    notice_captureNotPermitted: 'The Mac has not yet allowed MacRemote to record the screen (System Settings → Privacy & Security).',
    notice_captureFailed: 'Screen recording failed on the Mac: {detail}',
    notice_fileSavedOnMac: '“{name}” is on the Mac in Downloads › MacRemote.',
    notice_hostWindowsLocalOnly: 'MacRemote’s own windows on the Mac can only be used by someone at the Mac.',
  },
  de: {
    consentTitle: 'Bevor es losgeht',
    consentBody: 'MacRemote steuert deinen Mac von diesem PC aus. Bitte lies die Nutzungsbedingungen und die Datenschutzerklärung und stimme zu.',
    terms: 'Nutzungsbedingungen', privacy: 'Datenschutzerklärung', accept: 'Zustimmen', quit: 'Beenden',
    yourMacs: 'Deine Macs', noMacs: 'Noch kein Mac gekoppelt. Macs mit MacRemote in diesem Netzwerk erscheinen unten.',
    nearby: 'In diesem Netzwerk', noNearby: 'Suche nach Macs mit MacRemote …',
    connect: 'Verbinden', pair: 'Koppeln', remove: 'Entfernen', wake: 'Aufwecken', cancel: 'Abbrechen', ok: 'OK', close: 'Schließen',
    removeConfirm: '„{name}“ entfernen? Danach musst du neu koppeln.',
    wakeSent: 'Weckpaket gesendet. Der Mac braucht einen Moment.',
    badgeLan: 'Netzwerk', badgeOnline: 'Internet', badgeOffline: 'Offline',
    pairInternet: 'Über das Internet koppeln …',
    pairInternetTitle: 'Über das Internet koppeln',
    pairInternetHint: 'Die MacRemote-ID steht auf dem Mac im MacRemote-Menü unter „Über das Internet koppeln“.',
    macId: 'MacRemote-ID',
    codeTitle: 'Authenticator-Code',
    codeHint: 'Gib den 6-stelligen Code aus der Authenticator-App ein, die du für „{name}“ eingerichtet hast.',
    code: 'Code',
    compareTitle: 'Zahl vergleichen',
    compareHereHint: 'Zeigt der Mac dieselbe Zahl?',
    compareThereHint: 'Prüfe, ob der Mac dieselbe Zahl zeigt, und bestätige dort.',
    matches: 'Gleiche Zahl', differs: 'Andere Zahl',
    waitingForMac: 'Warte auf die Bestätigung am Mac …',
    connecting: 'Verbinde mit {name} …', connectingPair: 'Verbinde …',
    pairedWith: 'Mit „{name}“ gekoppelt.',
    icloud: 'Zugriff über das Internet (iCloud)',
    icloudUnconfigured: 'In diesem Build ist kein Internetzugang eingerichtet. Verbindungen im lokalen Netzwerk funktionieren.',
    icloudSignedOut: 'Melde dich mit deiner Apple-ID an, um den Mac über das Internet zu erreichen. Nimm dieselbe Apple-ID wie auf dem Mac.',
    icloudReady: 'Angemeldet. Macs sind über das Internet erreichbar.',
    icloudError: 'Problem mit iCloud: {message}',
    signIn: 'Mit Apple-ID anmelden', signOut: 'Abmelden',
    settings: 'Einstellungen',
    ctrlAsCommand: 'Strg wirkt als ⌘ (Strg+C kopiert auf dem Mac)',
    captureSystemKeys: 'Windows-Taste, Alt+Tab und Strg+Esc an den Mac senden',
    syncClipboard: 'Zwischenablage mit dem Mac teilen',
    language: 'Sprache', languageSystem: 'Wie Windows',
    portable: 'portabel', version: 'Version {version}',
    displays: 'Bildschirm', sendFile: 'Datei senden …', fullscreen: 'Vollbild', disconnect: 'Trennen',
    sendKeys: 'Tasten', ctrlAltDel: 'Bildschirm sperren (⌃⌘Q)', cmdTab: '⌘ Tab', cmdSpace: '⌘ Leertaste', missionControl: 'Mission Control',
    altTab: 'Alt Tab', startMenu: 'Startmenü (Win)', taskManager: 'Task-Manager (Strg+Umschalt+Esc)', winLock: 'Bildschirm sperren (Win+L)',
    screenLocked: 'Der Bildschirm des Macs ist gesperrt. Tippe dein Mac-Passwort, um ihn zu entsperren.',
    route_lan: 'Lokales Netzwerk', route_relay: 'Internet',
    sending: 'Sende „{name}“ … {percent} %', sent: '„{name}“ gesendet.', sendFailed: 'Senden von „{name}“ fehlgeschlagen.',
    receiving: 'Empfange „{name}“ … {percent} %', received: '„{name}“ in Downloads gespeichert.', show: 'Zeigen',
    receiveFailed: 'Empfang von „{name}“ fehlgeschlagen.', clipboardImage: 'Bild vom Mac liegt in der Zwischenablage.',
    tooLarge: 'Die Datei ist zu groß (höchstens 20 GB).',
    dropHint: 'Dateien hier ablegen, um sie an den Mac zu senden',
    waitingVideo: 'Warte auf das Bild …',
    end_wrongHost: 'Das ist nicht der gekoppelte Mac. Verbindung zur Sicherheit abgebrochen.',
    end_handshake: 'Die sichere Verbindung zum Mac ist fehlgeschlagen.',
    end_unreachable: 'Der Mac ist nicht erreichbar.',
    end_connectionLost: 'Die Verbindung zum Mac ist abgebrochen.',
    end_pairingAborted: 'Das Koppeln wurde abgebrochen.',
    end_macNotIdentified: 'Der Mac ließ sich nicht prüfen. Koppeln zur Sicherheit abgebrochen.',
    end_macIdTaken: 'Ein anderer Mac mit dieser ID ist schon gekoppelt. Entferne ihn zuerst.',
    end_pairingCancelled: 'Koppeln abgebrochen.',
    end_rejected: 'Der Mac hat die Verbindung abgelehnt.',
    end_macEnded: 'Der Mac hat die Sitzung beendet.',
    end_noRoute: 'Der Mac ist weder in diesem Netzwerk noch über das Internet erreichbar.',
    end_notPaired: 'Dieser Mac ist nicht gekoppelt.',
    end_pairingTimedOut: 'Der Mac hat nicht rechtzeitig geantwortet.',
    end_invalidMacId: 'Diese MacRemote-ID ist ungültig.',
    end_relayNotReady: 'Melde dich zuerst mit deiner Apple-ID an.',
    end_unknownMac: 'Kein Mac mit dieser MacRemote-ID gefunden. Ist das Koppeln über das Internet am Mac eingeschaltet?',
    end_videoFailed: 'Die Bildverbindung zum Mac ist fehlgeschlagen.',
    deny_pairingCodeMissing: 'Gib zum Koppeln den Code aus deiner Authenticator-App ein.',
    deny_wrongCode: 'Falscher Code.',
    deny_codeReused: 'Dieser Code wurde schon benutzt. Bitte warte auf den nächsten.',
    deny_lockedOut: 'Zu viele Fehlversuche. Bitte warte {minutes} Minuten.',
    deny_pairingBusy: 'Am Mac wartet schon eine andere Kopplung. Bitte versuche es gleich noch einmal.',
    deny_pairingTimedOut: 'Zeit für das Koppeln abgelaufen.',
    deny_rejectedOnMac: 'Am Mac abgelehnt.',
    deny_deviceIDTaken: 'Diese Geräte-ID ist am Mac schon mit einem anderen Gerät gekoppelt.',
    deny_notPaired: 'Dieses Gerät ist nicht (mehr) mit dem Mac gekoppelt.',
    deny_sessionExpired: 'Sitzung abgelaufen. Bitte gib den Code erneut ein.',
    deny_macNotReady: 'Mac nicht bereit.',
    notice_captureNotPermitted: 'Der Mac hat MacRemote die Bildschirmaufnahme noch nicht erlaubt (Systemeinstellungen → Datenschutz & Sicherheit).',
    notice_captureFailed: 'Bildschirmaufnahme auf dem Mac fehlgeschlagen: {detail}',
    notice_fileSavedOnMac: '„{name}“ liegt auf dem Mac in Downloads › MacRemote.',
    notice_hostWindowsLocalOnly: 'Die eigenen Fenster von MacRemote auf dem Mac kann nur bedienen, wer am Mac sitzt.',
  },
  es: {
    consentTitle: 'Antes de empezar',
    consentBody: 'MacRemote controla tu Mac desde este PC. Lee y acepta las condiciones de uso y la política de privacidad.',
    terms: 'Condiciones de uso', privacy: 'Política de privacidad', accept: 'Aceptar', quit: 'Salir',
    yourMacs: 'Tus Macs', noMacs: 'Aún no hay ningún Mac vinculado. Los Macs con MacRemote en esta red aparecen abajo.',
    nearby: 'En esta red', noNearby: 'Buscando Macs con MacRemote…',
    connect: 'Conectar', pair: 'Vincular', remove: 'Eliminar', wake: 'Despertar', cancel: 'Cancelar', ok: 'OK', close: 'Cerrar',
    removeConfirm: '¿Eliminar «{name}»? Tendrás que vincularlo de nuevo.',
    wakeSent: 'Paquete de activación enviado. El Mac necesita un momento.',
    badgeLan: 'Red', badgeOnline: 'Internet', badgeOffline: 'Sin conexión',
    pairInternet: 'Vincular por internet…',
    pairInternetTitle: 'Vincular por internet',
    pairInternetHint: 'El ID de MacRemote aparece en el Mac, en el menú de MacRemote, en «Vincular por internet».',
    macId: 'ID de MacRemote',
    codeTitle: 'Código del autenticador',
    codeHint: 'Introduce el código de 6 dígitos de la app de autenticación que configuraste para «{name}».',
    code: 'Código',
    compareTitle: 'Comparar el número',
    compareHereHint: '¿Muestra el Mac el mismo número?',
    compareThereHint: 'Comprueba que el Mac muestra el mismo número y confírmalo allí.',
    matches: 'Mismo número', differs: 'Distinto',
    waitingForMac: 'Esperando la confirmación en el Mac…',
    connecting: 'Conectando con {name}…', connectingPair: 'Conectando…',
    pairedWith: 'Vinculado con «{name}».',
    icloud: 'Acceso por internet (iCloud)',
    icloudUnconfigured: 'Esta versión no tiene acceso por internet configurado. Las conexiones en la red local funcionan.',
    icloudSignedOut: 'Inicia sesión con tu Apple ID para llegar a tu Mac por internet. Usa el mismo Apple ID que en el Mac.',
    icloudReady: 'Sesión iniciada. Los Macs son accesibles por internet.',
    icloudError: 'Problema con iCloud: {message}',
    signIn: 'Iniciar sesión con Apple ID', signOut: 'Cerrar sesión',
    settings: 'Ajustes',
    ctrlAsCommand: 'Ctrl actúa como ⌘ (Ctrl+C copia en el Mac)',
    captureSystemKeys: 'Enviar la tecla Windows, Alt+Tab y Ctrl+Esc al Mac',
    syncClipboard: 'Compartir el portapapeles con el Mac',
    language: 'Idioma', languageSystem: 'Como Windows',
    portable: 'portátil', version: 'Versión {version}',
    displays: 'Pantalla', sendFile: 'Enviar archivo…', fullscreen: 'Pantalla completa', disconnect: 'Desconectar',
    sendKeys: 'Teclas', ctrlAltDel: 'Bloquear pantalla (⌃⌘Q)', cmdTab: '⌘ Tab', cmdSpace: '⌘ Espacio', missionControl: 'Mission Control',
    altTab: 'Alt Tab', startMenu: 'Menú Inicio (Win)', taskManager: 'Administrador de tareas (Ctrl+Mayús+Esc)', winLock: 'Bloquear pantalla (Win+L)',
    screenLocked: 'La pantalla del Mac está bloqueada. Escribe la contraseña del Mac para desbloquearla.',
    route_lan: 'Red local', route_relay: 'Internet',
    sending: 'Enviando «{name}» … {percent} %', sent: '«{name}» enviado.', sendFailed: 'No se pudo enviar «{name}».',
    receiving: 'Recibiendo «{name}» … {percent} %', received: '«{name}» guardado en Descargas.', show: 'Mostrar',
    receiveFailed: 'No se pudo recibir «{name}».', clipboardImage: 'La imagen del Mac está en el portapapeles.',
    tooLarge: 'El archivo es demasiado grande (máximo 20 GB).',
    dropHint: 'Suelta archivos para enviarlos al Mac',
    waitingVideo: 'Esperando la imagen…',
    end_wrongHost: 'Este no es el Mac vinculado. Conexión cancelada por seguridad.',
    end_handshake: 'Falló la conexión segura con el Mac.',
    end_unreachable: 'No se puede acceder al Mac.',
    end_connectionLost: 'Se perdió la conexión con el Mac.',
    end_pairingAborted: 'Se canceló la vinculación.',
    end_macNotIdentified: 'No se pudo verificar el Mac. Vinculación cancelada por seguridad.',
    end_macIdTaken: 'Ya hay otro Mac vinculado con este ID. Elimínalo primero.',
    end_pairingCancelled: 'Vinculación cancelada.',
    end_rejected: 'El Mac rechazó la conexión.',
    end_macEnded: 'El Mac terminó la sesión.',
    end_noRoute: 'El Mac no está en esta red ni es accesible por internet.',
    end_notPaired: 'Este Mac no está vinculado.',
    end_pairingTimedOut: 'El Mac no respondió a tiempo.',
    end_invalidMacId: 'Ese ID de MacRemote no es válido.',
    end_relayNotReady: 'Primero inicia sesión con tu Apple ID.',
    end_unknownMac: 'No se encontró ningún Mac con ese ID de MacRemote. ¿Está activada la vinculación por internet en el Mac?',
    end_videoFailed: 'Falló la conexión de imagen con el Mac.',
    deny_pairingCodeMissing: 'Introduce el código de tu app de autenticación para vincular.',
    deny_wrongCode: 'Código incorrecto.',
    deny_codeReused: 'Este código ya se ha usado. Espera al siguiente.',
    deny_lockedOut: 'Demasiados intentos fallidos. Espera {minutes} minutos.',
    deny_pairingBusy: 'Ya hay otra vinculación esperando en el Mac. Inténtalo de nuevo en un momento.',
    deny_pairingTimedOut: 'Se agotó el tiempo de vinculación.',
    deny_rejectedOnMac: 'Rechazado en el Mac.',
    deny_deviceIDTaken: 'Este ID de dispositivo ya está vinculado con otro dispositivo en el Mac.',
    deny_notPaired: 'Este dispositivo no está (o ya no está) vinculado con el Mac.',
    deny_sessionExpired: 'La sesión ha caducado. Introduce el código de nuevo.',
    deny_macNotReady: 'El Mac no está listo.',
    notice_captureNotPermitted: 'El Mac aún no ha permitido a MacRemote grabar la pantalla (Ajustes del Sistema → Privacidad y seguridad).',
    notice_captureFailed: 'Falló la grabación de pantalla en el Mac: {detail}',
    notice_fileSavedOnMac: '«{name}» está en el Mac en Descargas › MacRemote.',
    notice_hostWindowsLocalOnly: 'Las ventanas propias de MacRemote en el Mac solo puede usarlas quien esté frente al Mac.',
  },
};

export const LANGUAGES = ['en', 'de', 'es'];
let language = 'en';

export function setLanguage(preferred) {
  const system = (navigator.language || 'en').slice(0, 2).toLowerCase();
  const wanted = preferred || system;
  language = LANGUAGES.includes(wanted) ? wanted : 'en';
  document.documentElement.lang = language;
  return language;
}

export function currentLanguage() {
  return language;
}

/** Text for `key` with `{name}` placeholders; falls back to English, then to the key itself. */
export function t(key, args = {}) {
  const text = TEXTS[language][key] ?? TEXTS.en[key] ?? key;
  return text.replace(/\{(\w+)\}/g, (_, name) => (args[name] ?? `{${name}}`).toString());
}

export function has(key) {
  return key in TEXTS.en;
}

/** A refusal (`key` from the Mac) in our language, or the Mac's own text for unknown ids. */
export function denialText(key, fallback) {
  if (key && has(`deny_${key.id}`) && (key.id !== 'lockedOut' || key.minutes != null)) return t(`deny_${key.id}`, key);
  return fallback || t('end_rejected');
}

export function noticeText(key, fallback) {
  if (key && has(`notice_${key.id}`)) return t(`notice_${key.id}`, { detail: key.detail ?? '', name: key.name ?? '' });
  return fallback ?? '';
}

export function endText(event) {
  if (event.reason === 'denied') return denialText(event.key, event.text);
  return has(`end_${event.reason}`) ? t(`end_${event.reason}`) : event.reason;
}

/** Fills `data-t` elements of a subtree. */
export function translate(root = document) {
  root.querySelectorAll('[data-t]').forEach((el) => { el.textContent = t(el.dataset.t); });
  root.querySelectorAll('[data-t-title]').forEach((el) => { el.title = t(el.dataset.tTitle); });
  root.querySelectorAll('[data-t-placeholder]').forEach((el) => { el.placeholder = t(el.dataset.tPlaceholder); });
}
