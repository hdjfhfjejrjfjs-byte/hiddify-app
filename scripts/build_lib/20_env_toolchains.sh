#!/usr/bin/env bash
# Sourced by root ./build.sh — do not execute standalone.

# ==============================================================================
# 阶段 1：基础系统与工具链检测 / 自动修复
# ==============================================================================
init_base_env() {
  log_step "1/6 检测系统与基础环境"

  if [[ "$(uname -s)" != "Darwin" ]]; then
    die "编译 macOS 与 iOS 客户端必须在 macOS 系统上运行（当前系统: $(uname -s)）"
  fi

  ARCH="$(uname -m)"
  MACOS_VER="$(sw_vers -productVersion)"
  BUILD_JOBS="${BUILD_JOBS:-$(sysctl -n hw.logicalcpu 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 8)}"
  export BUILD_JOBS
  export CARGO_BUILD_JOBS="$BUILD_JOBS"
  export CMAKE_BUILD_PARALLEL_LEVEL="$BUILD_JOBS"
  export NUM_JOBS="$BUILD_JOBS"
  export SWIFT_DRIVER_JOBS="$BUILD_JOBS"
  export COCOAPODS_PARALLEL_CODE_SIGN=true
  log_info "系统: macOS $MACOS_VER ($ARCH) | 并行编译核心数: ${BUILD_JOBS} 线程/进程"

  # 强制 UTF-8，避免 CocoaPods / Ruby 在非 UTF-8 环境下崩溃
  if [[ "${LANG:-}" != *UTF-8* ]] || [[ "${LC_ALL:-}" != *UTF-8* ]]; then
    log_fix "修复 Locale 为 en_US.UTF-8（防止 CocoaPods 编码异常）"
    export LANG="en_US.UTF-8"
    export LC_ALL="en_US.UTF-8"
  fi

  # 禁止外置磁盘写入 AppleDouble (._*) 资源分叉文件（防止破坏 XCFramework 与 App Store ITMS-90255 校验）
  export COPYFILE_DISABLE=1

  # 预加载常见路径
  prepend_path "$HOME/.cargo/bin"
  prepend_path "/opt/homebrew/bin"
  prepend_path "/opt/homebrew/sbin"
  prepend_path "/usr/local/bin"
  append_path "$HOME/.pub-cache/bin"
  append_path "$HOME/develop/flutter/bin"
  append_path "$HOME/flutter/bin"

  # 如果 Homebrew 已安装但未进入环境，自动加载 shellenv
  if [[ -x "/opt/homebrew/bin/brew" ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x "/usr/local/bin/brew" ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
  # 确保 ~/.cargo/bin 位于 Homebrew 之前，使 rustup 工具链（若已安装）优先于独立 Homebrew rust
  promote_path_front "$HOME/.cargo/bin"

  # 解析项目元信息（精确提取首个 X.Y.Z 版本号，避免复合范围约束拼接出错）
  cd "$ROOT_DIR"
  APP_VERSION="$(grep '^version:' pubspec.yaml | head -n 1 | sed -E 's/^version:[[:space:]]*//' | tr -d "\"'")"
  REQUIRED_FLUTTER="$(sed -n '/^environment:/,/^[a-zA-Z0-9_]*:/p' pubspec.yaml | grep -E '^[[:space:]]+flutter:' | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"
  APP_COMMIT="$(git rev-parse --short=7 HEAD 2>/dev/null || echo 'unknown')"

  [[ -n "$REQUIRED_FLUTTER" ]] || die "无法从 pubspec.yaml 解析所需 Flutter 版本"

  if [[ "$CHANNEL" == "prod" ]]; then
    BUILD_TARGET="lib/main_prod.dart"
  else
    BUILD_TARGET="lib/main.dart"
  fi

  local core_url core_branch
  core_url="$(git config -f "$ROOT_DIR/.gitmodules" submodule.hiddify-core.url 2>/dev/null || echo 'https://github.com/hdjfhfjejrjfjs-byte/hiddify-core.git')"
  core_branch="$(git config -f "$ROOT_DIR/.gitmodules" submodule.hiddify-core.branch 2>/dev/null || echo 'main')"
  log_info "应用版本: $APP_VERSION | Commit: $APP_COMMIT | 渠道: $CHANNEL ($BUILD_TARGET)"
  log_info "目标平台: $PLATFORM | 架构: macOS=$MACOS_ARCH / iOS-Rust=$IOS_RUST_ARCH | 签名模式: $SIGN_MODE | Flutter: >= $REQUIRED_FLUTTER"
  log_info "核心子模块: hiddify-core -> $core_url ($core_branch)"
}

ensure_homebrew() {
  if command -v brew >/dev/null 2>&1; then
    log_ok "Homebrew: $(brew --version | head -n 1)"
    return 0
  fi

  log_fix "未检测到 Homebrew，正在自动安装..."
  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  if [[ -x "/opt/homebrew/bin/brew" ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x "/usr/local/bin/brew" ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
  command -v brew >/dev/null 2>&1 || die "Homebrew 安装失败，请手动安装后重试"
  log_ok "Homebrew 安装完成"
}

ensure_basic_tools() {
  local missing=()
  local tool
  for tool in git curl tar unzip zip rsync make; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      missing+=("$tool")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    ensure_homebrew
    log_fix "自动安装缺失基础工具: ${missing[*]}"
    brew install "${missing[@]}"
  fi
  log_ok "基础 CLI 工具完整 (git/curl/tar/unzip/zip/rsync/make)"
}

PYTHON3_READY=false
ensure_python3() {
  [[ "$PYTHON3_READY" == true ]] && return 0
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import plistlib, socket' >/dev/null 2>&1; then
    PYTHON3_READY=true
    return 0
  fi
  ensure_homebrew
  log_fix "未检测到可用的 python3，正在通过 Homebrew 自动安装 python..."
  brew install python || die "python3 自动安装失败，请手动执行 brew install python"
  hash -r
  command -v python3 >/dev/null 2>&1 && python3 -c 'import plistlib, socket' >/dev/null 2>&1 \
    || die "python3 仍不可用，请检查 Xcode Command Line Tools 或 Homebrew Python 环境"
  PYTHON3_READY=true
  log_ok "Python3 已就绪: $(python3 --version 2>&1)"
}

run_sudo_cmd() {
  if sudo -n "$@" 2>/dev/null; then
    return 0
  elif [[ -r "$TUI_IN" ]]; then
    sudo "$@" < "$TUI_IN"
  elif [[ -t 0 ]]; then
    sudo "$@"
  else
    return 1
  fi
}

ensure_xcode() {
  log_step "2/6 检测 Xcode 与目标平台 SDK 环境"

  local dev_dir=""
  dev_dir="$(xcode-select -p 2>/dev/null || true)"

  if [[ -z "$dev_dir" || "$dev_dir" == *CommandLineTools* ]]; then
    if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
      log_fix "当前 xcode-select 指向 '${dev_dir:-空}'，需要切换至完整 Xcode..."
      if run_sudo_cmd xcode-select --switch /Applications/Xcode.app/Contents/Developer; then
        log_ok "已切换至 /Applications/Xcode.app/Contents/Developer"
      else
        die "请先执行: sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer"
      fi
    else
      die "未找到完整的 /Applications/Xcode.app，请先从 App Store 或 Apple Developer 安装 Xcode"
    fi
  fi

  local xcode_ver_out=""
  if ! xcode_ver_out="$(xcodebuild -version 2>&1)"; then
    if [[ "$xcode_ver_out" == *license* ]]; then
      log_fix "Xcode 许可协议尚未同意，正在请求授权接受..."
      if run_sudo_cmd xcodebuild -license accept; then
        xcode_ver_out="$(xcodebuild -version 2>&1)"
      else
        die "请先执行: sudo xcodebuild -license accept"
      fi
    else
      die "xcodebuild 不可用: $xcode_ver_out"
    fi
  fi
  log_ok "$(printf '%s' "$xcode_ver_out" | tr '\n' ' ')"

  # 检查 Xcode 首次启动组件（某些新版 Xcode 会返回 69，即使 SDK 已正常，非致命处理）
  if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
    log_warn "Xcode checkFirstLaunchStatus 返回非 0，尝试执行 xcodebuild -runFirstLaunch..."
    if xcodebuild -runFirstLaunch >/dev/null 2>&1; then
      log_ok "Xcode 首次启动组件初始化完成"
    else
      log_warn "xcodebuild -runFirstLaunch 未能无密码完成（若后续编译报组件缺失，请手动执行 sudo xcodebuild -runFirstLaunch）"
    fi
  fi

  # 检查目标平台 SDK
  local sdks
  sdks="$(xcodebuild -showsdks 2>/dev/null || true)"
  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
    if ! printf '%s\n' "$sdks" | grep -q 'macosx'; then
      die "未检测到 macOS SDK，请检查 Xcode 安装"
    fi
    log_ok "已就绪 SDK: $(printf '%s\n' "$sdks" | grep -m1 'macosx' | xargs)"
  fi

  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
    if ! printf '%s\n' "$sdks" | grep -q 'iphoneos'; then
      log_fix "未检测到 iOS 平台 SDK，正在尝试通过 xcodebuild 自动下载 iOS 平台..."
      xcodebuild -downloadPlatform iOS || die "自动下载 iOS SDK 失败，请在 Xcode -> Settings -> Components 中手动安装 iOS 平台"
      sdks="$(xcodebuild -showsdks 2>/dev/null || true)"
      printf '%s\n' "$sdks" | grep -q 'iphoneos' || die "iOS SDK 仍不可用"
    fi
    log_ok "已就绪 SDK: $(printf '%s\n' "$sdks" | grep -m1 'iphoneos' | xargs)"
  fi
}

# ==============================================================================
# 阶段 2：Flutter SDK 检测与自动修复
# ==============================================================================
is_compatible_flutter() {
  local ver="$1"
  [[ -n "$ver" ]] || return 1
  # 满足 pubspec.yaml ^3.47.9：>= REQUIRED_FLUTTER 且主版本一致
  local req_major cur_major
  req_major="${REQUIRED_FLUTTER%%.*}"
  cur_major="${ver%%.*}"
  [[ "$cur_major" == "$req_major" ]] && version_ge "$ver" "$REQUIRED_FLUTTER"
}

find_existing_compatible_flutter() {
  local candidates=()
  local p

  # 1. 优先精确匹配的 FVM / develop 目录
  candidates+=(
    "$HOME/fvm/versions/$REQUIRED_FLUTTER/bin/flutter"
    "$HOME/develop/flutter-$REQUIRED_FLUTTER/bin/flutter"
    "$HOME/develop/flutter/bin/flutter"
    "$HOME/flutter/bin/flutter"
    "$ROOT_DIR/.fvm/flutter_sdk/bin/flutter"
  )

  # 2. 扫描 ~/fvm/versions 下所有版本
  if [[ -d "$HOME/fvm/versions" ]]; then
    for p in "$HOME/fvm/versions"/*/bin/flutter; do
      [[ -x "$p" ]] && candidates+=("$p")
    done
  fi

  # 3. 当前 PATH 中的 flutter
  if command -v flutter >/dev/null 2>&1; then
    candidates+=("$(command -v flutter)")
  fi

  local ver best_bin="" best_ver=""
  for p in "${candidates[@]}"; do
    [[ -x "$p" ]] || continue
    ver="$(get_flutter_version_of_bin "$p" || true)"
    [[ -n "$ver" ]] || continue
    if [[ "$ver" == "$REQUIRED_FLUTTER" ]]; then
      printf '%s\n' "$(dirname "$p")"
      return 0
    fi
    if is_compatible_flutter "$ver"; then
      if [[ -z "$best_ver" ]] || version_ge "$ver" "$best_ver"; then
        best_ver="$ver"
        best_bin="$(dirname "$p")"
      fi
    fi
  done

  if [[ -n "$best_bin" ]]; then
    printf '%s\n' "$best_bin"
    return 0
  fi
  return 1
}

install_flutter_sdk() {
  FLUTTER_BIN_DIR=""
  # 优先使用已安装的 fvm（不污染全局其他版本）
  if command -v fvm >/dev/null 2>&1; then
    log_fix "检测到 FVM，正在自动安装 Flutter $REQUIRED_FLUTTER..."
    if fvm install "$REQUIRED_FLUTTER" --no-setup </dev/null; then
      if [[ -x "$HOME/fvm/versions/$REQUIRED_FLUTTER/bin/flutter" ]]; then
        FLUTTER_BIN_DIR="$HOME/fvm/versions/$REQUIRED_FLUTTER/bin"
        return 0
      fi
    fi
    log_warn "FVM 安装 Flutter $REQUIRED_FLUTTER 失败，回退至官方归档下载..."
  fi

  local install_parent="$HOME/develop"
  local install_dir="$install_parent/flutter-$REQUIRED_FLUTTER"
  mkdir -p "$install_parent"

  local arch_suffix=""
  [[ "$ARCH" == "arm64" ]] && arch_suffix="_arm64"
  local zip_name="flutter_macos${arch_suffix}_${REQUIRED_FLUTTER}-stable.zip"
  local url="https://storage.googleapis.com/flutter_infra_release/releases/stable/macos/${zip_name}"
  local tmp_dir
  tmp_dir="$(mktemp -d)"

  log_fix "正在下载官方 Flutter SDK ($REQUIRED_FLUTTER, $ARCH)..."
  if curl -fL --retry 3 --retry-delay 3 -o "$tmp_dir/$zip_name" "$url"; then
    # 校验官方发布清单中的 SHA-256 摘要，防止归档损坏或中间人篡改
    local manifest_json="$tmp_dir/releases_macos.json"
    local expected_sha="" actual_sha=""
    if curl -fsSL --retry 2 --max-time 15 -o "$manifest_json" \
      "https://storage.googleapis.com/flutter_infra_release/releases/releases_macos.json" 2>/dev/null \
      && command -v python3 >/dev/null 2>&1; then
      expected_sha="$(python3 - "$manifest_json" "$zip_name" <<'PY' 2>/dev/null || true
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
target = "stable/macos/" + sys.argv[2]
for rel in data.get("releases", []):
    if rel.get("archive") == target and rel.get("sha256"):
        print(rel["sha256"].strip().lower())
        break
PY
)"
    fi
    local archive_valid=true
    if [[ -n "$expected_sha" ]]; then
      actual_sha="$(shasum -a 256 "$tmp_dir/$zip_name" | awk '{print tolower($1)}')"
      if [[ "$actual_sha" != "$expected_sha" ]]; then
        log_warn "Flutter SDK 归档 SHA-256 校验不匹配 (expected=$expected_sha, got=$actual_sha)，放弃解压"
        archive_valid=false
      else
        log_ok "Flutter SDK 归档 SHA-256 校验通过"
      fi
    fi

    if [[ "$archive_valid" == true ]]; then
      log_info "正在解压 Flutter SDK 到 $install_dir..."
      unzip -q "$tmp_dir/$zip_name" -d "$tmp_dir/extract"
      rm -rf "$install_dir"
      mv "$tmp_dir/extract/flutter" "$install_dir"
      rm -rf "$tmp_dir"
      if [[ -x "$install_dir/bin/flutter" ]]; then
        FLUTTER_BIN_DIR="$install_dir/bin"
        return 0
      fi
    fi
  fi

  rm -rf "$tmp_dir"
  log_warn "官方归档下载失败，尝试通过 git clone Flutter tag $REQUIRED_FLUTTER..."
  rm -rf "$install_dir"
  git clone --branch "$REQUIRED_FLUTTER" --depth 1 https://github.com/flutter/flutter.git "$install_dir"
  if ! git config --global --get-all safe.directory 2>/dev/null | grep -Fxq "$install_dir"; then
    git config --global --add safe.directory "$install_dir" || true
  fi
  [[ -x "$install_dir/bin/flutter" ]] || die "Flutter SDK 自动安装失败"
  FLUTTER_BIN_DIR="$install_dir/bin"
}

ensure_flutter() {
  log_step "3/6 检测 Flutter SDK 与核心源码就绪状态"

  FLUTTER_BIN_DIR=""
  FLUTTER_VER=""
  if FLUTTER_BIN_DIR="$(find_existing_compatible_flutter)"; then
    prepend_path "$FLUTTER_BIN_DIR"
    FLUTTER_VER="$(get_flutter_version_of_bin "$FLUTTER_BIN_DIR/flutter" || echo unknown)"
    log_ok "找到兼容 Flutter SDK: $FLUTTER_VER ($FLUTTER_BIN_DIR)"
  else
    if command -v flutter >/dev/null 2>&1; then
      log_warn "当前 PATH 中的 Flutter 版本 ($(get_flutter_version_of_bin "$(command -v flutter)" || echo unknown)) 不满足 >= ${REQUIRED_FLUTTER}"
    else
      log_warn "未检测到兼容的 Flutter SDK（需求 >= ${REQUIRED_FLUTTER}）"
    fi
    install_flutter_sdk
    prepend_path "$FLUTTER_BIN_DIR"
    FLUTTER_VER="$(get_flutter_version_of_bin "$FLUTTER_BIN_DIR/flutter" || echo unknown)"
    log_ok "Flutter SDK 已安装就绪: $FLUTTER_BIN_DIR"
  fi

  export FLUTTER_SUPPRESS_ANALYTICS=true

  local precache_flags=()
  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
    precache_flags+=(--macos)
  fi
  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
    precache_flags+=(--ios)
  fi

  # Flutter 版本与目标平台未变化且引擎产物仍在缓存中时，跳过重复的 flutter config / precache 进程启动
  local sdk_root cache_root precache_stamp precache_key artifacts_ready=true flag
  sdk_root="$(cd "$FLUTTER_BIN_DIR/.." && pwd)"
  cache_root="$sdk_root/bin/cache"
  precache_stamp="$ROOT_DIR/.dart_tool/.build_sh_precache_stamp"
  precache_key="flutter=$FLUTTER_VER;flags=${precache_flags[*]}"
  [[ -d "$cache_root/dart-sdk" ]] || artifacts_ready=false
  for flag in "${precache_flags[@]}"; do
    case "$flag" in
      --macos)
        [[ -d "$cache_root/artifacts/engine/darwin-x64" ]] || artifacts_ready=false
        [[ -d "$cache_root/artifacts/engine/darwin-x64-release" ]] || artifacts_ready=false
        ;;
      --ios)
        [[ -d "$cache_root/artifacts/engine/ios" ]] || artifacts_ready=false
        [[ -d "$cache_root/artifacts/engine/ios-release" ]] || artifacts_ready=false
        ;;
    esac
  done

  if [[ "$FORCE_DEPS" != true && "$artifacts_ready" == true ]] && stamp_matches "$precache_stamp" "$precache_key"; then
    log_skip "Flutter 引擎产物已就绪（$FLUTTER_VER: ${precache_flags[*]}），跳过 flutter precache"
  else
    flutter --no-version-check --version --suppress-analytics >/dev/null
    if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
      flutter config --enable-macos-desktop --no-analytics >/dev/null 2>&1 || true
    fi
    log_info "按需预缓存目标平台 Flutter 引擎产物 (${precache_flags[*]})..."
    flutter precache "${precache_flags[@]}"
    stamp_write "$precache_stamp" "$precache_key"
  fi

  log_ok "Flutter $FLUTTER_VER | $(dart --version 2>&1)"
}

ensure_cocoapods() {
  [[ "$COCOAPODS_READY" == true ]] && return 0
  local pod_ok=false
  if command -v pod >/dev/null 2>&1; then
    local pod_ver=""
    if pod_ver="$(pod --version 2>/dev/null)" && [[ -n "$pod_ver" ]]; then
      log_ok "CocoaPods: $pod_ver ($(command -v pod))"
      pod_ok=true
    else
      log_warn "检测到 pod 命令存在但运行异常（常见于系统 Ruby 版本不兼容），将通过 Homebrew 自动修复..."
    fi
  else
    log_warn "未检测到 CocoaPods"
  fi

  if [[ "$pod_ok" == false ]]; then
    ensure_homebrew
    log_fix "通过 Homebrew 自动安装/修复 CocoaPods..."
    if brew list cocoapods >/dev/null 2>&1; then
      brew reinstall cocoapods || brew upgrade cocoapods || true
      brew link --overwrite cocoapods || true
    else
      brew install cocoapods
      brew link --overwrite cocoapods || true
    fi
    hash -r
    local pod_ver=""
    pod_ver="$(pod --version 2>/dev/null || true)"
    [[ -n "$pod_ver" ]] || die "CocoaPods 自动修复失败，请手动检查 brew install cocoapods"
    log_ok "CocoaPods 已修复就绪: $pod_ver ($(command -v pod))"
  fi
  COCOAPODS_READY=true
}

ensure_core_submodule() {
  local core_url core_branch
  core_url="$(git config -f "$ROOT_DIR/.gitmodules" submodule.hiddify-core.url 2>/dev/null || echo 'https://github.com/hdjfhfjejrjfjs-byte/hiddify-core.git')"
  core_branch="$(git config -f "$ROOT_DIR/.gitmodules" submodule.hiddify-core.branch 2>/dev/null || echo 'main')"

  local git_https_flags=(
    -c url."https://github.com/".insteadOf="git@github.com:"
    -c url."https://github.com/".insteadOf="ssh://git@github.com/"
  )

  local fresh_sub_init=false

  # 仅在子模块目录缺失或不完整时从远程拉取；已存在时绝不静默 git checkout -f，避免覆盖本地修改或回滚已同步的嵌套子模块
  if [[ ! -f "$HIDDIFY_CORE_DIR/Makefile" || ! -f "$HIDDIFY_CORE_DIR/cmd/launcher/Cargo.toml" ]]; then
    log_fix "未检测到完整的 hiddify-core 子模块源码，正在从远程 Git 拉取 ($core_url @ $core_branch)..."
    rm -rf "$HIDDIFY_CORE_DIR"
    git -C "$ROOT_DIR" submodule sync -- hiddify-core >/dev/null 2>&1 || true
    if git -C "$ROOT_DIR" "${git_https_flags[@]}" submodule update --init --remote hiddify-core; then
      git -C "$HIDDIFY_CORE_DIR" "${git_https_flags[@]}" submodule update --init --recursive \
        || die "初始化 hiddify-core 嵌套子模块失败"
    else
      rm -rf "$HIDDIFY_CORE_DIR"
      git "${git_https_flags[@]}" clone --recurse-submodules -b "$core_branch" "$core_url" "$HIDDIFY_CORE_DIR" \
        || die "无法从远程拉取 hiddify-core: $core_url"
    fi
    fresh_sub_init=true
  fi

  # 仅在 .gitmodules 声明的嵌套子模块实际缺失时按需初始化（动态解析 .gitmodules，避免写死已移除的历史目录）
  if [[ -f "$HIDDIFY_CORE_DIR/.gitmodules" ]]; then
    local sub_paths missing_sub=false sub_p
    sub_paths="$(git config -f "$HIDDIFY_CORE_DIR/.gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null | awk '{print $2}' || true)"
    while IFS= read -r sub_p; do
      [[ -n "$sub_p" ]] || continue
      if [[ ! -e "$HIDDIFY_CORE_DIR/$sub_p/.git" ]]; then
        missing_sub=true
        break
      fi
    done <<< "$sub_paths"
    if [[ "$missing_sub" == true ]]; then
      log_fix "补齐缺失的 hiddify-core 嵌套子模块..."
      git -C "$HIDDIFY_CORE_DIR" submodule sync --recursive >/dev/null 2>&1 || true
      git -C "$HIDDIFY_CORE_DIR" "${git_https_flags[@]}" submodule update --init --recursive \
        || die "初始化 hiddify-core 嵌套子模块失败"
      fresh_sub_init=true
    fi
  fi

  if [[ "$fresh_sub_init" == true && -e "$HIDDIFY_CORE_DIR/hiddify-sing-box/.git" ]]; then
    sync_singbox_if_outdated "$HIDDIFY_CORE_DIR/hiddify-sing-box"
  fi

  local core_head
  core_head="$(git -C "$HIDDIFY_CORE_DIR" rev-parse --short=7 HEAD 2>/dev/null || echo 'unknown')"
  log_ok "hiddify-core 子模块已就绪: commit=$core_head ($core_url)"
}

RUST_BASE_READY=false
rustc_target_ready() {
  local target="$1"
  local libdir=""
  libdir="$(rustc --print target-libdir --target "$target" 2>/dev/null || true)"
  [[ -n "$libdir" && -d "$libdir" ]] && compgen -G "$libdir/libcore*" >/dev/null
}

install_rustup_toolchain() {
  curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs \
    | sh -s -- -y --no-modify-path --profile minimal --default-toolchain stable \
    || die "Rust 工具链自动安装失败，请手动执行: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"
  promote_path_front "$HOME/.cargo/bin"
  hash -r
}

ensure_rust() {
  local requested_targets=("$@")
  promote_path_front "$HOME/.cargo/bin"

  if [[ "$RUST_BASE_READY" != true ]]; then
    if ! command -v cargo >/dev/null 2>&1 || ! command -v rustc >/dev/null 2>&1; then
      log_fix "未检测到 Rust 工具链 (cargo/rustc)，正在按需通过官方 rustup 安装 stable..."
      install_rustup_toolchain
    fi

    command -v cargo >/dev/null 2>&1 || die "cargo 仍不可用，请检查 ~/.cargo/bin"
    command -v rustc >/dev/null 2>&1 || die "rustc 仍不可用，请检查 ~/.cargo/bin"

    RUSTC_VER="$(rustc --version 2>/dev/null || echo unknown)"
    local cargo_ver
    cargo_ver="$(cargo --version 2>/dev/null || echo unknown)"
    log_ok "Rust 工具链: $RUSTC_VER | $cargo_ver"
    RUST_BASE_READY=true
  fi

  local required_targets=()
  if [[ ${#requested_targets[@]} -gt 0 ]]; then
    required_targets=("${requested_targets[@]}")
  else
    if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
      if [[ "$CHECK_ONLY" == true || "$MACOS_ARCH" == "universal" ]]; then
        required_targets+=(aarch64-apple-darwin x86_64-apple-darwin)
      elif [[ "$MACOS_ARCH" == "x86_64" ]]; then
        required_targets+=(x86_64-apple-darwin)
      else
        required_targets+=(aarch64-apple-darwin)
      fi
    fi
    if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
      if [[ "$CHECK_ONLY" == true || "$IOS_RUST_ARCH" != "arm64" ]]; then
        required_targets+=(aarch64-apple-ios aarch64-apple-ios-sim)
      else
        required_targets+=(aarch64-apple-ios)
      fi
    fi
  fi

  if [[ ${#required_targets[@]} -gt 0 ]]; then
    local missing_targets=() t
    for t in "${required_targets[@]}"; do
      if ! rustc_target_ready "$t"; then
        missing_targets+=("$t")
      fi
    done

    if [[ ${#missing_targets[@]} -gt 0 ]]; then
      if ! command -v rustup >/dev/null 2>&1; then
        log_fix "当前独立 rustc 缺少交叉编译目标 (${missing_targets[*]})，正在自动安装 rustup 以补齐目标标准库..."
        install_rustup_toolchain
        RUSTC_VER="$(rustc --version 2>/dev/null || echo unknown)"
        missing_targets=()
        for t in "${required_targets[@]}"; do
          if ! rustc_target_ready "$t"; then
            missing_targets+=("$t")
          fi
        done
      fi
      if [[ ${#missing_targets[@]} -gt 0 ]]; then
        log_fix "按需安装缺失的 Rust 交叉编译目标: ${missing_targets[*]}"
        rustup target add "${missing_targets[@]}" || die "安装 Rust 目标失败: ${missing_targets[*]}"
      fi
    fi
    log_ok "Rust 目标架构已就绪: ${required_targets[*]}"
  fi
}

