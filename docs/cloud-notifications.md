# Cloud relay and notifications

This describes local source implementation, not a deployed service or a signed,
device-accepted push release. Ordinary direct gateway connections remain available.
See [privacy](privacy.md) and [release gates](release-checklist.md) before distributing
either cloud variant.

Cross-layer connection, preview-storage and endpoint-withdrawal findings are
recorded in the [App architecture audit](../.agents/notes/implemented/architecture/2026-11-04-app-architecture-and-scope-audit.md).

## Account, pairing and control boundaries

- Add the exact canonical HTTP or HTTPS origin offered by the cloud server.
  Credentials are scoped to that origin and account ID; redirects, a similar domain,
  or membership in another account cannot migrate a credential or approval.
- HTTP is an explicit transport choice and exposes account credentials and
  metadata to the network. HTTPS still checks certificates. There is no automatic
  scheme downgrade; relay control and previews still use their paired Noise keys.
- Hosted service entitlement is account-wide service days. Mobile shows status;
  it provides no purchase, redemption, or external-purchase link. Desktop handles
  redemption. Selfhost capability is reported separately by the server.
- Service qualification is queried only on login, opening the cloud service page
  and explicit refresh. There is no periodic qualification query. Cached display
  data is never cloud authorization: the server checks new and live connections,
  applies real expiry deadlines and closes revoked sessions.
- Login lists same-account computers without creating permissions. Selecting an
  unpaired computer creates one ten-minute request. Scan its desktop QR and
  confirm once on that desktop. The phone checks the complete Noise fingerprint
  before sending the QR challenge over the encrypted channel. An existing trusted
  connection needs no scan. A replacement retires only the selected old binding
  after the new one is approved; it does not change the phone's installation ID.
- Directory reads run independently of the cloud service page and chat busy lock:
  immediately at login/restore/resume, then every three foreground seconds with
  bounded backoff and no overlap. Native cancellation aborts old HTTP/proof reads
  on backgrounding or account/server replacement, and stale responses are discarded.
  Device directory GETs use a scoped credential lease outside the account-write
  queue so a slow read cannot delay local logout.
- A transient directory failure marks the directory stale without suspending
  already verified chat. Unchanged approved identities reuse their verification;
  first connection, permission revision or identity changes require fresh checks.
- Desktop `disabled` permission preserves immutable keys and verification records;
  reopening needs no new phone request. Old revoked binding IDs stay revoked.
  Direct connections retain their existing removal and authorization flow.
- Reopening performs a restricted proof/status read before restoring business
  access. This read does not bypass local pins or authorize chat. Optional preview
  storage failures report notifications unavailable while verified chat remains
  usable; Android/iOS preview origins use the same explicit HTTP/HTTPS schemes.
- Control records use Noise KK and are bounded to 32 KiB. Preview keys are separate
  and use single-message Noise K. A preview key cannot send or approve a command.
- `bridge-relay-v2` reuses one encrypted session per binding with eight logical
  request streams and four-chunk flow control. Requests finish/cancel independently,
  while idle heartbeats and reconnect are owned by Rust. Backgrounding cancels
  reads and keepalive; already submitted writes drain for at most 60 seconds,
  retaining unknown outcomes. Vendor push handles background notifications.
- Login refresh stores a pending request ID in secure storage before networking.
  Retries recover the same five-minute server result instead of rotating again;
  application writes retain their separate no-replay policy.
- Direct/relay selection preserves the original gateway/account/host/session and
  unconfirmed-operation records. There are no offline commands or automatic replay
  of writes whose result is unknown.

## Delivery and login defaults

The desktop creates one durable random notification ID per event and approved
binding. Direct and vendor deliveries share that ID. The native receipt must be
persisted before a direct ACK or reconciliation. A live direct lease lasts 45
seconds; events expire after one hour. Initial observation is a quiet baseline,
not a burst of historical completion alerts.

The inbox reads each authenticated gateway once per round. It forwards the content-free
event batch to `CloudPushController` for native receipt reconciliation and direct heartbeats.
The controller also manages per-binding push registration. It does not execute
chat commands or treat a notification tap as an approval. A tap selects the
authenticated original conversation, subject to fresh scope checks.

Signing in to a cloud account, including restoring a saved login, automatically
enables cloud task notifications by default. Settings > Notifications controls
system alerts for all computers or individual computers. Muted events still appear in the inbox. The login page explains encrypted notifications and push metadata.
The controller initializes the versioned native state only while the app and native
window are interactive; initialization failures retry at most six times per login.
System notification permission remains independent, and a denied permission is not
requested again by every cloud polling cycle. Native state, binding activity, expiry, receipt IDs,
and native storage/key availability still gate rendering. Missing/unavailable keys
or invalid previews permit only fixed generic local text or suppression, never
remote HTML, images, arbitrary links, or unauthenticated conversation actions.

Preview plaintext is at most 1 KiB; the complete APNs JSON is at most 4 KiB. Cloud
operators and vendors still process account/routing/installation/delivery metadata
and ciphertext. End-to-end preview encryption is not a claim that a vendor SDK
collects no metadata or that delivery is guaranteed after force-stop.

## Android variants

Ordinary release/profile builds are vendor-SDK-free by default. Debug keeps the
separate [Lenovo manual trial](umeng-push-test.md); it is not a production cloud
device registration or consent grant.

Production release/profile integration requires:

- `BRIDGE_ANDROID_PUSH=umeng`.
- `UMENG_PRODUCTION_APP_KEY` and `UMENG_PRODUCTION_MESSAGE_SECRET`, both provided
  through a secure build environment; optional `UMENG_PRODUCTION_CHANNEL`.
- Current native initialization, performed automatically after cloud login:
  `cloud-umeng-push-v1` for production U-Push, `cloud-notifications-v1` for other
  Android variants. This does not grant OS notification permission.
- The matching server-side application key and `UMENG_APP_MASTER_SECRET`, stored
  only on the server. The Android Message Secret is not the App Master Secret.

Client build credentials are extractable from a distributed APK; environment
injection prevents source-control disclosure, not extraction. No real signing or
vendor credential is required by the isolated compilation helper:

```sh
python -B scripts/test_android_cloud.py
```

It compiles the default and opt-in Kotlin/native integration and runs debug unit
checks using nonfunctional fixtures. It strips real signing/vendor variables.
It is not an APK/AAB, device-registration, vendor-delivery, or 16 KB artifact pass.
Run the artifact alignment and signing gates on the exact production variant and
ABI set; historical SDK-free and ARM64 debug-trial artifacts cannot cover it.

The internal native withdrawal operation blocks new app-owned cloud notifications, clears cloud notifications,
and resets the quiet baseline. Preview credentials and unexpired receipts are
retained for deduplication and reconciliation; withdrawal does not delete the
  cloud account or approved binding. Desktop access disable and cloud-account
  logout have a separate preview-storage cleanup path. Restoring verified access
  reinstalls preview credentials and establishes a
  quiet baseline instead of replaying old queued notifications.

The default-on account behavior and its verification are recorded in
[cloud notifications on login](../.agents/notes/implemented/bug-fix/2026-11-05-cloud-notifications-on-login.md).

For approved cloud computers, the foreground alert feed subscribes to changes
over HTTPS/SSE and then fetches an encrypted inbox snapshot over HTTPS. Neither
operation opens a VNT session. Chat and files still use VNT. Authorized sessions
on VNTS can reattempt a direct route in place, with a per-binding backoff that
grows to one hour between attempts. See the [VNT probe policy](../.agents/notes/implemented/architecture/2026-12-05-vnt-probe-backoff.md).
See [cloud notification transport](../.agents/notes/implemented/architecture/2026-12-05-cloud-notifications-and-vnt-probe-budget.md).

While the selected cloud account remains enabled, the controller attempts to
disable its server endpoint through authenticated requests, with at most six
attempts per native-state revision. The work list retains disabled desktop
bindings for withdrawal; reducing notification permission does not open a chat
connection or require active desktop access. The matching server accepts only
the current phone's own binding. Offline or failed requests are not confirmed
remote revocation. The native SDK disable path is separate: U-Push 6.7.6 has no
public unregister API, and disable is not deletion of vendor installation metadata
or full deinitialization of common/asms. Reopening with a persisted decline must
not initialize the SDK; verify this on a real device.

## iOS variants and storage

Ordinary iOS does not embed the notification service extension, enable APNs, or
share a preview vault. Direct local cloud notifications remain available while
the app can perform authenticated reads; ordinary iOS is not background APNs.

The `cloud` Xcode scheme uses `RunnerCloud` and `BridgeNotificationService`.
Copy the public `ios/Cloud.example.xcconfig` to the ignored
`ios/Cloud.local.xcconfig` and configure your own values:

- `BRIDGE_CLOUD_APP_BUNDLE_ID`, `BRIDGE_CLOUD_NSE_BUNDLE_ID`.
- `BRIDGE_CLOUD_APP_GROUP`, `BRIDGE_CLOUD_PREVIEW_KEYCHAIN_GROUP`.
- `BRIDGE_CLOUD_TEAM`; optional `BRIDGE_CLOUD_APS_ENVIRONMENT`.

Do not commit provisioning profiles, private signing material, vendor secrets,
or production configuration. App Group and Keychain entitlements must agree with
the final registered identities and profiles, not just the Xcode source graph.

Shared routing/consent/receipt metadata is bounded JSON in the App Group, written
atomically with fsync, excluded from backup, and protected until first device
authentication. It contains no preview plaintext or keys. Preview secrets live
in a separate shared Keychain group using `AfterFirstUnlockThisDeviceOnly`, with
no synchronization. The NSE has no cloud account/control credentials, Flutter
runtime, or networking. It only checks local policy/receipts and decrypts the
bounded preview through the isolated Rust C ABI. The native notice is
`cloud-apns-push-v1`; ordinary iOS uses `cloud-notifications-v1`.

On macOS with the latest stable Flutter/Rust toolchains and Xcode:

```sh
python -B scripts/verify_build_snapshot.py
python -B scripts/check_ios_cloud.py
python -B scripts/test_ios_cloud.py
python -B scripts/build_ios.py --compile-only
python -B scripts/build_ios.py --compile-only --flavor cloud
python -B scripts/package_release.py ios --flavor cloud
```

The cloud artifact includes a `Payload/Runner.app` IPA with its notification
extension preserved. Its filename ends in `ios-cloud-unsigned.ipa`; see
[distribution](distribution.md#ios) for the download, signing and provisioning
requirements. The compile gate and IPA packaging do not establish APNs delivery
or make an unsigned package directly installable.

`prepare_build.py` is the separate explicit SDK/dependency update operation;
review its changes and regenerate matching FFI before accepting a new snapshot.

Keep Flutter analysis, tests, and builds serial in this checkout. Platform builds
intentionally omit `--no-pub` to regenerate mode-specific plugin registrations.
The Swift runner builds a Darwin-host preview archive in an isolated linker
directory and runs ordinary/native C ABI tests separately. Artifact checks inspect
app/NSE structure; they do not validate signatures, Mach-O architecture, real
shared-Keychain access, or delivery. Linux/Windows source checks cannot run these
native macOS gates.

## Acceptance still required

The existing CI now includes preview Rust lint/tests, Android compilation, Swift
C ABI tests, and serial ordinary/cloud unsigned iOS structure checks. Configuration
in this dirty checkout is not evidence of a completed hosted run.

Test the exact signed variants on real devices: consent denial and withdrawal;
foreground/background/locked/killed states; missing or locked keys; direct/push
race and restart deduplication; quiet baseline; expired/revoked accounts/bindings;
endpoint rotation and offline revocation; and NSE timeout with one safe completion.
Use only generic test content and non-production accounts. Provider acceptance,
native unit tests, and the dated Lenovo console experiment do not establish these
end-to-end cloud gates or store approval.
