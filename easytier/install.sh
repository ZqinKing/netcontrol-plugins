#!/bin/sh
set -eu

PLUGIN_NAME="easytier"
PLUGIN_VERSION="2.7.0-r1"
RELEASE_TAG="easytier-v2.7.0-r1"
REPO_SLUG="ZqinKing/netcontrol-plugins"
TARGET_ARCH="aarch64_cortex-a53"
MIN_OVERLAY_KB=12288
MIN_TMP_KB=16384
STATE_DIR="/etc/netcontrol/plugins"
STATE_FILE="${STATE_DIR}/${PLUGIN_NAME}.installed"
LOCK_DIR="/var/lock/netcontrol-plugin-${PLUGIN_NAME}.lock"

GH_PROXY="${GH_PROXY:-}"
BASE_URL="${BASE_URL:-}"
ALLOW_INSECURE_SSL="${ALLOW_INSECURE_SSL:-0}"
WORK_DIR=""
LOCK_ACQUIRED=0

package_list() {
	cat <<'EOF'
luci-compat|26.298.29275~c84adb9|1|luci-compat_26.298.29275.c84adb9_all.ipk|57db365c4989a3ae5588d09a0ada055fd301a4b8b659c63ac819d9a1ce330685
easytier|2.7.0|0|easytier_2.7.0_aarch64_cortex-a53.ipk|7ccb51c922c7281010ff7f50dffa9197f29dde115f789c5656ff7c8cdc1f30f6
luci-app-easytier|2.7.0-r1|0|luci-app-easytier_2.7.0-r1_all.ipk|ce7ec18d59e4ed7c5d52432851b03dbe114e290a51b1d89334a162a4d68c191d
luci-i18n-easytier-zh-cn|2.7.0|0|luci-i18n-easytier-zh-cn_2.7.0_all.ipk|f885ae5b63b717b13a696f3b957982615077a98cc09b0f19df4ba75bf9a15846
EOF
}

log() { printf '[%s] %s\n' "$PLUGIN_NAME" "$*"; }
die() { printf '[%s] ERROR: %s\n' "$PLUGIN_NAME" "$*" >&2; exit 1; }

cleanup() {
	[ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR"
	if [ "$LOCK_ACQUIRED" -eq 1 ]; then
		rm -f "$LOCK_DIR/pid"
		rmdir "$LOCK_DIR" 2>/dev/null || true
		LOCK_ACQUIRED=0
	fi
}

acquire_lock() {
	mkdir -p "$(dirname "$LOCK_DIR")"
	if ! mkdir "$LOCK_DIR" 2>/dev/null; then
		if [ -f "$LOCK_DIR/pid" ]; then
			old_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
			if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
				die "another install/uninstall process (pid=$old_pid) is running"
			fi
		fi
		rm -rf "$LOCK_DIR"
		mkdir "$LOCK_DIR" || die "unable to acquire lock $LOCK_DIR"
	fi
	LOCK_ACQUIRED=1
	trap cleanup EXIT HUP INT TERM
	printf '%s\n' "$$" > "$LOCK_DIR/pid"
}

pkg_installed() { opkg status "$1" 2>/dev/null | grep -q '^Status: install .* installed$'; }
pkg_version() { opkg status "$1" 2>/dev/null | awk '/^Version: / { print $2; exit }'; }
avail_kb() { target="$1"; [ -d "$target" ] || target="/"; df -k "$target" 2>/dev/null | awk 'END { print $(NF-2) }'; }
detect_arch() { opkg print-architecture 2>/dev/null | awk -v t="$TARGET_ARCH" '$1=="arch" && $2==t { f=1 } END { exit(f ? 0 : 1) }'; }
verify_sha256() { [ "$(sha256sum "$1" | awk '{ print $1 }')" = "$2" ]; }

download_url_for() {
	[ -n "$BASE_URL" ] && { printf '%s/%s\n' "${BASE_URL%/}" "$1"; return; }
	raw="https://github.com/${REPO_SLUG}/releases/download/${RELEASE_TAG}/$1"
	[ -n "$GH_PROXY" ] && printf '%s/%s\n' "${GH_PROXY%/}" "$raw" || printf '%s\n' "$raw"
}

download_file() {
	url="$1"
	dest="$2"
	if [ "$ALLOW_INSECURE_SSL" = "1" ]; then
		set -- --no-check-certificate
	else
		set --
	fi
	attempt=1
	while [ "$attempt" -le 3 ]; do
		if command -v wget >/dev/null 2>&1; then
			if wget --version 2>/dev/null | grep -qi 'GNU Wget'; then
				wget -nv -4 "$@" --connect-timeout=15 --read-timeout=30 -t 1 -O "$dest" "$url" && return 0
			else
				wget -q "$@" -T 30 -O "$dest" "$url" && return 0
			fi
		elif command -v uclient-fetch >/dev/null 2>&1; then
			uclient-fetch -q "$@" -T 30 -O "$dest" "$url" && return 0
		else
			die "neither wget nor uclient-fetch is available"
		fi
		rm -f "$dest"
		[ "$attempt" -lt 3 ] && { log "download attempt $attempt/3 failed, retrying ..."; sleep 2; }
		attempt=$((attempt + 1))
	done
	return 1
}

preflight() {
	[ "$(id -u)" -eq 0 ] || die "must run as root"
	command -v opkg >/dev/null 2>&1 || die "opkg not found"
	command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found"
	detect_arch || die "unsupported architecture; requires ${TARGET_ARCH}"
	log "arch check OK: ${TARGET_ARCH}"

	pkg_installed kmod-tun || die "missing required package: kmod-tun"
	[ -c /dev/net/tun ] || die "missing /dev/net/tun device"
	pkg_installed luci-lua-runtime || die "missing required package: luci-lua-runtime"
	log "system prerequisites OK: kmod-tun, /dev/net/tun, luci-lua-runtime"

	ov_kb=$(avail_kb /overlay)
	tmp_kb=$(avail_kb /tmp)
	log "available space: /overlay=${ov_kb}KB, /tmp=${tmp_kb}KB"
	[ "${ov_kb:-0}" -ge "$MIN_OVERLAY_KB" ] || die "insufficient /overlay space (${ov_kb}KB < ${MIN_OVERLAY_KB}KB)"
	[ "${tmp_kb:-0}" -ge "$MIN_TMP_KB" ] || die "insufficient /tmp space (${tmp_kb}KB < ${MIN_TMP_KB}KB)"
}

refresh_luci() {
	rm -f /tmp/luci-indexcache.* /tmp/luci-indexcache 2>/dev/null || true
	rm -rf /tmp/luci-modulecache/ 2>/dev/null || true
	[ -x /etc/init.d/rpcd ] && /etc/init.d/rpcd reload >/dev/null 2>&1 || true
}

verify_installed() {
	for pkg in luci-compat easytier luci-app-easytier luci-i18n-easytier-zh-cn; do
		pkg_installed "$pkg" || die "verification failed: package $pkg not installed"
	done
	for bin in /usr/bin/easytier-core /usr/bin/easytier-cli /etc/init.d/easytier; do
		[ -x "$bin" ] || die "verification failed: $bin missing"
	done
	log "verified: $(/usr/bin/easytier-core -V 2>&1 | head -n 1)"
	log "verified: $(/usr/bin/easytier-cli -V 2>&1 | head -n 1)"
}

reverse_words() {
	rev=""
	for w in $1; do rev="$w${rev:+ $rev}"; done
	printf '%s\n' "$rev"
}

save_state() {
	mkdir -p "$STATE_DIR"
	merged=$([ -f "$STATE_FILE" ] && awk '/^OWNED_PKGS=/ { sub(/^OWNED_PKGS=/, ""); print }' "$STATE_FILE" 2>/dev/null || true)
	for p in $1; do
		case " $merged " in
			*" $p "*) ;;
			*) merged="${merged:+$merged }$p" ;;
		esac
	done
	cat > "${STATE_FILE}.tmp" <<EOF
PLUGIN_NAME=${PLUGIN_NAME}
PLUGIN_VERSION=${PLUGIN_VERSION}
RELEASE_TAG=${RELEASE_TAG}
OWNED_PKGS=${merged}
UPDATED_AT=$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date '+%s')
EOF
	mv "${STATE_FILE}.tmp" "$STATE_FILE"
}

rollback_pkgs() {
	for p in $(reverse_words "$1"); do
		pkg_installed "$p" && opkg remove "$p" >/dev/null 2>&1 || true
	done
}

do_check() {
	preflight
	package_list | while IFS='|' read -r pkg ver skip_if_inst file _sha; do
		if pkg_installed "$pkg"; then
			cur=$(pkg_version "$pkg")
			log "package $pkg: installed ($cur)"
		else
			log "package $pkg: will install ($ver <- $file)"
		fi
	done
	log "preflight check PASSED (no changes made)"
}

do_install() {
	acquire_lock
	preflight

	WORK_DIR=$(mktemp -d /tmp/easytier-install.XXXXXX)
	plan_file="$WORK_DIR/plan.txt"
	: > "$plan_file"
	new_pkgs=""

	while IFS='|' read -r pkg ver skip_if_inst file sha; do
		if pkg_installed "$pkg"; then
			cur=$(pkg_version "$pkg")
			if [ "$skip_if_inst" = "1" ] || [ "$cur" = "$ver" ]; then
				log "skip $pkg (already installed: $cur)"
				continue
			fi
		else
			new_pkgs="${new_pkgs:+$new_pkgs }$pkg"
		fi
		printf '%s|%s|%s\n' "$pkg" "$file" "$sha" >> "$plan_file"
	done <<EOF
$(package_list)
EOF

	if [ ! -s "$plan_file" ]; then
		log "all packages for ${PLUGIN_NAME} ${PLUGIN_VERSION} are already installed"
		verify_installed
		return 0
	fi

	set --
	while IFS='|' read -r pkg file sha; do
		url=$(download_url_for "$file")
		dest="$WORK_DIR/$file"
		log "downloading $file ..."
		download_file "$url" "$dest" || die "download failed: $url"
		verify_sha256 "$dest" "$sha" || die "sha256 mismatch for $file"
		log "sha256 OK: $file"
		set -- "$@" "$dest"
	done < "$plan_file"

	log "installing packages via opkg (offline, no opkg update) ..."
	if ! opkg install "$@"; then
		log "opkg install failed; rolling back newly installed packages ..."
		rollback_pkgs "$new_pkgs"
		die "installation failed and rolled back"
	fi

	save_state "$new_pkgs"
	refresh_luci
	verify_installed
	log "installation complete! LuCI path: /cgi-bin/luci/admin/vpn/easytier (service defaults to disabled)"
}

do_uninstall() {
	acquire_lock
	[ "$(id -u)" -eq 0 ] || die "must run as root"
	if [ -x /etc/init.d/easytier ]; then
		/etc/init.d/easytier stop >/dev/null 2>&1 || true
		/etc/init.d/easytier disable >/dev/null 2>&1 || true
	fi
	owned=$([ -f "$STATE_FILE" ] && awk '/^OWNED_PKGS=/ { sub(/^OWNED_PKGS=/, ""); print }' "$STATE_FILE" 2>/dev/null || true)
	[ -n "$owned" ] || owned="easytier luci-app-easytier luci-i18n-easytier-zh-cn"
	for p in $(reverse_words "$owned"); do
		if pkg_installed "$p"; then
			log "removing $p ..."
			opkg remove "$p" || die "failed to remove $p"
		fi
	done
	rm -f "$STATE_FILE"
	refresh_luci
	log "uninstall complete"
}

case "${1:-}" in
	""|"--install") do_install ;;
	"--check") do_check ;;
	"--uninstall") do_uninstall ;;
	"-h"|"--help")
		printf 'Usage: sh %s [--check | --uninstall | --help]\n' "$0"
		printf 'Env:   GH_PROXY=https://... | BASE_URL=https://... | ALLOW_INSECURE_SSL=1\n'
		;;
	*) die "unknown argument: $1 (use --help)" ;;
esac
