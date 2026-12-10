#!/usr/bin/env bash
# Sourced by root ./build.sh — do not execute standalone.

if [[ -t 1 ]]; then
  C_RESET='\033[0m'
  C_BOLD='\033[1m'
  C_DIM='\033[2m'
  C_BLUE='\033[1;34m'
  C_GREEN='\033[1;32m'
  C_YELLOW='\033[1;33m'
  C_RED='\033[1;31m'
  C_CYAN='\033[1;36m'
else
  C_RESET='' C_BOLD='' C_DIM='' C_BLUE='' C_GREEN='' C_YELLOW='' C_RED='' C_CYAN=''
fi

log_step() { printf "\n${C_CYAN}==> %s${C_RESET}\n" "$*"; }
log_info() { printf "${C_BLUE}[INFO]${C_RESET} %s\n" "$*"; }
log_ok()   { printf "${C_GREEN}[OK]${C_RESET}   %s\n" "$*"; }
log_fix()  { printf "${C_YELLOW}[FIX]${C_RESET}  %s\n" "$*"; }
log_skip() { printf "${C_CYAN}[SKIP]${C_RESET} %s\n" "$*"; }
log_warn() { printf "${C_YELLOW}[WARN]${C_RESET} %s\n" "$*"; }
log_err()  { printf "${C_RED}[ERR]${C_RESET}  %s\n" "$*" >&2; }

TUI_IN="${TUI_TTY_IN:-/dev/tty}"
TUI_OUT="${TUI_TTY_OUT:-/dev/tty}"
TUI_FDS_OPEN=false
TUI_CURSOR_HIDDEN=false
TUI_RESULT=0
TUI_MULTI_SELECTED=()

tui_open_fds() {
  if [[ "$TUI_FDS_OPEN" != true ]]; then
    exec 3< "$TUI_IN"
    TUI_FDS_OPEN=true
  fi
}

tui_close_fds() {
  if [[ "$TUI_FDS_OPEN" == true ]]; then
    exec 3<&- || true
    TUI_FDS_OPEN=false
  fi
}

tui_show_cursor() {
  if [[ "$TUI_CURSOR_HIDDEN" == true ]]; then
    # 恢复终端自动折行 (DECAWM) 与光标显示
    printf '\033[?7h\033[?25h' >> "$TUI_OUT" 2>/dev/null || true
    TUI_CURSOR_HIDDEN=false
  fi
}

tui_hide_cursor() {
  if [[ "$TUI_CURSOR_HIDDEN" != true ]]; then
    tui_open_fds
    # 隐藏光标并在菜单绘制期间临时关闭自动折行，防止窄终端软换行导致 \033[NA 行数错位刷屏
    printf '\033[?25l\033[?7l' >> "$TUI_OUT" 2>/dev/null || true
    TUI_CURSOR_HIDDEN=true
  fi
}

tui_cleanup() {
  tui_show_cursor
  tui_close_fds
  if [[ -n "${ACTIVE_BG_PID:-}" ]]; then
    kill "$ACTIVE_BG_PID" >/dev/null 2>&1 || true
    wait "$ACTIVE_BG_PID" 2>/dev/null || true
    ACTIVE_BG_PID=""
  fi
  if [[ -n "${TEMP_XCCONFIG_FILE:-}" && -f "$TEMP_XCCONFIG_FILE" ]]; then
    rm -f "$TEMP_XCCONFIG_FILE" 2>/dev/null || true
    TEMP_XCCONFIG_FILE=""
  fi
}

trap 'tui_cleanup' EXIT INT TERM

die() {
  tui_cleanup
  log_err "$@"
  exit 1
}

record_built_artifact() {
  local raw_path="${1:-}"
  [[ -n "$raw_path" && -e "$raw_path" ]] || return 0

  # 去除末尾多余斜杠（兼容 Hiddify.app/ 等目录产物路径）
  while [[ "$raw_path" != "/" && "$raw_path" == */ ]]; do
    raw_path="${raw_path%/}"
  done

  local resolved_dir resolved_path
  resolved_dir="$(cd "$(dirname "$raw_path")" 2>/dev/null && pwd)" || return 0
  resolved_path="${resolved_dir}/$(basename "$raw_path")"

  local existing
  if [[ ${#BUILT_ARTIFACTS[@]} -gt 0 ]]; then
    for existing in "${BUILT_ARTIFACTS[@]}"; do
      if [[ "$existing" == "$resolved_path" ]] || [[ "$existing" -ef "$resolved_path" ]]; then
        return 0
      fi
    done
  fi

  BUILT_ARTIFACTS+=("$resolved_path")
}

# ==============================================================================
# 交互式方向键 TUI 引擎（兼容 macOS 默认 Bash 3.2）
# ==============================================================================
TUI_KEY=""

tui_read_key() {
  tui_open_fds
  local k="" c1="" c2=""
  if ! IFS= read -r -s -n 1 k <&3; then
    TUI_KEY="EOF"
    return 0
  fi
  if [[ -z "$k" ]]; then
    TUI_KEY="ENTER"
    return 0
  fi
  if [[ "$k" == $'\x1b' ]]; then
    # Bash 3.2 仅支持整数秒超时；方向键后续字节已在同一 fd 缓冲中，会瞬间返回
    if IFS= read -r -s -n 1 -t 1 c1 <&3; then
      if [[ "$c1" == "[" || "$c1" == "O" ]]; then
        if IFS= read -r -s -n 1 -t 1 c2 <&3; then
          case "$c2" in
            A) TUI_KEY="UP"; return 0 ;;
            B) TUI_KEY="DOWN"; return 0 ;;
            C) TUI_KEY="RIGHT"; return 0 ;;
            D) TUI_KEY="LEFT"; return 0 ;;
          esac
        fi
      fi
    fi
    TUI_KEY="ESC"
    return 0
  fi
  case "$k" in
    " ") TUI_KEY="SPACE" ;;
    $'\x7f'|$'\x08') TUI_KEY="BACK" ;;
    k|K) TUI_KEY="UP" ;;
    j|J) TUI_KEY="DOWN" ;;
    b|B) TUI_KEY="BACK" ;;
    a|A) TUI_KEY="ALL" ;;
    q|Q) TUI_KEY="QUIT" ;;
    [1-9]) TUI_KEY="NUM_$k" ;;
    *) TUI_KEY="OTHER" ;;
  esac
}

# 单选方向键菜单
# 参数: $1=标题, $2=默认索引(0起), $3=是否允许返回(true/false), 后续为选项列表
# 可选全局变量 TUI_NOTE: 非空时在标题下方额外显示一行说明提示（调用后自动清空）
# 返回: 0=确认(结果写入 TUI_RESULT), 2=返回上一步
TUI_NOTE=""
tui_select() {
  local title="$1"
  local cur="$2"
  local allow_back="$3"
  shift 3
  local options=("$@")
  local count=${#options[@]}
  local note="$TUI_NOTE"
  TUI_NOTE=""
  local total_lines=$((count + 3))
  [[ -n "$note" ]] && total_lines=$((total_lines + 1))
  local first_draw=true
  local i hint

  if [[ "$allow_back" == true ]]; then
    hint="↑/↓ 选择 · Enter 确认 · ←/b 返回上一步 · q 退出"
  else
    hint="↑/↓ 选择 · Enter 确认 · 数字键快选 · q 退出"
  fi

  tui_hide_cursor
  while true; do
    if [[ "$first_draw" == false ]]; then
      printf '\033[%dA\r' "$total_lines" >> "$TUI_OUT"
    fi
    first_draw=false

    printf "${C_CYAN}┌─${C_RESET} ${C_BOLD}%s${C_RESET}\033[K\n" "$title" >> "$TUI_OUT"
    if [[ -n "$note" ]]; then
      printf "${C_CYAN}│${C_RESET}  ${C_YELLOW}💡 %s${C_RESET}\033[K\n" "$note" >> "$TUI_OUT"
    fi
    printf "${C_CYAN}│${C_RESET}  ${C_DIM}%s${C_RESET}\033[K\n" "$hint" >> "$TUI_OUT"
    for ((i = 0; i < count; i++)); do
      if [[ $i -eq $cur ]]; then
        printf "${C_CYAN}│${C_RESET}  ${C_GREEN}❯ ● %s${C_RESET}\033[K\n" "${options[$i]}" >> "$TUI_OUT"
      else
        printf "${C_CYAN}│${C_RESET}    ○ %s\033[K\n" "${options[$i]}" >> "$TUI_OUT"
      fi
    done
    printf "${C_CYAN}└──────────────────────────────────────────────────────────${C_RESET}\033[K\n" >> "$TUI_OUT"

    tui_read_key
    case "$TUI_KEY" in
      UP)
        cur=$(((cur - 1 + count) % count))
        ;;
      DOWN)
        cur=$(((cur + 1) % count))
        ;;
      ENTER|RIGHT)
        printf '\033[%dA\r\033[J' "$total_lines" >> "$TUI_OUT"
        printf "${C_GREEN}✔${C_RESET} ${C_BOLD}%s${C_RESET} ${C_DIM}›${C_RESET} ${C_CYAN}%s${C_RESET}\n" \
          "$title" "${options[$cur]}" >> "$TUI_OUT"
        tui_show_cursor
        TUI_RESULT=$cur
        return 0
        ;;
      LEFT|BACK)
        if [[ "$allow_back" == true ]]; then
          # 擦除当前菜单及上一条已确认摘要行
          printf '\033[%dA\r\033[J' "$((total_lines + 1))" >> "$TUI_OUT"
          tui_show_cursor
          return 2
        fi
        ;;
      NUM_*)
        local num="${TUI_KEY#NUM_}"
        if [[ $num -ge 1 && $num -le $count ]]; then
          cur=$((num - 1))
        fi
        ;;
      QUIT|ESC|EOF)
        printf '\033[%dA\r\033[J' "$total_lines" >> "$TUI_OUT"
        tui_show_cursor
        log_warn "已取消操作并退出"
        exit 0
        ;;
    esac
  done
}

# 多选方向键开关面板
# 参数: $1=标题, $2=初始选中状态串(空格分隔 0/1，如 "0 1 0"), 后续为选项列表
# 返回: 0=确认(结果数组写入 TUI_MULTI_SELECTED), 2=返回上一步
tui_multiselect() {
  local title="$1"
  local init_flags="$2"
  shift 2
  local options=("$@")
  local count=${#options[@]}
  local total_lines=$((count + 3))
  local cur=0
  local first_draw=true
  local i

  TUI_MULTI_SELECTED=()
  local flag_arr=()
  if [[ -n "$init_flags" ]]; then
    read -r -a flag_arr <<< "$init_flags"
  fi
  for ((i = 0; i < count; i++)); do
    TUI_MULTI_SELECTED[$i]="${flag_arr[$i]:-0}"
  done

  tui_hide_cursor
  while true; do
    if [[ "$first_draw" == false ]]; then
      printf '\033[%dA\r' "$total_lines" >> "$TUI_OUT"
    fi
    first_draw=false

    printf "${C_CYAN}┌─${C_RESET} ${C_BOLD}%s${C_RESET}\033[K\n" "$title" >> "$TUI_OUT"
    printf "${C_CYAN}│${C_RESET}  ${C_DIM}↑/↓ 移动 · Space 勾选/取消 · a 全量重编 · Enter 下一步 · ←/b 返回 · q 退出${C_RESET}\033[K\n" >> "$TUI_OUT"
    for ((i = 0; i < count; i++)); do
      local mark="[ ]"
      local color=""
      if [[ "${TUI_MULTI_SELECTED[$i]}" == "1" ]]; then
        mark="[✔]"
        color="$C_GREEN"
      fi
      if [[ $i -eq $cur ]]; then
        printf "${C_CYAN}│${C_RESET}  ${C_CYAN}❯${C_RESET} ${color}${C_BOLD}%s %s${C_RESET}\033[K\n" "$mark" "${options[$i]}" >> "$TUI_OUT"
      else
        printf "${C_CYAN}│${C_RESET}    ${color}%s %s${C_RESET}\033[K\n" "$mark" "${options[$i]}" >> "$TUI_OUT"
      fi
    done
    printf "${C_CYAN}└──────────────────────────────────────────────────────────${C_RESET}\033[K\n" >> "$TUI_OUT"

    tui_read_key
    case "$TUI_KEY" in
      UP)
        cur=$(((cur - 1 + count) % count))
        ;;
      DOWN)
        cur=$(((cur + 1) % count))
        ;;
      SPACE)
        if [[ "${TUI_MULTI_SELECTED[$cur]}" == "1" ]]; then
          TUI_MULTI_SELECTED[$cur]="0"
        else
          TUI_MULTI_SELECTED[$cur]="1"
          tui_resolve_multiselect_conflicts "$cur" "${options[@]}"
        fi
        ;;
      ALL)
        # "a 全量重编" 仅切换正向构建/刷新项，自动排除反向 "跳过..." 与弹窗式 "自定义高级设置..."
        local any_positive_unset=false
        for ((i = 0; i < count; i++)); do
          case "${options[$i]}" in
            跳过*|自定义高级设置*) continue ;;
          esac
          [[ "${TUI_MULTI_SELECTED[$i]}" == "0" ]] && any_positive_unset=true
        done
        for ((i = 0; i < count; i++)); do
          case "${options[$i]}" in
            跳过*|自定义高级设置*)
              TUI_MULTI_SELECTED[$i]="0"
              ;;
            *)
              if [[ "$any_positive_unset" == true ]]; then
                TUI_MULTI_SELECTED[$i]="1"
              else
                TUI_MULTI_SELECTED[$i]="0"
              fi
              ;;
          esac
        done
        ;;
      NUM_*)
        local num="${TUI_KEY#NUM_}"
        if [[ $num -ge 1 && $num -le $count ]]; then
          local idx=$((num - 1))
          cur=$idx
          if [[ "${TUI_MULTI_SELECTED[$idx]}" == "1" ]]; then
            TUI_MULTI_SELECTED[$idx]="0"
          else
            TUI_MULTI_SELECTED[$idx]="1"
            tui_resolve_multiselect_conflicts "$idx" "${options[@]}"
          fi
        fi
        ;;
      ENTER)
        local picked_summary=""
        local short_label
        for ((i = 0; i < count; i++)); do
          if [[ "${TUI_MULTI_SELECTED[$i]}" == "1" ]]; then
            short_label="${options[$i]%% (*}"
            if [[ -z "$picked_summary" ]]; then
              picked_summary="$short_label"
            else
              picked_summary="$picked_summary, $short_label"
            fi
          fi
        done
        [[ -n "$picked_summary" ]] || picked_summary="默认增量构建"
        printf '\033[%dA\r\033[J' "$total_lines" >> "$TUI_OUT"
        printf "${C_GREEN}✔${C_RESET} ${C_BOLD}%s${C_RESET} ${C_DIM}›${C_RESET} ${C_CYAN}%s${C_RESET}\n" \
          "$title" "$picked_summary" >> "$TUI_OUT"
        tui_show_cursor
        return 0
        ;;
      LEFT|BACK)
        printf '\033[%dA\r\033[J' "$((total_lines + 1))" >> "$TUI_OUT"
        tui_show_cursor
        return 2
        ;;
      QUIT|ESC|EOF)
        printf '\033[%dA\r\033[J' "$total_lines" >> "$TUI_OUT"
        tui_show_cursor
        log_warn "已取消操作并退出"
        exit 0
        ;;
    esac
  done
}

# 当勾选某项时自动取消与其互斥的相反项（如"强制重编 Rust"与"跳过 Rust"、"强制刷新/clean"与"跳过代码生成"）
tui_resolve_multiselect_conflicts() {
  local toggled_idx="$1"
  shift
  local opts=("$@")
  local chosen="${opts[$toggled_idx]}"
  local j
  for ((j = 0; j < ${#opts[@]}; j++)); do
    [[ $j -eq $toggled_idx ]] && continue
    case "$chosen" in
      强制重编\ Rust*)
        [[ "${opts[$j]}" == 跳过\ Rust* ]] && TUI_MULTI_SELECTED[$j]="0"
        ;;
      跳过\ Rust*)
        [[ "${opts[$j]}" == 强制重编\ Rust* ]] && TUI_MULTI_SELECTED[$j]="0"
        ;;
      强制刷新依赖*|构建前执行\ flutter\ clean*)
        [[ "${opts[$j]}" == 跳过\ Dart* ]] && TUI_MULTI_SELECTED[$j]="0"
        ;;
      跳过\ Dart*)
        [[ "${opts[$j]}" == 强制刷新依赖* || "${opts[$j]}" == 构建前执行\ flutter\ clean* ]] && TUI_MULTI_SELECTED[$j]="0"
        ;;
    esac
  done
}

TUI_INPUT_VALUE=""
tui_prompt_input() {
  local label="$1"
  local default_val="${2:-}"
  tui_show_cursor
  if [[ -n "$default_val" ]]; then
    printf "${C_CYAN}  ▸ %s${C_RESET} ${C_DIM}[默认: %s]${C_RESET}: " "$label" "$default_val" >> "$TUI_OUT"
  else
    printf "${C_CYAN}  ▸ %s${C_RESET} ${C_DIM}[直接回车留空]${C_RESET}: " "$label" >> "$TUI_OUT"
  fi
  local line=""
  tui_open_fds
  IFS= read -r line <&3 || true
  # 剥离误按方向键/ESC 产生的控制序列与首尾空白
  line="$(printf '%s' "$line" | LC_ALL=C sed $'s/\x1b\\[[0-9;]*[A-Za-z~]//g; s/\x1b//g; s/^[[:space:]]*//; s/[[:space:]]*$//')"
  if [[ -z "$line" ]]; then
    TUI_INPUT_VALUE="$default_val"
  else
    case "$line" in
      "~/"*) line="${HOME}/${line#\~/}" ;;
      "~")   line="$HOME" ;;
    esac
    TUI_INPUT_VALUE="$line"
  fi
}

select_usb_device_interactive() {
  local devices_raw
  devices_raw="$(list_usb_ios_devices 2>/dev/null || true)"
  if [[ -z "$devices_raw" ]]; then
    return 0
  fi

  local udids=()
  local dev_ids=()
  local labels=("自动选用首个已连接的 USB 设备")
  local line u d
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    u="${line%%$'\t'*}"
    d="${line#*$'\t'}"
    udids+=("$u")
    dev_ids+=("$d")
    labels+=("真机 UDID: ${u} (DeviceID: ${d})")
  done <<< "$devices_raw"

  if [[ ${#udids[@]} -le 1 ]]; then
    DEVICE_ID=""
    return 0
  fi

  if tui_select "检测到多台 USB iOS 设备，请选择安装目标" 0 true "${labels[@]}"; then
    if [[ $TUI_RESULT -eq 0 ]]; then
      DEVICE_ID=""
    else
      DEVICE_ID="${udids[$((TUI_RESULT - 1))]}"
    fi
    return 0
  else
    return 2
  fi
}

prompt_advanced_settings() {
  local need_ios="$1"
  printf "\n${C_CYAN}  ── 高级路径与重签参数设置（直接回车保持默认）──${C_RESET}\n" >> "$TUI_OUT"
  tui_prompt_input "产物输出目录" "$OUTPUT_DIR"
  OUTPUT_DIR="$TUI_INPUT_VALUE"

  if [[ "$need_ios" == true ]]; then
    if [[ "$SIGN_MODE" == "signed" || "$SIGN_MODE" == "app-store" ]]; then
      tui_prompt_input "iOS ExportOptions.plist 路径" "${EXPORT_OPTIONS:-$ROOT_DIR/ios/exportOptions.plist}"
      EXPORT_OPTIONS="$TUI_INPUT_VALUE"
    fi
    if [[ "$TROLLSTORE_MODE" != true && "$INSTALL_MODE" != "never" ]]; then
      tui_prompt_input "自定义重签 Bundle ID" "$CUSTOM_BUNDLE_ID"
      CUSTOM_BUNDLE_ID="$TUI_INPUT_VALUE"
      tui_prompt_input "自定义应用显示名称" "$CUSTOM_APP_NAME"
      CUSTOM_APP_NAME="$TUI_INPUT_VALUE"
      tui_prompt_input "自定义 Provision 描述文件路径" "$PROVISION_PATH"
      PROVISION_PATH="$TUI_INPUT_VALUE"
      tui_prompt_input "指定 plumesign 可执行文件路径" "$PLUMESIGN_BIN"
      PLUMESIGN_BIN="$TUI_INPUT_VALUE"
    fi
  fi
  printf "\n" >> "$TUI_OUT"
}

run_install_only_wizard() {
  local step=1
  local ipa_candidates=()
  local ipa_labels=()
  local f

  for f in "$OUTPUT_DIR"/*.ipa "$ROOT_DIR"/*.ipa; do
    [[ -f "$f" ]] || continue
    ipa_candidates+=("$f")
    ipa_labels+=("$(basename "$f") (${f#$ROOT_DIR/})")
  done
  ipa_labels+=("手动输入其他 .ipa 文件路径...")

  local sel_ipa_idx=0
  local sel_mode_idx=0
  local sel_custom_idx=0

  while true; do
    case $step in
      1)
        if tui_select "选择待安装的 iOS .ipa 安装包" "$sel_ipa_idx" true "${ipa_labels[@]}"; then
          sel_ipa_idx=$TUI_RESULT
          if [[ $sel_ipa_idx -lt ${#ipa_candidates[@]} ]]; then
            IOS_IPA_OVERRIDE="${ipa_candidates[$sel_ipa_idx]}"
          else
            tui_prompt_input "请输入待安装的 .ipa 完整路径" "${IOS_IPA_OVERRIDE:-$OUTPUT_DIR/Hiddify-iOS-unsigned.ipa}"
            IOS_IPA_OVERRIDE="$TUI_INPUT_VALUE"
          fi
          step=2
        else
          return 2
        fi
        ;;
      2)
        TUI_NOTE="免费个人 Apple ID 无 NetworkExtension/VPN 权限会导致代理不可用！无 \$99 付费证书必须借助 TrollStore"
        if tui_select "选择真机安装方式" "$sel_mode_idx" true \
          "TrollStore / 巨魔模式推送安装 (推荐 · 免费账号必选，保留完整 VPN 代理权限)" \
          "付费开发者 Apple ID 重签安装 (plumesign · 需 \$99/年账号，免费账号将自动转巨魔)"; then
          sel_mode_idx=$TUI_RESULT
          if [[ $sel_mode_idx -eq 0 ]]; then
            TROLLSTORE_MODE=true
            SIGN_MODE="unsigned"
            step=4
          else
            TROLLSTORE_MODE=false
            step=3
          fi
        else
          step=1
        fi
        ;;
      3)
        if tui_select "重签安装参数设置" "$sel_custom_idx" true \
          "使用默认 Bundle ID 与自动描述文件安装 (推荐)" \
          "自定义 Bundle ID / 应用显示名 / 描述文件路径"; then
          sel_custom_idx=$TUI_RESULT
          if [[ $sel_custom_idx -eq 1 ]]; then
            tui_prompt_input "自定义重签 Bundle ID" "$CUSTOM_BUNDLE_ID"
            CUSTOM_BUNDLE_ID="$TUI_INPUT_VALUE"
            tui_prompt_input "自定义应用显示名称" "$CUSTOM_APP_NAME"
            CUSTOM_APP_NAME="$TUI_INPUT_VALUE"
            tui_prompt_input "自定义 Provision 描述文件路径" "$PROVISION_PATH"
            PROVISION_PATH="$TUI_INPUT_VALUE"
          fi
          step=4
        else
          step=2
        fi
        ;;
      4)
        if select_usb_device_interactive; then
          return 0
        else
          if [[ "$TROLLSTORE_MODE" == true ]]; then
            step=2
          else
            step=3
          fi
        fi
        ;;
    esac
  done
}

