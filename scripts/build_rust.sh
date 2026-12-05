#!/usr/bin/env bash
set -euo pipefail

# Prevent macOS from writing AppleDouble (._*) resource-fork files on external volumes (ITMS-90255).
export COPYFILE_DISABLE=1

# Cross-platform parallel build & packaging script for Hiddify Rust modules (`libhiddify_rust`).
# Targets:
#   host             - Build release shared lib for the current host OS/arch
#   ios              - Build iOS Dynamic Framework XCFramework (`ios/Frameworks/HiddifyRust.xcframework`)
#                      Optional 2nd arg / IOS_ARCH: arm64 (device-only) | all (device + simulator, default)
#   macos            - Build macOS dylib (`macos/Frameworks/libhiddify_rust.dylib`)
#                      Optional 2nd arg / MACOS_ARCH: arm64 | x86_64 | universal (default)
#   prebuild-targets - Compile multiple Rust target triples in a single multi-core Cargo pass
#   android          - Build Android JNI shared libs (`android/app/src/main/jniLibs/<abi>/libhiddify_rust.so`)
#   linux            - Build Linux shared lib (`rust/dist/linux/libhiddify_rust.so`)
#   windows          - Build Windows DLL (`rust/dist/windows/hiddify_rust.dll`)
#   test             - Run standalone Rust test suite (`standalone_tests/rust/Cargo.toml`)

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUST_DIR="${ROOT_DIR}/rust"
HEADER_FILE="${RUST_DIR}/include/hiddify_rust.h"
export PATH="${HOME}/.cargo/bin:${PATH}"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-12.0}"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-15.0}"

JOBS="${BUILD_JOBS:-${JOBS:-$(sysctl -n hw.logicalcpu 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null || echo 8)}}"
export CARGO_BUILD_JOBS="${JOBS}"
export CMAKE_BUILD_PARALLEL_LEVEL="${JOBS}"
export NUM_JOBS="${JOBS}"

clean_appledouble_and_perms() {
    local target_path="$1"
    if [[ -d "${target_path}" ]]; then
        find "${target_path}" -name '._*' -delete 2>/dev/null || true
    fi
    chmod -R a+rX "${target_path}" 2>/dev/null || true
}

ensure_target() {
    local target="$1"
    if command -v rustup >/dev/null 2>&1; then
        if ! rustup target list --installed | grep -qx "${target}"; then
            echo "==> Installing Rust target ${target}..."
            rustup target add "${target}"
        fi
    fi
}

prebuild_targets() {
    local targets=("$@")
    [[ ${#targets[@]} -gt 0 ]] || return 0
    local mobile_targets=()
    local desktop_targets=()
    local t
    for t in "${targets[@]}"; do
        ensure_target "${t}"
        case "${t}" in
            *apple-ios*|*linux-android*|*androideabi*)
                mobile_targets+=(--target "${t}")
                ;;
            *)
                desktop_targets+=(--target "${t}")
                ;;
        esac
    done
    if [[ ${#mobile_targets[@]} -gt 0 ]]; then
        echo "==> Parallel Cargo build (-j ${JOBS}) of hiddify-ffi for mobile targets..."
        IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET}" \
            cargo build -j "${JOBS}" --manifest-path "${RUST_DIR}/Cargo.toml" --release -p hiddify-ffi "${mobile_targets[@]}"
    fi
    if [[ ${#desktop_targets[@]} -gt 0 ]]; then
        echo "==> Parallel Cargo build (-j ${JOBS}) of hiddify-ffi + hiddify-firewall for desktop targets..."
        MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET}" \
            cargo build -j "${JOBS}" --manifest-path "${RUST_DIR}/Cargo.toml" --release -p hiddify-ffi -p hiddify-firewall "${desktop_targets[@]}"
    fi
}

create_ios_framework_bundle() {
    local dylib_src="$1"
    local platform_name="$2" # iPhoneOS | iPhoneSimulator
    local stage_root="$3"
    local fw_dir="${stage_root}/HiddifyRust.framework"

    rm -rf "${fw_dir}"
    mkdir -p "${fw_dir}/Headers" "${fw_dir}/Modules"

    cp "${dylib_src}" "${fw_dir}/HiddifyRust"
    chmod 0755 "${fw_dir}/HiddifyRust"
    install_name_tool -id "@rpath/HiddifyRust.framework/HiddifyRust" "${fw_dir}/HiddifyRust"

    cp "${HEADER_FILE}" "${fw_dir}/Headers/hiddify_rust.h"
    cat > "${fw_dir}/Modules/module.modulemap" <<'EOF'
framework module HiddifyRust {
    umbrella header "hiddify_rust.h"
    export *
    module * { export * }
}
EOF

    cat > "${fw_dir}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>HiddifyRust</string>
    <key>CFBundleIdentifier</key>
    <string>app.hiddify.com.HiddifyRust</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>HiddifyRust</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>${platform_name}</string>
    </array>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>MinimumOSVersion</key>
    <string>15.0</string>
</dict>
</plist>
EOF
    plutil -convert binary1 "${fw_dir}/Info.plist" 2>/dev/null || true
    clean_appledouble_and_perms "${fw_dir}"
}

build_host() {
    echo "==> Building libhiddify_rust and hiddify-firewall-ctl (release, -j ${JOBS}) for host..."
    cargo build -j "${JOBS}" --manifest-path "${RUST_DIR}/Cargo.toml" --release -p hiddify-ffi -p hiddify-firewall
    local uname_s
    uname_s="$(uname -s)"
    if [[ "${uname_s}" == "Darwin" ]]; then
        mkdir -p "${ROOT_DIR}/macos/Frameworks"
        local out_dylib="${ROOT_DIR}/macos/Frameworks/libhiddify_rust.dylib"
        cp "${RUST_DIR}/target/release/libhiddify_rust.dylib" "${out_dylib}"
        chmod 0755 "${out_dylib}"
        install_name_tool -id "@rpath/libhiddify_rust.dylib" "${out_dylib}" || true
        if [[ -f "${RUST_DIR}/target/release/hiddify-firewall-ctl" ]]; then
            cp "${RUST_DIR}/target/release/hiddify-firewall-ctl" "${ROOT_DIR}/macos/Frameworks/hiddify-firewall-ctl"
            chmod 0755 "${ROOT_DIR}/macos/Frameworks/hiddify-firewall-ctl"
        fi
        clean_appledouble_and_perms "${ROOT_DIR}/macos/Frameworks"
        echo "==> Installed ${out_dylib}"
    elif [[ "${uname_s}" == "Linux" ]]; then
        mkdir -p "${RUST_DIR}/dist/linux"
        cp "${RUST_DIR}/target/release/libhiddify_rust.so" "${RUST_DIR}/dist/linux/libhiddify_rust.so"
        chmod 0755 "${RUST_DIR}/dist/linux/libhiddify_rust.so"
        if [[ -f "${RUST_DIR}/target/release/hiddify-firewall-ctl" ]]; then
            cp "${RUST_DIR}/target/release/hiddify-firewall-ctl" "${RUST_DIR}/dist/linux/hiddify-firewall-ctl"
            chmod 0755 "${RUST_DIR}/dist/linux/hiddify-firewall-ctl"
        fi
        echo "==> Installed rust/dist/linux/libhiddify_rust.so"
    elif [[ "${uname_s}" == MINGW* || "${uname_s}" == MSYS* || "${uname_s}" == CYGWIN* ]]; then
        mkdir -p "${RUST_DIR}/dist/windows"
        local built_dll="${RUST_DIR}/target/release/hiddify_rust.dll"
        if [[ ! -f "${built_dll}" && -f "${RUST_DIR}/target/release/libhiddify_rust.dll" ]]; then
            built_dll="${RUST_DIR}/target/release/libhiddify_rust.dll"
        fi
        cp -f "${built_dll}" "${RUST_DIR}/dist/windows/hiddify_rust.dll"
        if [[ -f "${RUST_DIR}/target/release/hiddify-firewall-ctl.exe" ]]; then
            cp -f "${RUST_DIR}/target/release/hiddify-firewall-ctl.exe" "${RUST_DIR}/dist/windows/hiddify-firewall-ctl.exe"
        fi
        echo "==> Installed rust/dist/windows/hiddify_rust.dll"
    fi
}

build_ios() {
    local ios_arch="${1:-${IOS_ARCH:-all}}"
    case "${ios_arch}" in
        arm64|device)
            echo "==> Building HiddifyRust.xcframework (arm64 device-only, -j ${JOBS}) for iOS..."
            if [[ "${SKIP_CARGO_BUILD:-0}" != "1" ]]; then
                prebuild_targets aarch64-apple-ios
            fi

            local stage_dev="${RUST_DIR}/target/xcframework-stage/iphoneos"
            create_ios_framework_bundle \
                "${RUST_DIR}/target/aarch64-apple-ios/release/libhiddify_rust.dylib" \
                "iPhoneOS" \
                "${stage_dev}"

            local out_xcf="${ROOT_DIR}/ios/Frameworks/HiddifyRust.xcframework"
            rm -rf "${out_xcf}"
            mkdir -p "${ROOT_DIR}/ios/Frameworks"
            xcodebuild -create-xcframework \
                -framework "${stage_dev}/HiddifyRust.framework" \
                -output "${out_xcf}"
            clean_appledouble_and_perms "${out_xcf}"
            echo "==> Created device-only ${out_xcf} (arm64)"
            ;;
        all|universal)
            echo "==> Building HiddifyRust.xcframework (device + simulator, -j ${JOBS}) for iOS..."
            local targets=(aarch64-apple-ios aarch64-apple-ios-sim)
            local has_x86_sim=false
            if rustup target list --installed 2>/dev/null | grep -qx "x86_64-apple-ios"; then
                targets+=(x86_64-apple-ios)
                has_x86_sim=true
            fi
            if [[ "${SKIP_CARGO_BUILD:-0}" != "1" ]]; then
                prebuild_targets "${targets[@]}"
            fi

            local sim_dylib="${RUST_DIR}/target/aarch64-apple-ios-sim/release/libhiddify_rust.dylib"
            if [[ "${has_x86_sim}" == true ]]; then
                mkdir -p "${RUST_DIR}/target/ios-sim-universal"
                sim_dylib="${RUST_DIR}/target/ios-sim-universal/libhiddify_rust.dylib"
                lipo -create \
                    "${RUST_DIR}/target/aarch64-apple-ios-sim/release/libhiddify_rust.dylib" \
                    "${RUST_DIR}/target/x86_64-apple-ios/release/libhiddify_rust.dylib" \
                    -output "${sim_dylib}"
            fi

            local stage_dev="${RUST_DIR}/target/xcframework-stage/iphoneos"
            local stage_sim="${RUST_DIR}/target/xcframework-stage/iphonesimulator"
            create_ios_framework_bundle \
                "${RUST_DIR}/target/aarch64-apple-ios/release/libhiddify_rust.dylib" \
                "iPhoneOS" \
                "${stage_dev}" &
            local p1=$!
            create_ios_framework_bundle \
                "${sim_dylib}" \
                "iPhoneSimulator" \
                "${stage_sim}" &
            local p2=$!
            wait "${p1}"
            wait "${p2}"

            local out_xcf="${ROOT_DIR}/ios/Frameworks/HiddifyRust.xcframework"
            rm -rf "${out_xcf}"
            mkdir -p "${ROOT_DIR}/ios/Frameworks"
            xcodebuild -create-xcframework \
                -framework "${stage_dev}/HiddifyRust.framework" \
                -framework "${stage_sim}/HiddifyRust.framework" \
                -output "${out_xcf}"
            clean_appledouble_and_perms "${out_xcf}"
            echo "==> Created ${out_xcf} (device + simulator)"
            ;;
        *)
            echo "ERROR: Unsupported iOS arch '${ios_arch}' (expected: arm64 | all)" >&2
            exit 1
            ;;
    esac
}

prebuild_desktop_targets() {
    local targets=("$@")
    [[ ${#targets[@]} -gt 0 ]] || return 0
    local target_flags=()
    local t
    for t in "${targets[@]}"; do
        ensure_target "${t}"
        target_flags+=(--target "${t}")
    done
    echo "==> Parallel Cargo build (-j ${JOBS}) of hiddify-ffi + hiddify-firewall for targets: ${targets[*]}..."
    MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET}" \
        cargo build -j "${JOBS}" --manifest-path "${RUST_DIR}/Cargo.toml" --release -p hiddify-ffi -p hiddify-firewall ${target_flags[@]+"${target_flags[@]}"}
}

build_macos() {
    local macos_arch="${1:-${MACOS_ARCH:-universal}}"
    mkdir -p "${ROOT_DIR}/macos/Frameworks"
    local out_dylib="${ROOT_DIR}/macos/Frameworks/libhiddify_rust.dylib"
    local out_ctl="${ROOT_DIR}/macos/Frameworks/hiddify-firewall-ctl"

    case "${macos_arch}" in
        arm64)
            echo "==> Building arm64 libhiddify_rust.dylib + hiddify-firewall-ctl (-j ${JOBS}) for macOS..."
            if [[ "${SKIP_CARGO_BUILD:-0}" != "1" ]]; then
                prebuild_desktop_targets aarch64-apple-darwin
            fi
            cp -f "${RUST_DIR}/target/aarch64-apple-darwin/release/libhiddify_rust.dylib" "${out_dylib}"
            cp -f "${RUST_DIR}/target/aarch64-apple-darwin/release/hiddify-firewall-ctl" "${out_ctl}"
            ;;
        x86_64)
            echo "==> Building x86_64 libhiddify_rust.dylib + hiddify-firewall-ctl (-j ${JOBS}) for macOS..."
            if [[ "${SKIP_CARGO_BUILD:-0}" != "1" ]]; then
                prebuild_desktop_targets x86_64-apple-darwin
            fi
            cp -f "${RUST_DIR}/target/x86_64-apple-darwin/release/libhiddify_rust.dylib" "${out_dylib}"
            cp -f "${RUST_DIR}/target/x86_64-apple-darwin/release/hiddify-firewall-ctl" "${out_ctl}"
            ;;
        universal|all)
            echo "==> Building Universal2 libhiddify_rust.dylib + hiddify-firewall-ctl (-j ${JOBS}) for macOS..."
            if [[ "${SKIP_CARGO_BUILD:-0}" != "1" ]]; then
                prebuild_desktop_targets aarch64-apple-darwin x86_64-apple-darwin
            fi
            lipo -create \
                "${RUST_DIR}/target/aarch64-apple-darwin/release/libhiddify_rust.dylib" \
                "${RUST_DIR}/target/x86_64-apple-darwin/release/libhiddify_rust.dylib" \
                -output "${out_dylib}"
            lipo -create \
                "${RUST_DIR}/target/aarch64-apple-darwin/release/hiddify-firewall-ctl" \
                "${RUST_DIR}/target/x86_64-apple-darwin/release/hiddify-firewall-ctl" \
                -output "${out_ctl}"
            ;;
        *)
            echo "ERROR: Unsupported macOS arch '${macos_arch}' (expected: arm64 | x86_64 | universal)" >&2
            exit 1
            ;;
    esac

    chmod 0755 "${out_dylib}" "${out_ctl}"
    install_name_tool -id "@rpath/libhiddify_rust.dylib" "${out_dylib}"
    clean_appledouble_and_perms "${ROOT_DIR}/macos/Frameworks"
    echo "==> Created ${out_dylib} and ${out_ctl} ($(lipo -archs "${out_dylib}"))"
}

build_android() {
    echo "==> Building libhiddify_rust.so (-j ${JOBS}) for Android ABIs..."
    local jni_root="${ROOT_DIR}/android/app/src/main/jniLibs"
    ensure_target aarch64-linux-android
    ensure_target armv7-linux-androideabi
    ensure_target x86_64-linux-android

    if command -v cargo-ndk >/dev/null 2>&1; then
        (cd "${RUST_DIR}" && cargo ndk \
            -t arm64-v8a \
            -t armeabi-v7a \
            -t x86_64 \
            -o "${jni_root}" \
            build -j "${JOBS}" --release -p hiddify-ffi)
    else
        local ndk_root="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
        if [[ -z "${ndk_root}" || ! -d "${ndk_root}" ]]; then
            local sdk_dir
            for sdk_dir in "${ANDROID_SDK_ROOT:-}" "${ANDROID_HOME:-}" "${HOME}/Library/Android/sdk" "${HOME}/Android/Sdk" "/usr/local/lib/android/sdk"; do
                if [[ -n "${sdk_dir}" && -d "${sdk_dir}/ndk" ]]; then
                    local latest_ndk
                    latest_ndk="$(ls -1 "${sdk_dir}/ndk" 2>/dev/null | sort -V | tail -n 1 || true)"
                    if [[ -n "${latest_ndk}" && -d "${sdk_dir}/ndk/${latest_ndk}" ]]; then
                        ndk_root="${sdk_dir}/ndk/${latest_ndk}"
                        break
                    fi
                fi
            done
        fi
        if [[ -z "${ndk_root}" || ! -d "${ndk_root}" ]]; then
            echo "ERROR: Set ANDROID_NDK_HOME or install cargo-ndk ('cargo install cargo-ndk') to cross-compile Android targets." >&2
            exit 1
        fi
        local prebuilt_dir="${ndk_root}/toolchains/llvm/prebuilt"
        local host_os host_arch host_tag=""
        case "$(uname -s)" in
            Darwin) host_os="darwin" ;;
            Linux)  host_os="linux" ;;
            MINGW*|MSYS*|CYGWIN*) host_os="windows" ;;
            *)      host_os="$(uname -s | tr '[:upper:]' '[:lower:]')" ;;
        esac
        host_arch="$(uname -m)"
        local candidate
        for candidate in "${host_os}-${host_arch}" "${host_os}-x86_64" "${host_os}-arm64" "${host_os}-aarch64"; do
            if [[ -d "${prebuilt_dir}/${candidate}" ]]; then
                host_tag="${candidate}"
                break
            fi
        done
        if [[ -z "${host_tag}" ]]; then
            host_tag="$(ls "${prebuilt_dir}" 2>/dev/null | grep -E "^${host_os}-" | head -n 1 || ls "${prebuilt_dir}" | head -n 1)"
        fi
        local tc_bin="${prebuilt_dir}/${host_tag}/bin"
        local api=21

        CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="${tc_bin}/aarch64-linux-android${api}-clang" \
        CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER="${tc_bin}/armv7a-linux-androideabi${api}-clang" \
        CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="${tc_bin}/x86_64-linux-android${api}-clang" \
            cargo build -j "${JOBS}" --manifest-path "${RUST_DIR}/Cargo.toml" --release -p hiddify-ffi \
            --target aarch64-linux-android --target armv7-linux-androideabi --target x86_64-linux-android

        mkdir -p "${jni_root}/arm64-v8a" "${jni_root}/armeabi-v7a" "${jni_root}/x86_64"
        cp "${RUST_DIR}/target/aarch64-linux-android/release/libhiddify_rust.so" "${jni_root}/arm64-v8a/"
        cp "${RUST_DIR}/target/armv7-linux-androideabi/release/libhiddify_rust.so" "${jni_root}/armeabi-v7a/"
        cp "${RUST_DIR}/target/x86_64-linux-android/release/libhiddify_rust.so" "${jni_root}/x86_64/"
    fi
    echo "==> Installed Android JNI libraries in ${jni_root}"
}

build_linux() {
    echo "==> Building libhiddify_rust.so + hiddify-firewall-ctl (-j ${JOBS}) for Linux..."
    local target="${1:-${LINUX_RUST_TARGET:-}}"
    if [[ -z "${target}" ]]; then
        case "$(uname -m)" in
            aarch64|arm64) target="aarch64-unknown-linux-gnu" ;;
            *) target="x86_64-unknown-linux-gnu" ;;
        esac
    fi
    ensure_target "${target}"
    cargo build -j "${JOBS}" --manifest-path "${RUST_DIR}/Cargo.toml" --release -p hiddify-ffi -p hiddify-firewall --target "${target}"
    mkdir -p "${RUST_DIR}/dist/linux"
    cp "${RUST_DIR}/target/${target}/release/libhiddify_rust.so" "${RUST_DIR}/dist/linux/libhiddify_rust.so"
    chmod 0755 "${RUST_DIR}/dist/linux/libhiddify_rust.so"
    if [[ -f "${RUST_DIR}/target/${target}/release/hiddify-firewall-ctl" ]]; then
        cp "${RUST_DIR}/target/${target}/release/hiddify-firewall-ctl" "${RUST_DIR}/dist/linux/hiddify-firewall-ctl"
        chmod 0755 "${RUST_DIR}/dist/linux/hiddify-firewall-ctl"
    fi
    echo "==> Created ${RUST_DIR}/dist/linux/libhiddify_rust.so and hiddify-firewall-ctl"
}

build_windows() {
    local target="${1:-${RUST_WINDOWS_TARGET:-x86_64-pc-windows-msvc}}"
    echo "==> Building hiddify_rust.dll + hiddify-firewall-ctl.exe (-j ${JOBS}) for Windows (${target})..."
    ensure_target "${target}"
    cargo build -j "${JOBS}" --manifest-path "${RUST_DIR}/Cargo.toml" --release -p hiddify-ffi -p hiddify-firewall --target "${target}"
    mkdir -p "${RUST_DIR}/dist/windows"
    local built_dll="${RUST_DIR}/target/${target}/release/hiddify_rust.dll"
    if [[ ! -f "${built_dll}" && -f "${RUST_DIR}/target/${target}/release/libhiddify_rust.dll" ]]; then
        built_dll="${RUST_DIR}/target/${target}/release/libhiddify_rust.dll"
    fi
    cp -f "${built_dll}" "${RUST_DIR}/dist/windows/hiddify_rust.dll"
    if [[ -f "${RUST_DIR}/target/${target}/release/hiddify-firewall-ctl.exe" ]]; then
        cp -f "${RUST_DIR}/target/${target}/release/hiddify-firewall-ctl.exe" "${RUST_DIR}/dist/windows/hiddify-firewall-ctl.exe"
    fi
    echo "==> Created ${RUST_DIR}/dist/windows/hiddify_rust.dll and hiddify-firewall-ctl.exe"
}

run_tests() {
    echo "==> Running standalone Rust tests (-j ${JOBS})..."
    cargo test -j "${JOBS}" --manifest-path "${ROOT_DIR}/standalone_tests/rust/Cargo.toml"
}

case "${1:-host}" in
    host)    build_host ;;
    ios)     build_ios "${2:-${IOS_ARCH:-all}}" ;;
    macos)   build_macos "${2:-${MACOS_ARCH:-universal}}" ;;
    prebuild-targets) shift; prebuild_targets "$@" ;;
    android) build_android ;;
    linux)   build_linux "${2:-}" ;;
    windows) build_windows "${2:-}" ;;
    test)    run_tests ;;
    *)
        echo "Usage: $0 {host|ios [arm64|all]|macos [arm64|x86_64|universal]|prebuild-targets <triples...>|android|linux [target]|windows [target]|test}" >&2
        exit 1
        ;;
esac
