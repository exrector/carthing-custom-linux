# Car Thing as a Muse BLE-only gadget

**Prepared:** 2026-11-27  
**Status:** research and implementation plan; no Car Thing runtime, image or device changed  
**Repository baseline:** branch `assistant-v2-whisper-streaming`, commit `5a38354`  
**Muse Gadget SDK baseline audited:** `a5f809f621c4cbdbd37336fe17e7cdb74cebf3fe` (2026-11-26)  
**Target:** a separate experimental branch first; product integration only after hardware proof

## Decision

Car Thing is a strong candidate for a Muse gadget that has no Wi-Fi connection
of its own. The phone can be the network and compute side of the product while
Car Thing remains a Bluetooth display, microphone, controller and optional
audio endpoint.

This is technically plausible because both sides already exist:

- the current Car Thing image has a live-proven Linux/Bumble BLE stack, a
  persistent iPhone bond, AMS/ANCS/CTS, input handling, microphone work and a
  native screen/UI;
- the upstream Muse Gadget SDK now contains an experimental full BLE gadget
  transport, including a phone-relayed device session, commands, token proof,
  audio, live calls, image/video/UI streams and flow control.

It is not a direct SDK drop-in. Upstream's device implementation is written for
ESP-IDF/NimBLE. Car Thing uses Linux, Python and a vendored Bumble stack. The
right project is therefore a clean-room-compatible protocol port of the
portable parts and wire contracts, not an attempt to compile the ESP32 runtime
on Car Thing.

Do not modify the current product runtime or flash QN19 until the port works in
an isolated host test and a disposable Car Thing lab mode.

## What “without internet” means

There are three distinct operating states. They must not be described as one.

### 1. Car Thing has no Wi-Fi, but the phone is online

This is the intended Muse BLE-only mode.

```text
Car Thing <-- encrypted BLE session --> Muse app on phone <-- internet --> Muse service / VM
```

Car Thing does not open TCP, TLS, WebSocket or Noise connections to the
internet. The phone owns those network connections and relays the gadget's
device session. To the remote Muse service, the session still represents the
gadget's node and credentials.

This mode can support:

- registration and the normal gadget control stream;
- `link.invoke` / `link.result` commands;
- gadget-initiated request streams;
- push-to-talk microphone capture;
- replies played or displayed on Car Thing;
- live calls, if the production Muse app enables them for the account;
- images, video or UI streams within BLE throughput and memory limits;
- token refresh by the phone, because a BLE-only gadget cannot refresh its own
  credentials over Wi-Fi.

### 2. Car Thing has no Wi-Fi and the phone is offline

The Bluetooth link can remain connected, but Muse's cloud/VM functions cannot
produce new answers. Local Car Thing functions can still work:

- clock and time supplied by iPhone CTS;
- current media metadata and control through AMS;
- notifications through ANCS, subject to the user's iOS permissions;
- local menus, settings and diagnostics;
- cached content explicitly designed for offline use;
- local voice recording or a bounded offline queue, if implemented;
- classic A2DP/AVRCP routing where the selected product mode enables it.

The UI must say “Phone offline” or “Waiting for phone internet”, not “Car Thing
Wi-Fi error”. The device has no Wi-Fi contract in this product mode.

### 3. The phone is absent or BLE is disconnected

Only local behavior remains. Muse requests cannot be sent. The device may keep
a small bounded queue, but must never imply that a request reached Muse until
the phone acknowledges it.

## Current Car Thing facts that make the project realistic

The following are already hardware-proven in this repository and should be
reused rather than reimplemented:

- custom Buildroot userspace boots on QN19;
- the Broadcom controller is initialized without BlueZ;
- Bumble owns `hci0` through `hci-socket:0`;
- a clean BLE-only iPhone pair can produce one visible device row;
- the bond survives cold boot and reconnects;
- AMS supplies app name, title, artist, album, duration, playback state,
  position, volume and supported media commands;
- ANCS and CTS work on the same iPhone connection;
- the screen, encoder and local UI work;
- microphone capture and a BLE L2CAP CoC path have already been explored in the
  assistant-v2 work;
- a separate classic A2DP/AVRCP route exists, but it is not required for the
  first Muse BLE-only milestone.

This means the first Muse experiment can be additive: one more GATT service and
one protocol engine on the already working BLE peripheral, with classic audio
kept off.

## Upstream Muse BLE transport: exact role

The audited upstream implementation is experimental and the production Muse
apps gate it. Its primary GATT service UUID is:

`65E6635D-174A-4AF0-805E-D1EDED7C2A63`

The transport is described by upstream's
`esp32/components/muse_gadget_ble/README.md` and
`protocols/mgcommands.h`. The important separation is:

- GATT and GAP integration live in the platform layer;
- command parsing, token proof, session state, flow control and codecs are
  mostly separable protocol layers;
- the phone is the BLE central and network relay;
- the gadget is a BLE peripheral and GATT server;
- before normal traffic, the phone and gadget prove possession of the same
  setup token;
- the device session can be sealed independently of BLE bonding;
- the phone refreshes credentials when the gadget holds no Wi-Fi credentials;
- the BLE-only device session carries what a Wi-Fi gadget normally exchanges
  with its VM.

Upstream currently keeps the BLE-only control stream on daemon
`POST /link-control` through the phone relay. This differs intentionally from
the newer direct Wi-Fi Gadget API route `/api/gadget/control`. A port must not
mix these two routes.

## Coexistence with AMS, ANCS and CTS

The desired connection is:

```text
iPhone (BLE central)
  |
  +-- Car Thing GATT server
  |     +-- Muse gadget service
  |     +-- Device Information / Battery if retained
  |     +-- existing pairing-facing services
  |
  +-- iPhone GATT services consumed by Car Thing
        +-- AMS
        +-- ANCS
        +-- CTS
```

GAP role and GATT role are not the same concept. On one BLE connection Car
Thing can remain the peripheral that advertises the Muse service while also
acting as a GATT client of services exposed by iOS. The current runtime already
does the latter after iPhone connects.

However, this must be proven on the actual Bumble version. Acceptance requires
one connection, one bond, one iOS Settings row and simultaneous:

- Muse service discovery and command exchange;
- AMS metadata updates;
- ANCS delivery;
- CTS time synchronization;
- encoder/media-control commands;
- reconnect after phone lock and Car Thing cold boot.

Do not introduce a second Bluetooth persona or a second pairing flow.

## Product shape

The strongest first product is not “Spotify Car Thing restored exactly as
Spotify shipped it”. It is an open Bluetooth companion for iPhone and Muse:

- Now Playing dashboard for Spotify, Apple Music, Podcasts and other AMS apps;
- physical encoder and buttons for media and Muse actions;
- push-to-talk to Muse using Car Thing's microphones;
- replies on the screen and optionally through a selected audio route;
- notifications and time supplied locally by the phone;
- no Car Thing Wi-Fi provisioning;
- no cloud account or backend owned by this project;
- open-source firmware and reproducible image.

Spotify itself still needs internet for streaming unless the Spotify app on
the phone has downloaded the content for offline playback. Car Thing does not
need to understand Spotify's private protocol: AMS exposes the current media
session and remote commands at the iOS level.

## Non-goals for the first implementation

- Do not enable classic A2DP/AVRCP in the first Muse prototype.
- Do not change the existing working bond or clear `keys.json` automatically.
- Do not flash or reboot QN19 as part of host-side protocol development.
- Do not merge the port into `carthing_runtime.py` before isolated tests pass.
- Do not implement OTA over Muse BLE in the first product.
- Do not stream the phone screen or camera in the first product.
- Do not enable unencrypted mirror/UI streams.
- Do not claim production Muse app compatibility until it is observed with the
  real account and real app.
- Do not make the device dependent on a private test APK for its normal media
  remote behavior.

## Phase 0 — preserve the baseline

1. Create a new branch from the current active branch. Do not create another
   project folder or worktree.
2. Record local and remote SHA, dirty state and all existing untracked files.
3. Leave `ARCHITECTURE-BUMBLE-VS-BTSTACK.md` untouched unless its owner decides
   to commit it separately.
4. Read `INVARIANTS.md` before every Bluetooth integration change.
5. Never clear the real bond store during automated tests.
6. Use a separate test keystore and runtime directory.
7. Keep classic disabled for the first prototype.

Deliverable: a branch whose only initial change is the Muse BLE protocol lab
and tests.

## Phase 1 — vendor the protocol contract, not the ESP32 application

Create a small `muse_ble/` Python package under the Car Thing runtime with
strict boundaries:

- `constants.py`: UUIDs, command IDs, feature flags and fixed limits;
- `framing.py`: command/data frame encoding and parsing;
- `token_proof.py`: HKDF-SHA256 and HMAC-SHA256 proof handling;
- `sealing.py`: sealed-session counters, authentication and replay rules;
- `session.py`: hello, credentials, state, messages, credit and abort;
- `flow.py`: byte credits and bounded queues;
- `gatt_service.py`: Bumble-only adapter;
- `relay_model.py`: fake phone relay for tests;
- `errors.py`: explicit protocol refusal reasons.

For every copied constant or algorithm:

- cite the exact upstream file and audited commit;
- retain Apache-2.0 notices where required;
- port upstream test vectors before porting behavior;
- reject unknown commands and oversized frames safely;
- never log tokens, derived keys, plaintext credentials or authentication
  tags.

Deliverable: host tests that parse and reproduce the upstream vectors without
Bluetooth hardware.

## Phase 2 — isolated Bumble GATT service

Build a standalone lab executable that owns a fake or separate Bumble device
configuration and advertises only the Muse gadget service.

Required behavior:

1. advertise the exact Muse gadget UUID and the existing stable Car Thing name;
2. allow one central connection;
3. expose the required command/data/status characteristics with correct
   properties;
4. negotiate MTU and cap writes to the actual negotiated payload;
5. implement notification subscription and Write Without Response handling;
6. enforce flow-control credits;
7. reset all ephemeral session state on disconnect;
8. retain only explicitly allowed setup identity material;
9. expose sanitized diagnostics: connection state, MTU, bytes, frames, credits,
   refusals and last disconnect reason.

Test first with the upstream macOS/Python bench client or Android test app, not
the production Muse app. The test client is a protocol instrument, not a
product dependency.

Acceptance:

- repeated connect/disconnect cycles without a leaked task or stale session;
- corrupted frames are refused without crashing the runtime;
- replayed proof/session messages are refused;
- a dropped notification is recoverable by protocol state, not an implicit
  assumption of reliable delivery;
- no token material appears in logs.

## Phase 3 — credentials and phone-relayed device session

Implement the minimum session needed to demonstrate the answer to the network
question:

1. provision a dedicated test gadget identity and tokens;
2. complete token proof on every connection;
3. open a sealed session;
4. send hello and receive the bounded session window;
5. exchange credentials only inside the sealed session;
6. open the BLE-only device session;
7. send a minimal `link.register` through the phone relay;
8. receive one harmless test invocation;
9. return `link.result`;
10. disconnect the phone's internet and verify the device reports relay
    offline without losing the local bond;
11. restore internet and verify the session recovers without factory reset.

Credential storage must be separate from the existing Bluetooth keystore.
Store it with owner-only permissions and atomic replacement. A Forget/Reset
operation must remove Muse credentials without erasing unrelated Car Thing
settings unless the UI says it will.

Acceptance: a network packet capture on Car Thing shows no internet traffic for
the Muse session; only the phone uses the internet.

## Phase 4 — coexistence on the current Car Thing connection

Only after the isolated service passes, register it as another service in the
existing Bumble host before advertising begins.

Rules:

- one controller owner;
- one GATT database;
- one Bluetooth identity and visible name;
- one iPhone bond;
- one advertisement scheduler;
- no second runtime process touching HCI;
- no classic radio path in this milestone;
- preserve the current pairing-armed and bonded-only visibility policy.

The legacy advertising payload may hold only one 128-bit UUID. If both setup
and Muse identities must be discoverable, implement deterministic alternating
advertisements as upstream does, rather than truncating UUIDs or creating a
second name.

Acceptance matrix:

| Test | Required result |
|---|---|
| Fresh pair | One Car Thing row, one bond, no duplicate persona |
| Reconnect | AMS, ANCS, CTS and Muse service all recover |
| Phone lock | Session remains stable or reconnects without user repair |
| App switch | Spotify/Music/Podcasts metadata still updates through AMS |
| Muse command | One command reaches Car Thing and one result returns |
| Internet loss | Media remote remains local; Muse says phone offline |
| Cold boot | Existing bond reconnects; no pairing reset |
| Forget | Muse secret is removed according to explicit policy |

## Phase 5 — push-to-talk and reply

Start with audio only after command/session stability.

1. Map one explicit button gesture to Muse push-to-talk. Do not overload the
   encoder's media behavior silently.
2. Reuse the existing microphone capture path where its measured format and
   timing are valid.
3. Encode 16 kHz mono SBC first because upstream and the Car Thing project both
   already contain SBC-related work. Evaluate LC3 only after SBC works.
4. Use bounded capture queues and upstream credit semantics.
5. Show recording, sending, thinking, playing, offline and failed as distinct
   UI states.
6. Acknowledge a recording as sent only when the relay/session confirms it.
7. If disconnected, either refuse immediately or queue one bounded item with a
   visible “not sent” state. Never build an unbounded voice backlog.
8. Begin with text reply on screen. Add audio playback only after choosing and
   proving the output path.

Possible reply outputs, in order of product risk:

1. text on Car Thing screen;
2. audio played by the phone;
3. Car Thing local line-out, if the existing codec path is product-ready;
4. classic A2DP forwarding, only in a later dual-mode milestone.

## Phase 6 — UI and product behavior

Add a dedicated Muse surface without destroying the Now Playing product:

- default remains Now Playing when media is active;
- a clear button or menu action opens Muse;
- recording state overrides the content area but not critical status;
- reply history is bounded and owner-visible;
- phone online, phone offline, BLE disconnected and Muse unavailable are four
  separate states;
- no Wi-Fi setup screen appears in the BLE-only product;
- Settings shows which phone owns the Muse pairing and offers an explicit
  Forget Muse action;
- Bluetooth Forget and Muse Forget semantics are documented separately.

Do not add camera/screen mirroring until transport encryption and user consent
are settled. Upstream's test UI stream notes that some mirror frames are not
sealed; that is unsuitable as a default product feature.

## Phase 7 — optional classic audio

Classic A2DP/AVRCP is a separate project gate because the existing repository
documents real dual-mode/CTKD and duplicate-persona problems.

Only reopen it after BLE-only Muse + AMS is stable. Then test:

- whether Muse traffic and AMS survive classic paging and A2DP load;
- whether the iPhone still shows one logical accessory;
- whether connection intervals leave enough BLE bandwidth for voice;
- whether audio routing can be activated explicitly instead of at boot;
- whether Fosi standby affects BLE session latency;
- whether a failed classic route can fall back without resetting BLE.

No classic feature is allowed to regress the one-row BLE-only baseline.

## Phase 8 — release and open-source gate

Before calling this a release:

- production Muse iOS app compatibility is observed, not inferred from the
  test app;
- Meta's experimental gate is known to be open for ordinary users or the
  product is clearly labelled experimental;
- licenses and upstream attributions are complete;
- setup contains no developer token or account-specific material;
- the image is reproducible from public sources;
- a fresh user can flash, pair and recover without private infrastructure;
- no paid backend is required;
- internet behavior and privacy are documented plainly;
- a hardware recovery path is tested before distributing an image;
- the current QN19 product image remains recoverable and its proven baseline is
  not overwritten by the experiment.

## Tests to write before hardware integration

### Wire and crypto

- upstream token-proof vectors;
- correct HKDF info/salt separation;
- constant-time tag comparison;
- wrong token, nonce, direction and tag refusal;
- replayed counter refusal;
- one sealed session per proof;
- disconnect wipes ephemeral keys;
- logs contain no secrets.

### Framing and flow control

- partial frames and multiple frames per write;
- exact MTU boundaries;
- oversized and zero-length payloads;
- notification subscription ordering;
- credit exhaustion and recovery;
- dropped, duplicate and reordered test frames;
- bounded queues under a slow phone;
- disconnect during capture, reply and credential update.

### State machine

- unprovisioned -> proof -> hello -> session open;
- phone offline and online recovery;
- token refresh from the client;
- expired or revoked credentials;
- Forget during an active session;
- reconnect after Car Thing runtime restart;
- stale client cannot read a previous owner's content.

### Coexistence

- AMS/ANCS/CTS discovery before and after Muse discovery;
- simultaneous notifications in both directions;
- encoder command during a Muse reply;
- phone lock/unlock;
- Spotify, Music and Podcasts switching;
- 100 reconnect cycles in the host lab;
- overnight idle with bounded memory and no HCI-owner conflict.

## Principal risks

### Production app gate

The upstream feature is explicitly experimental while Muse apps gate it. A
perfect device port can still be unusable by ordinary users until Meta exposes
the client path. This is the first go/no-go check before product promises.

### BLE bandwidth and scheduling

Commands and metadata are easy; full-duplex voice, reply audio and video are
not. Connection parameters, MTU, phone scheduling and Write Without Response
back-pressure must be measured. Car Thing's controller and Bumble behavior may
differ from upstream ESP32/NimBLE assumptions.

### One connection, several GATT roles

The architecture is valid, but the exact vendored Bumble version must prove
that its local GATT server, remote GATT client and notification workloads can
coexist without handler conflicts.

### Pairing and identity

The current working bond is valuable. Muse token ownership must not be confused
with the Bluetooth bond. A factory reset, Bluetooth Forget and Muse Forget need
explicit, independently tested effects.

### CPU/event-loop contention

The current runtime already shares one asyncio loop among Bluetooth, UI and
other work. Crypto, codecs or rendering must not block BLE timing. Measure first;
move CPU-heavy audio/crypto work to a worker or native library if necessary.

### Upstream drift

The BLE protocol landed after the current Pal Again SDK pin and is moving
quickly. Pin the audited commit, save vectors, and compare only newer commits at
the next implementation run. Do not port against an unpinned moving branch.

## Go/no-go checkpoints

1. **Go for host port** if the audited license and protocol vectors are usable.
2. **Go for isolated Car Thing BLE lab** if host crypto/framing tests pass.
3. **Go for real Muse test** if the account's production app exposes BLE
   gadgets; otherwise stop at the bench client and label the dependency.
4. **Go for coexistence** if isolated BLE is stable for repeated reconnects.
5. **Go for microphone** if command/session traffic does not regress AMS.
6. **Go for release** only after a fresh-user setup and cold-boot test.

At any checkpoint, a failure preserves the existing Car Thing media remote.
The experiment is additive and must remain removable.

## Immediate next run

The next implementation session should not repeat this research. It should:

1. fetch upstream commits newer than
   `a5f809f621c4cbdbd37336fe17e7cdb74cebf3fe` only;
2. verify whether the production Muse iOS app exposes the BLE gadget path for
   the test account;
3. create the separate branch;
4. port token-proof and sealed-session vectors;
5. implement the host-only fake relay;
6. stop before touching QN19 unless the tests pass.

## Primary upstream references

- [Muse Gadget SDK commit audited](https://github.com/facebookincubator/muse-gadget-sdk/commit/a5f809f621c4cbdbd37336fe17e7cdb74cebf3fe)
- [PR #525 — Muse Gadgets over BLE](https://github.com/facebookincubator/muse-gadget-sdk/pull/525)
- [PR #526 — Live call over BLE](https://github.com/facebookincubator/muse-gadget-sdk/pull/526)
- [PR #528 — bench tools and test-app BLE support](https://github.com/facebookincubator/muse-gadget-sdk/pull/528)
- [PR #537 — BLE stack follow-ups](https://github.com/facebookincubator/muse-gadget-sdk/pull/537)
- `esp32/components/muse_gadget_ble/README.md`
- `protocols/mgcommands.h`
- `esp32/docs/product-integration.md`
- `android/musegadgetstest/README.md`

