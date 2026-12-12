#!/usr/bin/env bash
# Sourced by root ./build.sh — do not execute standalone.

# ==============================================================================
# 源码远程更新自动检测与安全同步 (hiddify-app / hiddify-core / hiddify-sing-box)
# ==============================================================================
git_https_cmd() {
  local repo_dir="$1"
  shift
  GIT_TERMINAL_PROMPT=0 git -C "$repo_dir" \
    -c http.lowSpeedLimit=1 \
    -c http.lowSpeedTime=8 \
    -c url."https://github.com/".insteadOf="git@github.com:" \
    -c url."https://github.com/".insteadOf="ssh://git@github.com/" \
    "$@"
}

# 解析指定仓库当前应跟踪的远程分支名（优先上游分支，其次传入默认分支，最后探测远程 HEAD）
resolve_repo_remote_branch() {
  local repo_dir="$1"
  local fallback_branch="${2:-}"
  local upstream=""

  upstream="$(git -C "$repo_dir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
  if [[ "$upstream" == origin/* ]]; then
    printf '%s' "${upstream#origin/}"
    return 0
  fi

  local cur_branch=""
  cur_branch="$(git -C "$repo_dir" symbolic-ref --short HEAD 2>/dev/null || true)"
  if [[ -n "$cur_branch" ]]; then
    if git_https_cmd "$repo_dir" ls-remote --exit-code --heads origin "refs/heads/$cur_branch" >/dev/null 2>&1; then
      printf '%s' "$cur_branch"
      return 0
    fi
  fi

  if [[ -n "$fallback_branch" ]]; then
    printf '%s' "$fallback_branch"
    return 0
  fi

  local symref=""
  symref="$(git_https_cmd "$repo_dir" ls-remote --symref origin HEAD 2>/dev/null | awk '/^ref:/ {print $2; exit}' || true)"
  if [[ "$symref" == refs/heads/* ]]; then
    printf '%s' "${symref#refs/heads/}"
    return 0
  fi

  printf 'main'
}

# 检查仓库工作区自身是否有未提交改动（忽略子模块指针变动）
repo_has_local_edits() {
  local repo_dir="$1"
  local dirty=""
  dirty="$(git -C "$repo_dir" status --porcelain --ignore-submodules=all 2>/dev/null || true)"
  [[ -n "$dirty" ]]
}

# 查询父仓库记录的子模块指针 SHA（若非已知子模块则返回空）
submodule_recorded_sha() {
  local repo_dir="$1"
  if [[ "$repo_dir" == "$HIDDIFY_CORE_DIR" ]]; then
    git -C "$ROOT_DIR" ls-tree HEAD hiddify-core 2>/dev/null | awk '{print $3}' || true
  elif [[ ( -d "$HIDDIFY_CORE_DIR/.git" || -f "$HIDDIFY_CORE_DIR/.git" ) && "$(dirname "$repo_dir")" == "$HIDDIFY_CORE_DIR" ]]; then
    git -C "$HIDDIFY_CORE_DIR" ls-tree HEAD "$(basename "$repo_dir")" 2>/dev/null | awk '{print $3}' || true
  fi
}

# 轻量探测单个仓库是否有远程更新（严格按提交祖先关系判定，防止把本地超前/分叉提交误判为落后）。
# 输出格式: status|local_short|remote_short|branch|dirty|subject
# status: up_to_date | ahead | diverged | outdated | offline | missing
probe_repo_update() {
  local repo_dir="$1"
  local fallback_branch="${2:-}"

  if [[ ! -e "$repo_dir/.git" ]]; then
    printf 'missing|||||'
    return 0
  fi

  local local_sha local_short branch remote_sha remote_short dirty="0" subject=""
  local_sha="$(git -C "$repo_dir" rev-parse HEAD 2>/dev/null || true)"
  if [[ -z "$local_sha" ]]; then
    printf 'missing|||||'
    return 0
  fi
  local_short="${local_sha:0:7}"

  branch="$(resolve_repo_remote_branch "$repo_dir" "$fallback_branch")"
  remote_sha="$(git_https_cmd "$repo_dir" ls-remote --heads origin "refs/heads/$branch" 2>/dev/null | awk 'NR==1 {print $1}' || true)"
  if [[ -z "$remote_sha" ]]; then
    printf 'offline|%s||%s|0|' "$local_short" "$branch"
    return 0
  fi
  remote_short="${remote_sha:0:7}"

  if repo_has_local_edits "$repo_dir"; then
    dirty="1"
  fi

  if [[ "$local_sha" == "$remote_sha" ]]; then
    printf 'up_to_date|%s|%s|%s|%s|' "$local_short" "$remote_short" "$branch" "$dirty"
    return 0
  fi

  # 仅在 SHA 变化时轻量 fetch 该分支，以便判断祖先关系并读取提交摘要
  if ! git_https_cmd "$repo_dir" fetch --no-tags --no-recurse-submodules origin "$branch" >/dev/null 2>&1; then
    printf 'offline|%s|%s|%s|%s|' "$local_short" "$remote_short" "$branch" "$dirty"
    return 0
  fi

  # 若远程提交已是本地 HEAD 的祖先，说明本地包含未推送的新提交，不应提示远程更新或重置本地提交
  if git -C "$repo_dir" merge-base --is-ancestor "$remote_sha" "$local_sha" 2>/dev/null; then
    printf 'ahead|%s|%s|%s|%s|' "$local_short" "$remote_short" "$branch" "$dirty"
    return 0
  fi

  local cur_br="" recorded_sha=""
  cur_br="$(git -C "$repo_dir" symbolic-ref --short HEAD 2>/dev/null || true)"
  if [[ -z "$cur_br" ]]; then
    recorded_sha="$(submodule_recorded_sha "$repo_dir")"
  fi

  subject="$(git -C "$repo_dir" log -1 --format='%s' "$remote_sha" 2>/dev/null | tr '|' '/' || true)"
  if git -C "$repo_dir" merge-base --is-ancestor "$local_sha" "$remote_sha" 2>/dev/null \
    || [[ -n "$recorded_sha" && "$local_sha" == "$recorded_sha" ]]; then
    printf 'outdated|%s|%s|%s|%s|%s' "$local_short" "$remote_short" "$branch" "$dirty" "$subject"
  else
    printf 'diverged|%s|%s|%s|%s|%s' "$local_short" "$remote_short" "$branch" "$dirty" "$subject"
  fi
}

_build_scripts_hash() {
  (
    shasum -a 256 "$SCRIPT_DIR/build.sh" 2>/dev/null || true
    for f in "$SCRIPT_DIR"/scripts/build_lib/*.sh; do
      [[ -f "$f" ]] && shasum -a 256 "$f" 2>/dev/null || true
    done
  ) | shasum -a 256 | awk '{print $1}'
}

sync_main_app_repo() {
  local branch="$1"
  if repo_has_local_edits "$ROOT_DIR"; then
    log_warn "hiddify-app 本地有未提交改动，已跳过自动拉取以避免覆盖你的修改"
    return 1
  fi
  local before_script_hash after_script_hash
  before_script_hash="$(_build_scripts_hash)"

  log_info "正在同步 hiddify-app (origin/$branch)..."
  if git_https_cmd "$ROOT_DIR" fetch --no-tags origin "$branch" \
    && git -C "$ROOT_DIR" merge --ff-only "origin/$branch"; then
    local new_head
    new_head="$(git -C "$ROOT_DIR" rev-parse --short=7 HEAD 2>/dev/null || echo 'unknown')"
    log_ok "hiddify-app 已更新至 $new_head"
    after_script_hash="$(_build_scripts_hash)"
    if [[ -n "$before_script_hash" && "$before_script_hash" != "$after_script_hash" ]]; then
      log_info "检测到构建脚本 (build.sh / scripts/build_lib/*.sh) 已更新，正在自动重新加载..."
      tui_cleanup
      exec "$SCRIPT_DIR/build.sh"
    fi
    return 0
  else
    log_warn "hiddify-app 无法快进合并 (本地与远程存在分叉)，已保留当前本地代码"
    return 1
  fi
}

sync_submodule_repo() {
  local name="$1"
  local repo_dir="$2"
  local branch="$3"
  local update_nested="${4:-true}"

  if repo_has_local_edits "$repo_dir"; then
    log_warn "$name 本地有未提交改动，已跳过自动拉取以避免覆盖你的修改"
    return 1
  fi

  log_info "正在同步 $name (origin/$branch)..."
  if ! git_https_cmd "$repo_dir" fetch --no-tags --no-recurse-submodules origin "$branch"; then
    log_warn "$name 远程拉取失败，继续使用当前本地版本"
    return 1
  fi

  local cur_branch=""
  cur_branch="$(git -C "$repo_dir" symbolic-ref --short HEAD 2>/dev/null || true)"
  if [[ -n "$cur_branch" ]]; then
    # 存在本地分支时仅允许快进更新，防止抹除用户在子模块分支上的本地提交
    if ! git -C "$repo_dir" merge-base --is-ancestor HEAD "origin/$branch" 2>/dev/null; then
      log_warn "$name 本地分支 ($cur_branch) 含有未推送提交或与 origin/$branch 分叉，已保留本地提交"
      return 1
    fi
    git -C "$repo_dir" branch -u "origin/$branch" "$cur_branch" >/dev/null 2>&1 || true
    if ! git -C "$repo_dir" merge --ff-only "origin/$branch" >/dev/null 2>&1; then
      log_warn "$name 快进更新分支 $cur_branch 失败，继续使用当前本地版本"
      return 1
    fi
  else
    # 游离 HEAD 状态（子模块默认态）：仅当 HEAD 是 origin/$branch 的祖先或是父仓库记录的子模块指针时才快进切换
    local recorded_sha head_sha
    recorded_sha="$(submodule_recorded_sha "$repo_dir")"
    head_sha="$(git -C "$repo_dir" rev-parse HEAD 2>/dev/null || true)"
    if [[ -n "$head_sha" && "$head_sha" != "$recorded_sha" ]] \
      && ! git -C "$repo_dir" merge-base --is-ancestor "$head_sha" "origin/$branch" 2>/dev/null; then
      log_warn "$name 处于包含本地独立提交的游离 HEAD ($head_sha)，已跳过覆盖以保护本地提交"
      return 1
    fi
    if ! git -C "$repo_dir" checkout -B "$branch" "origin/$branch" >/dev/null 2>&1; then
      log_warn "$name 检出 origin/$branch 失败，继续使用当前本地版本"
      return 1
    fi
    git -C "$repo_dir" branch -u "origin/$branch" "$branch" >/dev/null 2>&1 || true
  fi

  if [[ "$update_nested" == true ]]; then
    git -C "$repo_dir" submodule sync --recursive >/dev/null 2>&1 || true
    git_https_cmd "$repo_dir" submodule update --init --recursive >/dev/null 2>&1 \
      || log_warn "$name 嵌套子模块同步部分失败，可稍后重试"
    prune_orphaned_submodule_dirs "$repo_dir"
  fi

  local new_head
  new_head="$(git -C "$repo_dir" rev-parse --short=7 HEAD 2>/dev/null || echo 'unknown')"
  log_ok "$name 已更新至 $new_head (origin/$branch)"
  return 0
}

# 清理切换提交/分支后已被移除但残留在工作区的干净旧子模块目录（避免误触发 dirty 保护）
prune_orphaned_submodule_dirs() {
  local repo_dir="$1"
  local line rel_path
  while IFS= read -r line; do
    [[ "$line" == "?? "* ]] || continue
    rel_path="${line#\?\? }"
    rel_path="${rel_path%/}"
    [[ -n "$rel_path" && -d "$repo_dir/$rel_path" && -f "$repo_dir/$rel_path/.git" ]] || continue
    if grep -q 'modules/' "$repo_dir/$rel_path/.git" 2>/dev/null; then
      if [[ -z "$(git -C "$repo_dir/$rel_path" status --porcelain 2>/dev/null || true)" ]]; then
        rm -rf "$repo_dir/$rel_path"
      fi
    fi
  done < <(git -C "$repo_dir" status --porcelain --ignore-submodules=all 2>/dev/null || true)
}

sync_singbox_if_outdated() {
  local singbox_dir="$1"
  local fallback_br="$SINGBOX_BRANCH"
  local sb_reprobe sb_st2 sb_l2 sb_r2 sb_br2 sb_d2 sb_m2
  sb_reprobe="$(probe_repo_update "$singbox_dir" "$fallback_br")"
  IFS='|' read -r sb_st2 sb_l2 sb_r2 sb_br2 sb_d2 sb_m2 <<< "$sb_reprobe"
  if [[ "$sb_st2" == "outdated" ]]; then
    sync_submodule_repo "hiddify-sing-box" "$singbox_dir" "$sb_br2" true || true
  fi
}

check_remote_updates_interactive() {
  if [[ "$SKIP_UPDATE_CHECK" == "1" || "$SKIP_UPDATE_CHECK" == "true" ]]; then
    return 0
  fi

  printf "${C_DIM}  正在检测远程源码更新 (hiddify-app / hiddify-core / hiddify-sing-box)...${C_RESET}" >> "$TUI_OUT"

  local core_branch singbox_dir singbox_fallback
  core_branch="$(git config -f "$ROOT_DIR/.gitmodules" submodule.hiddify-core.branch 2>/dev/null || echo 'main')"
  singbox_dir="$HIDDIFY_CORE_DIR/hiddify-sing-box"
  singbox_fallback="$SINGBOX_BRANCH"

  local app_probe core_probe singbox_probe
  app_probe="$(probe_repo_update "$ROOT_DIR" "main")"
  core_probe="$(probe_repo_update "$HIDDIFY_CORE_DIR" "$core_branch")"
  singbox_probe="$(probe_repo_update "$singbox_dir" "$singbox_fallback")"

  # 清除检测提示行
  printf "\r\033[2K" >> "$TUI_OUT"

  local app_st app_l app_r app_br app_dirty app_msg
  local core_st core_l core_r core_br core_dirty core_msg
  local sb_st sb_l sb_r sb_br sb_dirty sb_msg

  IFS='|' read -r app_st app_l app_r app_br app_dirty app_msg <<< "$app_probe"
  IFS='|' read -r core_st core_l core_r core_br core_dirty core_msg <<< "$core_probe"
  IFS='|' read -r sb_st sb_l sb_r sb_br sb_dirty sb_msg <<< "$singbox_probe"

  local outdated_count=0
  local core_outdated=false
  local app_outdated=false
  local sb_outdated=false

  if [[ "$app_st" == "outdated" ]]; then
    outdated_count=$((outdated_count + 1))
    app_outdated=true
  fi
  if [[ "$core_st" == "outdated" ]]; then
    outdated_count=$((outdated_count + 1))
    core_outdated=true
  fi
  if [[ "$sb_st" == "outdated" ]]; then
    outdated_count=$((outdated_count + 1))
    sb_outdated=true
  fi

  if [[ "$app_st" == "diverged" ]]; then
    printf "  ${C_YELLOW}[WARN]${C_RESET} hiddify-app 本地 (%s) 与远程 (%s) 已分叉，自动保留本地提交\n" "$app_l" "$app_r" >> "$TUI_OUT"
  fi
  if [[ "$core_st" == "diverged" ]]; then
    printf "  ${C_YELLOW}[WARN]${C_RESET} hiddify-core 本地 (%s) 与远程 (%s) 已分叉，自动保留本地提交\n" "$core_l" "$core_r" >> "$TUI_OUT"
  fi
  if [[ "$sb_st" == "diverged" ]]; then
    printf "  ${C_YELLOW}[WARN]${C_RESET} hiddify-sing-box 本地 (%s) 与远程 (%s) 已分叉，自动保留本地提交\n" "$sb_l" "$sb_r" >> "$TUI_OUT"
  fi

  if [[ $outdated_count -eq 0 ]]; then
    if [[ "$app_st" == "offline" && "$core_st" == "offline" ]]; then
      printf "  ${C_YELLOW}[WARN]${C_RESET} 远程更新检测跳过（网络不可用或超时），将使用当前本地源码\n\n" >> "$TUI_OUT"
    else
      printf "  ${C_GREEN}[OK]${C_RESET}   源码无需拉取 (app=%s | core=%s | sing-box=%s)\n\n" \
        "${app_l:-n/a}" "${core_l:-n/a}" "${sb_l:-n/a}" >> "$TUI_OUT"
    fi
    return 0
  fi

  printf "  ${C_YELLOW}┌─ 检测到远程源码有更新 ───────────────────────────────────${C_RESET}\n" >> "$TUI_OUT"
  if [[ "$app_outdated" == true ]]; then
    local app_warn=""
    [[ "$app_dirty" == "1" ]] && app_warn=" ${C_YELLOW}[本地有未提交改动]${C_RESET}"
    printf "  ${C_YELLOW}│${C_RESET} ${C_BOLD}hiddify-app${C_RESET} (%s): %s → ${C_GREEN}%s${C_RESET}%b\n" "$app_br" "$app_l" "$app_r" "$app_warn" >> "$TUI_OUT"
    [[ -n "$app_msg" ]] && printf "  ${C_YELLOW}│${C_RESET}   ${C_DIM}%s${C_RESET}\n" "$app_msg" >> "$TUI_OUT"
  fi
  if [[ "$core_outdated" == true ]]; then
    local core_warn=""
    [[ "$core_dirty" == "1" ]] && core_warn=" ${C_YELLOW}[本地有未提交改动]${C_RESET}"
    printf "  ${C_YELLOW}│${C_RESET} ${C_BOLD}hiddify-core${C_RESET} (%s): %s → ${C_GREEN}%s${C_RESET}%b\n" "$core_br" "$core_l" "$core_r" "$core_warn" >> "$TUI_OUT"
    [[ -n "$core_msg" ]] && printf "  ${C_YELLOW}│${C_RESET}   ${C_DIM}%s${C_RESET}\n" "$core_msg" >> "$TUI_OUT"
  fi
  if [[ "$sb_outdated" == true ]]; then
    local sb_warn=""
    [[ "$sb_dirty" == "1" ]] && sb_warn=" ${C_YELLOW}[本地有未提交改动]${C_RESET}"
    printf "  ${C_YELLOW}│${C_RESET} ${C_BOLD}hiddify-sing-box${C_RESET} (%s): %s → ${C_GREEN}%s${C_RESET}%b\n" "$sb_br" "$sb_l" "$sb_r" "$sb_warn" >> "$TUI_OUT"
    [[ -n "$sb_msg" ]] && printf "  ${C_YELLOW}│${C_RESET}   ${C_DIM}%s${C_RESET}\n" "$sb_msg" >> "$TUI_OUT"
  fi
  printf "  ${C_YELLOW}└──────────────────────────────────────────────────────────${C_RESET}\n\n" >> "$TUI_OUT"

  local update_choices=()
  if [[ "$app_outdated" == true && ( "$core_outdated" == true || "$sb_outdated" == true ) ]]; then
    update_choices=(
      "同步全部远程更新并继续构建（推荐 · 本地未提交改动受保护）"
      "仅同步核心子模块 (hiddify-core / hiddify-sing-box)，保留主仓库不动"
      "暂不更新，直接使用当前本地源码构建"
    )
  else
    update_choices=(
      "立即拉取上述最新源码并继续构建（推荐 · 自动触发增量重编）"
      "暂不更新，直接使用当前本地源码构建"
    )
  fi

  tui_select "发现远程更新，是否同步到最新源码？" 0 false "${update_choices[@]}"
  local pick=$TUI_RESULT

  if [[ "$app_outdated" == true && ( "$core_outdated" == true || "$sb_outdated" == true ) ]]; then
    case $pick in
      0)
        sync_main_app_repo "$app_br" || true
        if [[ "$core_outdated" == true ]]; then
          sync_submodule_repo "hiddify-core" "$HIDDIFY_CORE_DIR" "$core_br" true || true
        fi
        if [[ "$sb_outdated" == true || "$core_outdated" == true ]]; then
          sync_singbox_if_outdated "$singbox_dir"
        fi
        printf "\n" >> "$TUI_OUT"
        ;;
      1)
        if [[ "$core_outdated" == true ]]; then
          sync_submodule_repo "hiddify-core" "$HIDDIFY_CORE_DIR" "$core_br" true || true
        fi
        if [[ "$sb_outdated" == true || "$core_outdated" == true ]]; then
          sync_singbox_if_outdated "$singbox_dir"
        fi
        printf "\n" >> "$TUI_OUT"
        ;;
      *)
        printf "  ${C_DIM}已跳过远程更新，继续使用当前本地源码。${C_RESET}\n\n" >> "$TUI_OUT"
        ;;
    esac
  else
    if [[ $pick -eq 0 ]]; then
      if [[ "$app_outdated" == true ]]; then
        sync_main_app_repo "$app_br" || true
      fi
      if [[ "$core_outdated" == true ]]; then
        sync_submodule_repo "hiddify-core" "$HIDDIFY_CORE_DIR" "$core_br" true || true
      fi
      if [[ "$sb_outdated" == true || "$core_outdated" == true ]]; then
        sync_singbox_if_outdated "$singbox_dir"
      fi
      printf "\n" >> "$TUI_OUT"
    else
      printf "  ${C_DIM}已跳过远程更新，继续使用当前本地源码。${C_RESET}\n\n" >> "$TUI_OUT"
    fi
  fi
}

run_interactive_wizard() {
  if [[ ! -r "$TUI_IN" || ! -w "$TUI_OUT" ]]; then
    die "当前非交互式终端环境，请在终端中直接运行 ./build.sh 并使用方向键选择"
  fi
  tui_open_fds

  cd "$ROOT_DIR"
  local ver_preview commit_preview
  ver_preview="$(grep '^version:' pubspec.yaml 2>/dev/null | head -n 1 | sed -E 's/^version:[[:space:]]*//' | tr -d "\"'" || echo 'unknown')"
  commit_preview="$(git rev-parse --short=7 HEAD 2>/dev/null || echo 'unknown')"

  printf "\n${C_CYAN}╔══════════════════════════════════════════════════════════╗${C_RESET}\n" >> "$TUI_OUT"
  printf "${C_CYAN}║${C_RESET}  ${C_BOLD}Hiddify 一键构建控制台 (Flutter + Pure Rust Core + FFI)${C_RESET} ${C_CYAN}║${C_RESET}\n" >> "$TUI_OUT"
  printf "${C_CYAN}║${C_RESET}  ${C_DIM}版本: %-18s Commit: %-21s${C_RESET} ${C_CYAN}║${C_RESET}\n" "$ver_preview" "$commit_preview" >> "$TUI_OUT"
  printf "${C_CYAN}╚══════════════════════════════════════════════════════════╝${C_RESET}\n\n" >> "$TUI_OUT"

  check_remote_updates_interactive

  local step=1
  local sel_task=0
  local sel_check_plat=0
  local sel_channel=0
  local sel_arch=0
  local sel_sign=0
  local sel_install=0
  local multi_state=""

  while true; do
    case $step in
      1)
        # 重置任务相关标志（默认勾选强制重编 Rust、hiddify-core、刷新依赖与代码生成及 flutter clean）
        INSTALL_ONLY=false
        CHECK_ONLY=false
        TROLLSTORE_MODE=false
        BUILD_DMG=false
        SKIP_CODEGEN=false
        SKIP_RUST=false
        FORCE_LIBS=true
        FORCE_RUST=true
        FORCE_DEPS=true
        DO_CLEAN=true
        multi_state=""
        BUILT_IOS_IPA=""
        BUILT_ARTIFACTS=()

        tui_select "选择要执行的任务" "$sel_task" false \
          "全平台一键构建 (macOS .app + iOS .ipa)" \
          "仅构建 iOS 客户端 (.ipa 打包 / 真机安装)" \
          "仅构建 macOS 客户端 (.app / 可选 .dmg)" \
          "仅安装已有 iOS .ipa 到 USB 真机 (跳过编译)" \
          "仅检测并自动修复构建环境 (Xcode / Flutter / Pods / Rust)"
        sel_task=$TUI_RESULT

        case $sel_task in
          0) PLATFORM="all"; step=2 ;;
          1) PLATFORM="ios"; step=2 ;;
          2) PLATFORM="macos"; step=2 ;;
          3)
            PLATFORM="ios"
            INSTALL_ONLY=true
            INSTALL_MODE="always"
            if run_install_only_wizard; then
              step=6
            else
              step=1
            fi
            ;;
          4)
            CHECK_ONLY=true
            step=10
            ;;
        esac
        ;;

      10)
        if tui_select "选择要检测修复的目标平台环境" "$sel_check_plat" true \
          "全平台环境 (macOS + iOS + Rust 全架构)" \
          "仅 iOS 构建环境 (iOS SDK + Pods + Rust iOS)" \
          "仅 macOS 构建环境 (macOS SDK + Pods + Rust Universal2)"; then
          sel_check_plat=$TUI_RESULT
          case $sel_check_plat in
            0) PLATFORM="all" ;;
            1) PLATFORM="ios" ;;
            2) PLATFORM="macos" ;;
          esac
          step=6
        else
          step=1
        fi
        ;;

      2)
        TUI_NOTE="两渠道共用当前本地 Core 与 Rust 原生加速模块，仅区分 Flutter 生产/调试入口"
        if tui_select "选择构建渠道 (日常使用请直接回车选 prod)" "$sel_channel" true \
          "正式渠道 prod [lib/main_prod.dart] — 生产环境配置 + 关闭调试开销 (推荐)" \
          "开发渠道 dev  [lib/main.dart]      — 开发测试配置 + 启用完整调试诊断日志"; then
          sel_channel=$TUI_RESULT
          if [[ $sel_channel -eq 0 ]]; then
            CHANNEL="prod"
          else
            CHANNEL="dev"
          fi
          step=25
        else
          step=1
        fi
        ;;

      25)
        if [[ "$PLATFORM" == "ios" ]]; then
          [[ $sel_arch -le 1 ]] || sel_arch=0
          TUI_NOTE="纯 Rust 核心 (HiddifyCore) 与 Rust 模块均按此处选择决定是否跳过模拟器切片"
          if tui_select "选择 iOS 原生模块构建架构" "$sel_arch" true \
            "arm64 真机单架构 — 跳过模拟器编译，提速一倍 (真机使用推荐)" \
            "arm64 + 模拟器全架构 — 同时包含 Xcode 模拟器切片"; then
            sel_arch=$TUI_RESULT
            if [[ $sel_arch -eq 0 ]]; then
              IOS_RUST_ARCH="arm64"
            else
              IOS_RUST_ARCH="all"
            fi
            step=3
          else
            step=2
          fi
        else
          [[ $sel_arch -le 2 ]] || sel_arch=0
          TUI_NOTE="单架构将自动单架构编译纯 Rust 内核与 App 二进制，全部协议与逻辑 100% 不变"
          if tui_select "选择目标架构 (单架构可使编译速度翻倍且体积减半)" "$sel_arch" true \
            "arm64 单架构 — Apple Silicon (M1-M4) / iOS 真机单架构 (体积减半 · 推荐)" \
            "universal 双架构 — macOS 通用包 (arm64+x86_64) / iOS 含模拟器" \
            "x86_64 单架构 — 仅 Intel Mac (iOS 仍为 arm64 真机)"; then
            sel_arch=$TUI_RESULT
            case $sel_arch in
              0) MACOS_ARCH="arm64"; IOS_RUST_ARCH="arm64" ;;
              1) MACOS_ARCH="universal"; IOS_RUST_ARCH="all" ;;
              2) MACOS_ARCH="x86_64"; IOS_RUST_ARCH="arm64" ;;
            esac
            step=3
          else
            step=2
          fi
        fi
        ;;

      3)
        TROLLSTORE_MODE=false
        if [[ "$PLATFORM" == "ios" ]]; then
          [[ $sel_sign -le 4 ]] || sel_sign=0
          TUI_NOTE="免费个人 Apple ID 签名无 VPN 扩展权限，代理软件无法工作！无付费证书真机使用必选 TrollStore"
          if tui_select "选择 iOS 签名与打包方式" "$sel_sign" true \
            "TrollStore / 巨魔模式 (推荐 · 无签名编译 + ldid 伪签完整 VPN/AppGroup 权限)" \
            "自动检测签名 (有付费证书导出签名包，否则生成无签名 IPA)" \
            "无签名 / Ad-hoc 打包 (供 \$99 付费开发者账号后续重签)" \
            "正式付费证书签名导出 (使用 ios/exportOptions.plist)" \
            "App Store 归档导出模式"; then
            sel_sign=$TUI_RESULT
            case $sel_sign in
              0) SIGN_MODE="unsigned"; TROLLSTORE_MODE=true ;;
              1) SIGN_MODE="auto" ;;
              2) SIGN_MODE="unsigned" ;;
              3) SIGN_MODE="signed" ;;
              4) SIGN_MODE="app-store" ;;
            esac
            step=4
          else
            step=25
          fi
        elif [[ "$PLATFORM" == "macos" ]]; then
          [[ $sel_sign -le 3 ]] || sel_sign=0
          if tui_select "选择 macOS 签名方式" "$sel_sign" true \
            "自动检测签名 (有 Developer ID 证书则签名，否则 Ad-hoc 无签名)" \
            "无签名 / Ad-hoc 构建 (本机直接运行)" \
            "Developer ID 证书签名构建" \
            "Mac App Store 签名构建"; then
            sel_sign=$TUI_RESULT
            case $sel_sign in
              0) SIGN_MODE="auto" ;;
              1) SIGN_MODE="unsigned" ;;
              2) SIGN_MODE="developer-id" ;;
              3) SIGN_MODE="app-store" ;;
            esac
            INSTALL_MODE="never"
            step=5
          else
            step=25
          fi
        else
          [[ $sel_sign -le 4 ]] || sel_sign=0
          TUI_NOTE="iOS 免费个人 Apple ID 无 VPN 扩展权限会导致代理不可用！无付费证书真机使用必选 TrollStore"
          if tui_select "选择双端签名与打包方式" "$sel_sign" true \
            "iOS 启用 TrollStore 巨魔伪签 (完整 VPN 权限) + macOS 自动检测签名 (推荐)" \
            "自动检测双端付费证书签名环境" \
            "双端无签名 / Ad-hoc 构建 (macOS Ad-hoc + iOS 无签名 IPA)" \
            "双端正式付费证书签名 (Developer ID + exportOptions.plist)" \
            "双端 App Store 签名模式"; then
            sel_sign=$TUI_RESULT
            case $sel_sign in
              0) SIGN_MODE="auto"; TROLLSTORE_MODE=true ;;
              1) SIGN_MODE="auto" ;;
              2) SIGN_MODE="unsigned" ;;
              3) SIGN_MODE="signed" ;;
              4) SIGN_MODE="app-store" ;;
            esac
            step=4
          else
            step=25
          fi
        fi
        ;;

      4)
        if [[ "$TROLLSTORE_MODE" == true ]]; then
          [[ $sel_install -le 1 ]] || sel_install=0
          if tui_select "选择巨魔真机安装策略" "$sel_install" true \
            "编译完成后自动通过 USB 推送并安装到巨魔真机" \
            "仅编译打包巨魔 .ipa 文件，暂不推送真机"; then
            sel_install=$TUI_RESULT
            if [[ $sel_install -eq 0 ]]; then
              INSTALL_MODE="always"
              select_usb_device_interactive || continue
            else
              INSTALL_MODE="never"
            fi
            step=5
          else
            step=3
          fi
        else
          [[ $sel_install -le 3 ]] || sel_install=0
          TUI_NOTE="免费个人 Apple ID 签名无 VPN 代理权限！无 \$99 付费账号请选 TrollStore 推送（免费账号重签也会自动转巨魔）"
          if tui_select "选择 iOS 编译后真机安装策略" "$sel_install" true \
            "编译后改用 TrollStore / 巨魔模式推送安装到真机 (补齐完整 VPN 权限 · 推荐)" \
            "仅编译生成 .ipa 文件，跳过真机安装" \
            "使用付费开发者 Apple ID 重签安装 (plumesign · 需 \$99/年账号)" \
            "自动检测 (连有真机时尝试重签，若为免费账号自动转 TrollStore 推送)"; then
            sel_install=$TUI_RESULT
            case $sel_install in
              0)
                TROLLSTORE_MODE=true
                INSTALL_MODE="always"
                select_usb_device_interactive || continue
                ;;
              1) INSTALL_MODE="never" ;;
              2)
                INSTALL_MODE="always"
                select_usb_device_interactive || continue
                ;;
              3) INSTALL_MODE="auto" ;;
            esac
            step=5
          else
            step=3
          fi
        fi
        ;;

      5)
        local multi_opts=()
        local has_dmg_opt=false
        if [[ "$PLATFORM" == "all" || "$PLATFORM" == "macos" ]]; then
          has_dmg_opt=true
          multi_opts+=("额外生成 macOS .dmg 安装镜像")
        fi
        multi_opts+=(
          "强制重编 Rust 原生模块 (libhiddify_rust / XCFramework)"
          "强制重编 hiddify-core 子模块核心库"
          "强制刷新依赖与代码生成 (precache / pub get / build_runner / pod)"
          "跳过 Dart 代码生成 (已有生成文件时跳过 build_runner)"
          "跳过 Rust 重新编译 (已有原生库产物时直接复用)"
          "构建前执行 flutter clean 全量清理缓存"
          "自定义高级设置 (输出目录 / 重签 Bundle ID / 名称 / 描述文件)"
        )

        if [[ -z "$multi_state" ]]; then
          if [[ "$has_dmg_opt" == true ]]; then
            multi_state="0 1 1 1 0 0 1 0"
          else
            multi_state="1 1 1 0 0 1 0"
          fi
        fi

        if tui_multiselect "构建附加开关 (默认已勾选强制重编 Rust / hiddify-core / 刷新依赖与代码生成 / flutter clean，按空格可切换)" "$multi_state" "${multi_opts[@]}"; then
          multi_state="${TUI_MULTI_SELECTED[*]}"
          local offset=0
          if [[ "$has_dmg_opt" == true ]]; then
            [[ "${TUI_MULTI_SELECTED[0]}" == "1" ]] && BUILD_DMG=true || BUILD_DMG=false
            offset=1
          fi
          [[ "${TUI_MULTI_SELECTED[$((offset + 0))]}" == "1" ]] && FORCE_RUST=true || FORCE_RUST=false
          [[ "${TUI_MULTI_SELECTED[$((offset + 1))]}" == "1" ]] && FORCE_LIBS=true || FORCE_LIBS=false
          [[ "${TUI_MULTI_SELECTED[$((offset + 2))]}" == "1" ]] && FORCE_DEPS=true || FORCE_DEPS=false
          [[ "${TUI_MULTI_SELECTED[$((offset + 3))]}" == "1" ]] && SKIP_CODEGEN=true || SKIP_CODEGEN=false
          [[ "${TUI_MULTI_SELECTED[$((offset + 4))]}" == "1" ]] && SKIP_RUST=true || SKIP_RUST=false
          [[ "${TUI_MULTI_SELECTED[$((offset + 5))]}" == "1" ]] && DO_CLEAN=true || DO_CLEAN=false
          local want_adv="${TUI_MULTI_SELECTED[$((offset + 6))]}"

          if [[ "$FORCE_RUST" == true && "$SKIP_RUST" == true ]]; then
            SKIP_RUST=false
          fi
          if [[ ( "$FORCE_DEPS" == true || "$DO_CLEAN" == true ) && "$SKIP_CODEGEN" == true ]]; then
            SKIP_CODEGEN=false
          fi
          if [[ "$want_adv" == "1" ]]; then
            local has_ios=false
            [[ "$PLATFORM" == "all" || "$PLATFORM" == "ios" ]] && has_ios=true
            prompt_advanced_settings "$has_ios"
          fi
          step=6
        else
          if [[ "$PLATFORM" == "macos" ]]; then
            step=3
          else
            step=4
          fi
        fi
        ;;

      6)
        local confirm_extra_lines=5
        printf "\n${C_CYAN}  ┌─ 待执行配置确认 ─────────────────────────────────────────${C_RESET}\n" >> "$TUI_OUT"
        if [[ "$CHECK_ONLY" == true ]]; then
          confirm_extra_lines=4
          printf "${C_CYAN}  │${C_RESET} 模式: 仅检测并自动修复构建环境 (目标: %s)\n" "$PLATFORM" >> "$TUI_OUT"
        elif [[ "$INSTALL_ONLY" == true ]]; then
          printf "${C_CYAN}  │${C_RESET} 模式: 仅签名/推送已有 IPA (%s)\n" "${IOS_IPA_OVERRIDE:-自动查找}" >> "$TUI_OUT"
          printf "${C_CYAN}  │${C_RESET} 方式: %s\n" "$([[ "$TROLLSTORE_MODE" == true ]] && echo 'TrollStore 巨魔推送' || echo 'plumesign 重签安装')" >> "$TUI_OUT"
        else
          confirm_extra_lines=6
          local arch_desc=""
          if [[ "$PLATFORM" == "macos" ]]; then
            arch_desc="macOS=${MACOS_ARCH}"
          elif [[ "$PLATFORM" == "ios" ]]; then
            arch_desc="iOS-Rust=${IOS_RUST_ARCH}"
          else
            arch_desc="macOS=${MACOS_ARCH} | iOS-Rust=${IOS_RUST_ARCH}"
          fi
          printf "${C_CYAN}  │${C_RESET} 平台: %-10s 渠道: %-8s 签名: %s%s\n" \
            "$PLATFORM" "$CHANNEL" "$SIGN_MODE" "$([[ "$TROLLSTORE_MODE" == true ]] && echo ' (iOS TrollStore)' || echo '')" >> "$TUI_OUT"
          printf "${C_CYAN}  │${C_RESET} 架构: %s\n" "$arch_desc" >> "$TUI_OUT"
          printf "${C_CYAN}  │${C_RESET} 输出: %s\n" "$OUTPUT_DIR" >> "$TUI_OUT"
        fi
        printf "${C_CYAN}  └──────────────────────────────────────────────────────────${C_RESET}\n\n" >> "$TUI_OUT"

        if tui_select "确认执行上述任务？" 0 true \
          "立即开始执行" \
          "返回从头重新选择" \
          "取消并退出"; then
          case $TUI_RESULT in
            0)
              tui_close_fds
              START_TS="$(date +%s)"
              return 0
              ;;
            1)
              printf "\n" >> "$TUI_OUT"
              step=1
              ;;
            2)
              log_warn "已取消操作并退出"
              exit 0
              ;;
          esac
        else
          # tui_select 已擦除自身与上一行空行，这里继续擦除确认框与上一级摘要行
          printf '\033[%dA\r\033[J' "$((confirm_extra_lines + 1))" >> "$TUI_OUT"
          if [[ "$CHECK_ONLY" == true ]]; then
            step=10
          elif [[ "$INSTALL_ONLY" == true ]]; then
            step=1
          else
            step=5
          fi
        fi
        ;;
    esac
  done
}

# --- 工具函数 ---
version_ge() {
  # 比较版本号 $1 >= $2（纯 POSIX/awk，不依赖 sort -V）
  awk -v v1="$1" -v v2="$2" '
    BEGIN {
      n1 = split(v1, a, ".")
      n2 = split(v2, b, ".")
      n = (n1 > n2 ? n1 : n2)
      for (i = 1; i <= n; i++) {
        x = (i <= n1 ? a[i] + 0 : 0)
        y = (i <= n2 ? b[i] + 0 : 0)
        if (x > y) exit 0
        if (x < y) exit 1
      }
      exit 0
    }
  '
}

get_flutter_version_of_bin() {
  local bin="$1"
  [[ -x "$bin" ]] || return 1
  local sdk_root v=""
  sdk_root="$(cd "$(dirname "$bin")/.." && pwd)"

  # 1) 官方 SDK 内置 version 文件（极快且不触发联网）
  if [[ -f "$sdk_root/version" ]]; then
    v="$(tr -d '[:space:]' < "$sdk_root/version")"
    if [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
      printf '%s\n' "${BASH_REMATCH[0]}"
      return 0
    fi
  fi

  # 2) FVM / 新版 SDK 的 flutter.version.json（无需启动 flutter 工具）
  if [[ -f "$sdk_root/bin/cache/flutter.version.json" ]]; then
    v="$(sed -n 's/.*"frameworkVersion": *"\([0-9][0-9.]*\)".*/\1/p' "$sdk_root/bin/cache/flutter.version.json" | head -n 1)"
    if [[ -n "$v" ]]; then
      printf '%s\n' "$v"
      return 0
    fi
  fi

  # 3) 兜底：直接询问 flutter 工具（禁止版本检查，避免联网）
  "$bin" --no-version-check --version --suppress-analytics 2>/dev/null | awk 'NR==1 {print $2}' | sed -E 's/[^0-9.].*$//'
}

prepend_path() {
  local dir="$1"
  [[ -d "$dir" ]] || return 0
  case ":$PATH:" in
    *":$dir:"*) ;;
    *) export PATH="$dir:$PATH" ;;
  esac
}

promote_path_front() {
  # 强制将指定目录移至 PATH 最前端（例如确保 ~/.cargo/bin 或匹配的 Flutter SDK 优先于 Homebrew 同名命令）
  local dir="$1"
  [[ -d "$dir" ]] || return 0
  local cleaned=":${PATH}:"
  cleaned="${cleaned//:$dir:/:}"
  cleaned="${cleaned#:}"
  cleaned="${cleaned%:}"
  if [[ -n "$cleaned" ]]; then
    export PATH="$dir:$cleaned"
  else
    export PATH="$dir"
  fi
}

append_path() {
  local dir="$1"
  [[ -d "$dir" ]] || return 0
  case ":$PATH:" in
    *":$dir:"*) ;;
    *) export PATH="$PATH:$dir" ;;
  esac
}

# --- 幂等缓存辅助：内容哈希 + 戳记，环境未变化时跳过重复安装 ---
hash_files() {
  # 对给定文件的内容做稳定哈希（不存在的文件直接忽略）
  local f
  for f in "$@"; do
    if [[ -f "$f" ]]; then
      shasum -a 256 "$f"
    fi
  done | shasum -a 256 | awk '{print $1}'
}

stamp_write() {
  local stamp="$1" value="$2"
  mkdir -p "$(dirname "$stamp")"
  printf '%s' "$value" > "$stamp"
}

stamp_matches() {
  local stamp="$1" value="$2"
  [[ -f "$stamp" ]] || return 1
  [[ "$(cat "$stamp")" == "$value" ]]
}

