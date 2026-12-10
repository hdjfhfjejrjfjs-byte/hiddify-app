#!/usr/bin/env bash
# Sourced by root ./build.sh — do not execute standalone.

# ==============================================================================
# 阶段 4：构建 macOS (.app / 可选 .dmg)
# ==============================================================================
resolve_macos_sign_mode() {
  case "$SIGN_MODE" in
    unsigned|adhoc)
      echo "unsigned"
      ;;
    developer-id|signed)
      echo "developer-id"
      ;;
    app-store)
      echo "app-store"
      ;;
    auto)
      if [[ -f "$ROOT_DIR/macos/Runner/Configs/NetworkExtension.local.xcconfig" ]] \
        && security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
        echo "developer-id"
      else
        echo "unsigned"
      fi
      ;;
  esac
}

load_env_file() {
  local env_file="$1"
  if [[ -f "$env_file" ]]; then
    set -a
    # shellcheck disable=SC1090
    . "$env_file"
    set +a
  fi
}

DETECTED_MACOS_SIGN_ID="-"
DETECTED_MACOS_USE_RUNTIME=false
detect_macos_sign_params() {
  local app="$1"
  local effective_sign="$2"
  DETECTED_MACOS_SIGN_ID="-"
  DETECTED_MACOS_USE_RUNTIME=false

  if [[ "$effective_sign" != "unsigned" ]]; then
    local cs_info detected_auth cert_sha1
    cs_info="$(codesign -dvv "$app" 2>&1 || true)"
    detected_auth="$(printf '%s\n' "$cs_info" | sed -n 's/^Authority=//p' | head -n 1)"
    if [[ -n "$detected_auth" ]]; then
      # 优先解析 40 位证书 SHA-1 指纹签名，防止钥匙串存在同名新旧证书时因名称歧义报错
      cert_sha1="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -v auth="\"$detected_auth\"" 'index($0, auth) > 0 {print $2; exit}')"
      if [[ "$cert_sha1" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        DETECTED_MACOS_SIGN_ID="$cert_sha1"
      else
        DETECTED_MACOS_SIGN_ID="$detected_auth"
      fi
    fi
    if printf '%s\n' "$cs_info" | grep -q '(runtime)'; then
      DETECTED_MACOS_USE_RUNTIME=true
    fi
  fi
}

resign_macos_target() {
  local target="$1"
  local sign_id="$2"
  local use_runtime="$3"
  local flags=(--force --sign "$sign_id")
  if [[ "$use_runtime" == true ]]; then
    flags+=(--options runtime --timestamp)
  else
    flags+=(--timestamp=none)
  fi

  # 预先备份目标原有的 entitlements，防止 --preserve-metadata 失败回退时静默丢失沙盒或扩展权限
  local ent_xml=""
  ent_xml="$(codesign -d --entitlements :- "$target" 2>/dev/null || true)"

  if ! codesign "${flags[@]}" --preserve-metadata=entitlements,requirements,flags,runtime "$target" >/dev/null 2>&1; then
    if [[ "$ent_xml" == *"<plist"* ]]; then
      local tmp_ent
      tmp_ent="$(mktemp "${TMPDIR:-/tmp}/hiddify-ent.XXXXXX")"
      printf '%s\n' "$ent_xml" > "$tmp_ent"
      if ! codesign "${flags[@]}" --entitlements "$tmp_ent" "$target" >/dev/null 2>&1; then
        rm -f "$tmp_ent"
        die "重签 macOS 组件失败 (带 entitlements): $target"
      fi
      rm -f "$tmp_ent"
    else
      codesign "${flags[@]}" "$target" >/dev/null 2>&1 || die "重签 macOS 组件失败: $target"
    fi
  fi
}

resign_macos_bundle_inside_out() {
  local app="$1"
  local sign_id="$2"
  local use_runtime="$3"

  # 按路径深度从深到浅依次重签所有嵌套二进制与子 Bundle（覆盖扩展内部嵌套 Frameworks）
  local item
  while IFS= read -r item; do
    [[ -n "$item" && -e "$item" ]] || continue
    resign_macos_target "$item" "$sign_id" "$use_runtime"
  done < <(
    find "$app/Contents" \( \
      -type f \( -name '*.dylib' -o -name '*.so' \) \
      -o -type d \( -name '*.framework' -o -name '*.xpc' -o -name '*.appex' -o -name '*.systemextension' -o -name '*.app' \) \
    \) -print 2>/dev/null | awk -F/ '{print NF "\t" $0}' | LC_ALL=C sort -rn | cut -f2-
  )

  resign_macos_target "$app" "$sign_id" "$use_runtime"
  codesign --verify --deep --strict "$app" >/dev/null 2>&1 || die "macOS 应用包代码签名校验失败: $app"
}

thin_macos_app_bundle() {
  local app="$1"
  local target_arch="$2"
  local effective_sign="$3"
  local force_resign="${4:-false}"
  [[ "$target_arch" == "arm64" || "$target_arch" == "x86_64" ]] || return 0

  local size_before core_before
  size_before="$(du -sh "$app" | awk '{print $1}')"
  core_before="$(du -sh "$app/Contents/Frameworks/hiddify-core.dylib" 2>/dev/null | awk '{print $1}' || echo 'N/A')"

  detect_macos_sign_params "$app" "$effective_sign"

  log_info "正在将 $app 中剩余预编译多架构框架裁剪为单架构 ($target_arch)..."
  local thinned_count=0
  local bin archs mode
  while IFS= read -r -d '' bin; do
    archs="$(lipo -archs "$bin" 2>/dev/null || true)"
    # 仅处理含多架构（包含空格）且包含目标架构的胖二进制
    if [[ "$archs" == *" "* && " $archs " == *" $target_arch "* ]]; then
      mode="$(stat -f '%Lp' "$bin" 2>/dev/null || echo '755')"
      lipo -thin "$target_arch" "$bin" -output "${bin}.thin" || die "lipo 裁剪失败: $bin"
      chmod "$mode" "${bin}.thin" 2>/dev/null || chmod 0755 "${bin}.thin"
      mv -f "${bin}.thin" "$bin"
      thinned_count=$((thinned_count + 1))
    fi
  done < <(find "$app" -type f \( -perm +111 -o -name '*.dylib' \) -print0)

  if [[ $thinned_count -gt 0 || "$force_resign" == true ]]; then
    resign_macos_bundle_inside_out "$app" "$DETECTED_MACOS_SIGN_ID" "$DETECTED_MACOS_USE_RUNTIME"
    local size_after core_after
    size_after="$(du -sh "$app" | awk '{print $1}')"
    core_after="$(du -sh "$app/Contents/Frameworks/hiddify-core.dylib" 2>/dev/null | awk '{print $1}' || echo 'N/A')"
    log_ok "单架构 ($target_arch) 裁剪并重签完成: 处理 ${thinned_count} 个胖二进制 | App ${size_before} -> ${size_after} | hiddify-core.dylib ${core_before} -> ${core_after}"
  else
    codesign --verify --deep --strict "$app" >/dev/null 2>&1 || die "macOS 应用包代码签名校验失败: $app"
    log_ok "单架构 ($target_arch) 校验完成: 全部二进制已原生为单架构 (${size_before})"
  fi
}

build_macos() {
  log_step "6/6 [macOS] 开始编译 macOS 客户端 (.app)"
  cd "$ROOT_DIR"

  local effective_sign
  effective_sign="$(resolve_macos_sign_mode)"
  log_info "macOS 签名方式: $effective_sign | 目标架构: $MACOS_ARCH"

  local extra_defines=()
  local saved_xcconfig="${XCODE_XCCONFIG_FILE:-}"
  local base_xcconfig=""

  case "$effective_sign" in
    unsigned)
      base_xcconfig="$ROOT_DIR/macos/Runner/Configs/Unsigned.xcconfig"
      ;;
    developer-id)
      load_env_file "$ROOT_DIR/macos/Runner/Configs/Notarization.local.env"
      if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
        die "未在本机钥匙串检测到 Developer ID Application 证书，请在菜单中选择无签名构建或先导入证书"
      fi
      if [[ -z "$saved_xcconfig" && ! -f "$ROOT_DIR/macos/Runner/Configs/NetworkExtension.local.xcconfig" ]]; then
        log_warn "未检测到 macos/Runner/Configs/NetworkExtension.local.xcconfig（System Extension 需配置 Developer ID 描述文件，若签名报错请参考 .example 创建）"
      fi
      base_xcconfig="$saved_xcconfig"
      ;;
    app-store)
      load_env_file "$ROOT_DIR/macos/Runner/Configs/AppStore.local.env"
      base_xcconfig="$ROOT_DIR/macos/Runner/Configs/AppStore.xcconfig"
      extra_defines+=(--dart-define "release=app-store")
      ;;
  esac

  local saved_arm64_only_set=false
  local saved_arm64_only=""
  if [[ "${FLUTTER_MACOS_ARM64_ONLY+set}" == "set" ]]; then
    saved_arm64_only_set=true
    saved_arm64_only="$FLUTTER_MACOS_ARM64_ONLY"
  fi
  if [[ "$MACOS_ARCH" == "arm64" ]]; then
    export FLUTTER_MACOS_ARM64_ONLY=true
  else
    export FLUTTER_MACOS_ARM64_ONLY=false
  fi

  # Xcode 27 的 xcodebuild -quiet 在第三方 SwiftPM 插件（如 mobile_scanner）输出告警时会误打印
  # "error: the following command failed with exit code 0"；通过 FLUTTER_XCODE_ 向 xcodebuild 注入告警抑制
  local saved_suppress_swift_warn_set=false
  local saved_suppress_swift_warn=""
  if [[ "${FLUTTER_XCODE_SWIFT_SUPPRESS_WARNINGS+set}" == "set" ]]; then
    saved_suppress_swift_warn_set=true
    saved_suppress_swift_warn="$FLUTTER_XCODE_SWIFT_SUPPRESS_WARNINGS"
  fi
  export FLUTTER_XCODE_SWIFT_SUPPRESS_WARNINGS=YES

  # 单架构模式下直接通过 XCODE_XCCONFIG_FILE 向 xcodebuild 注入 ARCHS，避免双架构重复编译 Dart/Swift/Pods/Launcher
  if [[ "$MACOS_ARCH" == "arm64" || "$MACOS_ARCH" == "x86_64" ]]; then
    TEMP_XCCONFIG_FILE="$(mktemp "${TMPDIR:-/tmp}/hiddify-macos-xcconfig.XXXXXX")"
    if [[ -n "$base_xcconfig" && -f "$base_xcconfig" ]]; then
      cat "$base_xcconfig" > "$TEMP_XCCONFIG_FILE"
      printf '\n' >> "$TEMP_XCCONFIG_FILE"
    fi
    printf 'ARCHS = %s\nONLY_ACTIVE_ARCH = NO\n' "$MACOS_ARCH" >> "$TEMP_XCCONFIG_FILE"
    export XCODE_XCCONFIG_FILE="$TEMP_XCCONFIG_FILE"
  elif [[ -n "$base_xcconfig" ]]; then
    export XCODE_XCCONFIG_FILE="$base_xcconfig"
  else
    unset XCODE_XCCONFIG_FILE || true
  fi

  # 校验核心框架存在并前置按需准备 macOS Pods（Pods 未变化时 1ms 跳过，避免构建中途失败重跑）
  bash "$ROOT_DIR/macos/scripts/build-admin-bgservice-core.sh"
  if [[ ! -f "$ROOT_DIR/macos/Flutter/ephemeral/Flutter-Generated.xcconfig" ]]; then
    run_pub_get
  fi
  run_pod_install "macos"

  log_info "执行 flutter build macos --release (arch=$MACOS_ARCH)..."
  local build_cmd=(
    flutter build macos --release
    --target "$BUILD_TARGET"
    --dart-define "sentry_dsn=$SENTRY_DSN"
    --dart-define "commit=$APP_COMMIT"
  )
  if [[ ${#extra_defines[@]} -gt 0 ]]; then
    build_cmd+=("${extra_defines[@]}")
  fi

  if ! "${build_cmd[@]}"; then
    log_fix "首次 macOS 构建失败，尝试强制刷新 macos Pods 依赖并重试..."
    FORCE_DEPS=true run_pod_install "macos"
    "${build_cmd[@]}" || die "macOS 客户端编译失败"
  fi

  # 清理临时 xcconfig 并恢复外部环境变量
  if [[ -n "${TEMP_XCCONFIG_FILE:-}" && -f "$TEMP_XCCONFIG_FILE" ]]; then
    rm -f "$TEMP_XCCONFIG_FILE"
    TEMP_XCCONFIG_FILE=""
  fi
  if [[ -n "$saved_xcconfig" ]]; then
    export XCODE_XCCONFIG_FILE="$saved_xcconfig"
  else
    unset XCODE_XCCONFIG_FILE || true
  fi
  if [[ "$saved_arm64_only_set" == true ]]; then
    export FLUTTER_MACOS_ARM64_ONLY="$saved_arm64_only"
  else
    unset FLUTTER_MACOS_ARM64_ONLY || true
  fi
  if [[ "$saved_suppress_swift_warn_set" == true ]]; then
    export FLUTTER_XCODE_SWIFT_SUPPRESS_WARNINGS="$saved_suppress_swift_warn"
  else
    unset FLUTTER_XCODE_SWIFT_SUPPRESS_WARNINGS || true
  fi

  local built_app="$ROOT_DIR/build/macos/Build/Products/Release/Hiddify.app"
  [[ -d "$built_app" ]] || die "未找到编译产物: $built_app"

  # 先复制到输出目录再做包内修补与裁剪，避免改动 Xcode 构建目录破坏下次增量构建缓存
  mkdir -p "$OUTPUT_DIR"
  local out_app="$OUTPUT_DIR/Hiddify.app"
  rm -rf "$out_app"
  ditto "$built_app" "$out_app"

  local bundle_mutated=false
  if [[ ! -f "$out_app/Contents/Frameworks/libhiddify_rust.dylib" ]]; then
    if [[ "$effective_sign" == "unsigned" && -f "$ROOT_DIR/macos/Frameworks/libhiddify_rust.dylib" ]]; then
      log_fix "补齐嵌入 libhiddify_rust.dylib 到 Hiddify.app/Contents/Frameworks..."
      mkdir -p "$out_app/Contents/Frameworks"
      cp -f "$ROOT_DIR/macos/Frameworks/libhiddify_rust.dylib" "$out_app/Contents/Frameworks/libhiddify_rust.dylib"
      bundle_mutated=true
    else
      die "macOS 产物缺少嵌入的 libhiddify_rust.dylib: $out_app/Contents/Frameworks/libhiddify_rust.dylib"
    fi
  fi
  if [[ -n "$(find "$out_app" -name '._*' -print -quit 2>/dev/null)" ]]; then
    find "$out_app" -name '._*' -delete 2>/dev/null || true
    bundle_mutated=true
  fi

  if [[ "$effective_sign" == "app-store" ]]; then
    local unreadable
    unreadable="$(find "$out_app" ! -perm -o=r -print 2>/dev/null || true)"
    if [[ -n "$unreadable" ]]; then
      chmod -R a+rX "$out_app"
      bundle_mutated=true
    fi
  fi

  if [[ "$MACOS_ARCH" != "universal" ]]; then
    thin_macos_app_bundle "$out_app" "$MACOS_ARCH" "$effective_sign" "$bundle_mutated"
  elif [[ "$bundle_mutated" == true ]]; then
    detect_macos_sign_params "$out_app" "$effective_sign"
    resign_macos_bundle_inside_out "$out_app" "$DETECTED_MACOS_SIGN_ID" "$DETECTED_MACOS_USE_RUNTIME"
  fi
  touch "$out_app"
  record_built_artifact "$out_app"

  log_ok "macOS .app 编译成功: $out_app ($MACOS_ARCH)"

  local out_pkg=""
  if [[ "$effective_sign" == "app-store" ]]; then
    local mas_identity="${APPLE_MAS_INSTALLER_SIGN_IDENTITY:-}"
    if [[ -z "$mas_identity" ]]; then
      mas_identity="$(security find-identity -v 2>/dev/null | sed -nE 's/.*"(3rd Party Mac Developer Installer: [^"]*)".*/\1/p' | head -n 1 || true)"
    fi
    if [[ -n "$mas_identity" ]]; then
      out_pkg="$OUTPUT_DIR/Hiddify-macOS-${APP_VERSION}-appstore.pkg"
      productbuild --component "$out_app" /Applications --sign "$mas_identity" "$out_pkg" >/dev/null
      record_built_artifact "$out_pkg"
      log_ok "Mac App Store 安装包构建成功: $out_pkg"
    else
      log_info "提示: 未检测到 '3rd Party Mac Developer Installer' 证书，已跳过生成上传 App Store Connect 所需的 .pkg"
    fi
  fi

  if [[ "$BUILD_DMG" == true ]]; then
    local dmg_suffix=""
    [[ "$MACOS_ARCH" != "universal" ]] && dmg_suffix="-${MACOS_ARCH}"
    local out_dmg="$OUTPUT_DIR/Hiddify-macOS-${APP_VERSION}${dmg_suffix}.dmg"
    local stage_dir
    stage_dir="$(mktemp -d)"
    ditto "$out_app" "$stage_dir/Hiddify.app"
    ln -s /Applications "$stage_dir/Applications"
    hdiutil create -volname "Hiddify" -srcfolder "$stage_dir" -format UDZO -ov "$out_dmg" >/dev/null
    rm -rf "$stage_dir"
    if [[ "$effective_sign" == "developer-id" ]] \
      && [[ -n "${APPLE_MACOS_INSTALLER_SIGN_IDENTITY:-}" ]] \
      && [[ -n "${APPLE_NOTARIZATION_APPLE_ID:-}" ]] \
      && [[ -n "${APPLE_NOTARIZATION_TEAM_ID:-}" ]] \
      && [[ -n "${APPLE_NOTARIZATION_PASSWORD:-}" ]]; then
      ensure_python3
      log_info "检测到公证凭据，正在对 Developer ID .dmg 执行 Apple 公证与装订..."
      bash "$ROOT_DIR/macos/scripts/notarize-release.sh" "$out_dmg"
    fi
    record_built_artifact "$out_dmg"
    log_ok "macOS .dmg 打包成功: $out_dmg"
  fi
}

# ==============================================================================
# 阶段 5：构建 iOS (.ipa) 与真机签名安装 (plumesign)
# ==============================================================================
RESOLVED_DEVICE_ID=""
RESOLVED_DEVICE_UDID=""

read_ios_pbx_value() {
  local key="$1"
  local pbx="$ROOT_DIR/ios/Runner.xcodeproj/project.pbxproj"
  [[ -f "$pbx" ]] || return 0
  sed -n "s/^[[:space:]]*${key} = \([^;]*\);.*/\1/p" "$pbx" | head -n 1 | tr -d '[:space:]"'"'"
}

read_ios_base_bundle_id() {
  local app_plist="$1"
  local base_id=""
  if [[ -f "$app_plist" ]]; then
    base_id="$(plutil -extract BASE_BUNDLE_IDENTIFIER raw -o - "$app_plist" 2>/dev/null || true)"
    if [[ -z "$base_id" || "$base_id" == *'$('* ]]; then
      base_id="$(plutil -extract CFBundleIdentifier raw -o - "$app_plist" 2>/dev/null || true)"
    fi
  fi
  if [[ -z "$base_id" || "$base_id" == *'$('* ]]; then
    base_id="$(awk -F= '/^[[:space:]]*BASE_BUNDLE_IDENTIFIER[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$ROOT_DIR/ios/Base.xcconfig" 2>/dev/null || true)"
  fi
  printf '%s\n' "${base_id:-apple.hiddify.com}"
}

verify_ios_app() {
  local app="$1"
  [[ -d "$app" ]] || die "未找到 iOS .app 产物: $app"
  [[ -f "$app/Info.plist" ]] || die "Info.plist 缺失: $app/Info.plist"
  plutil -lint "$app/Info.plist" >/dev/null || die "Info.plist 格式无效: $app/Info.plist"

  local exe_name exe_path
  exe_name="$(plutil -extract CFBundleExecutable raw -o - "$app/Info.plist" 2>/dev/null || basename "$app" .app)"
  exe_path="$app/$exe_name"
  [[ -f "$exe_path" ]] || die "主可执行文件缺失: $exe_path"
  [[ -x "$exe_path" ]] || log_warn "可执行文件缺少可执行权限标记: $exe_path"
  [[ -f "$app/Frameworks/HiddifyRust.framework/HiddifyRust" ]] \
    || die "iOS .app 缺少嵌入的 Rust 动态框架: $app/Frameworks/HiddifyRust.framework/HiddifyRust"

  local expected_short_ver="${APP_VERSION%%+*}"
  local got_ver
  got_ver="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Info.plist" 2>/dev/null || true)"
  if [[ -n "$got_ver" && -n "$expected_short_ver" && "$got_ver" != "$expected_short_ver" ]]; then
    log_warn "Info.plist CFBundleShortVersionString ($got_ver) 与 pubspec.yaml ($expected_short_ver) 不一致"
  fi
}

strip_single_bundle_signature() {
  local bundle="$1"
  [[ -d "$bundle" ]] || return 0
  codesign --remove-signature "$bundle" >/dev/null 2>&1 || codesign --remove "$bundle" >/dev/null 2>&1 || true
  rm -rf "$bundle/_CodeSignature" "$bundle/embedded.mobileprovision" "$bundle"/.ldid.*
}

strip_ios_app_signatures() {
  local app="$1"
  local sub nested_fw
  if [[ -d "$app/Frameworks" ]]; then
    for sub in "$app/Frameworks"/*; do
      [[ -e "$sub" ]] || continue
      if [[ -d "$sub" ]]; then
        strip_single_bundle_signature "$sub"
      else
        codesign --remove-signature "$sub" >/dev/null 2>&1 || true
      fi
    done
  fi
  if [[ -d "$app/PlugIns" ]]; then
    for sub in "$app/PlugIns"/*.appex; do
      [[ -d "$sub" ]] || continue
      if [[ -d "$sub/Frameworks" ]]; then
        for nested_fw in "$sub/Frameworks"/*; do
          [[ -e "$nested_fw" ]] || continue
          if [[ -d "$nested_fw" ]]; then
            strip_single_bundle_signature "$nested_fw"
          else
            codesign --remove-signature "$nested_fw" >/dev/null 2>&1 || true
          fi
        done
      fi
      strip_single_bundle_signature "$sub"
    done
  fi
  strip_single_bundle_signature "$app"
}

ensure_ldid() {
  if command -v ldid >/dev/null 2>&1; then
    return 0
  fi
  ensure_homebrew
  log_fix "未检测到 ldid，正在通过 Homebrew 自动安装 ldid（TrollStore 伪签 VPN 权限所需）..."
  brew install ldid || die "ldid 自动安装失败，请手动执行 brew install ldid"
  hash -r
  command -v ldid >/dev/null 2>&1 || die "ldid 仍不可用，请检查 Homebrew 环境"
}

ensure_afcclient() {
  if command -v afcclient >/dev/null 2>&1; then
    return 0
  fi
  ensure_homebrew
  log_fix "未检测到 afcclient，正在通过 Homebrew 自动安装 libimobiledevice（TrollStore USB 传输所需）..."
  brew install libimobiledevice || die "libimobiledevice 自动安装失败，请手动执行 brew install libimobiledevice"
  hash -r
  command -v afcclient >/dev/null 2>&1 || die "afcclient 仍不可用，请检查 libimobiledevice 安装"
}

render_ios_entitlements() {
  local src_plist="$1"
  local dst_plist="$2"
  local base_bundle_id="$3"
  local bundle_id="$4"
  local team_id="$5"

  [[ -f "$src_plist" ]] || die "未找到 entitlements 文件: $src_plist"
  ensure_python3
  python3 - "$src_plist" "$dst_plist" "$base_bundle_id" "$bundle_id" "$team_id" <<'PY'
import plistlib, sys

src, dst, base_id, bundle_id, team_id = sys.argv[1:6]
raw = open(src, "rb").read().decode("utf-8")
raw = raw.replace("$(BASE_BUNDLE_IDENTIFIER)", base_id).replace("${BASE_BUNDLE_IDENTIFIER}", base_id)
data = plistlib.loads(raw.encode("utf-8"))

if team_id and bundle_id:
    data["application-identifier"] = f"{team_id}.{bundle_id}"
    data["com.apple.developer.team-identifier"] = team_id
    data["keychain-access-groups"] = [f"{team_id}.{base_id}"]

with open(dst, "wb") as f:
    plistlib.dump(data, f, fmt=plistlib.FMT_XML, sort_keys=True)
PY

  plutil -lint "$dst_plist" >/dev/null || die "生成的 entitlements plist 无效: $dst_plist"
}

sign_bundle_ad_hoc() {
  local bundle="$1"
  local entitlements="${2:-}"
  if command -v ldid >/dev/null 2>&1; then
    local target="$bundle"
    # Procursus ldid 若直接传入 .app 目录会递归把主包的 entitlements 覆盖到 PlugIns/*.appex 和 Frameworks/* 上；
    # 因此对所有 .app / .appex / .framework 均精确指向其自身 Mach-O 主可执行文件单独签名
    if [[ -d "$bundle" ]]; then
      local bin_name=""
      if [[ -f "$bundle/Info.plist" ]]; then
        bin_name="$(plutil -extract CFBundleExecutable raw -o - "$bundle/Info.plist" 2>/dev/null || true)"
      fi
      if [[ -z "$bin_name" ]]; then
        bin_name="$(basename "$bundle")"
        bin_name="${bin_name%.*}"
      fi
      target="$bundle/$bin_name"
      [[ -f "$target" ]] || return 0
    fi
    if [[ -n "$entitlements" ]]; then
      ldid -S"$entitlements" "$target"
    else
      ldid -S "$target"
    fi
  else
    if [[ "${TROLLSTORE_MODE:-false}" == true ]]; then
      die "TrollStore 模式需要 ldid 将 VPN 与 App Group 权限伪签进二进制（请执行 brew install ldid）"
    fi
    if [[ -n "$entitlements" ]]; then
      codesign --force --sign - \
        --entitlements "$entitlements" \
        --generate-entitlement-der \
        --timestamp=none "$bundle"
    else
      codesign --force --sign - --timestamp=none "$bundle"
    fi
  fi
}

verify_bundle_entitlements() {
  local bundle="$1"
  local role="${2:-vpn}"
  local exe_name exe_path dump
  exe_name="$(plutil -extract CFBundleExecutable raw -o - "$bundle/Info.plist" 2>/dev/null || true)"
  if [[ -z "$exe_name" ]]; then
    exe_name="$(basename "$bundle")"
    exe_name="${exe_name%.*}"
  fi
  exe_path="$bundle/$exe_name"
  if [[ "${TROLLSTORE_MODE:-false}" == true && ! -f "$exe_path" ]]; then
    die "TrollStore 模式下找不到可执行文件 $exe_path，无法校验权限"
  fi
  if [[ "${TROLLSTORE_MODE:-false}" == true ]] && ! command -v ldid >/dev/null 2>&1; then
    die "TrollStore 模式需要 ldid 校验 entitlements（请执行 brew install ldid）"
  fi
  if command -v ldid >/dev/null 2>&1; then
    dump="$(ldid -e "$exe_path" 2>/dev/null || true)"
  else
    dump="$(codesign -d --entitlements :- "$exe_path" 2>/dev/null || codesign -d --entitlements - "$exe_path" 2>/dev/null || true)"
  fi
  # 巨魔安装不会补上描述文件里没有的权限，缺了 VPN 或 App Group 就必须让构建失败。
  if [[ "${TROLLSTORE_MODE:-false}" == true ]]; then
    local key
    local required_keys=(
      com.apple.security.application-groups
      com.apple.developer.networking.networkextension
      packet-tunnel-provider
    )
    if [[ "$role" != "widget" ]]; then
      required_keys+=(
        com.apple.developer.networking.vpn.api
        allow-vpn
      )
    fi
    for key in "${required_keys[@]}"; do
      [[ "$dump" == *"$key"* ]] || die "TrollStore 模式下 $exe_path 缺少权限 $key"
    done
  fi
  if [[ "$dump" != *com.apple.security.application-groups* ]]; then
    log_warn "未能在 $exe_path 中读回 com.apple.security.application-groups 权限声明"
  elif [[ "$dump" == *'$(BASE_BUNDLE_IDENTIFIER)'* ]]; then
    die "$exe_path 中的 BASE_BUNDLE_IDENTIFIER 未展开: $dump"
  fi
}

embed_ios_ad_hoc_entitlements() {
  local app="$1"
  local base_bundle_id team_id
  base_bundle_id="$(read_ios_base_bundle_id "$app/Info.plist")"
  team_id="$(awk -F= '/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$ROOT_DIR/ios/Base.xcconfig" 2>/dev/null || true)"
  team_id="${team_id:-M7Q8ASP66Z}"

  if [[ "${TROLLSTORE_MODE:-false}" == true ]]; then
    ensure_ldid
  fi

  local ent_dir
  ent_dir="$(mktemp -d)"

  local runner_ent="$ent_dir/Runner.entitlements"
  render_ios_entitlements "$ROOT_DIR/ios/Runner/Runner.entitlements" "$runner_ent" "$base_bundle_id" "$base_bundle_id" "$team_id"

  local tunnel_ent="$ent_dir/HiddifyPacketTunnel.entitlements"
  if [[ -f "$ROOT_DIR/ios/HiddifyPacketTunnel/HiddifyPacketTunnel.entitlements" ]]; then
    render_ios_entitlements "$ROOT_DIR/ios/HiddifyPacketTunnel/HiddifyPacketTunnel.entitlements" "$tunnel_ent" "$base_bundle_id" "${base_bundle_id}.HiddifyPacketTunnel" "$team_id"
  fi

  local widget_ent="$ent_dir/HiddifyWidget.entitlements"
  if [[ -f "$ROOT_DIR/ios/HiddifyWidget/HiddifyWidget.entitlements" ]]; then
    render_ios_entitlements "$ROOT_DIR/ios/HiddifyWidget/HiddifyWidget.entitlements" "$widget_ent" "$base_bundle_id" "${base_bundle_id}.HiddifyWidget" "$team_id"
  fi

  if [[ "${TROLLSTORE_MODE:-false}" == true ]]; then
    [[ -d "$app/PlugIns/HiddifyPacketTunnel.appex" ]] || die "TrollStore 模式下缺少 PlugIns/HiddifyPacketTunnel.appex，无法嵌入 VPN 权限"
    [[ -f "$tunnel_ent" ]] || die "TrollStore 模式下未能生成 HiddifyPacketTunnel entitlements"
  fi

  strip_ios_app_signatures "$app"

  # 由内向外依次对所有 Frameworks、PlugIns(.appex) 和主包进行 Ad-hoc 签名（兼容 TrollStore Lite / Dopamine / codesign）
  if [[ -d "$app/Frameworks" ]]; then
    local fw
    for fw in "$app/Frameworks"/*; do
      [[ -e "$fw" ]] && sign_bundle_ad_hoc "$fw"
    done
  fi

  if [[ -d "$app/PlugIns" ]]; then
    local appex nested_fw
    for appex in "$app/PlugIns"/*.appex; do
      [[ -d "$appex" ]] || continue
      if [[ -d "$appex/Frameworks" ]]; then
        for nested_fw in "$appex/Frameworks"/*; do
          [[ -e "$nested_fw" ]] && sign_bundle_ad_hoc "$nested_fw"
        done
      fi
      if [[ "$(basename "$appex")" == "HiddifyPacketTunnel.appex" && -f "$tunnel_ent" ]]; then
        sign_bundle_ad_hoc "$appex" "$tunnel_ent"
        verify_bundle_entitlements "$appex"
      elif [[ "$(basename "$appex")" == "HiddifyWidget.appex" && -f "$widget_ent" ]]; then
        sign_bundle_ad_hoc "$appex" "$widget_ent"
        verify_bundle_entitlements "$appex" "widget"
      else
        sign_bundle_ad_hoc "$appex"
      fi
    done
  fi

  sign_bundle_ad_hoc "$app" "$runner_ent"
  verify_bundle_entitlements "$app"

  rm -rf "$ent_dir"
}

has_ios_signing_ready() {
  local plist="$1"
  [[ -f "$plist" ]] || return 1
  # 检查钥匙串是否有 Apple Distribution 或 iPhone Distribution 证书
  security find-identity -v -p codesigning 2>/dev/null | grep -Eq "Apple Distribution|iPhone Distribution" || return 1
  # 检查本机是否存在匹配的 provisioning profile
  local profiles_dir="$HOME/Library/MobileDevice/Provisioning Profiles"
  local xcode_profiles_dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
  local has_profile=false
  if [[ -d "$profiles_dir" ]] && [[ -n "$(ls -A "$profiles_dir" 2>/dev/null)" ]]; then
    has_profile=true
  elif [[ -d "$xcode_profiles_dir" ]] && [[ -n "$(ls -A "$xcode_profiles_dir" 2>/dev/null)" ]]; then
    has_profile=true
  fi
  [[ "$has_profile" == true ]]
}

resolve_ios_sign_mode() {
  # 即使调用方没把 SIGN_MODE 改成 unsigned（例如本机已有 Distribution 证书的 auto），
  # TrollStore 也必须走无签名 + ldid，不能导出 app-store IPA。
  if [[ "${TROLLSTORE_MODE:-false}" == true ]]; then
    echo "unsigned"
    return
  fi
  local plist="${EXPORT_OPTIONS:-$ROOT_DIR/ios/exportOptions.plist}"
  case "$SIGN_MODE" in
    unsigned|adhoc)
      echo "unsigned"
      ;;
    signed|app-store)
      echo "signed"
      ;;
    developer-id|auto)
      if has_ios_signing_ready "$plist"; then
        echo "signed"
      else
        echo "unsigned"
      fi
      ;;
  esac
}

package_unsigned_ipa() {
  local app_path="$1"
  local out_ipa="$2"
  verify_ios_app "$app_path"

  local stage_dir
  stage_dir="$(mktemp -d)"
  mkdir -p "$stage_dir/Payload"
  local staged_app="$stage_dir/Payload/$(basename "$app_path")"
  ditto "$app_path" "$staged_app"

  log_info "清理旧签名并嵌入 Ad-hoc Entitlements (Hiddify + HiddifyPacketTunnel + HiddifyWidget)..."
  embed_ios_ad_hoc_entitlements "$staged_app"
  verify_ios_app "$staged_app"

  mkdir -p "$(dirname "$out_ipa")"
  rm -f "$out_ipa"
  (
    cd "$stage_dir"
    # 使用 -y 保留符号链接，标准 IPA zip 结构为 Payload/<App>.app
    zip -qry "$out_ipa" Payload
  )
  rm -rf "$stage_dir"
  [[ -s "$out_ipa" ]] || die "生成 IPA 文件失败: $out_ipa"
}

resolve_plumesign_bin() {
  local candidates=()
  if [[ -n "$PLUMESIGN_BIN" ]]; then
    candidates+=("$PLUMESIGN_BIN")
  fi
  candidates+=(
    "/Applications/Impactor.app/Contents/MacOS/plumesign"
    "$HOME/Applications/Impactor.app/Contents/MacOS/plumesign"
  )
  if command -v plumesign >/dev/null 2>&1; then
    candidates+=("$(command -v plumesign)")
  fi
  local parent1 parent2 parent3
  parent1="$(cd "$ROOT_DIR/.." 2>/dev/null && pwd || true)"
  parent2="$(cd "$ROOT_DIR/../.." 2>/dev/null && pwd || true)"
  parent3="$(cd "$ROOT_DIR/../../.." 2>/dev/null && pwd || true)"
  local base
  for base in "$parent1" "$parent2" "$parent3"; do
    [[ -n "$base" ]] || continue
    candidates+=(
      "$base/Impactor/dist/Impactor.app/Contents/MacOS/plumesign"
      "$base/Impactor/package/macos/Impactor.app/Contents/MacOS/plumesign"
      "$base/Impactor/target/release/plumesign"
    )
  done

  local c
  for c in "${candidates[@]}"; do
    if [[ -n "$c" && -x "$c" ]]; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  return 1
}

list_usb_ios_devices() {
  command -v python3 >/dev/null 2>&1 || return 1
  python3 - <<'PY' 2>/dev/null
import plistlib, socket, struct, sys

try:
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect("/var/run/usbmuxd")
except OSError:
    sys.exit(1)

body = plistlib.dumps({
    "MessageType": "ListDevices",
    "ClientVersionString": "1",
    "ProgName": "build.sh",
})
sock.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, 1) + body)

def recv_exact(n):
    chunks = []
    while n > 0:
        chunk = sock.recv(n)
        if not chunk:
            raise EOFError("usbmuxd closed connection")
        chunks.append(chunk)
        n -= len(chunk)
    return b"".join(chunks)

length = struct.unpack("<I", recv_exact(16)[:4])[0]
reply = plistlib.loads(recv_exact(length - 16))
found = 0
for dev in reply.get("DeviceList", []):
    props = dev.get("Properties", {})
    if props.get("ConnectionType") != "USB":
        continue
    # SerialNumber 为 USB 设备的 UDID；plumesign --udid 接收 usbmuxd 的数字 DeviceID
    print("%s\t%s" % (props.get("SerialNumber", ""), dev.get("DeviceID", "")))
    found += 1
if not found:
    sys.exit(1)
PY
}

resolve_ios_device() {
  ensure_python3
  local devices
  devices="$(list_usb_ios_devices)" || die "未检测到通过 USB 连接的 iOS 设备（请连接数据线，或在菜单中选择跳过真机安装）"

  RESOLVED_DEVICE_ID=""
  RESOLVED_DEVICE_UDID=""

  if [[ -z "$DEVICE_ID" ]]; then
    local first_line
    first_line="${devices%%$'\n'*}"
    RESOLVED_DEVICE_UDID="${first_line%%$'\t'*}"
    RESOLVED_DEVICE_ID="${first_line#*$'\t'}"
    [[ -n "$RESOLVED_DEVICE_ID" ]] || die "无法从 usbmuxd 响应解析 DeviceID"
    log_info "自动选用首个 USB 设备: UDID=$RESOLVED_DEVICE_UDID (DeviceID=$RESOLVED_DEVICE_ID)"
  else
    # 纯数字直接作为 usbmuxd DeviceID；UDID 字符串则映射为对应的数字 DeviceID
    case "$DEVICE_ID" in
      *[!0-9]*)
        local match_line
        match_line="$(printf '%s\n' "$devices" | awk -F'\t' -v s="$DEVICE_ID" \
          'tolower($1) == tolower(s) { print $0; exit }')"
        if [[ -n "$match_line" ]]; then
          RESOLVED_DEVICE_UDID="${match_line%%$'\t'*}"
          RESOLVED_DEVICE_ID="${match_line#*$'\t'}"
        else
          log_warn "未在当前 USB 设备列表中匹配到 $DEVICE_ID，将原样传递给 plumesign"
          RESOLVED_DEVICE_UDID="$DEVICE_ID"
          RESOLVED_DEVICE_ID="$DEVICE_ID"
        fi
        ;;
      *)
        RESOLVED_DEVICE_ID="$DEVICE_ID"
        RESOLVED_DEVICE_UDID="$(printf '%s\n' "$devices" | awk -F'\t' -v d="$DEVICE_ID" '$2 == d { print $1; exit }')"
        ;;
    esac
  fi
}

check_ios_device_os() {
  local target device_os
  target="$(read_ios_pbx_value IPHONEOS_DEPLOYMENT_TARGET)"
  [[ -n "$target" ]] || return 0
  command -v ideviceinfo >/dev/null 2>&1 || return 0
  if [[ -n "$RESOLVED_DEVICE_UDID" ]]; then
    device_os="$(ideviceinfo -u "$RESOLVED_DEVICE_UDID" -k ProductVersion 2>/dev/null | tr -d '[:space:]' || true)"
  else
    device_os="$(ideviceinfo -k ProductVersion 2>/dev/null | tr -d '[:space:]' || true)"
  fi
  [[ -n "$device_os" ]] || return 0
  if ! version_ge "$device_os" "$target"; then
    log_warn "当前设备系统 iOS ${device_os} 低于最低部署要求 iOS ${target}，installd 可能会拒绝安装"
  else
    log_ok "目标真机系统版本: iOS ${device_os}（满足最低要求 >= ${target}）"
  fi
}

repackage_ipa_for_trollstore() {
  local src_ipa="$1"
  local dst_ipa="$2"
  ensure_ldid

  local tmp_stage
  tmp_stage="$(mktemp -d)"
  unzip -q "$src_ipa" -d "$tmp_stage" || { rm -rf "$tmp_stage"; die "无法解压 IPA: $src_ipa"; }
  local app_bundle
  app_bundle="$(find "$tmp_stage/Payload" -maxdepth 1 -name '*.app' -type d | head -n 1)"
  [[ -n "$app_bundle" ]] || { rm -rf "$tmp_stage"; die "IPA 结构异常，缺少 Payload/*.app: $src_ipa"; }
  [[ -d "$app_bundle/PlugIns/HiddifyPacketTunnel.appex" ]] \
    || { rm -rf "$tmp_stage"; die "该 IPA 缺少 PlugIns/HiddifyPacketTunnel.appex，代理软件缺少 VPN 扩展，请重新完整编译 IPA"; }

  TROLLSTORE_MODE=true embed_ios_ad_hoc_entitlements "$app_bundle"
  TROLLSTORE_MODE=true verify_trollstore_app "$app_bundle"

  mkdir -p "$(dirname "$dst_ipa")"
  rm -f "$dst_ipa"
  (
    cd "$tmp_stage"
    zip -qry "$dst_ipa" Payload
  )
  rm -rf "$tmp_stage"
  [[ -s "$dst_ipa" ]] || die "生成 TrollStore IPA 失败: $dst_ipa"
}

find_default_ios_ipa() {
  if [[ -n "$IOS_IPA_OVERRIDE" ]]; then
    printf '%s\n' "$IOS_IPA_OVERRIDE"
    return 0
  fi
  if [[ -n "$BUILT_IOS_IPA" && -f "$BUILT_IOS_IPA" ]]; then
    printf '%s\n' "$BUILT_IOS_IPA"
    return 0
  fi
  if [[ "$TROLLSTORE_MODE" == true && -f "$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa" ]]; then
    printf '%s\n' "$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa"
    return 0
  fi
  if [[ -f "$OUTPUT_DIR/Hiddify-iOS.ipa" && -f "$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa" ]]; then
    if [[ "$OUTPUT_DIR/Hiddify-iOS.ipa" -nt "$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa" ]]; then
      printf '%s\n' "$OUTPUT_DIR/Hiddify-iOS.ipa"
    else
      printf '%s\n' "$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa"
    fi
    return 0
  fi
  [[ -f "$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa" ]] && { printf '%s\n' "$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa"; return 0; }
  [[ -f "$OUTPUT_DIR/Hiddify-iOS.ipa" ]] && { printf '%s\n' "$OUTPUT_DIR/Hiddify-iOS.ipa"; return 0; }
  printf '%s\n' "$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa"
}

verify_trollstore_app() {
  local app="$1"
  local appex="$app/PlugIns/HiddifyPacketTunnel.appex"
  [[ -d "$appex" ]] || die "TrollStore 模式下缺少 PlugIns/HiddifyPacketTunnel.appex，IPA 没有 VPN 扩展"
  verify_bundle_entitlements "$app"
  verify_bundle_entitlements "$appex"
  if [[ -d "$app/PlugIns/HiddifyWidget.appex" ]]; then
    verify_bundle_entitlements "$app/PlugIns/HiddifyWidget.appex" "widget"
  fi
}

verify_trollstore_ipa() {
  local ipa_path="$1"
  local stage app
  stage="$(mktemp -d)"
  if ! unzip -q "$ipa_path" -d "$stage"; then
    rm -rf "$stage"
    die "无法解压 IPA 以校验 entitlements: $ipa_path"
  fi
  app="$(find "$stage/Payload" -maxdepth 1 -name '*.app' -type d | head -n 1)"
  if [[ -z "$app" ]]; then
    rm -rf "$stage"
    die "IPA 结构异常，缺少 Payload/*.app: $ipa_path"
  fi
  # 校验失败会直接退出，避免把没有 VPN 权限的包推到手机上。
  verify_trollstore_app "$app"
  rm -rf "$stage"
}

install_ios_ipa_trollstore() {
  local ipa_path="$1"
  [[ -f "$ipa_path" ]] || die "未找到待安装的 IPA 文件: $ipa_path"
  ensure_ldid
  ensure_afcclient

  local push_ipa="$ipa_path"
  local ts_stage_dir=""
  log_info "安装前校验主程序与 HiddifyPacketTunnel.appex 的 VPN / App Group 权限..."
  if ! (
    set +e
    TROLLSTORE_MODE=true
    local check_stage check_app main_exe ext_exe main_dump ext_dump
    check_stage="$(mktemp -d)"
    unzip -q "$ipa_path" -d "$check_stage" 2>/dev/null || { rm -rf "$check_stage"; exit 1; }
    check_app="$(find "$check_stage/Payload" -maxdepth 1 -name '*.app' -type d | head -n 1)"
    [[ -n "$check_app" && -d "$check_app/PlugIns/HiddifyPacketTunnel.appex" ]] || { rm -rf "$check_stage"; exit 1; }
    main_exe="$(plutil -extract CFBundleExecutable raw -o - "$check_app/Info.plist" 2>/dev/null || true)"
    [[ -n "$main_exe" ]] || main_exe="$(basename "$check_app" .app)"
    ext_exe="$(plutil -extract CFBundleExecutable raw -o - "$check_app/PlugIns/HiddifyPacketTunnel.appex/Info.plist" 2>/dev/null || true)"
    [[ -n "$ext_exe" ]] || ext_exe="HiddifyPacketTunnel"
    main_dump="$(ldid -e "$check_app/$main_exe" 2>/dev/null || true)"
    ext_dump="$(ldid -e "$check_app/PlugIns/HiddifyPacketTunnel.appex/$ext_exe" 2>/dev/null || true)"
    rm -rf "$check_stage"
    [[ "$main_dump" == *com.apple.developer.networking.networkextension* && "$main_dump" == *allow-vpn* && "$ext_dump" == *packet-tunnel-provider* ]]
  ); then
    log_fix "检测到当前 IPA 尚未写入 ldid 巨魔伪签权限，正在自动补齐完整 VPN + App Group 权限..."
    ts_stage_dir="$(mktemp -d)"
    push_ipa="$ts_stage_dir/Hiddify-TrollStore.ipa"
    repackage_ipa_for_trollstore "$ipa_path" "$push_ipa"
  fi
  TROLLSTORE_MODE=true verify_trollstore_ipa "$push_ipa"

  log_step "通过 TrollStore / TrollStore Lite 模式推送 IPA 到越狱/巨魔真机"
  resolve_ios_device
  check_ios_device_os

  local remote_rel="/Downloads/Hiddify.ipa"
  local remote_abs="/var/mobile/Media/Downloads/Hiddify.ipa"
  local afc_args=()
  [[ -n "$RESOLVED_DEVICE_UDID" ]] && afc_args+=(-u "$RESOLVED_DEVICE_UDID")

  afcclient ${afc_args[@]+"${afc_args[@]}"} mkdir /Downloads >/dev/null 2>&1 || true
  afcclient ${afc_args[@]+"${afc_args[@]}"} rm "$remote_rel" >/dev/null 2>&1 || true
  log_info "正在通过 USB AFC 传输 $push_ipa -> 真机 $remote_abs ..."
  afcclient ${afc_args[@]+"${afc_args[@]}"} put "$push_ipa" "$remote_rel"
  [[ -n "$ts_stage_dir" ]] && rm -rf "$ts_stage_dir"
  log_ok "IPA 已传输至真机路径: $remote_abs"

  # 若本机已配置免密 SSH 到越狱设备的 root 账户，使用动态空闲端口启动 iproxy 并确认存活后静默安装
  local ssh_installed=false
  if command -v iproxy >/dev/null 2>&1; then
    ensure_python3
    local local_ssh_port=""
    local_ssh_port="$(python3 - <<'PY' 2>/dev/null || true
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)"
    if [[ "$local_ssh_port" =~ ^[0-9]+$ ]]; then
      local iproxy_args=()
      [[ -n "$RESOLVED_DEVICE_UDID" ]] && iproxy_args+=(-u "$RESOLVED_DEVICE_UDID")
      iproxy ${iproxy_args[@]+"${iproxy_args[@]}"} "${local_ssh_port}:22" >/dev/null 2>&1 &
      local iproxy_pid=$!
      ACTIVE_BG_PID="$iproxy_pid"
      sleep 0.4
      if kill -0 "$iproxy_pid" 2>/dev/null; then
        if ssh -p "$local_ssh_port" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 \
            root@127.0.0.1 \
            "HELPER=\$(find /var/jb/Applications /Applications /var/containers/Bundle/Application -maxdepth 3 -name 'trollstorehelper' 2>/dev/null | head -n 1); [ -x \"\$HELPER\" ] && \"\$HELPER\" install force custom '$remote_abs'"; then
          ssh_installed=true
        fi
      fi
      kill "$iproxy_pid" >/dev/null 2>&1 || true
      wait "$iproxy_pid" 2>/dev/null || true
      ACTIVE_BG_PID=""
    fi
  fi

  if [[ "$ssh_installed" == true ]]; then
    log_ok "已通过 SSH 调用 trollstorehelper 自动完成 Hiddify 巨魔安装（含完整 VPN/PacketTunnel 权限）！"
  else
    log_info "现在请直接在 iPhone 上打开 TrollStore Lite -> 点击右上角 '+' -> Install IPA File -> 选择 Downloads/Hiddify.ipa（或通过 Filza 打开 $remote_abs 用 TrollStore Lite 安装）"
  fi
}

install_ios_ipa() {
  local ipa_path="${1:-$(find_default_ios_ipa)}"
  [[ -f "$ipa_path" ]] || die "未找到待安装的 IPA 文件: $ipa_path（请先编译或在菜单中指定有效路径）"

  if [[ "$TROLLSTORE_MODE" == true ]]; then
    install_ios_ipa_trollstore "$ipa_path"
    return 0
  fi

  local plumesign=""
  if ! plumesign="$(resolve_plumesign_bin)"; then
    if [[ -n "$PLUMESIGN_BIN" ]]; then
      die "指定的 plumesign 不可执行: $PLUMESIGN_BIN"
    fi
    die "未找到 plumesign（请安装 Impactor.app 或在菜单高级设置中指定路径）"
  fi

  log_step "使用 plumesign 签名并安装到 iOS 真机"
  log_info "IPA 源文件: $ipa_path"
  log_info "签名工具: $plumesign"

  resolve_ios_device
  check_ios_device_os

  # plumesign 会原地改写签名包，复制临时副本以保持输出目录中的原始 IPA 纯净
  local sign_dir
  sign_dir="$(mktemp -d)"
  local work_ipa="$sign_dir/Hiddify.ipa"
  cp -f "$ipa_path" "$work_ipa"

  local args=(
    sign
    --package "$work_ipa"
    --apple-id
    --register-and-install
    --udid "$RESOLVED_DEVICE_ID"
  )
  [[ -n "$CUSTOM_BUNDLE_ID" ]] && args+=(--custom-identifier "$CUSTOM_BUNDLE_ID")
  [[ -n "$CUSTOM_APP_NAME" ]] && args+=(--custom-name "$CUSTOM_APP_NAME")
  if [[ -n "$PROVISION_PATH" ]]; then
    [[ -f "$PROVISION_PATH" ]] || { rm -rf "$sign_dir"; die "指定的描述文件不存在: $PROVISION_PATH"; }
    args+=(--provision "$PROVISION_PATH")
  else
    log_info "未指定描述文件：将由 plumesign 通过 Apple ID 自动注册 App ID / App Group 并签发描述文件"
  fi

  local sign_log="$sign_dir/plumesign.log"
  log_info "正在签名并安装到设备 DeviceID=$RESOLVED_DEVICE_ID (${RESOLVED_DEVICE_UDID:-unknown})..."
  if RUST_LOG="${RUST_LOG:-info}" "$plumesign" "${args[@]}" 2>&1 | tee "$sign_log"; then
    rm -rf "$sign_dir"
    log_ok "已安装 Hiddify ($APP_VERSION) 到设备 ${RESOLVED_DEVICE_UDID:-DeviceID $RESOLVED_DEVICE_ID}"
    return 0
  fi

  # 免费个人 Apple ID 不支持 NetworkExtension / PacketTunnel (VPN) 权限：
  # 代理软件绝不能剥离 VPN 扩展（否则装上也无法启动代理），必须借助 TrollStore 安装！
  if [[ -z "$PROVISION_PATH" ]] && grep -Eiq "capabilit|entitlement|networkextension|vpn|app.?id|0xe8008016|maxQuantity|limit|addApplicationGroup|not available" "$sign_log"; then
    rm -rf "$sign_dir"
    log_warn "检测到当前 Apple ID 为免费个人账户（无 NetworkExtension / VPN 扩展权限）："
    log_warn "代理软件剥离 VPN 权限后无法工作，免费账户真机安装必须借助 TrollStore！"
    log_fix "正在自动切换至 TrollStore / 巨魔模式（用 ldid 伪签完整 VPN + App Group 权限并推送真机）..."
    TROLLSTORE_MODE=true
    install_ios_ipa_trollstore "$ipa_path"
    return 0
  fi

  rm -rf "$sign_dir"
  die "plumesign 签名或真机安装失败（若使用的是免费 Apple ID，请重新运行 ./build.sh 并选择 TrollStore / 巨魔模式）"
}

maybe_install_ios_ipa() {
  local ipa_path="$1"
  case "$INSTALL_MODE" in
    never)
      log_skip "已选择跳过真机签名与安装"
      return 0
      ;;
    always)
      if [[ "$INSTALL_ONLY" != true ]] && ! list_usb_ios_devices >/dev/null 2>&1; then
        log_warn "当前未检测到通过 USB 连接的 iOS 真机，已保留编译好的 IPA: $ipa_path"
        log_info "连接数据线后可直接运行 ./build.sh 选择「仅安装已有 iOS .ipa 到 USB 真机」完成巨魔推送安装"
        return 0
      fi
      install_ios_ipa "$ipa_path"
      ;;
    auto)
      if ! list_usb_ios_devices >/dev/null 2>&1; then
        log_skip "未检测到 USB 连接的 iOS 设备，跳过自动安装（连接真机后可运行 ./build.sh 选择仅安装已有 IPA）"
        return 0
      fi
      if [[ "$TROLLSTORE_MODE" == true ]]; then
        install_ios_ipa_trollstore "$ipa_path"
        return 0
      fi
      if ! resolve_plumesign_bin >/dev/null 2>&1; then
        log_warn "检测到 USB iOS 设备但未找到 plumesign；无付费开发者证书运行代理必须借助 TrollStore，自动改走 TrollStore 推送..."
        TROLLSTORE_MODE=true
        install_ios_ipa_trollstore "$ipa_path"
        return 0
      fi
      install_ios_ipa "$ipa_path"
      ;;
  esac
}

build_ios() {
  log_step "6/6 [iOS] 开始编译 iOS 客户端 (.ipa)"
  cd "$ROOT_DIR"

  local export_plist="${EXPORT_OPTIONS:-$ROOT_DIR/ios/exportOptions.plist}"
  local effective_sign
  effective_sign="$(resolve_ios_sign_mode)"
  if [[ "$TROLLSTORE_MODE" == true ]]; then
    [[ "$effective_sign" == "unsigned" ]] || die "内部错误: TrollStore 模式必须走 unsigned 打包，当前为 ${effective_sign}"
    ensure_ldid
    log_info "TrollStore 模式：强制无签名编译，并用 ldid 伪签 VPN 与 App Group 权限（任一缺失则失败）"
  fi
  log_info "iOS 签名方式: $effective_sign"

  # Xcode 27 beta 的 IDESwiftPackageCore 在 iOS 迁移/解析 SwiftPM 时会触发 sortedInsert 内部异常崩溃，
  # 统一在 iOS 构建阶段回退 CocoaPods（禁用 Flutter SwiftPM 自动集成，避免破坏 macOS 的 SPM 配置）。
  local has_saved_spm=false
  local saved_spm=""
  if [[ "${FLUTTER_SWIFT_PACKAGE_MANAGER+set}" == "set" ]]; then
    has_saved_spm=true
    saved_spm="$FLUTTER_SWIFT_PACKAGE_MANAGER"
  fi
  export FLUTTER_SWIFT_PACKAGE_MANAGER=false

  # 预先确保 ios/Flutter/Generated.xcconfig 存在且插件清单处于 CocoaPods 模式并安装 Pods
  local need_ios_pub_get=false
  local force_ios_pods=false
  if [[ ! -f "$ROOT_DIR/ios/Flutter/Generated.xcconfig" ]]; then
    need_ios_pub_get=true
  elif [[ -f "$ROOT_DIR/.flutter-plugins-dependencies" ]] && \
       grep -qE '"swift_package_manager_enabled"[[:space:]]*:[[:space:]]*\{[^}]*"ios"[[:space:]]*:[[:space:]]*true' \
         "$ROOT_DIR/.flutter-plugins-dependencies"; then
    need_ios_pub_get=true
    force_ios_pods=true
  fi
  if [[ "$need_ios_pub_get" == true ]]; then
    flutter pub get
  fi
  if [[ "$force_ios_pods" == true ]]; then
    FORCE_DEPS=true run_pod_install "ios"
  else
    run_pod_install "ios"
  fi

  mkdir -p "$OUTPUT_DIR"

  if [[ "$effective_sign" == "signed" ]]; then
    [[ -f "$export_plist" ]] || die "未找到 iOS exportOptions.plist: $export_plist"
    log_info "执行 flutter build ipa --release --export-options-plist $export_plist ..."
    flutter build ipa --release \
      --target "$BUILD_TARGET" \
      --export-options-plist "$export_plist" \
      --dart-define "sentry_dsn=$SENTRY_DSN" \
      --dart-define "commit=$APP_COMMIT" \
      || die "已签名 iOS IPA 编译失败"

    local built_ipa
    built_ipa="$(find "$ROOT_DIR/build/ios/ipa" -maxdepth 1 -name '*.ipa' -type f | head -n 1)"
    [[ -n "$built_ipa" ]] || die "未在 build/ios/ipa 中找到生成的 .ipa 文件"

    local out_ipa="${IOS_IPA_OVERRIDE:-$OUTPUT_DIR/Hiddify-iOS.ipa}"
    mkdir -p "$(dirname "$out_ipa")"
    cp -f "$built_ipa" "$out_ipa"
    BUILT_IOS_IPA="$out_ipa"
    record_built_artifact "$BUILT_IOS_IPA"
    log_ok "已签名 iOS .ipa 编译成功: $out_ipa"
  else
    log_info "本机未配置 iOS 签名证书/描述文件（或指定了 unsigned），执行无签名编译并嵌入 Ad-hoc Entitlements..."
    flutter build ios --release --no-codesign \
      --target "$BUILD_TARGET" \
      --dart-define "sentry_dsn=$SENTRY_DSN" \
      --dart-define "commit=$APP_COMMIT" \
      || die "无签名 iOS 编译失败"

    local built_app="$ROOT_DIR/build/ios/iphoneos/Hiddify.app"
    if [[ ! -d "$built_app" && -d "$ROOT_DIR/build/ios/iphoneos/Runner.app" ]]; then
      built_app="$ROOT_DIR/build/ios/iphoneos/Runner.app"
    fi
    local out_ipa="${IOS_IPA_OVERRIDE:-$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa}"
    log_info "正在将 $built_app 打包为标准 .ipa ..."
    package_unsigned_ipa "$built_app" "$out_ipa"
    BUILT_IOS_IPA="$out_ipa"
    record_built_artifact "$BUILT_IOS_IPA"
    log_ok "无签名 iOS .ipa（已嵌入 Ad-hoc Entitlements）打包成功: ${out_ipa}"
  fi

  if [[ "$has_saved_spm" == true ]]; then
    export FLUTTER_SWIFT_PACKAGE_MANAGER="$saved_spm"
  else
    unset FLUTTER_SWIFT_PACKAGE_MANAGER || true
  fi

  maybe_install_ios_ipa "$BUILT_IOS_IPA"
}

