#!/usr/bin/env bash
set -euo pipefail

# Default configuration
DEFAULT_LABEL="GamingDisk"
LABEL="${DEFAULT_LABEL}"
DRY_RUN=false
ACTION="mount"
SKIP_COPY=false

# We want to store compatdata in the **user** directory, not in /root.
# If the script is run via sudo, get the SUDO_USER's HOME.
if [ -n "${SUDO_USER-}" ] && [ "${SUDO_USER}" != "root" ]; then
  USER_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6)
  ACTUAL_USER="${SUDO_USER}"
else
  USER_HOME="${HOME}"
  ACTUAL_USER="${USER}"
fi

LOCAL_COMPAT_BASE="${USER_HOME}/.local/share/Steam-Compat"
STEAM_PROC_NAME="steam"
LOG_FILE="${USER_HOME}/.local/share/gamingdisk_compat.log"

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

log() {
  local message="$1"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $message" | tee -a "$LOG_FILE"
}

usage() {
  cat << EOF
Usage: $(basename "$0") [OPTIONS]

Transparently redirect Steam's Proton compatdata from NTFS to ext4 using bind mounts.
This solves compatibility issues with NTFS (symlinks, permissions, case-sensitivity).

OPTIONS:
  -l, --label LABEL       Disk label to search for (default: $DEFAULT_LABEL)
  -u, --unmount          Unmount the bind mount
  -d, --dry-run          Show what would be done without executing
      --list             List all available disks with their labels and filesystems
      --no-copy          Skip copying existing compatdata (start fresh)
  -h, --help             Display this help message

EXAMPLES:
  $(basename "$0") --list                          # List available disks (no sudo)
  sudo $(basename "$0")                            # Mount using default label
  sudo $(basename "$0") -l MyGameDisk              # Mount using custom label
  sudo $(basename "$0") --no-copy                  # Mount without copying existing data
  sudo $(basename "$0") --unmount                  # Unmount the bind mount
  $(basename "$0") --dry-run                       # Preview actions (no sudo needed)

DESCRIPTION:
  This script creates a bind mount to redirect Steam's compatdata folder from
  an NTFS partition to your Linux filesystem (ext4). This ensures better
  compatibility with Proton games while keeping Steam pointing to the original
  location.

  The bind mount is temporary and will be lost on reboot. You can:
  - Re-run this script when needed
  - Create a systemd service for automatic mounting (see README)

EOF
  exit 0
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      -l|--label)
        LABEL="$2"
        shift 2
        ;;
      -u|--unmount)
        ACTION="unmount"
        shift
        ;;
      -d|--dry-run)
        DRY_RUN=true
        shift
        ;;
      --list)
        ACTION="list"
        shift
        ;;
      --no-copy)
        SKIP_COPY=true
        shift
        ;;
      -h|--help)
        usage
        ;;
      *)
        echo "❌ Unknown option: $1" >&2
        echo "Use --help for usage information" >&2
        exit 1
        ;;
    esac
  done
}

confirm() {
  local prompt="$1"
  if have_cmd gum; then
    if gum confirm "$prompt"; then
      return 0
    else
      return 1
    fi
  else
    read -rp "$prompt [y/N] " answer
    case "${answer:-}" in
      y|Y|o|O) return 0 ;;
      *) return 1 ;;
    esac
  fi
}

choose_item() {
  # usage: choose_item "a" "b" "c"
  if [ "$#" -eq 0 ]; then
    return 1
  fi
  if have_cmd gum; then
    printf '%s\n' "$@" | gum choose
  elif have_cmd fzf; then
    printf '%s\n' "$@" | fzf --prompt="Choix > "
  else
    echo "Choix :" >&2
    select item in "$@"; do
      if [ -n "${item:-}" ]; then
        echo "$item"
        return 0
      fi
    done
  fi
}

find_mountpoint() {
  local mp fs_type
  mp=$(lsblk -o LABEL,MOUNTPOINT -nr | awk -v label="$LABEL" '$1 == label {print $2; exit}')
  if [ -z "${mp:-}" ]; then
    echo "❌ Cannot find a mounted disk with label '$LABEL'." >&2
    echo "   Available labels:" >&2
    lsblk -o LABEL,MOUNTPOINT -nr | awk '$1 != "" {print "   - " $1}' >&2
    exit 1
  fi

  # Verify it's an NTFS filesystem
  fs_type=$(findmnt -n -o FSTYPE "$mp" 2>/dev/null || echo "unknown")
  if [[ ! "$fs_type" =~ ^(ntfs|fuseblk|ntfs3)$ ]]; then
    echo "⚠️  Warning: Disk '$LABEL' is not NTFS (detected: $fs_type)" >&2
    echo "   This script is designed for NTFS compatibility issues." >&2
    if ! confirm "Continue anyway?"; then
      exit 1
    fi
  fi

  echo "$mp"
}

find_steamapps_dir() {
  local mount_point="$1"
  local candidates
  mapfile -t candidates < <(find "$mount_point" -maxdepth 4 -type d \( -name "steamapps" -o -name "SteamApps" \) 2>/dev/null | sort -u)
  if [ "${#candidates[@]}" -eq 0 ]; then
    echo "❌ No 'steamapps' folder found on $mount_point" >&2
    exit 1
  elif [ "${#candidates[@]}" -eq 1 ]; then
    echo "${candidates[0]}"
  else
    echo "Multiple steamapps folders found:" >&2
    local choice
    choice=$(choose_item "${candidates[@]}")
    echo "$choice"
  fi
}

ensure_not_running() {
  local pids
  pids=$(pgrep -x "$STEAM_PROC_NAME" || true)
  if [ -n "$pids" ]; then
    echo "⚠️  Steam is currently running (PID: $pids)." >&2
    if confirm "Close Steam before continuing?"; then
      killall "$STEAM_PROC_NAME" 2>/dev/null || kill $pids 2>/dev/null || true
      sleep 2
    else
      echo "❌ Aborted: Steam must be closed to avoid data corruption." >&2
      exit 1
    fi
  fi
}

ensure_root() {
  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "⚠️  This script requires root privileges to manage mounts." >&2
    echo "   Please run with: sudo $0 $*" >&2
    exit 1
  fi
}

list_disks() {
  echo "════════════════════════════════════════════════════════"
  echo "  Available Disks"
  echo "════════════════════════════════════════════════════════"
  echo ""

  # Header
  printf "%-15s %-20s %-10s %-30s\n" "NAME" "LABEL" "FSTYPE" "MOUNTPOINT"
  printf "%-15s %-20s %-10s %-30s\n" "----" "-----" "------" "----------"

  # List all block devices with their info
  lsblk -o NAME,LABEL,FSTYPE,MOUNTPOINT -n | while IFS= read -r line; do
    # Only show mounted filesystems with labels
    if echo "$line" | grep -qE '\S+\s+\S+\s+\S+\s+/'; then
      printf "%s\n" "$line"
    fi
  done

  echo ""
  echo "════════════════════════════════════════════════════════"
  echo ""
  echo "💡 To use a specific disk, run:"
  echo "   sudo $(basename "$0") --label YOUR_LABEL"
  echo ""
  echo "💡 NTFS partitions are typically shown as 'ntfs', 'fuseblk', or 'ntfs3'"
  echo ""
}

do_unmount() {
  local mount_point steamapps_dir compat_ntfs

  mount_point=$(find_mountpoint)
  steamapps_dir=$(find_steamapps_dir "$mount_point")
  compat_ntfs="$steamapps_dir/compatdata"

  if ! mount | awk '{print $3}' | grep -qx "$compat_ntfs"; then
    echo "ℹ️  No bind mount found on: $compat_ntfs"
    exit 0
  fi

  echo "🔗 Unmounting bind mount from: $compat_ntfs"

  if [ "$DRY_RUN" = false ]; then
    umount "$compat_ntfs"
    echo "✅ Bind mount removed successfully"
    log "Unmounted bind mount from $compat_ntfs"
  else
    echo "[DRY RUN] Would unmount: $compat_ntfs"
  fi
}

do_mount() {
  local mount_point steamapps_dir compat_ntfs compat_target

  mount_point=$(find_mountpoint)
  echo "✔️  Disk '$LABEL' mounted at: $mount_point"

  steamapps_dir=$(find_steamapps_dir "$mount_point")
  echo "✔️  Steamapps folder detected: $steamapps_dir"

  compat_ntfs="$steamapps_dir/compatdata"
  if [ ! -d "$compat_ntfs" ]; then
    echo "ℹ️  No compatdata found on disk, creating folder..."
    if [ "$DRY_RUN" = false ]; then
      mkdir -p "$compat_ntfs"
    else
      echo "[DRY RUN] Would create: $compat_ntfs"
    fi
  fi

  compat_target="$LOCAL_COMPAT_BASE/${LABEL}_compatdata"
  if [ "$DRY_RUN" = false ]; then
    mkdir -p "$compat_target"
    # Fix ownership to actual user
    chown -R "$ACTUAL_USER:$ACTUAL_USER" "$compat_target"
  else
    echo "[DRY RUN] Would create: $compat_target"
  fi

  echo "✔️  Target ext4 folder for compatdata: $compat_target"

  # Check if bind mount already exists
  if mount | awk '{print $3}' | grep -qx "$compat_ntfs"; then
    echo "ℹ️  Bind mount already active on: $compat_ntfs"
    mount | grep "on $compat_ntfs " || true
    exit 0
  fi

  echo ""
  echo "This script will:"
  echo "  1. Copy current content from '$compat_ntfs' to '$compat_target'"
  echo "  2. Create a bind mount from '$compat_target' to '$compat_ntfs'"
  echo "Result:"
  echo "  → Steam still sees compatdata on the external disk"
  echo "  → In reality, files are on your Linux disk (ext4), more reliable"
  echo ""

  if [ "$DRY_RUN" = false ]; then
    if ! confirm "Continue?"; then
      echo "Cancelled."
      exit 0
    fi

    # Copy existing data if not empty (unless --no-copy is specified)
    if [ "$SKIP_COPY" = true ]; then
      echo "⚠️  Skipping copy of existing compatdata (--no-copy flag)"
      echo "   Starting with fresh compatdata directory"
    elif [ -n "$(ls -A "$compat_ntfs" 2>/dev/null || true)" ]; then
      echo "📦 Copying existing compatdata to ext4..."
      if have_cmd rsync; then
        rsync -aH --progress "$compat_ntfs"/ "$compat_target"/
      else
        cp -a "$compat_ntfs"/. "$compat_target"/
      fi
      # Fix ownership after copy
      chown -R "$ACTUAL_USER:$ACTUAL_USER" "$compat_target"
    else
      echo "ℹ️  Compatdata on NTFS is empty, nothing to copy."
      # Fix ownership even when empty
      chown -R "$ACTUAL_USER:$ACTUAL_USER" "$compat_target"
    fi

    # Bind mount
    echo "🔗 Activating bind mount..."
    mount --bind "$compat_target" "$compat_ntfs"

    log "Mounted $compat_target -> $compat_ntfs"

    echo ""
    echo "════════════════════════════════════════════════════════"
    echo "  ✅ Bind mount activated for compatdata"
    echo "  Disk: $LABEL"
    echo "  NTFS mount: $mount_point"
    echo "  compatdata (visible by Steam): $compat_ntfs"
    echo "  compatdata (real, ext4):       $compat_target"
    echo ""
    echo "⚠️  The bind mount will disappear on next reboot."
    echo "   → You can re-run this script whenever you plug the disk."
    echo "   → For automatic mounting, consider creating a systemd service (see README)."
    echo "════════════════════════════════════════════════════════"
  else
    if [ "$SKIP_COPY" = true ]; then
      echo "[DRY RUN] Would skip copying existing data (--no-copy)"
    else
      echo "[DRY RUN] Would copy from: $compat_ntfs"
      echo "[DRY RUN] Would copy to: $compat_target"
    fi
    echo "[DRY RUN] Would bind mount: $compat_target -> $compat_ntfs"
  fi
}

main() {
  parse_args "$@"

  # List action doesn't need root or other checks
  if [ "$ACTION" = "list" ]; then
    list_disks
    exit 0
  fi

  # Dry run doesn't need root
  if [ "$DRY_RUN" = false ]; then
    ensure_root
  fi

  if [ "$ACTION" = "unmount" ]; then
    if [ "$DRY_RUN" = false ]; then
      ensure_not_running
    fi
    do_unmount
  else
    if [ "$DRY_RUN" = false ]; then
      ensure_not_running
    fi
    do_mount
  fi
}

main "$@"
