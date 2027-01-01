# Secure pairing by QR code and link

## Problem

A phone needs the Bridge's API key, a long-term secret that allows running
commands on the host. Before this change the key reached the phone in a QR
code, a link, or by hand, and was then sent as `?token=<key>` on every
connection. Over plain `ws://`, anyone on the network could read it.
Links and QR codes no longer carry the key, which left typing it.

## Goals

- Scanning a QR code with the scanner inside the app needs nothing else.
- A link opened from outside the app carries no secret. Somebody at the Bridge
  has to allow the device.
- The API key never crosses an unencrypted network, neither while pairing nor
  while connecting, when both sides are new enough.
- Existing users, older apps and older Bridges keep connecting.

## Pairing

Both ways end in an ephemeral X25519 key agreement. HKDF-SHA256 derives a key
from it, and AES-256-GCM seals the API key. All primitives come from
`node:crypto` and the Dart packages `cryptography` and `crypto`; nothing here
implements one. `packages/bridge/src/pairing-vectors.json` holds vectors that
both sides are tested against.

### One-time QR code (in-app scanner)

The QR text is `1*SOZORO*<secret>*<base64url(wsUrl)>`. It is deliberately not
a URL: a camera app cannot hand it to another app. The app accepts it only
from its own scanner.

1. The app sends `POST /pair/redeem` with the ticket ID (derived from the
   secret), its public key, and an HMAC of that key made with the secret.
2. The Bridge checks the HMAC and answers with its public key and the box. The
   box key depends on both the key agreement and the secret, so a third party
   can neither read the answer nor make one up.

The secret has 128 bits, lasts 10 minutes and works for one device. The same
device may repeat its request if the answer got lost.

### Code (link or typed address)

1. `POST /pair/request`: the app sends its public key. The Bridge answers with
   its own and a commitment to a nonce.
2. `POST /pair/confirm`: the app sends its nonce, and the Bridge reveals the
   committed one. Both derive a 6-digit code from keys and nonces.
3. The app shows the code. A person types it at the Bridge, with
   `sozoro-bridge approve` or in "Bridge on this Mac".
4. `POST /pair/result`: once approved, the app receives the box.

The code is typed rather than compared, so it cannot be approved by habit. The
Bridge never prints or logs it. If someone sits in between, the two sides have
different codes and the approval fails. The commitment stops them from
searching for keys that give a matching code, which leaves one chance in a
million per attempt.

Limits: 5 minutes per request, 8 waiting requests, 10 new requests per minute
in total, and a request is dropped after 5 wrong codes.

`/pair/*` refuses requests with an `Origin` header (web pages), and answers
`409` when the Bridge has no API key.

## Connecting without sending the key

On plain `ws`/`http` to anything but loopback, the app first asks
`GET /auth/challenge` for a nonce and then proves that it knows the key:

- WebSocket: `?auth_nonce=<nonce>&auth_proof=<HMAC-SHA256>` instead of
  `?token=`.
- HTTP: `Authorization: Sozoro-Proof <nonce>.<proof>`, bound to method and
  path.

A nonce lasts 60 seconds and works once. Close code `4002` means the nonce was
stale (for example after a Bridge restart) and the app reconnects; `4001`
still means a wrong key. Every connection of the app that holds a key goes
through `BridgeKeyProof`, including the prompt history sync. Use it, not
`WebSocketChannel.connect`, for new ones.

`wss://` and loopback (which includes SSH tunnels) keep using `?token=`.

## Local management

| Interface | Purpose |
|---|---|
| `POST /admin/pairing/tickets` | issue a one-time QR secret |
| `GET /admin/pairing/requests?ticket=<id>` | waiting devices, and whether that ticket is `active`, `redeemed` or `unknown` |
| `POST /admin/pairing/approve` | `{code}` |
| `POST /admin/pairing/reject` | `{id}` |
| `sozoro-bridge qr` | one-time QR code |
| `sozoro-bridge qr --link` | address-only QR code and link |
| `sozoro-bridge qr --show-api-key` | also print the API key |
| `sozoro-bridge approve [<code>]` | allow a waiting device |

`/admin/*` is guarded as described in
[local-bridge-management.md](local-bridge-management.md). A paired phone
cannot approve other devices.

The CLI treats only a `404` as an older Bridge. Any other failure ends with an
error. The key is printed only with `--show-api-key`, for older Bridges too.

## Compatibility

| App | Bridge | Result |
|---|---|---|
| new | new | one-time QR code or code; the key is never sent over plain ws |
| new | old | as before: enter the API key; it is sent as `?token=` |
| old | new | saved machines connect as before with `?token=`. The one-time QR code is not recognised: use `qr --link` and the API key |
| old | old | unchanged |

Only a `401` or `404` to `/auth/challenge` means an old Bridge. After any other
answer (redirect, `429`, server error, malformed `200`) or a timeout the
connection fails without sending the key, and the app tries again. Once an address has
answered a challenge, the app remembers it and refuses to send the key there
again until the user enters a key for it by hand. Going back to an older
Bridge therefore requires entering the key once.

### Transition from older apps

The Bridge ships first so the new app can check for the correct Bridge
version. Saved connections continue to work. Until the app update is
available, use `npx sozoro-bridge@1 qr --link` and enter the key separately
on older devices. Only `npx sozoro-bridge@1 qr --show-api-key` displays the
key. Keep that terminal private.

## What plain ws still does not protect

This protects the API key, not the connection.

- Everything after the handshake (prompts, code, tool output) stays readable
  on the network. Somebody who can alter traffic can also take over an open
  connection and send commands through it. Use Tailscale, `wss://` or an SSH
  tunnel on networks you do not trust.
- On the first contact with an address, an attacker who can alter traffic can
  pretend to be an older Bridge and receive a key the app already has.
- A recorded proof allows guessing the key offline. Generated keys are random
  and out of reach; a short `BRIDGE_API_KEY` chosen by hand is not.
- Older apps and older Bridges still send the key itself.
- All devices share one API key. Removing a single device means rotating the
  key and pairing the others again.
