#!/usr/bin/env bash
set -euo pipefail

if [ "$EUID" -eq 0 ]; then
    echo "Error: Ejecuta este script como tu usuario normal (Vire), no con sudo."
    exit 1
fi

ENCRYPT=false
if [[ "${1:-}" == "--encrypt" ]] || [[ "${1:-}" == "-e" ]]; then
    ENCRYPT=true
fi

MAX_BACKUPS=5
TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
BACKUP_ROOT="$HOME/Backups-Arch-Rice"
DEST="$BACKUP_ROOT/rice-backup-$TIMESTAMP"
WARN_LOG="$DEST/backup-warnings.log"

mkdir -p "$DEST"/{config,local_share,home_dotfiles,system_configs,packages}
: > "$WARN_LOG"

TOTAL_ITEMS=0
OK_ITEMS=0

record_issue() {
    local category="$1"
    local target="$2"
    local reason="$3"
    echo "${category}|${target}|${reason}" >> "$WARN_LOG"
}

track_ok() {
    TOTAL_ITEMS=$((TOTAL_ITEMS + 1))
    OK_ITEMS=$((OK_ITEMS + 1))
}

track_fail() {
    TOTAL_ITEMS=$((TOTAL_ITEMS + 1))
    record_issue "$1" "$2" "$3"
}

echo "==> [1/7] Guardando configuraciones de usuario (~/.config) y mapa de symlinks..."
RSYNC_ERR_FILE=$(mktemp)
set +e
rsync -aL --ignore-errors --info=progress2 \
    --exclude='*.bak' \
    --exclude='**/Cache*' \
    --exclude='**/Code Cache*' \
    --exclude='**/GPUCache*' \
    --exclude='**/DawnCache*' \
    --exclude='**/ShaderCache*' \
    --exclude='**/GrShaderCache*' \
    --exclude='**/Service Worker*' \
    --exclude='**/blob_storage*' \
    --exclude='**/Singleton*' \
    --exclude='Code/CachedData*' \
    --exclude='spotify/Storage*' \
    "$HOME/.config/" "$DEST/config/" 2>"$RSYNC_ERR_FILE"
RSYNC_RC=$?
set -e

if [ "$RSYNC_RC" -ne 0 ] && [ "$RSYNC_RC" -ne 23 ] && [ "$RSYNC_RC" -ne 24 ]; then
    echo "Error crítico en rsync (código $RSYNC_RC). Abortando."
    cat "$RSYNC_ERR_FILE"
    rm -f "$RSYNC_ERR_FILE"
    exit "$RSYNC_RC"
elif [ "$RSYNC_RC" -eq 23 ] || [ "$RSYNC_RC" -eq 24 ]; then
    while IFS= read -r err_line; do
        [ -z "$err_line" ] && continue
        bad_path=$(echo "$err_line" | sed -n 's/.*"\([^"]*\)".*/\1/p' || true)
        [ -z "$bad_path" ] && bad_path="~/.config (archivo volátil o symlink roto)"
        track_fail "OMITIDOS" "~/.config/$bad_path" "$err_line"
    done < "$RSYNC_ERR_FILE"
    [ ! -s "$RSYNC_ERR_FILE" ] && track_fail "OMITIDOS" "~/.config" "Symlinks rotos o archivos volátiles (código rsync $RSYNC_RC)"
else
    track_ok
fi
rm -f "$RSYNC_ERR_FILE"

find "$HOME/.config" "$HOME/.local/bin" -maxdepth 4 -type l \
    ! -path "*/BraveSoftware*" \
    ! -path "*/brave*" \
    ! -path "*/chromium*" \
    ! -path "*/Code*" \
    ! -path "*/discord*" \
    ! -path "*/spotify*" \
    -printf '%p|%l\n' 2>/dev/null | sed "s|$HOME/||g" | sort > "$DEST/symlinks.map" || true

echo "==> [2/7] Guardando plugins de Hyprland y datos locales (~/.local/share y ~/.local/bin)..."
for dir in hyprland applications fonts icons themes; do
    if [ -d "$HOME/.local/share/$dir" ]; then
        if cp -aL "$HOME/.local/share/$dir" "$DEST/local_share/" 2>/dev/null; then
            track_ok
        else
            track_fail "OMITIDOS" "~/.local/share/$dir" "Error parcial al copiar el directorio"
        fi
    fi
done
if [ -d "$HOME/.local/bin" ]; then
    if cp -aL "$HOME/.local/bin" "$DEST/local_bin" 2>/dev/null; then
        track_ok
    else
        track_fail "OMITIDOS" "~/.local/bin" "Error parcial al copiar ~/.local/bin"
    fi
fi

echo "==> [3/7] Guardando dotfiles de la raíz de usuario (~/)..."
DOTFILES=(
    ".zshrc"
    ".zprofile"
    ".zshenv"
    ".zsh_history"
    ".bashrc"
    ".bash_profile"
    ".gitconfig"
    ".ssh"
    ".gnupg"
)
for item in "${DOTFILES[@]}"; do
    if [ -e "$HOME/$item" ] || [ -L "$HOME/$item" ]; then
        if cp -aL "$HOME/$item" "$DEST/home_dotfiles/" 2>/dev/null; then
            track_ok
        else
            track_fail "OMITIDOS" "~/$item" "Posible socket activo (ej. gpg-agent/ssh-agent) o enlace roto"
        fi
    fi
done

echo "==> [4/7] Exportando listas de paquetes (Pacman, AUR y Flatpak)..."
pacman -Qqen > "$DEST/packages/pacman-official.txt" && track_ok
pacman -Qqem > "$DEST/packages/aur-foreign.txt" && track_ok
if command -v flatpak >/dev/null 2>&1; then
    flatpak list --app --columns=application > "$DEST/packages/flatpak-apps.txt" 2>/dev/null || true
fi
crontab -l > "$DEST/packages/user-crontab.txt" 2>/dev/null || true

echo "==> [5/7] Guardando configuraciones de sistema (/etc/keyd, SDDM, pacman, mkinitcpio)..."
SUDO_CMD="sudo"
if [ ! -t 0 ]; then
    SUDO_CMD="sudo -n"
fi

if $SUDO_CMD true 2>/dev/null; then
    if [ -d "/etc/keyd" ]; then
        $SUDO_CMD mkdir -p "$DEST/system_configs/etc_keyd"
        if $SUDO_CMD cp -a /etc/keyd/* "$DEST/system_configs/etc_keyd/" 2>/dev/null; then
            track_ok
        else
            track_fail "SISTEMA" "/etc/keyd/*" "No se pudo copiar la configuración de keyd"
        fi
    fi
    if [ -d "/usr/share/sddm/themes/netwatch" ]; then
        $SUDO_CMD mkdir -p "$DEST/system_configs/sddm_netwatch"
        if $SUDO_CMD cp -a /usr/share/sddm/themes/netwatch/* "$DEST/system_configs/sddm_netwatch/" 2>/dev/null; then
            track_ok
        else
            track_fail "SISTEMA" "/usr/share/sddm/themes/netwatch" "No se pudo copiar el tema SDDM netwatch"
        fi
    fi
    if [ -f "/etc/sddm.conf" ] || [ -d "/etc/sddm.conf.d" ]; then
        if $SUDO_CMD cp -a /etc/sddm.conf* "$DEST/system_configs/" 2>/dev/null; then
            track_ok
        else
            track_fail "SISTEMA" "/etc/sddm.conf*" "No se pudo copiar /etc/sddm.conf*"
        fi
    fi
    for sys_file in /etc/pacman.conf /etc/mkinitcpio.conf; do
        if [ -f "$sys_file" ]; then
            if $SUDO_CMD cp -a "$sys_file" "$DEST/system_configs/" 2>/dev/null; then
                track_ok
            else
                track_fail "SISTEMA" "$sys_file" "No se pudo copiar $sys_file"
            fi
        fi
    done
    $SUDO_CMD chown -R "$USER": "$DEST/system_configs"
else
    [ -d "/etc/keyd" ] && track_fail "PERMISOS" "/etc/keyd" "Sin sesión sudo activa (ejecución no interactiva)"
    [ -d "/usr/share/sddm/themes/netwatch" ] && track_fail "PERMISOS" "/usr/share/sddm/themes/netwatch" "Sin sesión sudo activa (ejecución no interactiva)"
    for sys_file in /etc/pacman.conf /etc/mkinitcpio.conf; do
        if [ -f "$sys_file" ]; then
            if [ -r "$sys_file" ] && cp -a "$sys_file" "$DEST/system_configs/" 2>/dev/null; then
                track_ok
            else
                track_fail "PERMISOS" "$sys_file" "Sin permisos de lectura sin sudo"
            fi
        fi
    done
fi

echo "==> [6/7] Generando documento Markdown de contexto (RICE-CONTEXT.md)..."
MD_FILE="$DEST/RICE-CONTEXT.md"

set +e
HYPR_VER=$(hyprctl version 2>/dev/null | head -n 1)
[ -z "$HYPR_VER" ] && HYPR_VER="N/A"
HYPR_PLUGINS=$(hyprctl plugin list 2>/dev/null | grep 'Plugin ' | tr '\n' ' ')
[ -z "$HYPR_PLUGINS" ] && HYPR_PLUGINS="Ninguno"
USER_PASSWD_SHELL=$(getent passwd "$USER" | cut -d: -f7)
set -e

{
    echo "# Arch Linux & Hyprland Rice Snapshot ($TIMESTAMP)"
    echo ""
    echo "## 1. Información del Sistema y Servicios"
    echo "- **Kernel:** $(uname -r)"
    echo "- **Hyprland:** $HYPR_VER"
    echo "- **Plugins cargados:** $HYPR_PLUGINS"
    echo "- **Shell (\$SHELL / passwd):** $SHELL / $USER_PASSWD_SHELL"
    echo "- **Servicios habilitados:**"
    for svc in keyd bluetooth NetworkManager sddm; do
        svc_state=$(systemctl is-enabled "$svc" 2>/dev/null || echo 'no encontrado/deshabilitado')
        echo "  - \`$svc\`: $svc_state"
    done
    echo ""
    echo "## 2. Estructura de ~/.config, ~/.local/share y Symlinks"
    echo '```text'
    find -L "$HOME/.config" -maxdepth 4 \
        ! -name "*.bak" \
        ! -path "*/BraveSoftware*" \
        ! -path "*/brave*" \
        ! -path "*/chromium*" \
        ! -path "*/Code*" \
        ! -path "*/discord*" \
        ! -path "*/spotify*" \
        ! -path "*/pulse*" \
        ! -path "*/dconf*" 2>/dev/null | sed "s|$HOME|~|g" | sort || true
    echo "--- Plugins y recursos locales ---"
    find -L "$HOME/.local/share/hyprland" "$HOME/.local/share/fonts" "$HOME/.local/share/icons" "$HOME/.local/share/themes" "$HOME/.local/bin" -maxdepth 3 2>/dev/null | sed "s|$HOME|~|g" | sort || true
    echo "--- Symlinks activos registrados en symlinks.map ---"
    sed 's/|/ -> /g; s|^|~/|g' "$DEST/symlinks.map" || true
    echo '```'
    echo ""
    echo "## 3. Paquetes Instalados"
    echo "### Oficiales (Pacman)"
    echo '```text'
    tr '\n' ' ' < "$DEST/packages/pacman-official.txt"
    echo ""
    echo '```'
    echo "### AUR / Externos"
    echo '```text'
    tr '\n' ' ' < "$DEST/packages/aur-foreign.txt"
    echo ""
    echo '```'
    echo ""
    echo "## 4. Archivos de Configuración (Secretos Censurados)"

    sanitize_output() {
        sed -E 's/((API_KEY|SECRET|TOKEN|PASSWORD|PASSWD|CREDENTIALS|PRIVATE_KEY)[[:space:]]*[:=][[:space:]]*)["'\'']?[^"'\''[:space:]#]+["'\'']?/\1[REDACTED]/Ig'
    }

    dump_single_file() {
        local file="$1"
        [ -f "$file" ] || return 0
        local rel_path="${file/#$HOME/\~}"
        if [ ! -r "$file" ]; then
            record_issue "MARKDOWN" "$rel_path" "Sin permisos de lectura para volcar al Markdown"
            return 0
        fi
        if ! grep -Iq . "$file" 2>/dev/null; then
            return 0
        fi
        local filename
        filename="$(basename "$file")"
        local ext="${filename##*.}"
        [ "$ext" = "$filename" ] && ext="text"
        echo "### \`$rel_path\`"
        echo "\`\`\`$ext"
        sanitize_output < "$file"
        echo ""
        echo "\`\`\`"
        echo ""
    }

    dump_files() {
        local search_dir="$1"
        [ -d "$search_dir" ] || return 0
        while IFS= read -r file; do
            dump_single_file "$file"
        done < <(find -L "$search_dir" -type f ! -path "*/.git/*" ! -name "*.bak" 2>/dev/null | sort)
    }

    for sub in hypr quickshell keyboard matugen kitty mako rofi wallust waybar nvim fastfetch btop cava gtk-3.0 gtk-4.0 Kvantum systemd/user; do
        dump_files "$HOME/.config/$sub"
    done

    dump_files "$HOME/.local/bin"

    for extra_cfg in \
        "$HOME/.config/libinput-gestures.conf" \
        "$HOME/.config/starship.toml" \
        "$HOME/.zshrc" \
        "$HOME/.cache/current-wallpaper" \
        "$HOME/.cache/quickshell-colors.json" \
        "$HOME/.cache/quickshell-ws-anim" \
        "$HOME/.cache/matugen/nvim-base16.lua"; do
        dump_single_file "$extra_cfg"
    done

    if [ -d "$DEST/system_configs/etc_keyd" ]; then
        for kf in "$DEST/system_configs/etc_keyd"/*; do
            [ -f "$kf" ] || continue
            echo "### \`/etc/keyd/$(basename "$kf")\`"
            echo '```ini'
            sanitize_output < "$kf"
            echo ""
            echo '```'
            echo ""
        done
    fi

    for sys_cfg in "$DEST/system_configs/pacman.conf" "$DEST/system_configs/mkinitcpio.conf"; do
        if [ -f "$sys_cfg" ]; then
            echo "### \`/etc/$(basename "$sys_cfg")\`"
            echo '```ini'
            sanitize_output < "$sys_cfg"
            echo ""
            echo '```'
            echo ""
        fi
    done
} > "$MD_FILE"

DIFF_FILE="$BACKUP_ROOT/last-changes.diff"
if [ -f "$BACKUP_ROOT/RICE-CONTEXT.md" ]; then
    diff -u "$BACKUP_ROOT/RICE-CONTEXT.md" "$MD_FILE" > "$DIFF_FILE" || true
fi
cp "$MD_FILE" "$BACKUP_ROOT/RICE-CONTEXT.md"

echo "==> [7/7] Generando script automático de restauración (restore.sh), archivo comprimido y SHA256..."
cat << 'RESTORE_EOF' > "$DEST/restore.sh"
#!/usr/bin/env bash
set -euo pipefail

if [ "$EUID" -eq 0 ]; then
    echo "Error: Ejecuta restore.sh como tu usuario normal, no con sudo."
    exit 1
fi

DRY_RUN=false
VERIFY_HASH=false

for arg in "$@"; do
    case "$arg" in
        --dry-run|-n)
            DRY_RUN=true
            ;;
        --verify|-v)
            VERIFY_HASH=true
            ;;
        --help|-h)
            echo "Uso: ./restore.sh [--dry-run|-n] [--verify|-v]"
            echo "  --dry-run, -n   Simula la restauración sin modificar ningún archivo"
            echo "  --verify,  -v   Verifica el archivo .sha256 asociado antes de restaurar"
            exit 0
            ;;
    esac
done

BACKUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_NAME="$(basename "$BACKUP_DIR")"
PARENT_DIR="$(dirname "$BACKUP_DIR")"

if [ "$VERIFY_HASH" = true ]; then
    echo "-> Verificando integridad SHA-256..."
    HASH_FILE=$(ls -1 "$PARENT_DIR/$BACKUP_NAME".tar.zst*.sha256 2>/dev/null | head -n 1 || true)
    if [ -n "$HASH_FILE" ] && [ -f "$HASH_FILE" ]; then
        (cd "$PARENT_DIR" && sha256sum -c "$(basename "$HASH_FILE")")
    else
        echo "Error: No se encontró archivo .sha256 en $PARENT_DIR para $BACKUP_NAME."
        exit 1
    fi
fi

RSYNC_OPTS="-a"
if [ "$DRY_RUN" = true ]; then
    RSYNC_OPTS="-anv"
    echo "========================================================"
    echo " MODO SIMULACIÓN (--dry-run): No se modificará nada"
    echo "========================================================"
fi

echo "=== Restaurando Rice desde: $BACKUP_DIR ==="
if [ "$DRY_RUN" = false ]; then
    read -p "¿Reinstalar paquetes oficiales y AUR antes de copiar configs? (s/N): " install_pkgs
    if [[ "$install_pkgs" =~ ^[sS]$ ]]; then
        sudo pacman -Syu --needed - < "$BACKUP_DIR/packages/pacman-official.txt"
        if command -v yay >/dev/null 2>&1; then
            yay -S --needed - < "$BACKUP_DIR/packages/aur-foreign.txt"
        elif command -v paru >/dev/null 2>&1; then
            paru -S --needed - < "$BACKUP_DIR/packages/aur-foreign.txt"
        else
            echo "Aviso: Instala yay o paru para restaurar packages/aur-foreign.txt"
        fi
    fi
fi

echo "-> Restaurando ~/.config..."
[ "$DRY_RUN" = false ] && mkdir -p "$HOME/.config"
rsync $RSYNC_OPTS "$BACKUP_DIR/config/" "$HOME/.config/"

echo "-> Restaurando ~/.local/share y ~/.local/bin..."
if [ "$DRY_RUN" = false ]; then
    mkdir -p "$HOME/.local/share" "$HOME/.local/bin"
fi
[ -d "$BACKUP_DIR/local_share" ] && rsync $RSYNC_OPTS "$BACKUP_DIR/local_share/" "$HOME/.local/share/"
[ -d "$BACKUP_DIR/local_bin" ] && rsync $RSYNC_OPTS "$BACKUP_DIR/local_bin/" "$HOME/.local/bin/"
[ "$DRY_RUN" = false ] && chmod +x "$HOME/.local/bin/"* 2>/dev/null || true

echo "-> Restaurando dotfiles de ~/..."
rsync $RSYNC_OPTS "$BACKUP_DIR/home_dotfiles/" "$HOME/"
if [ "$DRY_RUN" = false ] && [ -d "$HOME/.ssh" ]; then
    chmod 700 "$HOME/.ssh"
    chmod 600 "$HOME/.ssh/"* 2>/dev/null || true
fi

if [ -s "$BACKUP_DIR/symlinks.map" ]; then
    echo "-> Reconstruyendo symlinks dinámicos desde symlinks.map..."
    while IFS='|' read -r rel_link target; do
        [ -z "$rel_link" ] && continue
        full_link="$HOME/$rel_link"
        adapted_target="${target/#\/home\/[^\/]*/$HOME}"
        if [ "$DRY_RUN" = true ]; then
            echo "   [SIMULACIÓN] ln -sfn \"$adapted_target\" \"$full_link\""
        else
            mkdir -p "$(dirname "$full_link")"
            ln -sfn "$adapted_target" "$full_link"
        fi
    done < "$BACKUP_DIR/symlinks.map"
fi

echo "-> Restaurando permisos de ejecución en scripts..."
if [ "$DRY_RUN" = false ]; then
    find "$HOME/.config/hypr/scripts" "$HOME/.config/keyboard" -type f -name "*.sh" -exec chmod +x {} + 2>/dev/null || true
fi

echo "-> Configuraciones de sistema (keyd / SDDM)..."
if [ "$DRY_RUN" = true ]; then
    [ -d "$BACKUP_DIR/system_configs/etc_keyd" ] && echo "   [SIMULACIÓN] Copiaría /etc/keyd y habilitaría keyd.service"
    [ -d "$BACKUP_DIR/system_configs/sddm_netwatch" ] && echo "   [SIMULACIÓN] Copiaría tema SDDM netwatch"
    [ -s "$BACKUP_DIR/packages/user-crontab.txt" ] && echo "   [SIMULACIÓN] Restauraría user-crontab.txt"
    echo "=== Simulación completada sin cambios en el sistema. ==="
    exit 0
fi

if [ -d "$BACKUP_DIR/system_configs/etc_keyd" ]; then
    sudo mkdir -p /etc/keyd
    sudo cp -a "$BACKUP_DIR/system_configs/etc_keyd/"* /etc/keyd/
    sudo systemctl enable --now keyd 2>/dev/null || true
fi
if [ -d "$BACKUP_DIR/system_configs/sddm_netwatch" ]; then
    sudo mkdir -p /usr/share/sddm/themes/netwatch
    sudo cp -a "$BACKUP_DIR/system_configs/sddm_netwatch/"* /usr/share/sddm/themes/netwatch/
fi

if [ -s "$BACKUP_DIR/packages/user-crontab.txt" ]; then
    crontab "$BACKUP_DIR/packages/user-crontab.txt"
fi

echo "=== Restauración completada. Ejecuta 'hyprctl reload' o reinicia sesión. ==="
RESTORE_EOF
chmod +x "$DEST/restore.sh"

ARCHIVE="$BACKUP_ROOT/rice-backup-$TIMESTAMP.tar.zst"
tar --zstd -cf "$ARCHIVE" -C "$BACKUP_ROOT" "rice-backup-$TIMESTAMP"

if [ "$ENCRYPT" = true ]; then
    if command -v gpg >/dev/null 2>&1; then
        echo "==> Cifrando backup con GPG..."
        gpg --symmetric --cipher-algo AES256 -o "$ARCHIVE.gpg" "$ARCHIVE"
        rm -f "$ARCHIVE"
        ARCHIVE="$ARCHIVE.gpg"
    else
        record_issue "CIFRADO" "$ARCHIVE" "Se pidió --encrypt pero gpg no está instalado"
    fi
fi

(cd "$BACKUP_ROOT" && sha256sum "$(basename "$ARCHIVE")" > "$(basename "$ARCHIVE").sha256")

echo "==> Aplicando rotación (conservando últimas $MAX_BACKUPS copias)..."
find "$BACKUP_ROOT" -maxdepth 1 -type f \( -name "rice-backup-*.tar.zst" -o -name "rice-backup-*.tar.zst.gpg" \) -printf "%T@ %p\n" | sort -rn | tail -n +$((MAX_BACKUPS + 1)) | cut -d" " -f2- | while IFS= read -r old_arch; do
    rm -f "$old_arch" "$old_arch.sha256"
done
find "$BACKUP_ROOT" -maxdepth 1 -mindepth 1 -type d -name "rice-backup-*" -printf "%T@ %p\n" | sort -rn | tail -n +$((MAX_BACKUPS + 1)) | cut -d" " -f2- | xargs -r rm -rf

if [ "$TOTAL_ITEMS" -gt 0 ]; then
    COVERAGE=$(( OK_ITEMS * 100 / TOTAL_ITEMS ))
else
    COVERAGE=100
fi
ARCHIVE_SIZE=$(du -h "$ARCHIVE" | cut -f1)

echo ""
echo "========================================================"
echo " RESUMEN DE COBERTURA DEL BACKUP ($TIMESTAMP)"
echo "========================================================"
echo " - Cobertura total : ${COVERAGE}% (${OK_ITEMS}/${TOTAL_ITEMS} bloques guardados)"
echo " - Carpeta         : $DEST"
echo " - Comprimido      : $ARCHIVE ($ARCHIVE_SIZE)"
echo " - Suma SHA-256    : $ARCHIVE.sha256"
echo " - Contexto MD     : $BACKUP_ROOT/RICE-CONTEXT.md"
[ -s "$DIFF_FILE" ] && echo " - Diff cambios    : $DIFF_FILE"
echo "--------------------------------------------------------"

if [ -s "$WARN_LOG" ]; then
    echo " ARCHIVOS O RUTAS NO GUARDADOS / CON AVISOS:"
    for cat_name in PERMISOS SISTEMA OMITIDOS MARKDOWN CIFRADO; do
        if grep -q "^${cat_name}|" "$WARN_LOG"; then
            case "$cat_name" in
                PERMISOS) echo "   [Permisos / Sudo]" ;;
                SISTEMA)  echo "   [Archivos de Sistema (/etc)]" ;;
                OMITIDOS) echo "   [Archivos / Enlaces Omitidos]" ;;
                MARKDOWN) echo "   [Excluidos de RICE-CONTEXT.md]" ;;
                CIFRADO)  echo "   [Cifrado]" ;;
            esac
            grep "^${cat_name}|" "$WARN_LOG" | while IFS='|' read -r _ target reason; do
                echo "     • $target -> $reason"
            done
        fi
    done
    echo " (Log completo en: $WARN_LOG)"
else
    echo " Estado: Cobertura completa al 100%. Todos los archivos se guardaron sin errores."
fi
echo "========================================================"
