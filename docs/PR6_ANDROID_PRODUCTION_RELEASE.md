# PR6 — Android production release and hardware readiness

## Production release automation

The manually triggered `Android Production Release` workflow builds a signed APK and Android App Bundle for Master, Billing, Waiter, Kitchen and Hotel POS. It reads the single app version from `pubspec.yaml`, assigns a distinct application ID per app, validates the keystore, verifies APK/AAB signatures, checks APK package identity, and publishes SHA-256 checksums with each artifact.

### Required GitHub Actions secrets

Configure these repository or environment secrets before dispatching the workflow:

- `ANDROID_KEYSTORE_BASE64`: base64-encoded private JKS/PKCS12 keystore.
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Never commit the keystore, passwords, or a signing properties file. If any secret is absent or the keystore cannot be opened, the workflow fails closed. Existing debug artifact workflow remains separate and is not a production signing path.

## Application identity

| App | Application ID |
|---|---|
| Master POS | `com.kushigrand.pos` |
| Billing POS | `com.kushigrand.billing` |
| Waiter POS | `com.kushigrand.server` |
| Kitchen POS | `com.kushigrand.kitchen` |
| Hotel POS | `com.funtastik.hotel` |

Version source: `pubspec.yaml` (currently `0.1.0+1`). Update that one value for coordinated releases.

## Existing integrations

The Flutter project already contains Bluetooth and private-LAN ESC/POS printing services, 58mm/80mm receipt generation, and Supabase OAuth callback setup in the generated Android manifest. This PR packages and verifies release artifacts; it does not assert every printer model, USB device, tablet, low-memory handset, or OAuth provider configuration has passed physical acceptance testing.

## Release gates requiring owner/hardware access

- Add the four signing secrets and dispatch the release workflow.
- Verify Google OAuth redirect configuration for the production Android package IDs in Supabase/Google Cloud.
- Validate actual Bluetooth printer models, LAN printer firmware, and supported USB adapters on physical devices.
- Test 58mm/80mm paper alignment, KOT routing, duplicate reprint labelling, offline print queue recovery, and connection-loss diagnostics on deployed hardware.
- Record startup/memory measurements on representative low-memory phones and tablets, including landscape mode.
- Validate upgrade and local SQLite migration against a backed-up production-like device database before public rollout.

A successful CI build is not a substitute for hardware acceptance, app-store policy review, or signing-key custody. No signed APK/AAB is claimed until the workflow runs with the owner's production keystore.
