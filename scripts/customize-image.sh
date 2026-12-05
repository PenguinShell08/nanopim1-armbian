#!/bin/bash
# Armbian customize-image.sh — runs INSIDE the target chroot (so "/" is the rootfs).
# v1.3: v1.2 forensic hooks + hardening of every runtime fix proven on the M1
# (CMA 192M, cgroup:rw LXC template, dbus-session-bus fix, waydroid autostart,
# linger, DHCP network, preinstalled waydroid packages). args:
# $1=RELEASE $2=LINUXFAMILY $3=BOARD $4=BUILD_DESKTOP $5=ARCH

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
# 5) auto-diag — on-screen diagnostics each boot. v1.3: NO 30s pause
#    (was slowing boot); still writes the full boot log to
#    /root/loop-diag.txt and prints to tty1 for photographability.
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
# v1.3 HARDENING — persist every runtime fix proven on the M1 so a
# fresh flash is usable out of the box (board has no internet).
# ==================================================================

# ------------------------------------------------------------------
# 7) Preinstall Waydroid + display stack. waydroid lives in
#    trixie-backports (already in debian.sources by default); pull it
#    explicitly from backports. dbus-x11 is deliberately NOT installed
#    (we bypass libdbus autolaunch via an explicit session-bus address).
# ------------------------------------------------------------------
apt-get update -o Acquire::Retries=3 >/dev/null 2>&1
apt-get install -y -t trixie-backports waydroid >/dev/null 2>&1
apt-get install -y cage wlr-randr lxc python3-dbus >/dev/null 2>&1
log "packages installed: waydroid/cage/wlr-randr/lxc/python3-dbus (rc=$?)"

# ------------------------------------------------------------------
# 8) CMA 192M + 1080p default in /boot/armbianEnv.txt. The file is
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
# 9) LXC config template: cgroup MUST be rw. The shipped template has
#    cgroup:ro; Android's createProcessGroup then fails read-only →
#    boot loop. Edit the template so every regenerated config is rw.
#    (memory.max=1536M / oom.group=1 / lima are already in the template.)
# ------------------------------------------------------------------
CFG_BASE=/usr/lib/waydroid/data/configs/config_base
if [ -f "$CFG_BASE" ]; then
  sed -i 's/^lxc.mount.auto = cgroup:ro sys:ro proc/lxc.mount.auto = cgroup:rw sys:ro proc/' "$CFG_BASE"
  grep -q 'cgroup:rw' "$CFG_BASE" && log "config_base: cgroup:rw set" || log "WARN: config_base cgroup edit failed"
else
  log "WARN: config_base template not found (waydroid install failed?)"
fi

# ------------------------------------------------------------------
# 10) Preinstall the Waydroid launch scripts + systemd units. These
#     are the proven v2 versions: clean_launch.sh fixes the dbus-launch
#     crash (explicit session bus + fallback daemon + linger + graceful
#     SIGTERM), policy_watchdog.sh keeps the status bar visible.
# ------------------------------------------------------------------
cat > /root/clean_launch.sh <<'WDL_EOF'
#!/bin/bash
# Canonical Waydroid launch for NanoPi M1. All props persisted in waydroid.prop + base.prop.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/system/bin

# Ensure root has linger so systemd --user (and the session bus /run/user/0/bus)
# starts at boot and persists without a login session. Idempotent.
loginctl enable-linger root >/dev/null 2>&1

sysctl -w vm.min_free_kbytes=16384 vm.watermark_scale_factor=10 vm.swappiness=100 vm.oom_kill_allocating_task=1 >/dev/null 2>&1
waydroid session stop 2>/dev/null
waydroid container stop 2>/dev/null
sleep 2
# Graceful first, then force. Repeated SIGKILL of cage leaks GPU dmabuf (needs reboot
# to recover); giving SIGTERM a moment lets cage/lxc release buffers cleanly.
pkill -TERM -x cage 2>/dev/null
pkill -TERM -x lxc-start 2>/dev/null
sleep 1
pkill -9 -x cage 2>/dev/null
pkill -9 -x lxc-start 2>/dev/null
# Clean up any leftover dedicated session-bus daemon from a crashed previous run.
pkill -f 'dbus-daemon.*waydroid-session-bus' 2>/dev/null
sleep 2
rm -f /run/user/0/wayland-0*
mkdir -p /run/user/0/pulse
chmod 700 /run/user/0
touch /run/user/0/pulse/native
export XDG_RUNTIME_DIR=/run/user/0
export WLR_RENDERER=gles2
export GALLIUM_DRIVER=lima

# Make the session bus reachable WITHOUT relying on libdbus autolaunch.
# Autolaunch needs X11 $DISPLAY and the dbus-launch binary (dbus-x11), neither of
# which is available here → dbus.SessionBus() dies with "dbus-launch terminated
# abnormally", crashing cage and looping. Fix: export an explicit address, verified
# reachable; if the systemd user bus is down, spawn a dedicated per-run bus.
WD_FB_BUS_PID=""
cleanup_fb_bus() { [ -n "$WD_FB_BUS_PID" ] && kill "$WD_FB_BUS_PID" 2>/dev/null; }
trap cleanup_fb_bus EXIT
ensure_session_bus() {
  local i
  for i in 1 2 3; do
    if [ -S /run/user/0/bus ] && \
       env -i PATH="$PATH" XDG_RUNTIME_DIR=/run/user/0 \
           DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/0/bus" \
           python3 -c "import dbus; dbus.SessionBus()" 2>/dev/null; then
      export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/0/bus"
      return 0
    fi
    sleep 1
  done
  local sock=/run/user/0/waydroid-session-bus
  rm -f "$sock"
  dbus-daemon --session --address="unix:path=$sock" --nofork --nopidfile \
              --syslog-only >/dev/null 2>&1 &
  WD_FB_BUS_PID=$!
  sleep 1
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$sock"
}
ensure_session_bus

nohup cage -- waydroid show-full-ui > /root/cage.log 2>&1 &
CAGE_PID=$!
for i in $(seq 1 40); do
  if wlr-randr --output HDMI-A-1 --mode 1920x1080 >/dev/null 2>&1; then echo "switch OK"; break; fi
  sleep 1
done
# Watchdog: keep sshd alive, drop caches / kill background if host memory very low
( while true; do
    a=$(free -m | awk 'NR==2{print $7}')
    if [ -n "$a" ] && [ "$a" -lt 50 ] 2>/dev/null; then
      sync; echo 3 > /proc/sys/vm/drop_caches
      lxc-attach -P /var/lib/waydroid/lxc -n waydroid -- am kill-all >/dev/null 2>&1
    fi
    systemctl is-active ssh >/dev/null 2>&1 || systemctl restart ssh
    sleep 4
  done ) >/dev/null 2>&1 &
# After boot: provision device + reset policy_control (status bar visible).
( for i in $(seq 1 90); do
    b=$(lxc-attach -P /var/lib/waydroid/lxc -n waydroid -- getprop sys.boot_completed 2>/dev/null | tr -d '\n')
    if [ "$b" = "1" ]; then
      lxc-attach -P /var/lib/waydroid/lxc -n waydroid --uid 2000 --gid 2000 -- settings put global device_provisioned 1 >/dev/null 2>&1
      lxc-attach -P /var/lib/waydroid/lxc -n waydroid -- pm disable --user 0 org.lineageos.settingsconfig >/dev/null 2>&1
      lxc-attach -P /var/lib/waydroid/lxc -n waydroid --uid 2000 --gid 2000 -- settings put global policy_control null >/dev/null 2>&1
      break
    fi
    sleep 2
  done ) >/dev/null 2>&1 &

wait $CAGE_PID
WDL_EOF
chmod +x /root/clean_launch.sh

cat > /root/policy_watchdog.sh <<'PWD_EOF'
#!/bin/bash
# SystemUI writes Settings.Global policy_control=immersive.status=* once per
# app-foreground transition, collapsing the status bar to height 0. Reset to
# null whenever observed non-null. Conditional + low frequency (3s) keeps
# binder load negligible (the old 0.7s unconditional loop deadlocked system_server).
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/system/bin
export XDG_RUNTIME_DIR=/run/user/0
LXC="lxc-attach -P /var/lib/waydroid/lxc -n waydroid"
while true; do
  cur=$(timeout 8 $LXC --uid 2000 --gid 2000 -- settings get global policy_control 2>/dev/null | tr -d '\n')
  if [ -n "$cur" ] && [ "$cur" != "null" ]; then
    timeout 8 $LXC --uid 2000 --gid 2000 -- settings put global policy_control null >/dev/null 2>&1
  fi
  sleep 3
done
PWD_EOF
chmod +x /root/policy_watchdog.sh

cat > /etc/systemd/system/waydroid-launch.service <<'EOF'
[Unit]
Description=Waydroid session + policy watchdog auto-launch
After=waydroid-container.service network.target
Wants=waydroid-container.service

[Service]
Type=simple
ExecStart=/root/clean_launch.sh
Restart=always
RestartSec=5
TimeoutStartSec=0

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/policy-watchdog.service <<'EOF'
[Unit]
Description=Reset Settings.Global policy_control to null (keep status bar visible)
After=waydroid-container.service
Wants=waydroid-container.service

[Service]
Type=simple
ExecStart=/root/policy_watchdog.sh
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
log "preinstalled clean_launch.sh + policy_watchdog.sh + 2 units"

# ------------------------------------------------------------------
# 11) Network: default to DHCP on end0 so a fresh flash gets network
#     without manual config (v1.2 had none → first boot offline).
# ------------------------------------------------------------------
cat > /etc/systemd/network/10-end0.network <<'EOF'
[Match]
Name=end0

[Network]
DHCP=yes
EOF
log "network: 10-end0.network DHCP configured"

# ------------------------------------------------------------------
# 12) linger for root at build time (clean_launch also does it at
#     runtime, but baking it in means the user bus survives reboots
#     even if the launch script hasn't run yet).
# ------------------------------------------------------------------
mkdir -p /var/lib/systemd/linger
touch /var/lib/systemd/linger/root
log "linger enabled for root (baked in)"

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
enable_unit waydroid-launch.service
enable_unit policy-watchdog.service
install -d -m 755 /etc/systemd/system/sysinit.target.wants
ln -sf ../journal-mirror.service    /etc/systemd/system/sysinit.target.wants/journal-mirror.service
ln -sf ../shutdown-snapshot.service /etc/systemd/system/sysinit.target.wants/shutdown-snapshot.service
install -d -m 755 /etc/systemd/system/multi-user.target.wants
ln -sf ../auto-diag.service         /etc/systemd/system/multi-user.target.wants/auto-diag.service
ln -sf ../waydroid-launch.service   /etc/systemd/system/multi-user.target.wants/waydroid-launch.service
ln -sf ../policy-watchdog.service   /etc/systemd/system/multi-user.target.wants/policy-watchdog.service

log "DONE v1.3 (RELEASE=$RELEASE BOARD=$BOARD)"
