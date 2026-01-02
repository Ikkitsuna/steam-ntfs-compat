#!/usr/bin/env bash
set -euo pipefail

# Configuration par défaut
DEFAULT_LABEL="GamingDisk"
LABEL="${DEFAULT_LABEL}"
DRY_RUN=false
ACTION="mount"
SKIP_COPY=false

# Gestion de l'utilisateur pour stocker les données sur le disque Linux (ext4/btrfs)
if [ -n "${SUDO_USER-}" ] && [ "${SUDO_USER}" != "root" ]; then
  USER_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6)
  ACTUAL_USER="${SUDO_USER}"
else
  USER_HOME="${HOME}"
  ACTUAL_USER="${USER}"
fi

LOCAL_BASE="${USER_HOME}/.local/share/Steam-Compat"
LOG_FILE="${USER_HOME}/.local/share/gamingdisk_compat.log"

# --- FONCTIONS UTILITAIRES ---

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

log() {
  mkdir -p "$(dirname "$LOG_FILE")"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

confirm() {
  local prompt="$1"
  if have_cmd gum; then
    gum confirm "$prompt"
  else
    read -rp "$prompt [y/N] " answer
    [[ "$answer" =~ ^[yYoO] ]]
  fi
}

# --- FONCTIONS DE DIAGNOSTIC AMÉLIORÉES ---

find_mountpoint() {
  local mp
  mp=$(lsblk -o LABEL,MOUNTPOINT -nr | awk -v label="$LABEL" '$1 == label {print $2; exit}')
  
  if [ -z "${mp:-}" ]; then
    echo "❌ Disque avec label '$LABEL' non trouvé ou non monté." >&2
    echo "   Labels disponibles :" >&2
    lsblk -o LABEL,MOUNTPOINT -nr | awk '$1 != "" && $2 != "" {print "   - " $1 " (" $2 ")"}' >&2
    return 1
  fi
  
  echo "$mp"
}

verify_ntfs() {
  local mp="$1"
  local fs_type
  fs_type=$(findmnt -n -o FSTYPE "$mp" 2>/dev/null || echo "unknown")
  
  if [[ ! "$fs_type" =~ ^(ntfs|fuseblk|ntfs3)$ ]]; then
    echo "⚠️  Attention : Le disque '$LABEL' n'est pas NTFS (détecté : $fs_type)" >&2
    echo "   Ce script est conçu pour résoudre les problèmes de compatibilité NTFS." >&2
    if ! confirm "Continuer quand même ?"; then
      return 1
    fi
  fi
  return 0
}

find_steamapps_dir() {
  local mp="$1"
  local candidates
  mapfile -t candidates < <(find "$mp" -maxdepth 4 -type d \( -name "steamapps" -o -name "SteamApps" \) 2>/dev/null | sort -u)
  
  if [ "${#candidates[@]}" -eq 0 ]; then
    echo "❌ Aucun dossier 'steamapps' trouvé sur $mp" >&2
    return 1
  elif [ "${#candidates[@]}" -eq 1 ]; then
    echo "${candidates[0]}"
  else
    echo "Plusieurs dossiers steamapps trouvés :" >&2
    select dir in "${candidates[@]}"; do
      if [ -n "$dir" ]; then
        echo "$dir"
        return 0
      fi
    done
  fi
}

ensure_not_running() {
  local steam_pids wine_pids
  steam_pids=$(pgrep -x "steam" || true)
  wine_pids=$(pgrep -i "wineserver" || true)
  
  if [ -n "$steam_pids" ] || [ -n "$wine_pids" ]; then
    echo "⚠️  Processus actifs détectés :"
    [ -n "$steam_pids" ] && echo "   - Steam (PID: $steam_pids)"
    [ -n "$wine_pids" ] && echo "   - Wineserver (PID: $wine_pids)"
    echo ""
    
    if confirm "Forcer la fermeture pour éviter la corruption de données ?"; then
      [ -n "$steam_pids" ] && { pkill -TERM -x "steam" || true; }
      [ -n "$wine_pids" ] && { pkill -TERM -i "wineserver" || true; }
      
      sleep 2
      
      # Vérification post-fermeture
      if pgrep -x "steam" >/dev/null || pgrep -i "wineserver" >/dev/null; then
        echo "⚠️  Certains processus résistent, force brute..." >&2
        pkill -9 -x "steam" 2>/dev/null || true
        pkill -9 -i "wineserver" 2>/dev/null || true
        sleep 1
      fi
      
      log "Processus Steam/Wine terminés avant montage"
    else
      echo "❌ Opération annulée par l'utilisateur." >&2
      return 1
    fi
  fi
}

check_space() {
  local target="$1"
  local source="$2"
  
  if [ -d "$source" ] && [ -n "$(ls -A "$source" 2>/dev/null)" ]; then
    local source_size target_avail
    source_size=$(du -sb "$source" 2>/dev/null | awk '{print $1}')
    target_avail=$(df --output=avail -B1 "$(dirname "$target")" | tail -1)
    
    # Ajouter 20% de marge pour les métadonnées
    local required=$((source_size * 120 / 100))
    
    if [ "$target_avail" -lt "$required" ]; then
      echo "❌ Espace disque insuffisant !" >&2
      echo "   Requis : $(numfmt --to=iec "$required") (avec marge de sécurité)" >&2
      echo "   Disponible : $(numfmt --to=iec "$target_avail")" >&2
      return 1
    fi
  fi
  return 0
}

check_mount_busy() {
  local dir="$1"
  
  # Essayer lsof d'abord (plus verbeux)
  if have_cmd lsof; then
    if lsof "$dir" 2>/dev/null | grep -q .; then
      echo "⚠️  Attention : Des processus utilisent encore $dir" >&2
      lsof "$dir" 2>/dev/null | tail -n +2 | awk '{print "   - " $1 " (PID: " $2 ")"}' >&2
      return 1
    fi
  # Fallback sur fuser (plus léger, souvent présent)
  elif have_cmd fuser; then
    if fuser -m "$dir" 2>/dev/null | grep -q '[0-9]'; then
      echo "⚠️  Attention : Des processus utilisent encore $dir" >&2
      echo "   PIDs: $(fuser -m "$dir" 2>/dev/null)" >&2
      return 1
    fi
  else
    # Aucun outil disponible, on continue prudemment
    echo "ℹ️  Impossible de vérifier les processus actifs (lsof/fuser manquant)" >&2
  fi
  
  return 0
}

# --- LOGIQUE DE REDIRECTION (Bind Mount) AMÉLIORÉE ---

manage_redirection() {
  local type="$1" # "compatdata" ou "shadercache"
  local source_ntfs="$2"
  local target_ext4="$3"

  echo ""
  echo "🔧 Configuration de $type..."
  
  # Vérification 1 : Créer les répertoires si nécessaire
  if [ ! -d "$source_ntfs" ]; then
    if [ "$DRY_RUN" = false ]; then
      mkdir -p "$source_ntfs"
      log "Création de $source_ntfs"
    else
      echo "[DRY RUN] Créerait : $source_ntfs"
    fi
  fi
  
  if [ "$DRY_RUN" = false ]; then
    mkdir -p "$target_ext4"
    chown -R "$ACTUAL_USER:$ACTUAL_USER" "$target_ext4"
  else
    echo "[DRY RUN] Créerait : $target_ext4"
    echo "[DRY RUN] Appliquerait chown à : $ACTUAL_USER:$ACTUAL_USER"
  fi

  # Vérification 2 : Vérifier si déjà monté
  if mount | grep -q " on $source_ntfs "; then
    echo "ℹ️  $type déjà redirigé."
    mount | grep " on $source_ntfs "
    return 0
  fi

  # Vérification 3 : Nettoyage des fichiers problématiques
  if [ "$DRY_RUN" = false ]; then
    echo "🧹 Nettoyage des fichiers résiduels..."
    local cleaned=0
    local lock_count socket_count fifo_count
    
    # Compter d'abord pour le dry-run potentiel
    lock_count=$(find "$target_ext4" -name "*.lock" -type f 2>/dev/null | wc -l)
    socket_count=$(find "$target_ext4" -type s 2>/dev/null | wc -l)
    fifo_count=$(find "$target_ext4" -type p 2>/dev/null | wc -l)
    
    # Suppression des .lock (cause des crashes Ace Combat 7)
    find "$target_ext4" -name "*.lock" -type f -delete 2>/dev/null || true
    cleaned=$((cleaned + lock_count))
    
    # Suppression des sockets orphelins
    find "$target_ext4" -type s -delete 2>/dev/null || true
    cleaned=$((cleaned + socket_count))
    
    # Suppression des fifos orphelins
    find "$target_ext4" -type p -delete 2>/dev/null || true
    cleaned=$((cleaned + fifo_count))
    
    [ "$cleaned" -gt 0 ] && log "Nettoyé $cleaned fichiers résiduels dans $type ($lock_count .lock, $socket_count sockets, $fifo_count fifos)"
  else
    local would_clean
    would_clean=$(find "$target_ext4" -type f -name "*.lock" -o -type s -o -type p 2>/dev/null | wc -l)
    echo "[DRY RUN] Nettoierait $would_clean fichiers résiduels (.lock, sockets, fifos)"
  fi

  # Vérification 4 : Copie des données si nécessaire
  if [ "$SKIP_COPY" = false ] && [ -n "$(ls -A "$source_ntfs" 2>/dev/null)" ]; then
    if [ "$DRY_RUN" = false ]; then
      echo "📊 Vérification de l'espace disque..."
      if ! check_space "$target_ext4" "$source_ntfs"; then
        echo "❌ Espace insuffisant pour copier $type" >&2
        return 1
      fi
      
      echo "📦 Copie des données $type vers le disque Linux..."
      if have_cmd rsync; then
        rsync -aH --info=progress2 --no-inc-recursive "$source_ntfs/" "$target_ext4/"
      else
        cp -av "$source_ntfs"/. "$target_ext4"/
      fi
      
      chown -R "$ACTUAL_USER:$ACTUAL_USER" "$target_ext4"
      log "Copie de $type terminée ($(du -sh "$target_ext4" | cut -f1))"
    else
      local size_estimate
      size_estimate=$(du -sh "$source_ntfs" 2>/dev/null | cut -f1)
      echo "[DRY RUN] Copierait $size_estimate de données depuis : $source_ntfs"
      echo "[DRY RUN] Vers : $target_ext4"
    fi
  elif [ "$SKIP_COPY" = true ]; then
    echo "⚠️  Copie ignorée (--no-copy)"
  fi

  # Vérification 5 : Bind mount
  if [ "$DRY_RUN" = false ]; then
    echo "🔗 Activation du bind mount pour $type..."
    mount --bind "$target_ext4" "$source_ntfs"
    
    # Vérification post-mount
    if ! mount | grep -q " on $source_ntfs "; then
      echo "❌ Échec du bind mount pour $type !" >&2
      return 1
    fi
    
    log "Bind mount activé : $target_ext4 -> $source_ntfs"
    echo "✅ $type configuré avec succès"
  else
    echo "[DRY RUN] Créerait bind mount : $target_ext4 -> $source_ntfs"
  fi
}

# --- ACTIONS PRINCIPALES ---

do_mount() {
  local mp steamapps
  
  # Étape 1 : Trouver le point de montage
  mp=$(find_mountpoint) || exit 1
  echo "✅ Disque '$LABEL' trouvé : $mp"
  
  # Étape 2 : Vérifier le système de fichiers
  verify_ntfs "$mp" || exit 1
  
  # Étape 3 : Trouver le dossier steamapps
  steamapps=$(find_steamapps_dir "$mp") || exit 1
  echo "✅ Dossier steamapps détecté : $steamapps"
  
  # Étape 4 : Redirection du compatdata (Préfixes Wine)
  manage_redirection "compatdata" \
    "$steamapps/compatdata" \
    "$LOCAL_BASE/${LABEL}_compatdata" || exit 1

  # Étape 5 : Redirection du shadercache (Performance & Stabilité)
  manage_redirection "shadercache" \
    "$steamapps/shadercache" \
    "$LOCAL_BASE/${LABEL}_shadercache" || exit 1

  echo ""
  echo "════════════════════════════════════════════════════════"
  echo "  ✅ Configuration terminée avec succès !"
  echo "════════════════════════════════════════════════════════"
  echo "  Disque : $LABEL"
  echo "  Stockage compatdata : $LOCAL_BASE/${LABEL}_compatdata"
  echo "  Stockage shadercache : $LOCAL_BASE/${LABEL}_shadercache"
  echo ""
  echo "⚠️  Les bind mounts sont temporaires (perdus au reboot)."
  echo "   Pour automatiser, consultez le README (systemd/udev)."
  echo ""
  log "Montage réussi pour $LABEL"
}

do_unmount() {
  local mp steamapps
  
  mp=$(find_mountpoint) || exit 0
  steamapps=$(find_steamapps_dir "$mp") || exit 0
  
  local unmounted=0
  
  for dir in "compatdata" "shadercache"; do
    local path="$steamapps/$dir"
    
    if mount | grep -q " on $path "; then
      echo "🔓 Démontage de $dir..."
      
      # Vérifier qu'aucun processus n'utilise le point de montage
      if ! check_mount_busy "$path"; then
        if confirm "Certains processus utilisent $dir. Forcer le démontage ?"; then
          umount -l "$path"  # Lazy unmount
        else
          echo "⚠️  Démontage de $dir ignoré." >&2
          continue
        fi
      else
        umount "$path"
      fi
      
      log "Démonté : $path"
      unmounted=$((unmounted + 1))
    fi
  done
  
  if [ "$unmounted" -eq 0 ]; then
    echo "ℹ️  Aucun bind mount actif trouvé."
  else
    echo "✅ $unmounted bind mount(s) démonté(s) avec succès."
  fi
}

usage() {
  cat << 'EOF'
Usage: ./gamingdisk_compat_helper.sh [OPTIONS] [COMMANDE]

Redirige compatdata et shadercache de Steam depuis NTFS vers ext4/btrfs.

COMMANDES:
  mount        Monte les redirections (défaut)
  unmount, -u  Démonte les redirections

OPTIONS:
  -l, --label LABEL     Label du disque (défaut: GamingDisk)
  --no-copy            Ne pas copier les données existantes
  --dry-run            Simule les actions sans les exécuter
  -h, --help           Affiche cette aide

EXEMPLES:
  sudo ./gamingdisk_compat_helper.sh
  sudo ./gamingdisk_compat_helper.sh -l MonDisque
  sudo ./gamingdisk_compat_helper.sh unmount

Pour plus d'infos : README-fr.md
EOF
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
      --no-copy)
        SKIP_COPY=true
        shift
        ;;
      --dry-run)
        DRY_RUN=true
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      mount)
        ACTION="mount"
        shift
        ;;
      unmount)
        ACTION="unmount"
        shift
        ;;
      *)
        echo "❌ Option inconnue : $1" >&2
        echo "Utilisez --help pour voir l'aide" >&2
        exit 1
        ;;
    esac
  done
}

# --- POINT D'ENTRÉE ---

main() {
  parse_args "$@"
  
  # Vérification root (sauf pour dry-run)
  if [ "$DRY_RUN" = false ] && [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "⚠️  Privilèges root requis. Relance avec sudo..." >&2
    exec sudo "$0" "$@"
  fi
  
  case "$ACTION" in
    "mount")
      if [ "$DRY_RUN" = false ]; then
        ensure_not_running || exit 1
      fi
      do_mount
      echo ""
      echo "🎮 Vous pouvez maintenant lancer Steam !"
      ;;
      
    "unmount")
      if [ "$DRY_RUN" = false ]; then
        ensure_not_running || exit 1
      fi
      do_unmount
      ;;
      
    *)
      echo "❌ Action inconnue : $ACTION" >&2
      exit 1
      ;;
  esac
}

main "$@"
