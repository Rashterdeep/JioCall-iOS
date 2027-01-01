# JioCall-iOS

Unofficial open-source **iPhone (SwiftUI + PJSIP 2.18 + OpenCORE AMR)** port of [`ap415274-cmyk/JioCall`](https://github.com/ap415274-cmyk/JioCall) for **JioFiber / JioAirFiber** landline calling over Wi-Fi, built automatically into an **unsigned sideloadable `.ipa`** via GitHub Actions.

> Independent open-source project under Apache License 2.0. Not affiliated with or endorsed by Reliance Jio Infocomm Ltd.

## Features (Phase 1 MVP)
- **Zero-config Jio Router Discovery**: Probes `192.168.29.1`, `192.168.31.1`, and `jiofiber.local.html` (`:8080/request_account`).
- **Temporary (No OTP) & Permanent (OTP) Provisioning**: Talks directly to `:8443` HTTPS using local self-signed TLS acceptance (strictly restricted to local/private/CGNAT addresses).
- **Deterministic Jio IMS Identity**: Computes pjproject-compatible virtual MAC and `+sip.instance` UUID header (`00000000-0000-1000-8000-0000XXXXXXXX`).
- **Native PJSIP 2.18 Audio Engine (iOS `arm64`)**:
  - Apple `Network.framework` TLS (`:5068`, self-signed ONT cert supported)
  - **OpenCORE AMR-NB & AMR-WB** (`octet-align=1`) + `PCMA` / `PCMU`
  - Jio IMS headers (`P-Access-Network-Info`, `P-Preferred-Identity`, RFC 5626 outbound)
- **SwiftUI App**:
  - Keypad with contact matching & long-press redial
  - Active / Incoming call UI with Mute, Speaker, Hold, DTMF keypad, live timer, and negotiated codec badge
  - CallKit integration (toggleable in Settings)
  - Recents call history with tap-to-redial & swipe-to-delete
  - Auto-renewal of temporary router credentials & Keychain password storage
  - Live SIP wire TX/RX **Diagnostics** log viewer

## Download & Sideload (iPhone)
1. Go to the **Actions** tab → open the latest green **Build Unsigned iOS IPA** run.
2. Download the **`JioCall-iOS-unsigned-ipa`** artifact (unzip to get `JioCall-iOS-unsigned.ipa`).
3. Sideload onto your iPhone using **SideStore**, **AltStore**, **Sideloadly**, **Feather**, or **TrollStore**.
4. Ensure **Developer Mode** is enabled (*Settings → Privacy & Security → Developer Mode*) for free Apple ID signing.
5. On first launch, **Allow Local Network** permission so the app can reach `192.168.29.1`.
6. Connect your iPhone to your JioFiber / JioAirFiber Wi-Fi, tap **Auto-Discover Router**, pick **Temporary (No OTP)** or **Permanent (OTP)**, and connect.

## Important iOS Sideloading Limitations
- **Outgoing calls & foreground incoming calls**: Work reliably.
- **Background / lock-screen incoming calls**: Apple restricts **PushKit (VoIP Push)** entitlements on free sideloaded IPAs, so iOS suspends background apps after some time. Reliable lock-screen wake requires a paid Apple Developer account ($99/yr) and a VoIP push server.
- **Free Apple ID signing**: Expires every 7 days unless refreshed (SideStore can refresh over Wi-Fi without a PC).

## Build Details
The GitHub Actions workflow (`.github/workflows/build-ipa.yml`):
1. Runs `scripts/build_pjsip_ios.sh` to compile `opencore-amr 0.1.6`, `vo-amrwbenc 0.1.3`, and `PJSIP 2.18` (`-DPJLIB_WITH_SSL=apple`, `arm64`, iOS `16.0+`) into a single cached static archive (`vendor/pjsip-ios/lib/libpjsip_all.a`).
2. Generates `JioCall.xcodeproj` via **XcodeGen** from `project.yml`.
3. Builds an unsigned Release `arm64` `.app` and zips `Payload/JioCall.app` into `JioCall-iOS-unsigned.ipa`.

## Credits & License
- Based on the JioFiber/AirFiber provisioning & SIP design of [ap415274-cmyk/JioCall](https://github.com/ap415274-cmyk/JioCall) (Apache License 2.0).
- See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).
