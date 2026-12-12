#!/usr/bin/env bash
# Sourced by root ./build.sh — do not execute standalone.

# ==============================================================================
# 阶段 3：项目依赖、代码生成与 hiddify-core 原生库
# ==============================================================================
pub_get_needed() {
  # 返回 0 表示需要执行 pub get；返回 1 表示依赖已是最新
  [[ -f "$ROOT_DIR/.dart_tool/package_config.json" ]] || return 0
  # ios/macos 的 Generated.xcconfig 由 pub get 生成，缺失时必须重新执行
  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
    [[ -f "$ROOT_DIR/ios/Flutter/Generated.xcconfig" ]] || return 0
  fi
  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
    [[ -f "$ROOT_DIR/macos/Flutter/ephemeral/Flutter-Generated.xcconfig" ]] || return 0
  fi
  local want
  want="sdk=$FLUTTER_VER@$FLUTTER_BIN_DIR;$(hash_files "$ROOT_DIR/pubspec.yaml" "$ROOT_DIR/pubspec.lock" "$ROOT_DIR/.flutter-plugins-dependencies")"
  stamp_matches "$ROOT_DIR/.dart_tool/.build_sh_pub_stamp" "$want" && return 1
  return 0
}

run_pub_get() {
  log_info "执行 flutter pub get..."
  if ! flutter pub get; then
    log_fix "flutter pub get 失败，尝试清理 .dart_tool 并重试..."
    rm -rf .dart_tool/package_config.json .dart_tool/flutter_build
    flutter pub get || die "flutter pub get 失败，请检查网络连接或 pub 镜像配置"
  fi
  stamp_write "$ROOT_DIR/.dart_tool/.build_sh_pub_stamp" \
    "sdk=$FLUTTER_VER@$FLUTTER_BIN_DIR;$(hash_files "$ROOT_DIR/pubspec.yaml" "$ROOT_DIR/pubspec.lock" "$ROOT_DIR/.flutter-plugins-dependencies")"
  log_ok "Flutter 依赖获取完成"
}

codegen_input_hash() {
  # 哈希所有影响生成代码的输入：排除全部自动生成文件 (*.g / *.freezed / *.gen / *.mapper)，纳入 Drift 数据库 schema 与静态资源
  local files_hash
  files_hash="$(
    {
      find "$ROOT_DIR/lib" -type f -name '*.dart' \
        ! -name '*.g.dart' \
        ! -name '*.freezed.dart' \
        ! -name '*.gen.dart' \
        ! -name '*.mapper.dart' \
        -print
      if [[ -d "$ROOT_DIR/lib/core/db/schemas" ]]; then
        find "$ROOT_DIR/lib/core/db/schemas" -type f -name '*.json' -print
      fi
      find "$ROOT_DIR/assets" -type f ! -name '.*' -print
      printf '%s\n' "$ROOT_DIR/build.yaml" "$ROOT_DIR/pubspec.yaml"
      if [[ -f "$ROOT_DIR/pubspec.lock" ]]; then
        printf '%s\n' "$ROOT_DIR/pubspec.lock"
      fi
    } | LC_ALL=C sort | tr '\n' '\0' | xargs -0 shasum -a 256 | shasum -a 256 | awk '{print $1}'
  )"
  printf 'sdk=%s@%s;%s' "$FLUTTER_VER" "$FLUTTER_BIN_DIR" "$files_hash"
}

codegen_outputs_exist() {
  [[ -f "$ROOT_DIR/lib/gen/translations.g.dart" ]] || return 1
  [[ -f "$ROOT_DIR/lib/gen/assets.gen.dart" ]] || return 1
  [[ -n "$(find "$ROOT_DIR/lib" -name '*.g.dart' -type f -print -quit 2>/dev/null)" ]]
}

run_codegen() {
  local input_hash="$1"
  log_info "运行 build_runner 生成 Dart 代码..."
  dart run build_runner build --delete-conflicting-outputs
  log_info "运行 slang 生成多语言代码..."
  dart run slang
  stamp_write "$ROOT_DIR/.dart_tool/.build_sh_codegen_stamp" "$input_hash"
  log_ok "代码生成与翻译生成完成"
}

prepare_flutter_project() {
  log_step "4/6 准备 Flutter 依赖与代码生成"
  cd "$ROOT_DIR"

  if [[ "$DO_CLEAN" == true ]]; then
    log_info "执行 flutter clean..."
    flutter clean
  fi

  if [[ "$FORCE_DEPS" == true ]]; then
    log_fix "已勾选强制刷新依赖：重新执行 flutter pub get"
    run_pub_get
  elif pub_get_needed; then
    run_pub_get
  else
    log_skip "Flutter 依赖已是最新（pubspec 未变化），跳过 flutter pub get"
  fi

  local need_codegen=true
  local codegen_hash=""
  if [[ "$SKIP_CODEGEN" == true ]]; then
    if codegen_outputs_exist; then
      need_codegen=false
      log_skip "已勾选跳过代码生成且生成文件存在，跳过 build_runner/slang"
    else
      log_warn "勾选了跳过代码生成，但未检测到生成文件，自动执行代码生成..."
    fi
  elif [[ "$FORCE_DEPS" != true ]] && codegen_outputs_exist; then
    codegen_hash="$(codegen_input_hash)"
    if stamp_matches "$ROOT_DIR/.dart_tool/.build_sh_codegen_stamp" "$codegen_hash"; then
      need_codegen=false
      log_skip "Dart 代码生成结果已是最新，跳过 build_runner/slang"
    fi
  fi

  if [[ "$need_codegen" == true ]]; then
    [[ -n "$codegen_hash" ]] || codegen_hash="$(codegen_input_hash)"
    run_codegen "$codegen_hash"
  fi
}

hiddify_core_input_hash() {
  [[ -d "$HIDDIFY_CORE_DIR" ]] || die "未找到本地 hiddify-core 源码目录: $HIDDIFY_CORE_DIR"
  local head_rev sub_hash status_hash diff_hash
  head_rev="$(git -C "$HIDDIFY_CORE_DIR" rev-parse HEAD 2>/dev/null || echo nogit)"
  sub_hash="$({ git -C "$HIDDIFY_CORE_DIR" submodule status --recursive 2>/dev/null || true; } | shasum -a 256 | awk '{print $1}')"
  status_hash="$({ git -C "$HIDDIFY_CORE_DIR" status --porcelain --untracked-files=all 2>/dev/null || true; } | shasum -a 256 | awk '{print $1}')"
  diff_hash="$(
    {
      git -C "$HIDDIFY_CORE_DIR" diff 2>/dev/null || true
      { git -C "$HIDDIFY_CORE_DIR" ls-files --others --exclude-standard 2>/dev/null || true; } | LC_ALL=C sort | while IFS= read -r rel; do
        if [[ -f "$HIDDIFY_CORE_DIR/$rel" ]]; then
          shasum -a 256 "$HIDDIFY_CORE_DIR/$rel"
        fi
      done
    } | shasum -a 256 | awk '{print $1}'
  )"
  printf 'dir=%s;head=%s;sub=%s;st=%s;diff=%s' "$HIDDIFY_CORE_DIR" "$head_rev" "$sub_hash" "$status_hash" "$diff_hash"
}

macos_core_dylib_ready() {
  local dylib="$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib"
  [[ -f "$dylib" ]] || return 1
  local archs
  archs="$(lipo -archs "$dylib" 2>/dev/null || true)"
  case "$MACOS_ARCH" in
    arm64)  [[ "$archs" == "arm64" ]] ;;
    x86_64) [[ "$archs" == "x86_64" ]] ;;
    *)      [[ "$archs" == *arm64* && "$archs" == *x86_64* ]] ;;
  esac
}

sync_xcode_macos_core_dylib() {
  # macos/Runner.xcodeproj 固定从 ../hiddify-core/bin/hiddify-core.dylib 拷贝核心库；
  # 当外部自定义了 HIDDIFY_CORE_DIR 时，按需同步到默认相对路径以保证 Xcode 嵌入最新产物。
  local src="$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib"
  local dst_dir="$ROOT_DIR/hiddify-core/bin"
  local dst="$dst_dir/hiddify-core.dylib"
  [[ -f "$src" ]] || return 0
  if [[ ! -e "$dst" ]] || [[ ! "$src" -ef "$dst" ]]; then
    mkdir -p "$dst_dir"
    if ! cmp -s "$src" "$dst" 2>/dev/null; then
      cp -f "$src" "$dst"
    fi
  fi
}

macos_tunnel_xcf_ready() {
  local xcf="$ROOT_DIR/macos/Frameworks/HiddifyTunnelCore.xcframework"
  [[ -f "$xcf/Info.plist" ]] || return 1
  local bin archs=""
  bin="$(find "$xcf" -type f -name 'HiddifyTunnelCore' -print -quit 2>/dev/null || true)"
  [[ -n "$bin" && -f "$bin" ]] || return 1
  archs="$(lipo -archs "$bin" 2>/dev/null || true)"
  case "$MACOS_ARCH" in
    arm64)  [[ " $archs " == *" arm64 "* ]] ;;
    x86_64) [[ " $archs " == *" x86_64 "* ]] ;;
    *)      [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] ;;
  esac
}

macos_core_needs_build() {
  local core_hash="$1"
  local want="${core_hash};arch=${MACOS_ARCH}"
  [[ "$FORCE_LIBS" == true ]] && return 0
  if ! macos_core_dylib_ready || ! stamp_matches "$ROOT_DIR/.dart_tool/.build_sh_core_macos_stamp" "$want"; then
    return 0
  fi
  if ! macos_tunnel_xcf_ready || ! stamp_matches "$ROOT_DIR/.dart_tool/.build_sh_core_macos_tunnel_stamp" "$want"; then
    return 0
  fi
  return 1
}

ios_core_xcf_ready() {
  local xcf="$ROOT_DIR/ios/Frameworks/HiddifyCore.xcframework"
  [[ -f "$xcf/Info.plist" ]] || return 1
  [[ -e "$xcf/ios-arm64/HiddifyCore.framework/HiddifyCore" ]] || return 1
  if [[ "$IOS_RUST_ARCH" != "arm64" ]]; then
    [[ -n "$(find "$xcf" -maxdepth 2 -name 'HiddifyCore.framework' -path '*simulator*' -print -quit 2>/dev/null)" ]] || return 1
  fi
  return 0
}

ios_core_needs_build() {
  local core_hash="$1"
  local want="${core_hash};arch=${IOS_RUST_ARCH}"
  [[ "$FORCE_LIBS" == true ]] && return 0
  ios_core_xcf_ready || return 0
  stamp_matches "$ROOT_DIR/.dart_tool/.build_sh_core_ios_stamp" "$want" && return 1
  return 0
}

prepare_macos_core_libs() {
  local core_hash="${1:-$(hiddify_core_input_hash)}"
  [[ -d "$HIDDIFY_CORE_DIR" && -f "$HIDDIFY_CORE_DIR/Makefile" ]] \
    || die "未找到本地 hiddify-core 源码目录或 Makefile: $HIDDIFY_CORE_DIR"
  [[ -f "$HIDDIFY_CORE_DIR/cmd/launcher/Cargo.toml" ]] \
    || die "本地 hiddify-core 缺少 Rust launcher (cmd/launcher/Cargo.toml): $HIDDIFY_CORE_DIR"

  local stamp="$ROOT_DIR/.dart_tool/.build_sh_core_macos_stamp"
  local tunnel_stamp="$ROOT_DIR/.dart_tool/.build_sh_core_macos_tunnel_stamp"
  local want="${core_hash};arch=${MACOS_ARCH}"

  local need_dylib=false
  local need_tunnel=false
  if [[ "$FORCE_LIBS" == true ]]; then
    need_dylib=true
    need_tunnel=true
  else
    if ! macos_core_dylib_ready || ! stamp_matches "$stamp" "$want"; then
      need_dylib=true
    fi
    if ! macos_tunnel_xcf_ready || ! stamp_matches "$tunnel_stamp" "$want"; then
      need_tunnel=true
    fi
  fi

  if [[ "$need_dylib" == false && "$need_tunnel" == false ]]; then
    sync_xcode_macos_core_dylib
    log_skip "本地 macOS 核心库已是最新 ($HIDDIFY_CORE_DIR, arch=$MACOS_ARCH)，跳过纯 Rust 核心编译"
    return 0
  fi

  mkdir -p "$HIDDIFY_CORE_DIR/bin" "$ROOT_DIR/macos/Frameworks"

  local skip_cargo_flags=()
  if [[ "${SKIP_CORE_CARGO:-false}" == true ]]; then
    skip_cargo_flags=(-o rust-lib-darwin-arm64 -o rust-lib-darwin-amd64 -o rust-lib-darwin-universal)
  fi

  if [[ "$need_dylib" == true ]]; then
    log_info "准备本地 macOS hiddify-core.dylib ($HIDDIFY_CORE_DIR, arch=$MACOS_ARCH, jobs=$BUILD_JOBS)..."
    case "$MACOS_ARCH" in
      arm64)
        make -C "$HIDDIFY_CORE_DIR" -f Makefile "JOBS=$BUILD_JOBS" \
          ${skip_cargo_flags[@]+"${skip_cargo_flags[@]}"} macos-arm64 \
          || die "编译本地 macOS arm64 hiddify-core.dylib 失败"
        cp -f "$HIDDIFY_CORE_DIR/bin/hiddify-core-arm64.dylib" "$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib"
        [[ -f "$HIDDIFY_CORE_DIR/bin/hiddify-core-arm64.h" ]] \
          && cp -f "$HIDDIFY_CORE_DIR/bin/hiddify-core-arm64.h" "$HIDDIFY_CORE_DIR/bin/desktop.h"
        ;;
      x86_64)
        make -C "$HIDDIFY_CORE_DIR" -f Makefile "JOBS=$BUILD_JOBS" \
          ${skip_cargo_flags[@]+"${skip_cargo_flags[@]}"} macos-amd64 \
          || die "编译本地 macOS x86_64 hiddify-core.dylib 失败"
        cp -f "$HIDDIFY_CORE_DIR/bin/hiddify-core-amd64.dylib" "$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib"
        [[ -f "$HIDDIFY_CORE_DIR/bin/hiddify-core-amd64.h" ]] \
          && cp -f "$HIDDIFY_CORE_DIR/bin/hiddify-core-amd64.h" "$HIDDIFY_CORE_DIR/bin/desktop.h"
        ;;
      *)
        if [[ "${SKIP_CORE_CARGO:-false}" != true ]]; then
          make -C "$HIDDIFY_CORE_DIR" -f Makefile "JOBS=$BUILD_JOBS" rust-lib-darwin-universal \
            || die "并行编译本地 macOS Universal2 Rust 核心库失败"
        fi
        make -C "$HIDDIFY_CORE_DIR" -f Makefile "JOBS=$BUILD_JOBS" \
          -o rust-lib-darwin-amd64 -o rust-lib-darwin-arm64 macos-amd64 macos-arm64 \
          || die "打包本地 macOS Universal2 hiddify-core.dylib 失败"
        lipo -create \
          "$HIDDIFY_CORE_DIR/bin/hiddify-core-amd64.dylib" \
          "$HIDDIFY_CORE_DIR/bin/hiddify-core-arm64.dylib" \
          -output "$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib"
        install_name_tool -id "@rpath/hiddify-core.dylib" "$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib"
        [[ -f "$HIDDIFY_CORE_DIR/bin/hiddify-core-arm64.h" ]] \
          && cp -f "$HIDDIFY_CORE_DIR/bin/hiddify-core-arm64.h" "$HIDDIFY_CORE_DIR/bin/desktop.h"
        ;;
    esac
    cp -f "$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib" "$HIDDIFY_CORE_DIR/hiddify-core.dylib"
    macos_core_dylib_ready || die "生成的 $HIDDIFY_CORE_DIR/bin/hiddify-core.dylib 架构与目标 $MACOS_ARCH 不匹配"
    sync_xcode_macos_core_dylib
    stamp_write "$stamp" "$want"
    log_ok "本地 macOS hiddify-core.dylib 编译完成 ($(lipo -archs "$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib"), $(du -sh "$HIDDIFY_CORE_DIR/bin/hiddify-core.dylib" | awk '{print $1}'))"
  else
    sync_xcode_macos_core_dylib
  fi

  if [[ "$need_tunnel" == true ]]; then
    local tunnel_target="macos"
    local tunnel_skip_prereqs=()
    if [[ "${SKIP_CORE_CARGO:-false}" == true ]]; then
      tunnel_skip_prereqs=(-o rust-lib-darwin-arm64 -o rust-lib-darwin-amd64 -o rust-lib-darwin-universal)
    fi
    case "$MACOS_ARCH" in
      arm64)
        tunnel_target="macos/arm64"
        tunnel_skip_prereqs+=(-o rust-lib-darwin-amd64)
        if [[ "$need_dylib" == true && -f "$HIDDIFY_CORE_DIR/rust/lib/darwin_arm64/libhiddify_core_rs.a" ]]; then
          tunnel_skip_prereqs+=(-o rust-lib-darwin-arm64)
        fi
        ;;
      x86_64)
        tunnel_target="macos/amd64"
        tunnel_skip_prereqs+=(-o rust-lib-darwin-arm64)
        if [[ "$need_dylib" == true && -f "$HIDDIFY_CORE_DIR/rust/lib/darwin_amd64/libhiddify_core_rs.a" ]]; then
          tunnel_skip_prereqs+=(-o rust-lib-darwin-amd64)
        fi
        ;;
      *)
        if [[ "$need_dylib" == true \
          && -f "$HIDDIFY_CORE_DIR/rust/lib/darwin_amd64/libhiddify_core_rs.a" \
          && -f "$HIDDIFY_CORE_DIR/rust/lib/darwin_arm64/libhiddify_core_rs.a" ]]; then
          tunnel_skip_prereqs+=(-o rust-lib-darwin-amd64 -o rust-lib-darwin-arm64 -o rust-lib-darwin-universal)
        fi
        ;;
    esac
    log_info "打包 macOS HiddifyTunnelCore.xcframework (target=$tunnel_target)..."
    rm -rf "$HIDDIFY_CORE_DIR/bin/HiddifyTunnelCore.xcframework"
    make -C "$HIDDIFY_CORE_DIR" -f Makefile "JOBS=$BUILD_JOBS" \
      ${tunnel_skip_prereqs[@]+"${tunnel_skip_prereqs[@]}"} \
      macos-tunnel "MACOS_TUNNEL_TARGET=$tunnel_target" \
      || die "编译 macOS HiddifyTunnelCore.xcframework 失败"
    [[ -d "$HIDDIFY_CORE_DIR/bin/HiddifyTunnelCore.xcframework" ]] \
      || die "缺少编译产物: $HIDDIFY_CORE_DIR/bin/HiddifyTunnelCore.xcframework"
    rm -rf "$ROOT_DIR/macos/Frameworks/HiddifyTunnelCore.xcframework"
    ditto "$HIDDIFY_CORE_DIR/bin/HiddifyTunnelCore.xcframework" "$ROOT_DIR/macos/Frameworks/HiddifyTunnelCore.xcframework"
    stamp_write "$tunnel_stamp" "$want"
  fi

  log_ok "macOS 核心库与 Rust launcher 源码就绪 ($HIDDIFY_CORE_DIR)"
}

prepare_ios_core_libs() {
  local core_hash="${1:-$(hiddify_core_input_hash)}"
  local want="${core_hash};arch=${IOS_RUST_ARCH}"
  [[ -d "$HIDDIFY_CORE_DIR" && -f "$HIDDIFY_CORE_DIR/Makefile" ]] \
    || die "未找到 hiddify-core 子模块源码目录或 Makefile: $HIDDIFY_CORE_DIR"

  local stamp="$ROOT_DIR/.dart_tool/.build_sh_core_ios_stamp"

  if [[ "$FORCE_LIBS" != true ]] \
    && ios_core_xcf_ready \
    && stamp_matches "$stamp" "$want"; then
    log_skip "iOS 核心库已是最新 (hiddify-core 子模块, arch=$IOS_RUST_ARCH)，跳过纯 Rust 核心编译"
    return 0
  fi

  local ios_target="ios"
  if [[ "$IOS_RUST_ARCH" != "arm64" ]]; then
    ios_target="ios,iossimulator"
  fi

  local skip_cargo_flags=()
  if [[ "${SKIP_CORE_CARGO:-false}" == true ]]; then
    skip_cargo_flags=(-o rust-lib-ios-device -o rust-lib-ios)
  fi

  log_info "准备纯 Rust iOS HiddifyCore.xcframework (target=$ios_target, jobs=$BUILD_JOBS)..."
  mkdir -p "$HIDDIFY_CORE_DIR/bin" "$ROOT_DIR/ios/Frameworks"
  rm -rf "$HIDDIFY_CORE_DIR/bin/HiddifyCore.xcframework"
  make -C "$HIDDIFY_CORE_DIR" -f Makefile "JOBS=$BUILD_JOBS" \
    ${skip_cargo_flags[@]+"${skip_cargo_flags[@]}"} \
    ios "IOS_TARGET=$ios_target" \
    || die "编译 iOS HiddifyCore.xcframework 失败"
  [[ -d "$HIDDIFY_CORE_DIR/bin/HiddifyCore.xcframework" ]] \
    || die "缺少编译产物: $HIDDIFY_CORE_DIR/bin/HiddifyCore.xcframework"
  rm -rf "$ROOT_DIR/ios/Frameworks/HiddifyCore.xcframework"
  ditto "$HIDDIFY_CORE_DIR/bin/HiddifyCore.xcframework" "$ROOT_DIR/ios/Frameworks/HiddifyCore.xcframework"
  ios_core_xcf_ready || die "生成的 HiddifyCore.xcframework 结构与目标 ${IOS_RUST_ARCH} 不匹配"
  stamp_write "$stamp" "$want"
  log_ok "iOS 核心库编译就绪: $ROOT_DIR/ios/Frameworks/HiddifyCore.xcframework ($ios_target)"
}

rust_input_hash() {
  promote_path_front "$HOME/.cargo/bin"
  local ver="${RUSTC_VER:-}"
  if [[ -z "$ver" ]] && command -v rustc >/dev/null 2>&1; then
    ver="$(rustc --version 2>/dev/null || echo unknown)"
  fi
  local files_hash
  files_hash="$(
    {
      # 纳入 crates 与 include 下全部非隐藏源码/静态嵌入资源（如 grpcweb_index.html 等）
      find "$ROOT_DIR/rust/crates" "$ROOT_DIR/rust/include" -type f ! -name '.*' -print
      printf '%s\n' \
        "$ROOT_DIR/rust/Cargo.toml" \
        "$ROOT_DIR/scripts/build_rust.sh"
      if [[ -f "$ROOT_DIR/rust/Cargo.lock" ]]; then
        printf '%s\n' "$ROOT_DIR/rust/Cargo.lock"
      fi
    } | LC_ALL=C sort | tr '\n' '\0' | xargs -0 shasum -a 256 | shasum -a 256 | awk '{print $1}'
  )"
  printf 'rustc=%s;%s' "${ver:-missing}" "$files_hash"
}

macos_rust_artifacts_ready() {
  local dylib="$ROOT_DIR/macos/Frameworks/libhiddify_rust.dylib"
  local ctl="$ROOT_DIR/macos/Frameworks/hiddify-firewall-ctl"
  [[ -f "$dylib" && -f "$ctl" ]] || return 1
  local archs ctl_archs
  archs="$(lipo -archs "$dylib" 2>/dev/null || true)"
  ctl_archs="$(lipo -archs "$ctl" 2>/dev/null || true)"
  case "$MACOS_ARCH" in
    arm64)
      [[ "$archs" == "arm64" && "$ctl_archs" == "arm64" ]]
      ;;
    x86_64)
      [[ "$archs" == "x86_64" && "$ctl_archs" == "x86_64" ]]
      ;;
    *)
      [[ "$archs" == *arm64* && "$archs" == *x86_64* && "$ctl_archs" == *arm64* && "$ctl_archs" == *x86_64* ]]
      ;;
  esac
}

ios_rust_artifacts_ready() {
  local xcf="$ROOT_DIR/ios/Frameworks/HiddifyRust.xcframework"
  [[ -f "$xcf/Info.plist" ]] || return 1
  [[ -f "$xcf/ios-arm64/HiddifyRust.framework/HiddifyRust" ]] || return 1
  if [[ "$IOS_RUST_ARCH" == "arm64" ]]; then
    [[ -z "$(find "$xcf" -maxdepth 2 -name 'HiddifyRust.framework' -path '*simulator*' -print -quit 2>/dev/null)" ]]
  else
    [[ -n "$(find "$xcf" -maxdepth 2 -name 'HiddifyRust.framework' -path '*simulator*' -print -quit 2>/dev/null)" ]]
  fi
}

macos_rust_needs_build() {
  local want="${1};arch=${MACOS_ARCH}"
  if [[ "$SKIP_RUST" == true ]] && macos_rust_artifacts_ready; then
    return 1
  fi
  if [[ "$FORCE_RUST" != true ]] \
    && macos_rust_artifacts_ready \
    && stamp_matches "$ROOT_DIR/.dart_tool/.build_sh_rust_macos_stamp" "$want"; then
    return 1
  fi
  return 0
}

ios_rust_needs_build() {
  local want="${1};arch=${IOS_RUST_ARCH}"
  if [[ "$SKIP_RUST" == true ]] && ios_rust_artifacts_ready; then
    return 1
  fi
  if [[ "$FORCE_RUST" != true ]] \
    && ios_rust_artifacts_ready \
    && stamp_matches "$ROOT_DIR/.dart_tool/.build_sh_rust_ios_stamp" "$want"; then
    return 1
  fi
  return 0
}

prepare_macos_rust_libs() {
  local stamp="$ROOT_DIR/.dart_tool/.build_sh_rust_macos_stamp"
  local dylib="$ROOT_DIR/macos/Frameworks/libhiddify_rust.dylib"
  local want="${1};arch=${MACOS_ARCH}"

  if [[ "$SKIP_RUST" == true ]] && macos_rust_artifacts_ready; then
    log_skip "已勾选跳过 Rust 编译且检测到匹配的 macOS libhiddify_rust.dylib ($MACOS_ARCH)，直接复用"
    return 0
  fi

  if [[ "$FORCE_RUST" != true ]] \
    && macos_rust_artifacts_ready \
    && stamp_matches "$stamp" "$want"; then
    log_skip "macOS Rust 原生库已是最新 ($MACOS_ARCH)，跳过编译"
    return 0
  fi

  log_info "编译 macOS Rust 原生库 (libhiddify_rust.dylib, arch=$MACOS_ARCH)..."
  bash "$ROOT_DIR/scripts/build_rust.sh" macos "$MACOS_ARCH" || die "macOS Rust 原生库编译失败"
  macos_rust_artifacts_ready || die "生成的 libhiddify_rust.dylib 架构与目标 ${MACOS_ARCH} 不匹配"
  stamp_write "$stamp" "$want"
  log_ok "macOS Rust 原生库编译就绪: $dylib ($(lipo -archs "$dylib"))"
}

prepare_ios_rust_libs() {
  local stamp="$ROOT_DIR/.dart_tool/.build_sh_rust_ios_stamp"
  local xcf="$ROOT_DIR/ios/Frameworks/HiddifyRust.xcframework"
  local want="${1};arch=${IOS_RUST_ARCH}"

  if [[ "$SKIP_RUST" == true ]] && ios_rust_artifacts_ready; then
    log_skip "已勾选跳过 Rust 编译且检测到匹配的 HiddifyRust.xcframework ($IOS_RUST_ARCH)，直接复用"
    return 0
  fi

  if [[ "$FORCE_RUST" != true ]] \
    && ios_rust_artifacts_ready \
    && stamp_matches "$stamp" "$want"; then
    log_skip "iOS Rust 原生框架已是最新 (HiddifyRust.xcframework, arch=$IOS_RUST_ARCH)，跳过编译"
    return 0
  fi

  log_info "编译 iOS Rust 原生动态框架 (HiddifyRust.xcframework, arch=$IOS_RUST_ARCH)..."
  bash "$ROOT_DIR/scripts/build_rust.sh" ios "$IOS_RUST_ARCH" || die "iOS Rust 原生框架编译失败"
  ios_rust_artifacts_ready || die "生成的 HiddifyRust.xcframework 结构与目标 ${IOS_RUST_ARCH} 不匹配"
  stamp_write "$stamp" "$want"
  log_ok "iOS Rust 原生框架编译就绪: $xcf ($IOS_RUST_ARCH)"
}

prepare_core_libs() {
  log_step "5/6 并行准备纯 Rust hiddify-core 与 Rust 原生库 (jobs=$BUILD_JOBS)"

  local core_hash rust_hash
  local need_macos_core=false need_ios_core=false
  local need_macos_rust=false need_ios_rust=false
  core_hash="$(hiddify_core_input_hash)"
  rust_hash="$(rust_input_hash)"

  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
    macos_core_needs_build "$core_hash" && need_macos_core=true
    macos_rust_needs_build "$rust_hash" && need_macos_rust=true
  fi
  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
    ios_core_needs_build "$core_hash" && need_ios_core=true
    ios_rust_needs_build "$rust_hash" && need_ios_rust=true
  fi

  local core_targets=() app_rust_targets=() needed_rust_targets=()
  if [[ "$need_macos_core" == true || "$need_macos_rust" == true ]]; then
    local mac_triples=()
    case "$MACOS_ARCH" in
      arm64)  mac_triples=(aarch64-apple-darwin) ;;
      x86_64) mac_triples=(x86_64-apple-darwin) ;;
      *)      mac_triples=(aarch64-apple-darwin x86_64-apple-darwin) ;;
    esac
    needed_rust_targets+=("${mac_triples[@]}")
    [[ "$need_macos_core" == true ]] && core_targets+=("${mac_triples[@]}")
    [[ "$need_macos_rust" == true ]] && app_rust_targets+=("${mac_triples[@]}")
  fi

  if [[ "$need_ios_core" == true || "$need_ios_rust" == true ]]; then
    local ios_triples=(aarch64-apple-ios)
    if [[ "$IOS_RUST_ARCH" != "arm64" ]]; then
      ios_triples+=(aarch64-apple-ios-sim)
      if command -v rustup >/dev/null 2>&1 && rustup target list --installed 2>/dev/null | grep -qx "x86_64-apple-ios"; then
        ios_triples+=(x86_64-apple-ios)
      fi
    fi
    needed_rust_targets+=("${ios_triples[@]}")
    [[ "$need_ios_core" == true ]] && core_targets+=("${ios_triples[@]}")
    [[ "$need_ios_rust" == true ]] && app_rust_targets+=("${ios_triples[@]}")
  fi

  if [[ ${#needed_rust_targets[@]} -gt 0 ]]; then
    ensure_rust "${needed_rust_targets[@]}"
    rust_hash="$(rust_input_hash)"
  else
    log_skip "核心库与 Rust 原生框架均已是最新，跳过 Rust 工具链检测"
  fi

  # 两个独立的 Cargo 工作区（hiddify-core/rust 与 rust/）拥有完全隔离的 target 目录与输出目录，
  # 采用多进程并发调度 + 单工作区内多目标 (--target A --target B) 统一编译图，跑满全部 CPU 核心！
  local ws_pids=()

  if [[ "$need_macos_core" == true || "$need_ios_core" == true ]]; then
    (
      if [[ ${#core_targets[@]} -gt 0 ]]; then
        log_info "[并行工作区 1/2] 统一多目标编译 hiddify-core (${core_targets[*]}, -j $BUILD_JOBS)..."
        make -C "$HIDDIFY_CORE_DIR" -f Makefile "JOBS=$BUILD_JOBS" \
          rust-libs-multi "RUST_TARGETS=${core_targets[*]}" \
          || exit 1
      fi
      local pkg_pids=()
      if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
        SKIP_CORE_CARGO=true prepare_macos_core_libs "$core_hash" &
        pkg_pids+=($!)
      fi
      if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
        SKIP_CORE_CARGO=true prepare_ios_core_libs "$core_hash" &
        pkg_pids+=($!)
      fi
      local pp
      for pp in ${pkg_pids[@]+"${pkg_pids[@]}"}; do
        wait "$pp" || exit 1
      done
    ) &
    ws_pids+=($!)
  else
    [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]] && prepare_macos_core_libs "$core_hash"
    [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]] && prepare_ios_core_libs "$core_hash"
  fi

  if [[ "$need_macos_rust" == true || "$need_ios_rust" == true ]]; then
    (
      if [[ ${#app_rust_targets[@]} -gt 0 ]]; then
        log_info "[并行工作区 2/2] 统一多目标编译 hiddify-ffi (${app_rust_targets[*]}, -j $BUILD_JOBS)..."
        BUILD_JOBS="$BUILD_JOBS" bash "$ROOT_DIR/scripts/build_rust.sh" prebuild-targets "${app_rust_targets[@]}" \
          || exit 1
      fi
      local app_pkg_pids=()
      if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
        SKIP_CARGO_BUILD=1 prepare_macos_rust_libs "$rust_hash" &
        app_pkg_pids+=($!)
      fi
      if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
        SKIP_CARGO_BUILD=1 prepare_ios_rust_libs "$rust_hash" &
        app_pkg_pids+=($!)
      fi
      local ap
      for ap in ${app_pkg_pids[@]+"${app_pkg_pids[@]}"}; do
        wait "$ap" || exit 1
      done
    ) &
    ws_pids+=($!)
  else
    [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]] && prepare_macos_rust_libs "$rust_hash"
    [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]] && prepare_ios_rust_libs "$rust_hash"
  fi

  local wp ws_failed=false
  for wp in ${ws_pids[@]+"${ws_pids[@]}"}; do
    if ! wait "$wp"; then
      ws_failed=true
    fi
  done
  [[ "$ws_failed" == false ]] || die "并行编译原生核心库或 Rust 模块失败"
}

# ==============================================================================
# CocoaPods 安装与自愈封装
# ==============================================================================
pods_config_hash() {
  # Pods 配置的内容哈希：Podfile / Podfile.lock / 插件清单 / Generated.xcconfig 中的 FLUTTER_ROOT
  # （排除 flutter build 追加重写的 DART_DEFINES / FLUTTER_TARGET 等编译宏，避免构建后误判 Pods 过期）
  local platform_dir="$1"
  local gen="" flutter_root_line=""
  if [[ "$platform_dir" == "ios" ]]; then
    gen="$ROOT_DIR/ios/Flutter/Generated.xcconfig"
  else
    gen="$ROOT_DIR/macos/Flutter/ephemeral/Flutter-Generated.xcconfig"
  fi
  if [[ -f "$gen" ]]; then
    flutter_root_line="$(grep '^FLUTTER_ROOT=' "$gen" 2>/dev/null | head -n 1 || true)"
  fi
  printf 'root=%s;%s' "$flutter_root_line" \
    "$(hash_files "$ROOT_DIR/$platform_dir/Podfile" "$ROOT_DIR/$platform_dir/Podfile.lock" "$ROOT_DIR/.flutter-plugins-dependencies")"
}

pods_up_to_date() {
  # 返回 0 表示 Pods 与当前配置一致，可跳过 pod install
  local platform_dir="$1"
  local lock="$ROOT_DIR/$platform_dir/Podfile.lock"
  local pods_dir="$ROOT_DIR/$platform_dir/Pods"
  local manifest="$pods_dir/Manifest.lock"

  [[ -d "$pods_dir" && -f "$lock" && -f "$manifest" ]] || return 1
  # CocoaPods 自身的判定：Pods/Manifest.lock 必须与 Podfile.lock 完全一致
  cmp -s "$lock" "$manifest" || return 1

  # 用内容哈希而不是 mtime：flutter build 会重写 Generated.xcconfig，
  # 但内容未变化时不应重复执行 pod install
  local stamp="$ROOT_DIR/.dart_tool/.build_sh_pods_${platform_dir}_stamp"
  local want
  want="$(pods_config_hash "$platform_dir")"
  if [[ -f "$stamp" ]]; then
    if stamp_matches "$stamp" "$want"; then
      return 0
    fi
    return 1
  fi
  # 已有 Pods 且 Manifest 与 lock 一致：视为已安装，补写戳记，避免重复 pod install
  stamp_write "$stamp" "$want"
  return 0
}

run_pod_install() {
  local platform_dir="$1"

  if [[ "$FORCE_DEPS" != true ]] && pods_up_to_date "$platform_dir"; then
    log_skip "$platform_dir Pods 已是最新（Podfile.lock 与 Manifest.lock 一致），跳过 pod install"
    return 0
  fi

  # 仅在真正需要执行 pod install 时才按需检测/修复 CocoaPods
  ensure_cocoapods

  log_info "在 $platform_dir 执行 pod install..."
  (
    cd "$ROOT_DIR/$platform_dir"
    if pod install; then
      exit 0
    fi
    log_fix "$platform_dir pod install 失败，尝试更新仓库索引 (pod install --repo-update)..."
    if pod install --repo-update; then
      exit 0
    fi
    log_fix "$platform_dir pod install 仍失败，清理 $platform_dir/Pods 目录缓存后重试..."
    rm -rf Pods
    pod install --repo-update
  ) || die "$platform_dir CocoaPods 依赖安装失败"
  stamp_write "$ROOT_DIR/.dart_tool/.build_sh_pods_${platform_dir}_stamp" \
    "$(pods_config_hash "$platform_dir")"
  log_ok "$platform_dir CocoaPods 依赖安装完成"
}

