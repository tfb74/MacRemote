# Privacy Policy

As of November 1, 2026 · Version 1

**Controller:** Felix Baumann, [ADDRESS], [EMAIL]

## In short
- No account, no tracking, no ads, no analytics services.
- The provider runs no servers of his own. Screen, input, clipboard and files travel encrypted directly between your devices.
- To connect over the internet, the apps use Apple iCloud. Your Mac’s name and technical identifiers are stored in a database the provider can view (section 3).

## 1. Data on your devices
This data stays on your devices; the provider has no access:
- **Pairings:** name, device ID and public key of paired devices; the device’s own private key is kept in the Keychain.
- **Security log (Mac):** sessions, pairings and refused attempts with time and device name, at most 200 entries.
- **Received files** in the “MacRemote” folder and the apps’ **settings**.
- **Authenticator secret (Mac)** in the Keychain, if you set up an authenticator.

## 2. During a session
Screen content, mouse and keyboard input, the clipboard (if you sync it) and files you transfer travel via WebRTC directly between the iPad or iPhone and the Mac. The connection is end-to-end encrypted (DTLS/SRTP). The provider cannot see this content.

**Address discovery (STUN):** So that the devices can find each other across different networks, the apps ask STUN servers of Google (Google LLC, USA) and Cloudflare (Cloudflare, Inc., USA) for the public address. These servers receive your device’s IP address and port, but no content.

**Relay (optional):** If you set up your own Cloudflare account as a relay on the Mac, connections that cannot be made directly go through Cloudflare. The content stays encrypted; Cloudflare sees IP addresses, times and data volumes. The contractual relationship is then between you and Cloudflare.

## 3. Connecting via iCloud
For connections outside your own Wi-Fi, the apps use the app’s public database in Apple iCloud (CloudKit). It stores:
- **The Mac’s announcement:** the Mac’s name, MacRemote ID, device ID, public key and the time it was last reachable. These details are not encrypted, so that an iPad can find the Mac by its ID. They are kept as long as MacRemote Host is in use.
- **Pairing requests and connection messages:** end-to-end encrypted; they are deleted after about five minutes.

Apple processes this data as a service provider. The provider can technically view the public database (Mac name, identifiers, times – not the encrypted content) and only does so for troubleshooting or in case of abuse. Tip: if your Mac’s name contains your name, you can change it in System Settings.

Through the Apple Push Notification service, iCloud wakes the app when a new message arrives; Apple processes a device token for this.

## 4. Apple and the App Store
Apple’s privacy policy applies to download, updates and – if you allowed it – crash reports. The provider receives crash reports from Apple without your name.

## 5. Legal bases
- Art. 6(1)(b) GDPR: processing needed so that remote control works the way you use it.
- Art. 6(1)(f) GDPR: address discovery via STUN, abuse prevention and troubleshooting; the legitimate interest is a secure and working connection setup.

## 6. Transfers to third countries
Apple, Google and Cloudflare may process data in the USA. These companies are certified under the EU-U.S. Data Privacy Framework; the European Commission’s standard contractual clauses apply in addition.

## 7. Retention and deletion
- You delete pairings and the log in the apps (Unpair) or by deleting the apps.
- Connection messages in iCloud are deleted after about five minutes.
- The Mac’s announcement remains until it is next updated. If you no longer use MacRemote Host, the provider deletes it on request by email.

## 8. Your rights
You have the right of access, rectification, erasure, restriction of processing, data portability and to object to processing based on Art. 6(1)(f) GDPR. Contact the email address above. You may also lodge a complaint with a data protection supervisory authority.

## 9. Changes
If the apps change, this policy may change too. You always find the current version in both apps.
