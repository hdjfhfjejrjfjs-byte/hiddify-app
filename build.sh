#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Hiddify macOS (.app) & iOS (.ipa) 交互式一键构建脚本
# 使用方式：
#   1. 交互式 TUI 向导：直接无参运行 ./build.sh，全程通过方向键 ↑/↓、空格与回车交互选择。
#   2. 非交互式 CLI 模式：./build.sh --platform macos|ios|all [--arch arm64|x86_64|universal]
#      [--channel prod|dev] [--sign auto|unsigned|adhoc] [--skip-codegen] [--force] [--help]
# 功能：
#   1. 启动自动检测远程更新（hiddify-app / hiddify-core / hiddify-sing-box），支持一键安全同步
#   2. 交互式 TUI 向导：方向键选择构建平台、渠道、签名/巨魔模式、真机安装与增量/强制开关
#   3. 自动检测与自愈环境（macOS、Xcode、Homebrew、Flutter SDK、CocoaPods、Rust 工具链及架构）
#   4. 编译 macOS .app（可选 .dmg）和 iOS .ipa（自动识别签名、TrollStore 伪签或无签名打包）
#   5. 幂等增量构建：依赖、代码生成、Pods、hiddify-core 与 Rust 原生模块均按内容哈希缓存跳过
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$SCRIPT_DIR"

# --- 默认配置 ---
PLATFORM="all"            # all | macos | ios
MACOS_ARCH="arm64"        # arm64 | universal | x86_64
IOS_RUST_ARCH="arm64"     # arm64 | all
CHANNEL="prod"            # prod | dev
SIGN_MODE="auto"          # auto | unsigned | signed | developer-id | app-store
EXPORT_OPTIONS=""         # 自定义 iOS exportOptions.plist 路径
OUTPUT_DIR="$ROOT_DIR/build_output"
HIDDIFY_CORE_DIR="${HIDDIFY_CORE_DIR:-$ROOT_DIR/hiddify-core}"
export HIDDIFY_CORE_DIR
SINGBOX_BRANCH="${SINGBOX_BRANCH:-v5}"
IOS_IPA_OVERRIDE=""       # 自定义 iOS .ipa 输出/安装路径
INSTALL_MODE="auto"       # auto | always | never
INSTALL_ONLY=false
TROLLSTORE_MODE=false
DEVICE_ID="${UDID:-${DEVICE_UDID:-}}"
CUSTOM_BUNDLE_ID="${BUNDLE_ID:-}"
CUSTOM_APP_NAME="${APP_DISPLAY_NAME:-}"
PROVISION_PATH="${PLUMESIGN_PROVISION:-}"
PLUMESIGN_BIN="${PLUMESIGN:-}"
BUILD_DMG=false
SKIP_CODEGEN=false
SKIP_RUST=false
FORCE_LIBS=true
FORCE_RUST=true
FORCE_DEPS=true
DO_CLEAN=true
CHECK_ONLY=false
SKIP_UPDATE_CHECK="${SKIP_UPDATE_CHECK:-0}"
SENTRY_DSN="${SENTRY_DSN:-}"
FLUTTER_BIN_DIR=""
FLUTTER_VER=""
RUSTC_VER=""
COCOAPODS_READY=false
ACTIVE_BG_PID=""
TEMP_XCCONFIG_FILE=""
BUILT_IOS_IPA=""
BUILT_ARTIFACTS=()

START_TS="$(date +%s)"

# --- 颜色与日志 ---

# --- 模块化子脚本加载 ---
for _build_mod in \
  "$ROOT_DIR/scripts/build_lib/00_core_tui.sh" \
  "$ROOT_DIR/scripts/build_lib/10_git_wizard.sh" \
  "$ROOT_DIR/scripts/build_lib/20_env_toolchains.sh" \
  "$ROOT_DIR/scripts/build_lib/30_rust_core.sh" \
  "$ROOT_DIR/scripts/build_lib/40_build_targets.sh"; do
  # shellcheck source=/dev/null
  source "$_build_mod"
done
unset _build_mod

# ==============================================================================
# 汇总输出
# ==============================================================================
print_summary() {
  local end_ts elapsed
  end_ts="$(date +%s)"
  elapsed="$((end_ts - START_TS))"

  log_step "构建汇总（总耗时: ${elapsed}s）"
  if [[ "$CHECK_ONLY" == true ]]; then
    log_ok "环境检测与自动修复已全部通过！"
    return 0
  fi

  local min_ts=$((START_TS - 2))
  local valid_artifacts=()
  local item item_mtime size
  if [[ ${#BUILT_ARTIFACTS[@]} -gt 0 ]]; then
    for item in "${BUILT_ARTIFACTS[@]}"; do
      [[ -e "$item" ]] || continue
      item_mtime="$(stat -f '%m' "$item" 2>/dev/null || echo 0)"
      if [[ "$item_mtime" =~ ^[0-9]+$ ]] && [[ "$item_mtime" -ge "$min_ts" ]]; then
        valid_artifacts+=("$item")
      fi
    done
  fi

  log_info "本次构建产物 (目录: $OUTPUT_DIR):"
  if [[ ${#valid_artifacts[@]} -gt 0 ]]; then
    for item in "${valid_artifacts[@]}"; do
      size="$(du -sh "$item" | awk '{print $1}')"
      printf "  - %-40s (%s)\n" "$(basename "$item")" "$size"
    done
  else
    log_warn "本次运行未记录到新生成的构建产物"
  fi

  if [[ -d "$OUTPUT_DIR" ]]; then
    local stale_count=0
    local candidate built is_current
    for candidate in "$OUTPUT_DIR"/*; do
      [[ -e "$candidate" ]] || continue
      is_current=false
      if [[ ${#valid_artifacts[@]} -gt 0 ]]; then
        for built in "${valid_artifacts[@]}"; do
          if [[ "$candidate" == "$built" ]] || [[ "$candidate" -ef "$built" ]]; then
            is_current=true
            break
          fi
        done
      fi
      if [[ "$is_current" == false ]]; then
        stale_count=$((stale_count + 1))
      fi
    done
    if [[ $stale_count -gt 0 ]]; then
      log_info "提示: 输出目录中另有 ${stale_count} 个历史构建残留文件（本次未重新编译）"
    fi
  fi
}

print_cli_help() {
  cat <<'EOF'
Usage: ./build.sh [options]

Run without arguments to launch the interactive TUI build wizard, or pass CLI flags
for non-interactive macOS / iOS builds:

  --platform <macos|ios|all>       Target platform(s) to build (default: all)
  --arch <arm64|x86_64|universal>  Target CPU architecture (default: arm64)
  --channel <prod|dev>             Build channel / Dart entrypoint (default: prod)
  --sign <auto|unsigned|adhoc>     Code signing mode (also accepts developer-id, signed, app-store)
  --skip-codegen                   Skip build_runner / slang when generated files exist
  --skip-rust                      Skip compiling hiddify-core and Rust FFI libraries
  --force                          Force rebuild of Rust FFI, hiddify-core, and dependencies
  --dmg                            Package macOS .app into a distributable .dmg image
  --clean                          Clean Flutter and native build caches before building
  --check-only                     Verify toolchains, SDKs, and signing setup without building
  --trollstore                     Build unsigned iOS IPA configured for TrollStore installation
  -h, --help                       Show this help message and exit
EOF
}

parse_cli_args() {
  INSTALL_MODE="never"
  FORCE_LIBS=false
  FORCE_RUST=false
  FORCE_DEPS=false
  DO_CLEAN=false
  local arch_arg=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        print_cli_help
        exit 0
        ;;
      --platform)
        [[ $# -ge 2 ]] || die "--platform requires an argument (macos|ios|all)"
        PLATFORM="$2"
        shift 2
        ;;
      --platform=*)
        PLATFORM="${1#*=}"
        shift
        ;;
      --arch)
        [[ $# -ge 2 ]] || die "--arch requires an argument (arm64|x86_64|universal)"
        arch_arg="$2"
        shift 2
        ;;
      --arch=*)
        arch_arg="${1#*=}"
        shift
        ;;
      --channel)
        [[ $# -ge 2 ]] || die "--channel requires an argument (prod|dev)"
        CHANNEL="$2"
        shift 2
        ;;
      --channel=*)
        CHANNEL="${1#*=}"
        shift
        ;;
      --sign)
        [[ $# -ge 2 ]] || die "--sign requires an argument (auto|unsigned|adhoc)"
        SIGN_MODE="$2"
        shift 2
        ;;
      --sign=*)
        SIGN_MODE="${1#*=}"
        shift
        ;;
      --skip-codegen)
        SKIP_CODEGEN=true
        shift
        ;;
      --skip-rust)
        SKIP_RUST=true
        shift
        ;;
      --force)
        FORCE_LIBS=true
        FORCE_RUST=true
        FORCE_DEPS=true
        shift
        ;;
      --dmg)
        BUILD_DMG=true
        shift
        ;;
      --clean)
        DO_CLEAN=true
        shift
        ;;
      --check-only)
        CHECK_ONLY=true
        shift
        ;;
      --trollstore)
        TROLLSTORE_MODE=true
        SIGN_MODE="unsigned"
        shift
        ;;
      *)
        die "Unknown option: $1 (run './build.sh --help' for usage)"
        ;;
    esac
  done

  case "$PLATFORM" in
    macos|ios|all) ;;
    *) die "Invalid --platform '$PLATFORM' (expected: macos | ios | all)" ;;
  esac

  case "$CHANNEL" in
    prod|dev) ;;
    *) die "Invalid --channel '$CHANNEL' (expected: prod | dev)" ;;
  esac

  if [[ -n "$arch_arg" ]]; then
    case "$arch_arg" in
      arm64)
        MACOS_ARCH="arm64"
        IOS_RUST_ARCH="arm64"
        ;;
      x86_64)
        MACOS_ARCH="x86_64"
        IOS_RUST_ARCH="arm64"
        ;;
      universal|all)
        MACOS_ARCH="universal"
        IOS_RUST_ARCH="all"
        ;;
      *)
        die "Invalid --arch '$arch_arg' (expected: arm64 | x86_64 | universal)"
        ;;
    esac
  fi

  case "$SIGN_MODE" in
    adhoc)
      SIGN_MODE="unsigned"
      ;;
    auto|unsigned|signed|developer-id|app-store) ;;
    *)
      die "Invalid --sign '$SIGN_MODE' (expected: auto | unsigned | adhoc | developer-id | signed | app-store)"
      ;;
  esac
}

main() {
  local arg
  for arg in "$@"; do
    if [[ "$arg" == "-h" || "$arg" == "--help" ]]; then
      print_cli_help
      exit 0
    fi
  done

  if [[ $# -gt 0 ]]; then
    parse_cli_args "$@"
    init_base_env
  else
    init_base_env
    run_interactive_wizard
    if [[ "$CHANNEL" == "prod" ]]; then
      BUILD_TARGET="lib/main_prod.dart"
    else
      BUILD_TARGET="lib/main.dart"
    fi
  fi

  if [[ "$INSTALL_ONLY" == true ]]; then
    ensure_basic_tools
    ensure_python3
    cd "$ROOT_DIR"
    install_ios_ipa "$(find_default_ios_ipa)"
    exit 0
  fi
  ensure_basic_tools
  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
    ensure_python3
  fi
  ensure_xcode
  ensure_flutter
  ensure_core_submodule

  if [[ "$CHECK_ONLY" == true ]]; then
    # 仅在“环境检测修复”模式下显式全量巡检 CocoaPods / Rust
    ensure_cocoapods
    ensure_rust
    if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
      if command -v ldid >/dev/null 2>&1; then
        log_ok "TrollStore 签名工具已就绪: $(command -v ldid)"
      else
        log_info "提示: ldid 未安装（使用 TrollStore 模式时脚本将按需自动安装）"
      fi
      if command -v afcclient >/dev/null 2>&1; then
        log_ok "USB AFC 传输工具已就绪: $(command -v afcclient)"
      else
        log_info "提示: afcclient 未安装（使用 TrollStore USB 推送时脚本将按需自动安装）"
      fi
    fi
    print_summary
    exit 0
  fi

  # 正常构建模式：CocoaPods / Rust 均在对应缓存未命中时按需懒加载检测
  prepare_flutter_project
  prepare_core_libs

  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
    build_macos
  fi

  if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]]; then
    build_ios
  fi

  print_summary
}

# 仅当直接执行时运行；被其他脚本 source 时只加载函数
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
