#!/usr/bin/env bash
# customize-image-host.sh — runs on the BUILD HOST (outside chroot), sourced by
# Armbian's customize.sh BEFORE customize-image.sh. Copies the prebuilt Waydroid
# payload (system/vendor images + tuned waydroid.cfg) from userpatches into the
# rootfs at ${SDCARD} so a flash with no internet has Waydroid ready to start.
#
# Available vars (set by Armbian): SDCARD (rootfs mount), USERPATCHES_PATH.
# Large .img files are NOT committed to git (gitignored); they live only in the
# VM build tree here and in the GitHub Release asset.

PAYLOAD_DIR="${USERPATCHES_PATH}/waydroid_payload"
DEST_IMG="${SDCARD}/var/lib/waydroid/images"
DEST_CFG="${SDCARD}/var/lib/waydroid"

display_alert "customize-image-host" "copying waydroid payload into rootfs" "info"

if [ ! -d "$PAYLOAD_DIR" ]; then
  display_alert "customize-image-host" "no waydroid_payload dir at ${PAYLOAD_DIR} — skipping (image will need waydroid init online)" "wrn"
  return 0
fi

install -d -m 755 "$DEST_IMG"
for f in system.img vendor.img; do
  if [ -f "${PAYLOAD_DIR}/${f}" ]; then
    cp -v "${PAYLOAD_DIR}/${f}" "${DEST_IMG}/${f}"
    display_alert "payload" "copied ${f} ($(du -h "${DEST_IMG}/${f}" | cut -f1))" "info"
  else
    display_alert "payload" "missing ${PAYLOAD_DIR}/${f} — skipping" "wrn"
  fi
done

if [ -f "${PAYLOAD_DIR}/waydroid.cfg" ]; then
  install -d -m 755 "$DEST_CFG"
  cp -v "${PAYLOAD_DIR}/waydroid.cfg" "${DEST_CFG}/waydroid.cfg"
  display_alert "payload" "copied waydroid.cfg" "info"
fi

display_alert "customize-image-host" "payload copy done" "info"
