#!/bin/bash
# Armbian customize-image.sh — runs INSIDE the target chroot (so "/" is the rootfs).
# v1.3 (pure Armbian): v1.2 forensic hooks + the Armbian-layer fixes proven during
# v1.2 debugging. This build deliberately contains NO Waydroid packages/images/
# services — Waydroid is a separate optional layer. Retained fixes:
#   - build-info with IMAGE_VERSION=v1.3
#   - journald persistent + machine-id normalization
#   - journal-mirror / shutdown-snapshot / auto-diag services (auto-diag no 30s pause)
#   - CMA 192M + 1080p default in armbianEnv.txt
#   - DHCP on end0 so a fresh flash gets network (v1.2 had none → first boot offline)
# args: $1=RELEASE $2=LINUXFAMILY $3=BOARD $4=BUILD_DESKTOP $5=ARCH

RELEASE=$1
LINUXFAMILY=$2
BOARD=$3

log(){ echo "[customize-image] $*"; }

# ------------------------------------------------------------------
# 0) build-info — record who/when, plus the image version so a running
#    system can report which hardened build it is.
# ------------------------------------------------------------------
BUILDER_GITHUB="${BUILDER_GITHUB:-PenguinShell08}"
BUILD_TIME_STAMP="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
cat > /etc/build-info <<EOF
BUILDER_GITHUB=${BUILDER_GITHUB}
BUILD_TIME=${BUILD_TIME_STAMP}
BOARD=${BOARD}
RELEASE=${RELEASE}
IMAGE_VERSION=v1.3
EOF
chmod 644 /etc/build-info
log "build-info: builder=${BUILDER_GITHUB} time=${BUILD_TIME_STAMP} ver=v1.3"

# ------------------------------------------------------------------
# 1) journald: force persistent storage  +  ensure journal dir exists
# ------------------------------------------------------------------
install -d -m 755 /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/90-persistent.conf <<'EOF'
[Journal]
Storage=persistent
EOF
install -d -m 755 /var/log/journal
log "journald persistent configured"

# ------------------------------------------------------------------
# 2) machine-id: normalize to exactly 32 hex chars (no hyphens).
# ------------------------------------------------------------------
MID="$(cat /etc/machine-id 2>/dev/null | tr -cd '0-9a-fA-F')"
if [ "${#MID}" -ne 32 ]; then
  MID="$(tr -dc '0-9a-f' < /dev/urandom 2>/dev/null | head -c 32)"
  [ "${#MID}" -ne 32 ] && MID="$(cat /proc/sys/kernel/random/uuid | tr -d '-')"
fi
printf '%s\n' "$MID" > /etc/machine-id
chmod 444 /etc/machine-id
log "machine-id=$(cat /etc/machine-id)"

# ------------------------------------------------------------------
# 3) journal-mirror.service — append live journal to a plain text file
# ------------------------------------------------------------------
cat > /etc/systemd/system/journal-mirror.service <<'EOF'
[Unit]
Description=Mirror journal to plain text file
DefaultDependencies=no
After=systemd-journald.service
Before=shutdown.target

[Service]
Type=simple
ExecStart=/bin/sh -c 'exec /usr/bin/journalctl -f -n all >> /root/journal-live.txt 2>&1'

[Install]
WantedBy=sysinit.target
EOF

# ------------------------------------------------------------------
# 4) shutdown-snapshot.service — full state snapshot at reboot/shutdown
# ------------------------------------------------------------------
cat > /etc/systemd/system/shutdown-snapshot.service <<'EOF'
[Unit]
Description=Snapshot full boot log at shutdown instant
DefaultDependencies=no
After=systemd-journald.socket
Before=shutdown.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/true
ExecStop=/bin/sh -c '{ echo "--- $(date)"; echo "---MOUNT---"; mount | grep -E "mmcblk|/var" ; echo "---JOURNAL-DIR---"; ls -la /var/log/journal/ 2>&1; echo "---JOURNAL-TAIL---"; /usr/bin/journalctl -b --no-pager -n 120 2>&1; echo "---DMESG-TAIL---"; /bin/dmesg 2>&1 | tail -60; } > /var/log/shutdown-snapshot.txt 2>&1'

[Install]
WantedBy=sysinit.target
EOF

# ------------------------------------------------------------------
# 5) auto-diag — on-screen diagnostics each boot. NO 30s pause (was
#    slowing boot); still writes the full boot log to /root/loop-diag.txt
#    and prints to tty1 for photographability.
# ------------------------------------------------------------------
install -d -m 755 /usr/local/sbin
cat > /usr/local/sbin/auto-diag.sh <<'EOF'
#!/bin/bash
# Mirror everything to the screen (tty1) so it is visible + photographable.
exec > /dev/tty1 2>&1 < /dev/null
clear 2>/dev/null || true
echo "============================================================"
echo " [auto-diag]  boot  $(date -Is 2>/dev/null || date)"
echo " machine-id : $(cat /etc/machine-id 2>/dev/null)"
echo " image ver  : $(grep -m1 '^IMAGE_VERSION=' /etc/build-info 2>/dev/null | cut -d= -f2)"
echo " built by   : $(grep -m1 '^BUILDER_GITHUB=' /etc/build-info 2>/dev/null | cut -d= -f2)"
echo " journal files on card : $(find /var/log/journal -type f 2>/dev/null | wc -l)"
echo "============================================================"
echo
echo "=== [auto-diag] previous boot: reboot trigger lines ==="
journalctl -b -1 --no-pager 2>/dev/null | grep -iE "reboot|shutdown|panic|oops|watchdog|hwmon|thermal|voltage|regulator|mmc|ext4|under-voltage|critical" | tail -30
echo
if [ -r /var/log/shutdown-snapshot.txt ]; then
  echo "=== [auto-diag] SHUTDOWN SNAPSHOT (written at reboot instant) ==="
  cat /var/log/shutdown-snapshot.txt
fi
echo
if [ -r /root/journal-live.txt ]; then
  echo "=== [auto-diag] live-mirror: reboot trigger lines ==="
  grep -iE "reboot|shutdown|panic|oops|watchdog|hwmon|thermal|voltage|regulator|mmc|ext4|under-voltage|critical" /root/journal-live.txt 2>/dev/null | tail -20
fi
echo
echo "=== [auto-diag] appending full boot log to /root/loop-diag.txt ==="
{ echo "##### boot $(date -Is 2>/dev/null || date) #####"; journalctl -b --no-pager 2>/dev/null; } >> /root/loop-diag.txt 2>&1
echo
echo ">>> auto-diag done (no pause) <<<"
EOF
chmod 755 /usr/local/sbin/auto-diag.sh
cat > /etc/systemd/system/auto-diag.service <<'EOF'
[Unit]
Description=On-screen auto diagnostic (reboot-loop forensics)
After=multi-user.target systemd-journald.service local-fs.target
Before=shutdown.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/auto-diag.sh
[Install]
WantedBy=multi-user.target
EOF

# ------------------------------------------------------------------
# 6) default.target — ensure it points at multi-user.target
# ------------------------------------------------------------------
ln -sf /lib/systemd/system/multi-user.target /etc/systemd/system/default.target

# ==================================================================
# v1.3 PURE-ARMBIAN FIXES — persist the Armbian-layer fixes proven
# during v1.2 debugging. No Waydroid is installed in this image.
# ==================================================================

# ------------------------------------------------------------------
# 7) CMA 192M + 1080p default in /boot/armbianEnv.txt. The file is
#    already written by the build at this point; edit only the
#    extraargs/disp_mode lines, never touch rootdev/rootfstype.
# ------------------------------------------------------------------
AE=/boot/armbianEnv.txt
if [ -f "$AE" ]; then
  # disp_mode: replace if present, else append
  if grep -q '^disp_mode=' "$AE"; then
    sed -i 's/^disp_mode=.*/disp_mode=1920x1080p60/' "$AE"
  else
    echo 'disp_mode=1920x1080p60' >> "$AE"
  fi
  # extraargs: append cma=192M if not already there (keep existing args)
  if grep -q '^extraargs=' "$AE"; then
    grep -q 'cma=192M' "$AE" || sed -i 's/^extraargs=/extraargs=video=HDMI-A-1:1920x1080@60 /' "$AE"
    # ensure cma present (the sed above may have only added video; add cma)
    grep -q 'cma=192M' "$AE" || sed -i '/^extraargs=/ s/$/ cma=192M/' "$AE"
  else
    echo 'extraargs=video=HDMI-A-1:1920x1080@60 cma=192M' >> "$AE"
  fi
  log "armbianEnv.txt: cma=192M + 1080p set"
else
  log "WARN: /boot/armbianEnv.txt not found, skip CMA"
fi

# ------------------------------------------------------------------
# 8) Network: default to DHCP on end0 so a fresh flash gets network
#    without manual config (v1.2 had none → first boot offline).
# ------------------------------------------------------------------
cat > /etc/systemd/network/10-end0.network <<'EOF'
[Match]
Name=end0

[Network]
DHCP=yes
EOF
log "network: 10-end0.network DHCP configured"

# ------------------------------------------------------------------
# enable units. systemctl offline creates *.wants symlinks; fall back
# to manual symlinks so it is robust inside a chroot.
# ------------------------------------------------------------------
enable_unit(){
  local u="$1"
  if systemctl enable "$u" >/dev/null 2>&1; then
    log "enabled $u (systemctl)"
  else
    log "systemctl enable $u failed; creating symlink manually"
  fi
}
enable_unit journal-mirror.service
enable_unit shutdown-snapshot.service
enable_unit auto-diag.service
install -d -m 755 /etc/systemd/system/sysinit.target.wants
ln -sf ../journal-mirror.service    /etc/systemd/system/sysinit.target.wants/journal-mirror.service
ln -sf ../shutdown-snapshot.service /etc/systemd/system/sysinit.target.wants/shutdown-snapshot.service
install -d -m 755 /etc/systemd/system/multi-user.target.wants
ln -sf ../auto-diag.service         /etc/systemd/system/multi-user.target.wants/auto-diag.service

log "DONE v1.3 pure-armbian (RELEASE=$RELEASE BOARD=$BOARD)"
