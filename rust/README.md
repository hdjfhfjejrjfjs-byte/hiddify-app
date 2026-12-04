# Hiddify Rust Workspace (`libhiddify_rust`)

Modular, pure-Rust domain libraries for `hiddify-app` with a unified panic-safe C-ABI v10 facade (`libhiddify_rust`) across **iOS, Android, macOS, Windows, and Linux**.

## Workspace Crates

| Crate | Type | Responsibility |
| :--- | :--- | :--- |
| `hiddify-crypto` | Standalone lib + CLI (`cli-extras`) | RSA-2048 PKCS#8 + self-signed X.509 v3 mTLS identity generation & atomic renewal (`0o600` private keys), PEM/DER pinning verification, CSPRNG secrets, streaming SHA-256 verification; optional `cli-extras` feature for `henc` AES-256-GCM secrets, loopback certs, and VLESS X25519 pairs. |
| `hiddify-net` | Standalone lib + CLI (`cli-extras`) | Network/route validators, IP masking, Rust HTTP/1.1 & HTTP/2 client (`fetch_url`, `http_client`), verified update downloads, task cancellation, LAN phone-import & file servers, LAN IP discovery, desktop `admin_bgservice` & AppImage elevation, `CoreProcess` supervisor, system proxy, Sentry envelope upload, IP geolocation, and Windows URL protocol registration; optional `cli-extras` feature for `hiddify-ezytel`, `hiddify-grpcweb`, `hiddify-health`, `hiddify-speedtest`, and `url_request`. |
| `hiddify-ray2sing` | Standalone lib + CLI | Pure-Rust URI/share-link, `.ovpn`, and `[Interface]` WireGuard/AWG to Sing-box JSON converter (`hiddify-ray2sing`). |
| `hiddify-config` | Standalone lib + CLI | Offline multi-format parser (JSONC Sing-box, Clash YAML, Xray JSON, share links), stable proxy tags, proxy counting & `keep-top` extraction, flag/country/protocol mapping, `singleProxyConfig` detour extraction, `profileOverride` deep merge, built-in route rules, and VPN config resource snapshotting (`hiddify-parse`). |
| `hiddify-profile` | Standalone lib | Native remote/local subscription fetch & link-expansion pipeline, header merging, tolerant `subscription-userinfo` parser, RFC 5987 `Content-Disposition` decoding, 7-tier profile name resolution, download problem classification, deep-link parsing, and ZIP text extraction. |
| `hiddify-diagnostics` | Standalone lib | Log file & fatal/non-fatal app crash stores, stack frame origin filtering, preference & report PII scrubbing, scrubbed + `age`-encrypted ZIP diagnostics export, core crash/OOM inspection, Telegram diagnostic payload encoding, and OS version detection. |
| `hiddify-ffi` | `cdylib` + `staticlib` + `rlib` | Lean, panic-safe (`catch_unwind`) C-ABI v10 facade matching `include/hiddify_rust.h` (default app build excludes `cli-extras`). |

## Building & Testing

```bash
# Check default lean app profile (no CLI-only modules compiled)
(cd rust && cargo check --workspace)

# Check, lint, and test all targets and CLI extras
(cd rust && cargo clippy --workspace --all-targets --all-features -- -D warnings)
(cd rust && cargo test --workspace --all-features)
(cd standalone_tests/rust && cargo test)

# Build standalone CLI tools (ezytel, grpcweb, health, speedtest, encryptconfig, gen-cert, parse, ray2sing)
(cd rust && cargo build --release --bins --features hiddify-net/cli-extras,hiddify-crypto/cli-extras)

# Cross-build app FFI library per target platform
./scripts/build_rust.sh host
./scripts/build_rust.sh ios       # -> ios/Frameworks/HiddifyRust.xcframework
./scripts/build_rust.sh macos     # -> macos/Frameworks/libhiddify_rust.dylib
./scripts/build_rust.sh android   # -> android/app/src/main/jniLibs/<abi>/libhiddify_rust.so
./scripts/build_rust.sh linux     # -> rust/dist/linux/libhiddify_rust.so
```
