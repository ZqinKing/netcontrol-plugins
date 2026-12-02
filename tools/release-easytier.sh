#!/bin/sh
set -eu

IPK_DIR="${1:-$HOME/tmp_easytier}"
REPO_ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
INSTALLER="${REPO_ROOT}/easytier/install.sh"

[ -d "$IPK_DIR" ] || { printf 'ERROR: ipk directory not found: %s\n' "$IPK_DIR" >&2; exit 1; }
[ -f "$INSTALLER" ] || { printf 'ERROR: installer not found: %s\n' "$INSTALLER" >&2; exit 1; }

find_one() {
	pattern="$1"
	found=""
	count=0
	for f in "$IPK_DIR"/$pattern; do
		[ -f "$f" ] || continue
		found="$f"
		count=$((count + 1))
	done
	[ "$count" -eq 1 ] || { printf 'ERROR: expected 1 file matching %s in %s, found %d\n' "$pattern" "$IPK_DIR" "$count" >&2; exit 1; }
	printf '%s\n' "$found"
}

ipk_field() {
	ipk="$1"
	field="$2"
	tmp=$(mktemp -d)
	tar -xzf "$ipk" -C "$tmp" ./control.tar.gz 2>/dev/null || tar -xzf "$ipk" -C "$tmp" control.tar.gz
	val=$(tar -xzOf "$tmp/control.tar.gz" ./control 2>/dev/null || tar -xzOf "$tmp/control.tar.gz" control)
	rm -rf "$tmp"
	printf '%s\n' "$val" | awk -v k="$field:" '$1==k { print $2; exit }'
}

compat_ipk=$(find_one 'luci-compat_*_all.ipk')
core_ipk=$(find_one 'easytier_*_aarch64_cortex-a53.ipk')
app_ipk=$(find_one 'luci-app-easytier_*_all.ipk')
i18n_ipk=$(find_one 'luci-i18n-easytier-zh-cn_*_all.ipk')

printf 'Validated 4 ipk files in %s:\n' "$IPK_DIR"
for entry in \
	"1:$compat_ipk" \
	"0:$core_ipk" \
	"0:$app_ipk" \
	"0:$i18n_ipk"; do
	skip="${entry%%:*}"
	path="${entry#*:}"
	base=$(basename "$path" | tr '~' '.')
	pkg=$(ipk_field "$path" Package)
	ver=$(ipk_field "$path" Version)
	sha=$(sha256sum "$path" | awk '{ print $1 }')
	printf '%s|%s|%s|%s|%s\n' "$pkg" "$ver" "$skip" "$base" "$sha"
done
