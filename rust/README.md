# Hiddify Rust Workspace (`libhiddify_rust`)

Modular, pure-Rust domain libraries for `hiddify-app` with a unified panic-safe C-ABI v11 facade (`libhiddify_rust`) across **iOS, Android, macOS, Windows, and Linux**.

## Workspace Crates

| Crate | Type | Responsibility |
| :--- | :--- | :--- |
| `hiddify-crypto` | Standalone lib + CLI (`cli-extras`) | RSA-2048 PKCS#8 + self-signed X.509 v3 mTLS identity generation & atomic renewal (`0o600` private keys), PEM/DER pinning verification, CSPRNG secrets, streaming SHA-256 verification; optional `cli-extras` feature for `henc` AES-256-GCM secrets, loopback certs, and VLESS X25519 pairs. |
| `hiddify-net` | Standalone lib | Network/route validators, IP masking, Rust HTTP/1.1 & HTTP/2 client over `rustls` + `ring` (`fetch_url`, `http_client`), verified update downloads, task cancellation, LAN phone-import & file servers, LAN IP discovery, desktop `admin_bgservice` & AppImage elevation, `CoreProcess` supervisor, system proxy, Sentry envelope upload, IP geolocation, and Windows URL protocol registration. |
| `hiddify-firewall` | Standalone lib + CLI (`hiddify-firewall-ctl`) | Host-level Kill Switch & global IP/CIDR blocklist engine across macOS (`pf`), Linux (`nftables` / `iptables`), and Windows (`WFP`), with atomic apply/reconcile/teardown, DNS leak protection, and dry-run rule inspection. |
| `hiddify-ray2sing` | Standalone lib + CLI | Pure-Rust URI/share-link, `.ovpn`, and `[Interface]` WireGuard/AWG to Sing-box JSON converter (`hiddify-ray2sing`). |
| `hiddify-config` | Standalone lib + CLI | Offline multi-format parser (JSONC Sing-box, Clash YAML, Xray JSON, share links), stable proxy tags, proxy counting & `keep-top` extraction, flag/country/protocol mapping, `singleProxyConfig` detour extraction, `profileOverride` deep merge, built-in route rules, and VPN config resource snapshotting (`hiddify-parse`). |
| `hiddify-profile` | Standalone lib | Native remote/local subscription fetch & link-expansion pipeline, header merging, tolerant `subscription-userinfo` parser, RFC 5987 `Content-Disposition` decoding, 7-tier profile name resolution, download problem classification, deep-link parsing, and bounded ZIP text extraction. |
| `hiddify-diagnostics` | Standalone lib | Log file & fatal/non-fatal app crash stores, stack frame origin filtering, preference & report PII scrubbing, scrubbed + `age`-encrypted ZIP diagnostics export, core crash/OOM inspection, Telegram diagnostic payload encoding, and OS version detection. |
| `hiddify-ffi` | `cdylib` + `staticlib` + `rlib` | Lean, panic-safe (`catch_unwind`) C-ABI v11 facade matching `include/hiddify_rust.h`. |

## Building & Testing

```bash
# Check workspace
(cd rust && cargo check --workspace)

# Check, lint, and test all workspace targets and standalone tests
(cd rust && cargo clippy --workspace --all-targets -- -D warnings)
(cd rust && cargo test --workspace)
(cd standalone_tests/rust && cargo test)

# Cross-build app FFI library (and desktop hiddify-firewall-ctl) per target platform
./scripts/build_rust.sh host
./scripts/build_rust.sh ios       # -> ios/Frameworks/HiddifyRust.xcframework
./scripts/build_rust.sh macos     # -> macos/Frameworks/libhiddify_rust.dylib + hiddify-firewall-ctl
./scripts/build_rust.sh android   # -> android/app/src/main/jniLibs/<abi>/libhiddify_rust.so
./scripts/build_rust.sh linux     # -> rust/dist/linux/libhiddify_rust.so + hiddify-firewall-ctl
./scripts/build_rust.sh windows   # -> rust/dist/windows/hiddify_rust.dll + hiddify-firewall-ctl.exe
```
