#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
trap 'printf "Seedbox Bootstrap failed at line %s (exit %s).\n" "$LINENO" "$?" >&2' ERR
die() { printf '%s\n' "$*" >&2; exit 1; }
[[ $EUID == 0 && $# -le 1 ]] || die 'Usage: sudo bash install.sh [/PT]'
printf 'Starting Seedbox Bootstrap preflight.\n'
mount=/PT
if (($#)); then mount=$1; fi
mount=$(realpath -e -- "$mount") || die 'PT mount path does not exist.'
vendor=$(dirname -- "$(realpath -e -- "$0")")/vendor
[[ $mount =~ ^/[a-zA-Z0-9/_-]+$ && $mount != / ]] || die 'Invalid PT mount path.'
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 24.04 && $(uname -m) == x86_64 ]] ||
    die 'Ubuntu 24.04 x86_64 is required.'
exec 9>/run/lock/seedbox-bootstrap.lock
flock -n 9 || die 'Another install is running.'

unit=seedbox-qbittorrent.service
account=seedbox-qb
state=/var/lib/seedbox-qbittorrent
binary=/usr/local/lib/seedbox/qbittorrent-nox
reuse_qb=false
service_units=$(systemctl list-unit-files --type=service --no-legend --no-pager) ||
    die 'Could not list systemd services.'
other_qb_units=$(awk -v unit="$unit" '$1 != unit && tolower($1) ~ /qbittorrent.*\.service$/ {print $1}' <<< "$service_units")
if [[ -n $other_qb_units ]]; then
    reuse_qb=true
    printf 'Using the existing qBittorrent service configuration:\n%s\n' "$other_qb_units"
elif pgrep -x qbittorrent-nox >/dev/null && ! systemctl is-active --quiet "$unit"; then
    reuse_qb=true
    printf 'Using the existing qBittorrent process.\n'
fi
if [[ $reuse_qb == false ]]; then
    /lib64/ld-linux-x86-64.so.2 --help | grep -F 'x86-64-v3 (supported' >/dev/null ||
        die 'CPU does not support x86-64-v3.'
fi
source_dev=$(findmnt -n --mountpoint "$mount" -o SOURCE) || die "Mount $mount first."
findmnt --fstab --mountpoint "$mount" >/dev/null || die "Register $mount in /etc/fstab."
[[ -b $source_dev ]] || die 'A local block device is required for the PT mount.'
devices=$(lsblk -snrpo NAME,TYPE "$source_dev" | sort -u)
while read -r dev type; do
    block=$(basename "$dev")
    if [[ $type == part ]]; then
        read -r start <"/sys/class/block/$block/start"
        [[ $start =~ ^[0-9]+$ ]] && ((start % 8 == 0)) || die "4 KiB misalignment: $dev"
    fi
    for offset in /sys/class/block/"$block"/md/dev-*/offset; do
        [[ -f $offset ]] || continue
        read -r sectors <"$offset"
        ((sectors % 8 == 0)) || die "4 KiB misalignment: $offset"
    done
done <<< "$devices"
printf 'PT mount checked: %s on %s\n' "$source_dev" "$mount"
for policy in /sys/devices/system/cpu/cpufreq/policy*; do
    grep -qw performance "$policy/scaling_available_governors" || die 'Performance governor unavailable.'
done

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export DEBIAN_FRONTEND=noninteractive
(cd "$vendor" && sha256sum --check SHA256SUMS) || die 'Vendor files are missing or damaged. Clone the whole repository.'
packages=(ca-certificates "linux-headers-$(uname -r)")
if [[ $reuse_qb == false ]]; then
    packages+=(acl curl python3)
else
    export NEEDRESTART_SUSPEND=1
fi
apt-get update
apt-get install -y --no-install-recommends "${packages[@]}"
if [[ $reuse_qb == false ]]; then
    install -m 755 "$vendor/qb/qbittorrent-nox" "$work/qb"
    [[ $("$work/qb" --version) == *'v5.0.5' ]] || die 'Unexpected qBittorrent version.'
fi

cat >/etc/systemd/system/seedbox-cpu-performance.service <<'UNIT'
[Unit]
Description=Set CPU governor to performance
After=ondemand.service power-profiles-daemon.service tuned.service
[Service]
Type=oneshot
ExecStart=/bin/sh -ec 'for p in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do echo performance > "$p"; done'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable seedbox-cpu-performance.service
systemctl restart seedbox-cpu-performance.service
for governor in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
    [[ $(<"$governor") == performance ]] || die "Could not set performance: $governor"
done

if [[ $(sysctl -n net.ipv4.tcp_congestion_control) != bbrx ]] ||
   ! grep -qx tcp_bbrx /etc/modules-load.d/90-bbr-congestion-control.conf 2>/dev/null ||
   ! grep -qx 'net.ipv4.tcp_congestion_control = bbrx' /etc/sysctl.d/90-bbr-congestion-control.conf 2>/dev/null; then
    bash "$vendor/BBRInstall.sh" --algo bbrx --raw-base "$vendor"
fi
[[ $(sysctl -n net.ipv4.tcp_congestion_control) == bbrx ]] || die 'BBRx did not activate.'

if [[ $reuse_qb == true ]]; then
    printf 'Ready: PT alignment verified, CPU performance mode and BBRx enabled. Existing qBittorrent retained.\n'
    exit 0
fi

if ! id "$account" >/dev/null 2>&1; then
    useradd --system --user-group --home-dir "$state" --shell /usr/sbin/nologin "$account"
fi
install -d -m 755 "$(dirname "$binary")"
if ! cmp -s "$work/qb" "$binary"; then
    install -m 755 "$work/qb" "$binary.new"
    mv -f "$binary.new" "$binary"
fi
install -d -m 750 -o "$account" -g "$account" "$state" "$state/config" "$state/config/qBittorrent"
if ! runuser -u "$account" -- test -w "$mount" ||
   ! runuser -u "$account" -- test -x "$mount"; then
    setfacl -m "u:$account:rwx" -- "$mount" ||
        die "Grant $account write and traverse access to $mount."
fi
runuser -u "$account" -- test -w "$mount" &&
    runuser -u "$account" -- test -x "$mount" || die "$account cannot access $mount"
conf="$state/config/qBittorrent/qBittorrent.conf"
pending=/etc/seedbox-qbittorrent.initial-password
web_password=
if [[ ! -e $conf ]]; then
    web_password=$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')
    web_hash=$(python3 -c '
import base64
import hashlib
import secrets
import sys

password = sys.stdin.buffer.readline().rstrip(b"\n")
salt = secrets.token_bytes(16)
key = hashlib.pbkdf2_hmac("sha512", password, salt, 100000, dklen=64)
print((base64.b64encode(salt) + b":" + base64.b64encode(key)).decode("ascii"))
' <<< "$web_password")
    cat >"$work/qb.conf" <<CONFIG
[Application]
MemoryWorkingSetLimit=10240
[BitTorrent]
Session\\DefaultSavePath=$mount/
Session\\TempPathEnabled=false
Session\\DiskCacheSize=10240
Session\\Port=55000
[LegalNotice]
Accepted=true
[Preferences]
WebUI\\Address=0.0.0.0
WebUI\\Port=8080
WebUI\\Username=admin
WebUI\\Password_PBKDF2="@ByteArray($web_hash)"
CONFIG
    printf '%s\n' "$web_password" >"$pending"
    install -m 600 -o "$account" -g "$account" "$work/qb.conf" "$conf"
elif [[ -f $pending ]]; then
    read -r web_password <"$pending"
fi
cat >"/etc/systemd/system/$unit" <<UNIT
[Unit]
Description=Seedbox qBittorrent
Wants=network-online.target
After=network-online.target
RequiresMountsFor=$mount
ConditionPathIsMountPoint=$mount
[Service]
User=$account
Group=$account
Environment=HOME=$state
Environment=XDG_CONFIG_HOME=$state/config
WorkingDirectory=$state
ExecStart=$binary
LimitNOFILE=512000
Restart=on-failure
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now "$unit"
for ((attempt=0; attempt<20; attempt++)); do
    if systemctl is-active --quiet "$unit" &&
       curl -fsS --max-time 2 http://127.0.0.1:8080/ >/dev/null; then
        printf 'Ready: qBittorrent 5.0.5, BBRx, and CPU performance mode.\n'
        if [[ -n $web_password ]]; then
            python3 -c '
import sys
import urllib.parse
import urllib.request

base = "http://127.0.0.1:8080"
data = urllib.parse.urlencode({"username": "admin", "password": sys.stdin.readline().rstrip("\n")})
request = urllib.request.Request(base + "/api/v2/auth/login", data.encode(), {"Referer": base + "/"})
with urllib.request.urlopen(request, timeout=5) as response:
    if response.read().strip() != b"Ok.":
        sys.exit("WebUI rejected the generated password.")
' <<< "$web_password"
            web_host=$(ip -4 route get 1.1.1.1 2>/dev/null |
                awk '{for (i=1; i<NF; i++) if ($i=="src") {print $(i+1); exit}}') || web_host=
            printf 'WebUI: http://%s:8080/\nUsername: admin\nPassword: %s\n' \
                "${web_host:-SERVER_IP}" "$web_password"
            rm -f -- "$pending"
        else
            printf 'Existing WebUI settings and credentials were preserved.\n'
        fi
        exit 0
    fi
    sleep 1
done
die "WebUI did not respond. Run: journalctl -u $unit -n 50"
