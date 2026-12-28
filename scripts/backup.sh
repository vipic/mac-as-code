#!/bin/bash
set -eu

if [ "$#" -gt 1 ] || [ "${MAC_AS_CODE_BACKUP_CONFIRMED:-0}" != 1 ]; then
    echo "请运行 sh mac.sh，从菜单选择备份。" >&2
    exit 1
fi
BACKUP_ROOT="${1:-$HOME/Desktop/backup/reset-kit}"
STAMP="$(date +%Y%m%d-%H%M%S)"
HOST_NAME="$(scutil --get ComputerName 2>/dev/null || hostname)"
SAFE_HOST_NAME="$(printf '%s' "$HOST_NAME" | tr -c '[:alnum:]_.-' '-')"
SNAPSHOT_DIR="$BACKUP_ROOT/$STAMP-$SAFE_HOST_NAME"
SUMMARY=""
KEYBOARD_MAESTRO_WAS_RUNNING=0
KEYBOARD_MAESTRO_QUIT_ATTEMPTED=0

record_summary() {
    status="$1"
    item="$2"
    detail="$3"
    SUMMARY+="$(printf '%s\t%s\t%s' "$status" "$item" "$detail")"$'\n'
}

copy_path() {
    label="$1"
    src="$2"
    rel_dest="$3"

    if [ ! -e "$src" ]; then
        echo "[warn] 跳过，不存在：$src"
        record_summary "SKIP" "$label" "不存在：$src"
        return 0
    fi

    dest="$SNAPSHOT_DIR/$rel_dest"
    mkdir -p "$(dirname "$dest")"
    if [ -d "$src" ]; then
        /usr/bin/rsync -a --exclude '.DS_Store' "$src/" "$dest/"
    else
        /usr/bin/ditto "$src" "$dest"
    fi
    echo "[ok] 已备份：$src"
    record_summary "DONE" "$label" "$rel_dest"
}

copy_ghostty_config() {
    label="$1"
    src="$2"
    rel_dest="$3"

    if [ ! -d "$src" ]; then
        echo "[warn] 跳过，不存在：$src"
        record_summary "SKIP" "$label" "不存在：$src"
        return 0
    fi

    # 只备份统一使用的 XDG 目录，包括目录内的主题和引用文件。
    # 只有 .bak / .DS_Store 时不创建空的快照目录。
    meaningful_path="$(
        find "$src" -mindepth 1 \( -type f -o -type l \) \
            ! -name '*.bak' \
            ! -name '.DS_Store' \
            -print -quit
    )"
    if [ -z "$meaningful_path" ]; then
        echo "[warn] 跳过，目录中只有备份文件或无有效配置：$src"
        record_summary "SKIP" "$label" "无有效配置（已排除 *.bak）"
        return 0
    fi

    dest="$SNAPSHOT_DIR/$rel_dest"
    mkdir -p "$dest"
    /usr/bin/rsync -a \
        --exclude '.DS_Store' \
        --exclude '*.bak' \
        "$src/" "$dest/"
    echo "[ok] 已备份：${src}（已排除 *.bak）"
    record_summary "DONE" "$label" "$rel_dest"
}

copy_ssh() {
    src="$HOME/.ssh"
    rel_dest="home/.ssh"
    dest="$SNAPSHOT_DIR/$rel_dest"

    if [ ! -e "$src" ]; then
        echo "[warn] 跳过，不存在：$src"
        record_summary "SKIP" "SSH 配置" "不存在：$src"
        return 0
    fi

    mkdir -p "$(dirname "$dest")"
    /usr/bin/rsync -a --exclude '.DS_Store' --exclude '/agent/' "$src/" "$dest/"
    echo "[ok] 已备份：${src}（已排除运行时 agent socket）"
    record_summary "DONE" "SSH 配置" "$rel_dest"
}

copy_rime() {
    src="$HOME/Library/Rime"
    rel_dest="library/Rime"
    dest="$SNAPSHOT_DIR/$rel_dest"

    if [ ! -d "$src" ]; then
        echo "[warn] 跳过，不存在：$src"
        record_summary "SKIP" "Rime 配置" "不存在：$src"
        return 0
    fi

    mkdir -p "$dest"
    /usr/bin/rsync -a \
        --exclude '.DS_Store' \
        --exclude '/build/' \
        --exclude '/plum/' \
        --exclude 'LOCK' \
        --exclude 'LOG' \
        --exclude 'LOG.old' \
        --exclude '*.log' \
        "$src/" "$dest/"
    echo "[ok] 已备份：${src}（已排除 build、plum 和运行时日志/锁文件）"
    record_summary "DONE" "Rime 配置" "$rel_dest"
}

export_defaults() {
    label="$1"
    domain="$2"
    rel_dest="$3"

    if ! defaults read "$domain" &>/dev/null; then
        echo "[warn] 跳过，未找到偏好域：$domain"
        record_summary "SKIP" "$label" "未找到偏好域：$domain"
        return 0
    fi

    mkdir -p "$(dirname "$SNAPSHOT_DIR/$rel_dest")"
    defaults export "$domain" "$SNAPSHOT_DIR/$rel_dest"
    echo "[ok] 已导出偏好：$domain"
    record_summary "DONE" "$label" "$rel_dest"
}

quit_keyboard_maestro() {
    if [ "${RESET_KIT_SKIP_QUIT_APPS:-}" = "1" ]; then
        echo "[info] 跳过退出 Keyboard Maestro（测试模式）"
        return 0
    fi

    KEYBOARD_MAESTRO_QUIT_ATTEMPTED=1
    if /usr/bin/pgrep -f "Keyboard Maestro Engine" &>/dev/null; then
        /usr/bin/osascript -e 'tell application "Keyboard Maestro Engine" to quit' &>/dev/null || true
    fi

    if /usr/bin/pgrep -f "Keyboard Maestro" &>/dev/null; then
        /usr/bin/osascript -e 'tell application "Keyboard Maestro" to quit' &>/dev/null || true
    fi

    sleep 2
}

# 同时写入新快照的独立恢复脚本。Handy CLI 按单个文件的字节数限制导入。
check_handy_files() {
    local name file bytes reason errors=""
    for name in snippets.json config.json; do
        file="$1/$name${2:-}"
        if [ ! -f "$file" ] || ! bytes=$(wc -c <"$file" 2>/dev/null); then
            reason="缺失或无法读取"
        elif [ "$bytes" -eq 0 ]; then
            reason="为空"
        elif [ "$bytes" -gt 2097152 ]; then
            reason="超过 CLI 导入上限 2 MiB"
        else
            continue
        fi
        errors="${errors}${errors:+；}$name $reason"
    done
    [ -z "$errors" ] || { echo "$errors"; return 1; }
}

backup_handy() {
    handy_bin="${HANDY_APP_PATH:-/Applications/Handy.app}/Contents/MacOS/Handy"
    rel_dest_root="application-backups/Handy"
    dest_root="$SNAPSHOT_DIR/$rel_dest_root"

    if [ ! -x "$handy_bin" ] || /usr/bin/pgrep -fx "$handy_bin( .*)?" >/dev/null; then
        echo "[warn] 未备份：请安装 Handy 正式版并退出后重试"
        record_summary "SKIP" "Handy 文本展开" "未安装或仍在运行"
        return 0
    fi

    mkdir -p "$dest_root"
    snippets_tmp="$dest_root/snippets.json.tmp"
    config_tmp="$dest_root/config.json.tmp"
    local reason="CLI 导出失败"
    if "$handy_bin" export snippets -o "$snippets_tmp" >/dev/null 2>&1 &&
        "$handy_bin" export config -o "$config_tmp" >/dev/null 2>&1 &&
        reason=$(check_handy_files "$dest_root" .tmp); then
        mv "$snippets_tmp" "$dest_root/snippets.json"
        mv "$config_tmp" "$dest_root/config.json"
        echo "[ok] 已导出 Handy 文本展开片段与配置"
        record_summary "DONE" "Handy 文本展开" "${rel_dest_root}（snippets.json + config.json）"
    else
        rm -f "$snippets_tmp" "$config_tmp"
        echo "[warn] 未备份 Handy：$reason"
        record_summary "SKIP" "Handy 文本展开" "$reason"
    fi
}

# 备份前会退出 Keyboard Maestro（含 Engine）。macOS Tahoe 起第三方菜单栏
# NSStatusItem 改由 ControlCenter（StatusKit）统一托管；KM Engine 退出并卸下
# Status Menu 后，ControlCenter 布局偶发错乱（图标错位/空白）。杀进程让系统
# 自动拉起即可恢复。
restart_control_center() {
    if /usr/bin/killall ControlCenter 2>/dev/null; then
        echo "已重启 ControlCenter（修复菜单栏显示）"
    fi
}

# 只重新打开备份前本就在运行、但在备份中被退出的应用。
# 测试模式（RESET_KIT_SKIP_QUIT_APPS=1）下未退出应用，同样跳过重新打开。
reopen_backed_up_apps() {
    if [ "${RESET_KIT_SKIP_QUIT_APPS:-}" = "1" ]; then
        echo "[info] 跳过重新打开应用（测试模式）"
        return 0
    fi

    if [ "$KEYBOARD_MAESTRO_WAS_RUNNING" -eq 1 ] &&
        ! /usr/bin/pgrep -f "Keyboard Maestro" &>/dev/null; then
        if /usr/bin/open -a "Keyboard Maestro"; then
            echo "[ok] 已重新打开 Keyboard Maestro"
        else
            echo "[warn] 未能重新打开 Keyboard Maestro"
        fi
    fi

    return 0
}

if /usr/bin/pgrep -f "[K]eyboard Maestro" &>/dev/null; then
    KEYBOARD_MAESTRO_WAS_RUNNING=1
fi

finish_backup() {
    status=$?
    trap - EXIT
    reopen_backed_up_apps
    if [ "$KEYBOARD_MAESTRO_WAS_RUNNING" -eq 1 ] &&
        [ "$KEYBOARD_MAESTRO_QUIT_ATTEMPTED" -eq 1 ]; then
        restart_control_center
    fi
    exit "$status"
}

trap finish_backup EXIT

write_restore_script() {
    restore_script="$SNAPSHOT_DIR/restore.sh"

    printf '#!/bin/bash\nset -eu\n\n' > "$restore_script"
    declare -f check_handy_files >> "$restore_script"
    cat >> "$restore_script" <<'RESTORE_SCRIPT'

case "${1:-}" in
    --help) echo "用法：bash restore.sh；会先校验快照并保留现有文件"; exit 0 ;;
esac
if [ "$#" -gt 0 ]; then
    echo "用法：bash restore.sh"
    echo "请在快照目录中执行，脚本会自动使用自身所在目录作为恢复来源。"
    exit 1
fi

SNAPSHOT_DIR="$(cd "$(dirname "$0")" && pwd)"
STAMP="$(date +%Y%m%d-%H%M%S)"
SUMMARY=""

record_summary() {
    status="$1"
    item="$2"
    detail="$3"
    SUMMARY+="$(printf '%s\t%s\t%s' "$status" "$item" "$detail")"$'\n'
}

restore_path() {
    label="$1"
    rel_src="$2"
    dest="$3"

    src="$SNAPSHOT_DIR/$rel_src"
    if [ ! -e "$src" ]; then
        echo "[warn] 跳过，快照中不存在：$rel_src"
        record_summary "SKIP" "$label" "快照中不存在：$rel_src"
        return 0
    fi

    mkdir -p "$(dirname "$dest")"

    if [ -e "$dest" ]; then
        backup_dest="$dest.before-restore-$STAMP"
        mv "$dest" "$backup_dest"
        echo "已保留现有配置：$backup_dest"
    fi

    /usr/bin/ditto "$src" "$dest"
    echo "[ok] 已恢复：$dest"
    record_summary "DONE" "$label" "$dest"
}

backup_defaults() {
    domain="$1"
    backup_path="$HOME/Library/Preferences/$domain.plist.before-restore-$STAMP"

    if defaults read "$domain" &>/dev/null; then
        defaults export "$domain" "$backup_path"
        echo "已保留现有偏好：$backup_path"
    fi
}

import_defaults() {
    label="$1"
    rel_src="$2"
    domain="$3"

    src="$SNAPSHOT_DIR/$rel_src"
    if [ ! -f "$src" ]; then
        echo "[warn] 跳过，快照中不存在：$rel_src"
        record_summary "SKIP" "$label" "快照中不存在：$rel_src"
        return 0
    fi

    backup_defaults "$domain"
    defaults import "$domain" "$src"
    echo "[ok] 已导入偏好：$domain"
    record_summary "DONE" "$label" "$domain"
}

quit_app() {
    app_name="$1"

    if [ "${RESET_KIT_SKIP_QUIT_APPS:-}" = "1" ]; then
        echo "[info] 跳过退出 ${app_name}（测试模式）"
        return 0
    fi

    if /usr/bin/pgrep -f "$app_name" &>/dev/null; then
        /usr/bin/osascript -e "tell application \"$app_name\" to quit" &>/dev/null || true
    fi
}

restore_handy() {
    handy_bin="${HANDY_APP_PATH:-/Applications/Handy.app}/Contents/MacOS/Handy"
    backup_root="$SNAPSHOT_DIR/application-backups/Handy"
    local reason
    if ! reason=$(check_handy_files "$backup_root"); then
        record_summary "SKIP" "Handy 文本展开" "快照：${reason}，未导入"
        return 0
    fi
    if [ ! -x "$handy_bin" ] || /usr/bin/pgrep -fx "$handy_bin( .*)?" >/dev/null; then
        record_summary "SKIP" "Handy 文本展开" "请安装正式版并退出后重试"
        return 0
    fi
    # 导入会替换现有片段。先在快照外保留副本，两份均导出成功后才可写入。
    if ! previous=$(mktemp -d "$HOME/.handy-before-restore-XXXXXX") ||
        ! "$handy_bin" export snippets -o "$previous/snippets.json" >/dev/null 2>&1 ||
        ! "$handy_bin" export config -o "$previous/config.json" >/dev/null 2>&1; then
        record_summary "SKIP" "Handy 文本展开" "无法备份现有数据，未导入"
        return 0
    fi
    echo "[info] Handy 恢复前副本：~/${previous##*/}"
    if ! reason=$(check_handy_files "$previous"); then
        record_summary "SKIP" "Handy 文本展开" "恢复前副本：${reason}，未导入"
        return 0
    fi
    if ! "$handy_bin" import snippets "$backup_root/snippets.json" >/dev/null 2>&1; then
        record_summary "SKIP" "Handy 文本展开" "片段导入失败，未导入配置；保留恢复前副本"
    elif ! diagnostics=$("$handy_bin" import config "$backup_root/config.json" 2>&1 >/dev/null); then
        record_summary "SKIP" "Handy 文本展开" "已替换片段，但配置导入失败；保留恢复前副本"
    elif [ -n "$diagnostics" ]; then
        # CLI 可能成功退出但跳过部分偏好；不要把诊断正文写入日志。
        record_summary "SKIP" "Handy 文本展开" "已替换片段，配置导入有警告；请核对偏好和登录项"
    else
        record_summary "DONE" "Handy 文本展开" "已恢复片段与配置"
    fi
}

if [ "${MAC_AS_CODE_RESTORE_CONFIRMED:-0}" != 1 ]; then
    [ -t 0 ] || { echo "请在交互终端运行 bash restore.sh。" >&2; exit 1; }
    printf '\033[2J\033[H\033[1;36mmac-as-code · 快照恢复\033[0m\n\033[90mmacOS 配置、备份与恢复\033[0m\n\n'
    echo "将从 $SNAPSHOT_DIR 恢复个人数据，保留现有文件为 .before-restore-*，并退出相关应用。请先退出 Handy，导入会替换全部片段和配置。"
    restore_tty="$(stty -g)"
    trap 'stty "$restore_tty" 2>/dev/null || true; printf "\033[0m\033[?25h"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    stty -echo -icanon -ixon min 1 time 0
    printf '\033[90mEnter / y 确认恢复 · q 退出（直接按键）\033[0m\n'
    while true; do
        answer="$(dd bs=1 count=1 2>/dev/null; printf '.')"
        answer="${answer%.}"
        case "$answer" in
            y|Y|"$(printf '\r')"|'
') break ;;
            q|Q) exit 0 ;;
            ''|"$(printf '\004')") exit 1 ;;
        esac
    done
    stty "$restore_tty"
    trap - EXIT INT TERM
fi
[ -s "$SNAPSHOT_DIR/SHA256SUMS" ] || { echo "缺少或空的完整性校验文件，停止恢复。" >&2; exit 1; }
# 校验快照完整性
if [ -f "$SNAPSHOT_DIR/SHA256SUMS" ]; then
    echo "校验快照完整性..."
    if ! (cd "$SNAPSHOT_DIR" && shasum -a 256 -c SHA256SUMS > /dev/null 2>&1); then
        echo "[fail] 快照完整性校验失败。文件可能已损坏或被篡改。"
        exit 1
    fi
    echo "[ok] 快照完整性校验通过"
fi

echo "从快照恢复：$SNAPSHOT_DIR"

restore_path "SSH 配置" "home/.ssh" "$HOME/.ssh"
if [ -d "$HOME/.ssh" ]; then
    chmod 700 "$HOME/.ssh"
    find "$HOME/.ssh" -type f -name 'id_*' ! -name '*.pub' -exec chmod 600 {} \;
    find "$HOME/.ssh" -type f -name '*.pub' -exec chmod 644 {} \;
fi

restore_path "Git 配置" "home/.gitconfig" "$HOME/.gitconfig"
restore_path "Zsh 配置" "home/.zshrc" "$HOME/.zshrc"

# 避免在 Ghostty 中运行恢复时关闭承载当前任务的终端。
restore_path "Ghostty XDG 配置" "home/.config/ghostty" "$HOME/.config/ghostty"
# 兼容已有快照；新备份不再包含 macOS 专用目录。
if [ -d "$SNAPSHOT_DIR/application-support/com.mitchellh.ghostty" ]; then
    restore_path "Ghostty macOS 配置" "application-support/com.mitchellh.ghostty" "$HOME/Library/Application Support/com.mitchellh.ghostty"
fi

quit_app "CleanShot X"
import_defaults "CleanShot 偏好" "preferences/pl.maketheweb.cleanshotx.plist" "pl.maketheweb.cleanshotx"

quit_app "Keyboard Maestro Engine"
quit_app "Keyboard Maestro"
restore_path "Keyboard Maestro 宏" \
    "application-support/Keyboard Maestro/Keyboard Maestro Macros.plist" \
    "$HOME/Library/Application Support/Keyboard Maestro/Keyboard Maestro Macros.plist"
restore_path "Keyboard Maestro 状态栏图标" \
    "application-support/Keyboard Maestro/Status Menu Icons" \
    "$HOME/Library/Application Support/Keyboard Maestro/Status Menu Icons"
import_defaults "Keyboard Maestro 偏好" "preferences/com.stairways.keyboardmaestro.plist" "com.stairways.keyboardmaestro"
import_defaults "Keyboard Maestro Editor 偏好" "preferences/com.stairways.keyboardmaestro.editor.plist" "com.stairways.keyboardmaestro.editor"
import_defaults "Keyboard Maestro Engine 偏好" "preferences/com.stairways.keyboardmaestro.engine.plist" "com.stairways.keyboardmaestro.engine"

restore_path "Rime 配置" "library/Rime" "$HOME/Library/Rime"

restore_handy

echo
echo "==> 恢复汇总"
printf '%s' "$SUMMARY" | while IFS=$'\t' read -r status item detail || [ -n "${status:-}" ]; do
    [ -n "$status" ] || continue
    case "$status" in
        DONE) echo "[ok] ${item:-未知项目}：已恢复到 ${detail:-未知位置}" ;;
        SKIP) echo "[warn] ${item:-未知项目}：已跳过，${detail:-无详情}" ;;
        *) echo "$status ${item:-未知项目}：${detail:-无详情}" ;;
    esac
done

printf '%s' "$SUMMARY" | awk -F '\t' '$1 == "DONE" { done++ } $1 == "SKIP" { skip++ } END { printf "恢复结束：完成 %d，未恢复 %d；未恢复项目见上方。\n", done, skip }'
echo "建议重新打开 Ghostty、CleanShot 和 Keyboard Maestro 检查设置。"
RESTORE_SCRIPT

    chmod +x "$restore_script"
}

# 同一秒再次运行也不能覆盖已有快照。
mkdir -p "$BACKUP_ROOT"
if ! mkdir "$SNAPSHOT_DIR"; then
    echo "无法创建快照目录；如目录已存在，请稍后重试。" >&2
    exit 1
fi
chmod 700 "$SNAPSHOT_DIR"
mkdir -p "$SNAPSHOT_DIR/metadata"

{
    echo "created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "host_name=$HOST_NAME"
    sw_vers 2>/dev/null || true
    uname -a
} > "$SNAPSHOT_DIR/metadata/manifest.txt"

write_restore_script

echo "创建离线迁移快照：$SNAPSHOT_DIR"

copy_ssh
copy_path "Git 配置" "$HOME/.gitconfig" "home/.gitconfig"
copy_path "Zsh 配置" "$HOME/.zshrc" "home/.zshrc"
copy_ghostty_config "Ghostty XDG 配置" "$HOME/.config/ghostty" "home/.config/ghostty"

export_defaults "CleanShot 偏好" "pl.maketheweb.cleanshotx" "preferences/pl.maketheweb.cleanshotx.plist"

echo "退出 Keyboard Maestro 后备份配置..."
quit_keyboard_maestro
copy_path "Keyboard Maestro 宏" \
    "$HOME/Library/Application Support/Keyboard Maestro/Keyboard Maestro Macros.plist" \
    "application-support/Keyboard Maestro/Keyboard Maestro Macros.plist"
keyboard_maestro_icon="$(defaults read com.stairways.keyboardmaestro.engine StatusMenuIcon 2>/dev/null || true)"
case "$keyboard_maestro_icon" in
    ''|*/*)
        echo "[warn] 跳过 Keyboard Maestro 状态栏图标，未找到有效的自定义图标名"
        record_summary "SKIP" "Keyboard Maestro 状态栏图标" "未配置有效的自定义图标"
        ;;
    *)
        copy_path "Keyboard Maestro 状态栏图标" \
            "$HOME/Library/Application Support/Keyboard Maestro/Status Menu Icons/$keyboard_maestro_icon" \
            "application-support/Keyboard Maestro/Status Menu Icons/$keyboard_maestro_icon"
        ;;
esac
export_defaults "Keyboard Maestro 偏好" "com.stairways.keyboardmaestro" "preferences/com.stairways.keyboardmaestro.plist"
export_defaults "Keyboard Maestro Editor 偏好" "com.stairways.keyboardmaestro.editor" "preferences/com.stairways.keyboardmaestro.editor.plist"
export_defaults "Keyboard Maestro Engine 偏好" "com.stairways.keyboardmaestro.engine" "preferences/com.stairways.keyboardmaestro.engine.plist"

copy_rime
backup_handy

echo "生成快照校验文件..."
printf '%s' "$SUMMARY" > "$SNAPSHOT_DIR/metadata/summary.tsv"
if ! sh "$(dirname "$0")/snapshot_checksums.sh" "$SNAPSHOT_DIR"; then
    echo "快照校验清单生成失败，备份不完整，不能用于恢复。" >&2
    exit 1
fi

echo
echo "==> 备份汇总"
printf '%s' "$SUMMARY" | while IFS=$'\t' read -r status item detail || [ -n "${status:-}" ]; do
    [ -n "$status" ] || continue
    case "$status" in
        DONE) echo "[ok] ${item:-未知项目}：已备份到 ${detail:-未知位置}" ;;
        SKIP) echo "[warn] ${item:-未知项目}：已跳过，${detail:-无详情}" ;;
        *) echo "$status ${item:-未知项目}：${detail:-无详情}" ;;
    esac
done

printf '%s' "$SUMMARY" | awk -F '\t' '$1 == "DONE" { done++ } $1 == "SKIP" { skip++ } END { printf "备份结束：完成 %d，未备份 %d；未备份项目见上方。\n", done, skip }'
echo "快照位置：$SNAPSHOT_DIR"
echo "请将整个快照目录拷到外置盘；新机运行 sh mac.sh，选择恢复个人数据。"
