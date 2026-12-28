#!/bin/sh
# 隔离 HOME、配置、命令与输出；不访问网络或运行安装器。
set -eu
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SANDBOX="$(mktemp -d -t mac-as-code-workflow-test.XXXXXX)"
trap 'rm -rf "$SANDBOX"' EXIT HUP INT TERM
mkdir -p "$SANDBOX/bin" "$SANDBOX/config/recipes" "$SANDBOX/home" "$SANDBOX/Applications/Demo.app"
export HOME="$SANDBOX/home"
export ZSH="$HOME/.oh-my-zsh"
export PATH="$SANDBOX/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export MAC_AS_CODE_CONFIG_DIR="$SANDBOX/config"
export MAC_AS_CODE_DEFAULTS_CONFIG="$SANDBOX/config/defaults_config.sh"
export MAC_AS_CODE_DOCK_CONFIG="$SANDBOX/config/defaults_dock.sh"
export MAC_AS_CODE_BREWFILE="$SANDBOX/config/Brewfile"
export MAC_AS_CODE_GITHUB_APPS_CONFIG="$SANDBOX/config/github_release_apps.conf"
export MAC_AS_CODE_APPLICATIONS_DIR="$SANDBOX/Applications"
export MAC_AS_CODE_STATE_DIR="$SANDBOX/state"
export MAC_AS_CODE_CACHE_DIR="$SANDBOX/cache"
export TEST_DEFAULTS_STATE="$SANDBOX/defaults"
cat >"$MAC_AS_CODE_DEFAULTS_CONFIG" <<'EOF'
# matched | 已满足的设置
defaults write Test Same -bool true
# grouped | 多键设置
defaults write Test One -int 1
defaults write Test Two -int 2
# complex | 需要确认的复合设置
defaults write Test Complex -dict-add key value
EOF
cat >"$MAC_AS_CODE_DOCK_CONFIG" <<'EOF'
# launchpad-grid | 重置布局
defaults write Dock ResetLaunchPad -int 1
EOF
cat >"$MAC_AS_CODE_BREWFILE" <<'EOF'
brew "installed"
brew "alias"
brew "missing"
cask "present-cask"
cask "alias-cask"
cask "external-cask"
mas "Store App", id: 123
EOF
cat >"$MAC_AS_CODE_GITHUB_APPS_CONFIG" <<'EOF'
owner/demo|Demo
owner/missing|Missing
EOF
cat >"$SANDBOX/config/recipes/custom.sh" <<'EOF'
#!/bin/sh
# custom | 自定义步骤
exit 0
EOF
cat >"$TEST_DEFAULTS_STATE" <<'EOF'
Test|Same|1
Test|One|1
Test|Two|0
Dock|ResetLaunchPad|1
EOF
cat >"$SANDBOX/bin/defaults" <<'EOF'
#!/bin/sh
[ "$1" = read ] || exit 99
awk -F '|' -v d="$2" -v k="$3" '$1==d && $2==k {print $3; found=1} END {exit found ? 0 : 1}' "$TEST_DEFAULTS_STATE"
EOF
cat >"$SANDBOX/bin/brew" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$TEST_BREW_CALLS"
case "$*" in
    'list --formula --full-name')
        [ "${TEST_BREW_FAIL_FORMULA:-0}" -eq 0 ] || exit 1
        printf 'installed\n'; exit 0 ;;
    'list --cask --full-name')
        [ "${TEST_BREW_FAIL_CASK:-0}" -eq 0 ] || exit 1
        printf 'present-cask\n'; exit 0 ;;
    'list --formula alias'|'list --cask alias-cask'|'list --cask codex') exit 0 ;;
    'list --formula missing'|'list --cask external-cask') exit 1 ;;
    'info --cask external-cask') printf '==> Artifacts\nDemo.app (App)\n'; exit 0 ;;
    *) echo "测试中禁止未声明的 brew 调用：$*" >&2; exit 99 ;;
esac
EOF
cat >"$SANDBOX/bin/mas" <<'EOF'
#!/bin/sh
[ "$1" = list ] || exit 99
printf '123 Store App (1.0)\n'
EOF
cat >"$SANDBOX/bin/curl" <<'EOF'
#!/bin/sh
exit 99
EOF
chmod +x "$SANDBOX/bin/"*
export TEST_BREW_CALLS="$SANDBOX/brew-calls"
fail() { echo "失败：$*" >&2; exit 1; }
pass() { echo "通过：$*"; }
sh "$ROOT_DIR/scripts/plan.sh" "$SANDBOX/plan" "$SANDBOX/details"
grep -q '^ON|defaults|grouped|' "$SANDBOX/plan" || fail '多键差异未被选中'
[ "$(grep -c '|grouped|' "$SANDBOX/plan")" -eq 1 ] || fail '多键设置重复执行'
grep -q '^ON|defaults|matched|' "$SANDBOX/plan" || fail '已满足设置未列出'
grep -q '^OFF|defaults|complex|' "$SANDBOX/plan" || fail '复合设置默认执行'
grep -q '^OFF|dock|launchpad-grid|' "$SANDBOX/plan" || fail '重置布局默认执行'
grep -q '^OFF|recipe|custom|' "$SANDBOX/plan" || fail '未知 recipe 默认执行'
grep -q '^ON|brew|missing|' "$SANDBOX/plan" || fail '未安装软件未进入计划'
grep -q '^ON|github-release|missing|' "$SANDBOX/plan" || fail 'GitHub 软件未进入计划'
grep -q '^ON|github-release|demo|' "$SANDBOX/plan" || fail '已存在 GitHub 软件未列出'
grep -q '^ON|brew|installed|' "$SANDBOX/plan" || fail '已安装 formula 未列出'
grep -q '^ON|brew|alias|' "$SANDBOX/plan" || fail 'Homebrew formula 别名未列出'
grep -q '^ON|cask|alias-cask|' "$SANDBOX/plan" || fail 'Homebrew cask 别名未列出'
grep -q '^ON|cask|external-cask|' "$SANDBOX/plan" || fail '手工安装 cask 未列出'
grep -q '^ON|mas|Store App|' "$SANDBOX/plan" || fail '已安装 MAS 应用未列出'
grep -q 'Two: 0 → 2' "$SANDBOX/details" || fail '缺少当前值与目标值'
[ "$(grep -c '^list --formula --full-name$' "$TEST_BREW_CALLS")" -eq 1 ] || fail 'formula 清单未只读取一次'
[ "$(grep -c '^list --cask --full-name$' "$TEST_BREW_CALLS")" -eq 1 ] || fail 'cask 清单未只读取一次'
! grep -q '^list --formula installed$' "$TEST_BREW_CALLS" || fail '批量命中 formula 仍被逐项查询'
! grep -q '^list --cask present-cask$' "$TEST_BREW_CALLS" || fail '批量命中 cask 仍被逐项查询'
grep -q '^list --formula alias$' "$TEST_BREW_CALLS" || fail 'formula 别名未做回退验证'
grep -q '^list --cask alias-cask$' "$TEST_BREW_CALLS" || fail 'cask 别名未做回退验证'
pass '实时计划列出已满足和待处理项，并保留需确认项'

if TEST_BREW_FAIL_FORMULA=1 sh "$ROOT_DIR/scripts/plan.sh" "$SANDBOX/failed.plan" "$SANDBOX/failed.details" >"$SANDBOX/out" 2>&1; then
    fail 'formula 清单读取失败后仍生成计划'
fi
grep -q '无法读取 Homebrew formula 安装清单' "$SANDBOX/out" || fail '缺少明确的 formula 清单错误'
[ ! -e "$SANDBOX/failed.plan" ] && [ ! -e "$SANDBOX/failed.details" ] || fail 'formula 清单失败后生成了误导性结果'
if TEST_BREW_FAIL_CASK=1 sh "$ROOT_DIR/scripts/plan.sh" "$SANDBOX/failed.plan" "$SANDBOX/failed.details" >"$SANDBOX/out" 2>&1; then
    fail 'Homebrew 清单读取失败后仍生成计划'
fi
grep -q '无法读取 Homebrew cask 安装清单' "$SANDBOX/out" || fail '缺少明确的清单错误'
[ ! -e "$SANDBOX/failed.plan" ] && [ ! -e "$SANDBOX/failed.details" ] || fail '清单失败后生成了误导性结果'
pass 'Homebrew 清单读取失败时明确停止'

# 状态改变后下一次计划立即反映，不使用当天缓存。
sed 's/Test|Two|0/Test|Two|2/' "$TEST_DEFAULTS_STATE" >"$SANDBOX/new"
mv "$SANDBOX/new" "$TEST_DEFAULTS_STATE"
sh "$ROOT_DIR/scripts/plan.sh" "$SANDBOX/plan" "$SANDBOX/details"
awk -F '\t' '$1 == "defaults" && $2 == "grouped" && $3 == "met" { found = 1 } END { exit found ? 0 : 1 }' "$SANDBOX/details" || fail '计划读取了过期状态'
[ ! -d "$SANDBOX/cache" ] || fail '生成计划不应写入审计缓存'
pass '计划始终读取实时状态'

for task in '' configure backup restore doctor check --yes --from --skip-doctor; do
    # task 为受控的单词或空串。
    # shellcheck disable=SC2086
    if sh "$ROOT_DIR/mac.sh" $task </dev/null >"$SANDBOX/out" 2>&1; then
        fail "非交互 $task 未拒绝隐式执行"
    fi
done
sh "$ROOT_DIR/mac.sh" --help >"$SANDBOX/out"
[ ! -d "$HOME/Desktop" ] || fail '打开入口或帮助创建了备份'
pass '非交互入口与帮助无执行副作用'

# 部分成功时，仅更新成功应用项的基线。
sh "$ROOT_DIR/scripts/audit.sh" snapshot --quiet
sed 's/Test|Same|1/Test|Same|0/; s/Test|Two|2/Test|Two|5/' "$TEST_DEFAULTS_STATE" >"$SANDBOX/new"
mv "$SANDBOX/new" "$TEST_DEFAULTS_STATE"
printf 'OK\tdefaults:grouped\t完成\n' >"$SANDBOX/results"
MAC_AS_CODE_RESULTS="$SANDBOX/results" sh "$ROOT_DIR/scripts/audit.sh" snapshot --quiet
awk -F '\t' '$3=="Test" && $4=="Same" {exit $6==1 ? 0 : 1}' "$SANDBOX/state/defaults-baseline.tsv" || fail '无关基线被覆盖'
awk -F '\t' '$3=="Test" && $4=="Two" {exit $6==5 ? 0 : 1}' "$SANDBOX/state/defaults-baseline.tsv" || fail '成功项基线未更新'
pass '部分应用保留无关项目的变化基线'

# 从模板提取独立恢复脚本，只验证拒绝路径，绝不触及真实应用。
mkdir "$SANDBOX/snapshot"
awk '/^check_handy_files\(\)|^backup_handy\(\)/ {copy=1} copy {print} /^}/ {copy=0}' "$ROOT_DIR/scripts/backup.sh" >"$SANDBOX/handy.sh"
awk '/^write_restore_script\(\)/ {copy=1} copy {print} /^RESTORE_SCRIPT$/ {end=1} end && /^}/ {exit}' "$ROOT_DIR/scripts/backup.sh" >"$SANDBOX/generator.sh"
SNAPSHOT_DIR="$SANDBOX/snapshot" bash -eu -c 'source "$1"; source "$2"; write_restore_script' _ "$SANDBOX/handy.sh" "$SANDBOX/generator.sh"
[ -s "$SANDBOX/snapshot/restore.sh" ] || fail '恢复模板未提取'
bash -n "$SANDBOX/snapshot/restore.sh"
# 只提取快照的文本展开函数，以隔离的 CLI 桩验证替换前保护和局部失败。
awk '/^check_handy_files *\(\)|^restore_handy\(\)/ {copy=1} copy {print} /^}/ {copy=0}' "$SANDBOX/snapshot/restore.sh" >"$SANDBOX/restore-handy.sh"
mkdir -p "$SANDBOX/Handy.app/Contents/MacOS"
cat >"$SANDBOX/Handy.app/Contents/MacOS/Handy" <<'EOF'
#!/bin/sh
echo "$1 $2" >>"$HOME/calls"
[ "$1 $2" != "${FAIL_AT:-}" ] || exit 1
if [ "$1 $2" = "import config" ] && [ "${WARN:-}" = 1 ]; then echo warning >&2; fi
if [ "$1" != export ]; then test -s "$3"; exit $?; fi
if [ "$2" = "${SIZED:-}" ]; then
    printf '%*s' "$SIZE" '' >"$4"
else
    printf '{}\n' >"$4"
fi
EOF
chmod +x "$SANDBOX/Handy.app/Contents/MacOS/Handy"
HANDY_APP_PATH="$SANDBOX/Handy.app" SNAPSHOT_DIR="$SANDBOX/handy-snapshot" bash -eu -c '
    source "$1"
    record_summary() { result="$1:$3"; }
    root="$SNAPSHOT_DIR/application-backups/Handy"
    for kind in snippets config; do
        SIZED=$kind SIZE=0 backup_handy
        [[ $result = SKIP:*"$kind.json 为空"* ]]
        SIZED=$kind SIZE=2097153 backup_handy
        [[ $result = SKIP:*"$kind.json 超过"*"2 MiB"* ]]
        [[ ! -e $root/snippets.json && ! -e $root/config.json ]]
    done
    backup_handy
    [[ $result = DONE:* ]]
    unset -f check_handy_files
    source "$2"
    for kind in snippets config; do
        : >"$HOME/calls"
        printf "%*s" 2097153 "" >"$root/$kind.json"
        restore_handy
        [[ $result = SKIP:快照*"$kind.json 超过"* && ! -s $HOME/calls ]]
        printf "{}" >"$root/$kind.json"
        SIZED=$kind SIZE=2097153 restore_handy
        [[ $result = SKIP:恢复前副本*"$kind.json 超过"* && -s $previous/$kind.json ]]
        ! grep -q "^import" "$HOME/calls" || exit 1
    done
    export FAIL_AT="export config"
    restore_handy
    [[ $result = SKIP:* ]]
    ! grep -q "^import" "$HOME/calls" || exit 1
    export FAIL_AT="import config"
    restore_handy
    [[ $result = SKIP:已替换片段* ]]
    unset FAIL_AT
    SIZED=snippets SIZE=2097152 backup_handy
    [[ $result = DONE:* ]]
    SIZED=config SIZE=2097152 restore_handy
    [[ $result = DONE:* ]]
    WARN=1 restore_handy
    [[ $result = SKIP:*警告* ]]
    restore_handy
    [[ $result = DONE:* ]]
' _ "$SANDBOX/handy.sh" "$SANDBOX/restore-handy.sh" || fail 'Handy 备份与恢复保护失效'
if bash "$SANDBOX/snapshot/restore.sh" </dev/null >"$SANDBOX/out" 2>&1; then fail '独立恢复隐式执行'; fi
if MAC_AS_CODE_RESTORE_CONFIRMED=1 bash "$SANDBOX/snapshot/restore.sh" >"$SANDBOX/out" 2>&1; then fail '独立恢复接受无校验快照'; fi
printf 'invalid\n' >"$SANDBOX/snapshot/SHA256SUMS"
if MAC_AS_CODE_RESTORE_CONFIRMED=1 bash "$SANDBOX/snapshot/restore.sh" >"$SANDBOX/out" 2>&1; then fail '独立恢复接受损坏快照'; fi
pass '独立恢复拒绝缺失或损坏的校验数据'



# 实际执行器使用隔离的仓库与命令，验证只应用计划项和失败重试。
mkdir -p "$SANDBOX/repo/config/recipes"
cp -R "$ROOT_DIR/scripts" "$SANDBOX/repo/scripts"
cp "$ROOT_DIR/mac.sh" "$SANDBOX/repo/mac.sh"
awk '/^# menu-bar-visible / {exit} {print}' "$ROOT_DIR/config/defaults_config.sh" >"$SANDBOX/repo/config/defaults_config.sh"
cat >>"$SANDBOX/repo/config/defaults_config.sh" <<'EOF'
# first | 第一个设置
defaults write Test First -int 1
# fail | 失败的设置
defaults write Test Fail -int 1
# untouched | 未选择设置
defaults write Test Untouched -int 1
EOF
cp "$MAC_AS_CODE_DOCK_CONFIG" "$SANDBOX/repo/config/defaults_dock.sh"
: >"$SANDBOX/repo/config/Brewfile"
: >"$SANDBOX/repo/config/github_release_apps.conf"
export TEST_WRITES="$SANDBOX/writes"
cat >"$SANDBOX/bin/defaults" <<'EOF'
#!/bin/sh
case "$1" in
    read) exit 1 ;;
    write)
        printf '%s\n' "$3" >>"$TEST_WRITES"
        [ "$3" != Fail ]
        ;;
    *) exit 99 ;;
esac
EOF
cat >"$SANDBOX/bin/killall" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$SANDBOX/bin/uname" <<'EOF'
#!/bin/sh
printf 'Darwin\n'
EOF
chmod +x "$SANDBOX/bin/"*
export MAC_AS_CODE_DEFAULTS_CONFIG="$SANDBOX/repo/config/defaults_config.sh"
export MAC_AS_CODE_DOCK_CONFIG="$SANDBOX/repo/config/defaults_dock.sh"
export MAC_AS_CODE_BREWFILE="$SANDBOX/repo/config/Brewfile"
export MAC_AS_CODE_GITHUB_APPS_CONFIG="$SANDBOX/repo/config/github_release_apps.conf"

# Brewfile 解析不得覆盖当前追加项；历史缺陷会把 codex 错换成最后一项 Xcode。
cat >"$MAC_AS_CODE_BREWFILE" <<'EOF'
mas "Xcode", id: 497799835
EOF
cat >"$SANDBOX/repo/scripts/append-variable-test.sh" <<'EOF'
#!/bin/sh
set -eu
MAC_AS_CODE_AUDIT_LIBRARY=1
export MAC_AS_CODE_AUDIT_LIBRARY
# shellcheck source=audit.sh
. "$(dirname "$0")/audit.sh"
execute_append_action add-brewfile cask codex
EOF
sh "$SANDBOX/repo/scripts/append-variable-test.sh"
grep -qx 'cask "codex"' "$MAC_AS_CODE_BREWFILE" || fail '追加项被 Brewfile 最后一项覆盖'
! grep -qx 'cask "Xcode"' "$MAC_AS_CODE_BREWFILE" || fail '错误追加了 Xcode cask'
pass '追加应用时保留用户选择的包名'

printf 'ON|defaults|first|第一个设置\nON|defaults|fail|失败的设置\nOFF|defaults|untouched|未选择设置\n' >"$SANDBOX/input.plan"
if MAC_AS_CODE_INPUT_PLAN="$SANDBOX/input.plan" sh "$SANDBOX/repo/scripts/apply.sh" >"$SANDBOX/out" 2>&1; then
    cat "$SANDBOX/out"
    fail '部分失败应返回非零'
fi
grep -qx First "$TEST_WRITES" || fail '未执行选中设置'
grep -qx Fail "$TEST_WRITES" || fail '未尝试第二个设置'
! grep -q Untouched "$TEST_WRITES" || fail '执行了未选择设置'
[ "$(wc -l <"$SANDBOX/state/retry.plan" | tr -d ' ')" -eq 1 ] || fail '重试计划包含非失败项'
grep -q '^ON|defaults|fail|' "$SANDBOX/state/retry.plan" || fail '重试计划缺失失败项'
pass '执行器仅应用选中项，并只记录失败项供重试'

# 确认后复核发现变化时必须重新确认，不能执行过期计划。
cat >"$SANDBOX/repo/scripts/plan.sh" <<'EOF'
#!/bin/sh
printf 'ON|defaults|first|测试设置\nON|defaults|key-repeat|按键输入间隔\nOFF|dock|layout|测试 Dock\nON|brew|installed|已安装软件\nON|recipe|oh-my-zsh|Oh My Zsh\n' >"$1"
printf 'defaults\tfirst\tpending\t测试设置\t1 → 1\ndefaults\tkey-repeat\tmet\t按键输入间隔\t与配置清单一致\ndock\tlayout\tmanual\t测试 Dock\t需确认\nbrew\tinstalled\tmet\t已安装软件\t已安装\nrecipe\toh-my-zsh\tmet\tOh My Zsh\t已安装\n' >"$2"
EOF
cat >"$SANDBOX/repo/scripts/apply.sh" <<'EOF'
#!/bin/sh
touch "$TEST_EXECUTED"
EOF
export TEST_SCAN_COUNT="$SANDBOX/scans"
export TEST_EXECUTED="$SANDBOX/executed"
export TEST_REPO="$SANDBOX/repo"
export TEST_SNAPSHOT="$SANDBOX/snapshot"
# 所有可执行任务替换为哨兵；实际导航、复核、多选与校验逻辑保持不变。
for helper in backup doctor; do
    # shellcheck disable=SC2016 # 哨兵运行时读取隔离路径。
    printf '#!/bin/sh\ntouch "$TEST_EXECUTED"\n' >"$SANDBOX/repo/scripts/$helper.sh"
done
cat >"$SANDBOX/repo/scripts/doctor.sh" <<'EOF'
#!/bin/sh
sleep 1
echo '测试环境正常'
EOF
cat >"$SANDBOX/repo/scripts/append-test.sh" <<'EOF'
#!/bin/sh
MAC_AS_CODE_AUDIT_LIBRARY=1
export MAC_AS_CODE_AUDIT_LIBRARY
# shellcheck source=audit.sh
. "$(dirname "$0")/audit.sh"
print_cached_result() { :; }
build_append_plan() { printf 'OFF|audit|1|测试软件\n' >"$1"; }
CACHE_ACTIONS="$(mktemp -t mac-as-code-ui-actions.XXXXXX)"
trap 'rm -f "$CACHE_ACTIONS"' EXIT
printf 'invalid\tcask\tdemo\tDemo.app\n' >"$CACHE_ACTIONS"
append_selected_items
EOF
command -v expect >/dev/null 2>&1 || fail '缺少 macOS 自带的 Expect'
export TEST_UI_HELPERS="$ROOT_DIR/tests/terminal_helpers.exp"
cat >"$SANDBOX/repo/launch-test.sh" <<'EOF'
#!/bin/sh
# macOS 的 PENDIN（0x20000000）是内核瞬时状态，比较时屏蔽它。
tty_signature() {
    tty_value="$(stty -g)"
    tty_lflag="${tty_value#*:lflag=}"
    tty_lflag="${tty_lflag%%:*}"
    tty_normal="$(printf '%x' "$((0x$tty_lflag & ~0x20000000))")"
    printf '%s\n' "$tty_value" | sed "s/lflag=$tty_lflag:/lflag=$tty_normal:/"
}
tty_before="$(tty_signature)"
sh "$(dirname "$0")/mac.sh"
status=$?
[ "$(tty_signature)" = "$tty_before" ] || { echo "TTY_CHANGED: $tty_before / $(tty_signature)"; exit 99; }
echo TTY_RESTORED
exit "$status"
EOF
mkdir -p "$MAC_AS_CODE_STATE_DIR"
printf 'ON|defaults|fail|失败的设置\n' >"$MAC_AS_CODE_STATE_DIR/retry.plan"
rm -f "$TEST_EXECUTED"
expect <<'EOF'
source $env(TEST_UI_HELPERS)
spawn sh "$env(TEST_REPO)/launch-test.sh"
see {\x1b\[2J}
page "选择任务" "重试上次失败项" "备份个人数据" "恢复个人数据"
key "0"
page "选择任务"
move_without_clear "\033\[B" "备份个人数据"
move_without_clear "\033\[A" "配置这台 Mac"
choose 1 ""
page "配置这台 Mac"
choose 1 "根据仓库配置此电脑"
page "根据仓库配置此电脑" "配置" "软件" "Recipe" "全部"
choose 1 "配置"
see {\[x\] 测试设置}
see {\[x\] 按键输入间隔}
see {\[ \] 测试 Dock}
see "空格切换 · Enter 执行"
key "\033\[B"
see {› \[x\] 按键输入间隔}
key "\033\[B"
see {› \[ \] 测试 Dock}
key " "
see {› \[x\] 测试 Dock}
key "\r"
see "b 返回主菜单"
if {![file exists $env(TEST_EXECUTED)]} { puts stderr "未执行所选范围"; exit 1 }
# 后续取消场景需独立判断是否又触发了操作。
file delete "$env(TEST_EXECUTED)"
key b
page "选择任务"
choose 2 "备份个人数据"

page "备份位置"
choose 1 ""
confirmation "开始备份" "开始备份"
key b
page "备份位置"
key b
page "选择任务"
choose 3 "恢复个人数据"
page "选择快照"
choose 1 ""
page "输入快照路径"
file delete "$env(TEST_SNAPSHOT)/SHA256SUMS"
key "$env(TEST_SNAPSHOT)\r"
page "无法恢复"
key b
page "选择快照"
choose 1 ""
page "输入快照路径"
set sums [open "$env(TEST_SNAPSHOT)/SHA256SUMS" w]
puts $sums "invalid"
close $sums
key "$env(TEST_SNAPSHOT)\r"
page "无法恢复"
key b
page "选择快照"
choose 1 ""
page "输入快照路径"
set data [open "$env(TEST_SNAPSHOT)/data" w]
puts $data "test"
close $data
set sums [open "$env(TEST_SNAPSHOT)/SHA256SUMS" w]
puts $sums "[lindex [exec shasum -a 256 "$env(TEST_SNAPSHOT)/data"] 0]  data"
close $sums
key "$env(TEST_SNAPSHOT)\r"
page "恢复方式"
choose 1 ""
confirmation "确认恢复上述个人数据" "确认恢复上述个人数据"
key b
page "恢复方式"
key b
page "选择快照"
key b
page "选择任务"
choose 4 "检查环境"
see "正在检查工具与安装状态"
see "测试环境正常"
key b
page "选择任务"
key q
see TTY_RESTORED
done

spawn sh "$env(TEST_REPO)/scripts/append-test.sh"
page "选择要处理的应用差异"
see "Enter 保存"
key " "
page "选择要处理的应用差异"
see "Enter 保存"
key "\r"
confirmation "确认写入配置清单" "确认写入配置清单"
key b
page "选择要处理的应用差异"
see "Enter 保存"
key "\r"
see "确认操作"
see "追加 1 个软件条目"
see "y / Enter：确认写入配置清单"
see {\x1b\[[0-9]+;1H\x1b\[90mb 返回 · q 退出}
see {\x1b\[[0-9]+;1H\x1b\[1;36m确认写入配置清单}
key b
page "选择要处理的应用差异"
see "Enter 保存"
key b
done

# 确认后展示逐项结果；非法测试动作只报错，不操作真实清单。
spawn sh "$env(TEST_REPO)/scripts/append-test.sh"
page "选择要处理的应用差异"
see "Enter 保存"
key " "
page "选择要处理的应用差异"
see "Enter 保存"
key "\r"
confirmation "确认写入配置清单" "确认写入配置清单"
key y
see "清单更新结果"
see "失败.*cask.*demo"
see "q 退出"
key q
done 2

spawn sh "$env(TEST_REPO)/launch-test.sh"
stty rows 16 columns 48 < $spawn_out(slave,name)
page "选择任务"
choose 1 ""
page "配置这台 Mac"
choose 1 "根据仓库配置此电脑"
page "根据仓库配置此电脑"
choose 1 "配置"
see "空格切换"
key q
see TTY_RESTORED
done
EOF
cat >"$SANDBOX/repo/scripts/confirm-scroll-test.sh" <<'EOF'
#!/bin/sh
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
confirm_action "开始备份？" "说明第一行
说明第二行
说明第三行
说明第四行
说明第五行
说明第六行
说明第七行
说明第八行
说明第九行
说明第十行
说明第十一行"
EOF
expect <<'EOF'
source $env(TEST_UI_HELPERS)
spawn sh "$env(TEST_REPO)/scripts/confirm-scroll-test.sh"
stty rows 16 columns 48 < $spawn_out(slave,name)
see "确认操作"
see "说明第一行"
see {\x1b\[14;1H\x1b\[90my / Enter：开始备份}
see {\x1b\[15;1H\x1b\[90mb 返回 · q 退出}
see {\x1b\[13;1H\x1b\[1;36m开始备份}
key "\033\[6~"
see "确认操作"
see "说明第九行"
see {\x1b\[14;1H\x1b\[90my / Enter：开始备份}
see {\x1b\[15;1H\x1b\[90mb 返回 · q 退出}
see {\x1b\[13;1H\x1b\[1;36m开始备份}
key b
done 3
EOF
[ ! -f "$TEST_EXECUTED" ] || fail '取消或状态变化时执行了操作'
pass '方向键单选、确认提示固定底部、即时返回退出、窄窗口和终端恢复'

export TEST_BACKUP_DEST="$SANDBOX/backup-destination"
cat >"$SANDBOX/repo/scripts/backup.sh" <<'EOF'
#!/bin/sh
[ "${MAC_AS_CODE_BACKUP_CONFIRMED:-0}" = 1 ] || exit 99
printf '%s\n' "$1" >"$TEST_BACKUP_DEST"
echo '测试备份完成'
EOF
cat >"$SANDBOX/snapshot/restore.sh" <<'EOF'
#!/bin/sh
[ "${MAC_AS_CODE_RESTORE_CONFIRMED:-0}" = 1 ] || exit 99
touch "$TEST_EXECUTED"
echo '测试恢复完成'
EOF
expect <<'EOF'
source $env(TEST_UI_HELPERS)
spawn sh "$env(TEST_REPO)/launch-test.sh"
page "选择任务"
choose 2 "备份个人数据"
page "备份位置"
choose 2 "输入其他目录"
page "输入备份根目录"
key "$env(TEST_SNAPSHOT)/custom bq 备份误\177\r"
confirmation "开始备份" "开始备份"
key "\r"
see "测试备份完成"
see "q 退出"
key b
page "选择任务"
choose 3 "恢复个人数据"
page "选择快照"
choose 1 ""
page "输入快照路径"
key "$env(TEST_SNAPSHOT)\r"
page "恢复方式"
choose 1 ""
confirmation "确认恢复上述个人数据" "确认恢复上述个人数据"
key "\r"
see "测试恢复完成"
see "q 退出"
key q
see TTY_RESTORED
done

spawn sh "$env(TEST_REPO)/launch-test.sh"
page "选择任务"
choose 2 "备份个人数据"
page "备份位置"
choose 2 "输入其他目录"
page "输入备份根目录"
key "/tmp/bq"
see "Ctrl.Q 退出"
key "\021"
see TTY_RESTORED
done
EOF
[ "$(cat "$TEST_BACKUP_DEST")" = "$SANDBOX/snapshot/custom bq 备份" ] || fail '自定义备份目录传递错误'
[ -f "$TEST_EXECUTED" ] || fail '确认后没有调度快照恢复脚本'
pass 'Enter 确认调度任务，路径支持空格、中文和 b/q，编辑时可即时退出'
echo "工作流测试通过。"
