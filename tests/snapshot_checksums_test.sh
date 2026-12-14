#!/bin/sh
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
sandbox="$(mktemp -d -t snapshot-check.XXXXXXXX)"
trap 'rm -rf "$sandbox"' EXIT
snapshot="$sandbox/snapshot"
mkdir -p "$snapshot/metadata" "$sandbox/bin"
touch "$snapshot/metadata/summary.tsv" "$snapshot/restore.sh"
reject_incomplete() {
    if sh "$root/scripts/snapshot_checksums.sh" "$snapshot" 2>/dev/null || [ -e "$snapshot/SHA256SUMS" ]; then
        echo "错误发布了不完整的快照清单" >&2
        exit 1
    fi
}
reject_incomplete
printf 'one\n' >"$snapshot/测试 数据"
printf 'two\n' >"$snapshot/other"
# 一次模拟静默漏项，另一次即使输出完整也必须尊重非零状态。
cat >"$sandbox/bin/shasum" <<'EOF'
#!/bin/sh
if [ "$MODE" = omit ]; then
    exec /usr/bin/shasum -a 256 "$3"
fi
/usr/bin/shasum "$@"
exit 1
EOF
chmod +x "$sandbox/bin/shasum"
(
    export PATH="$sandbox/bin:$PATH"
    export MODE=omit
    reject_incomplete
    MODE=fail
    reject_incomplete
)
sh "$root/scripts/snapshot_checksums.sh" "$snapshot"
(cd "$snapshot" && [ "$(wc -l <SHA256SUMS)" -eq 2 ] && shasum -a 256 -c SHA256SUMS >/dev/null)
echo "通过：快照摘要拒绝空数据、漏项和命令失败，支持中文与空格"
