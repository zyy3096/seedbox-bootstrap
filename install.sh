#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
die() { printf '%s\n' "$*" >&2; exit 1; }
[[ $EUID == 0 && $# -le 1 ]] || die 'Usage: sudo bash install.sh [/PT]'
mount=/PT
if (($#)); then mount=$1; fi
mount=$(realpath -e -- "$mount") || die 'PT mount path does not exist.'
[[ $mount =~ ^/[a-zA-Z0-9/_-]+$ && $mount != / ]] || die 'Invalid PT mount path.'
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 24.04 && $(uname -m) == x86_64 ]] ||
    die 'Ubuntu 24.04 x86-64-v3 is required.'
/lib64/ld-linux-x86-64.so.2 --help | grep -F 'x86-64-v3 (supported' >/dev/null ||
    die 'CPU does not support x86-64-v3.'
exec 9>/run/lock/seedbox-bootstrap.lock
flock -n 9 || die 'Another install is running.'

unit=seedbox-qbittorrent.service
account=seedbox-qb
state=/var/lib/seedbox-qbittorrent
binary=/usr/local/lib/seedbox/qbittorrent-nox
systemctl list-unit-files '*qbittorrent*' --no-legend |
    awk -v unit="$unit" '$1 != unit && $1 ~ /\.service$/ {found=1} END {exit found}' ||
    die 'Existing qBittorrent service detected. Use this installer on a fresh system.'
if pgrep -x qbittorrent-nox >/dev/null && ! systemctl is-active --quiet "$unit"; then
    die 'Existing qBittorrent process detected.'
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
apt-get update
apt-get install -y --no-install-recommends acl curl ca-certificates "linux-headers-$(uname -r)"
qb_url='https://raw.githubusercontent.com/SAGIRIxr/Seedbox-Components-P/92e09e03ccba0c0b0d5f621b44a2c3b2221452d9/Torrent%20Clients/qBittorrent/x86_64/qBittorrent-5.0.5%20-%20libtorrent-v1.2.20%20-%20x64_v3/qbittorrent-nox'
bbr_url='https://raw.githubusercontent.com/jerry048/Dedicated-Seedbox/a72ac50371d3b35f03d9a45d6fc27a51aaf8e9ad/lib/components/bbr/BBRInstall.sh'
curl -fLsS --retry 3 "$qb_url" -o "$work/qb"
chmod 755 "$work/qb"
[[ $("$work/qb" --version) == *'v5.0.5' ]] || die 'Unexpected qBittorrent version.'
curl -fLsS --retry 3 "$bbr_url" -o "$work/bbr.sh"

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
    bash "$work/bbr.sh" --algo bbrx
fi
[[ $(sysctl -n net.ipv4.tcp_congestion_control) == bbrx ]] || die 'BBRx did not activate.'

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
if [[ ! -e $conf ]]; then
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
WebUI\\Address=127.0.0.1
WebUI\\Port=8080
CONFIG
    install -m 600 -o "$account" -g "$account" "$work/qb.conf" "$conf"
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
        exit 0
    fi
    sleep 1
done
die "WebUI did not respond. Run: journalctl -u $unit -n 50"
