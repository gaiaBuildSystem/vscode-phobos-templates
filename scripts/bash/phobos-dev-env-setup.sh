#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# phobos-dev-env-setup.sh — Install phobos-dev environment system-wide
# Run as your normal user:  ./phobos-dev-env-setup.sh
# Per-user assets go to ~/.phobos-dev; the system-wide bits (/usr/local/bin
# and /usr/share/bash-completion/completions/) are installed through
# sudo automatically. Running it with plain `sudo` also works: the
# invoking user's home is resolved from $SUDO_USER.
# ============================================================

echo "=== Installing Phobos dev environment ==="

# --- Resolve the real (non-root) user and its home directory ---
if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        __PDEV_REAL_USER="$SUDO_USER"
    else
        __PDEV_REAL_USER="root"
    fi
else
    if ! command -v sudo > /dev/null 2>&1; then
        echo "ERROR: sudo is required to install phobos-dev system-wide."
        exit 1
    fi
    SUDO="sudo"
    __PDEV_REAL_USER="$(id -un)"
fi

HOME="$(getent passwd "$__PDEV_REAL_USER" | cut -d: -f6)"
if [ -z "$HOME" ] || [ ! -d "$HOME" ]; then
    echo "ERROR: Could not resolve home directory for user '$__PDEV_REAL_USER'."
    exit 1
fi
export HOME

__PDEV_COMPOSE_FILE="$HOME/.phobos-dev/docker-compose.yml"
__PDEV_BASH_COMPLETION_FILE="$HOME/.phobos-dev/phobos-dev-completion.bash"
export __PDEV_APOLLOX_REPO="gaiaBuildSystem/vscode-phobos-templates"
export __PDEV_APOLLOX_BRANCH="dev"
export __PDEV_BRANCH="dev"
export __PDEV_UUID=$(id -u "$__PDEV_REAL_USER")
export __PDEV_DGID=$(getent group docker | cut -d: -f3 2>/dev/null || echo 100)

# --- Create .phobos-dev directory and download required files ---
# migrate per-user assets from the old ~/.tcd location (pre-rename)
if [ -d "$HOME/.tcd" ] && [ ! -d "$HOME/.phobos-dev" ]; then
    echo "Migrating $HOME/.tcd to $HOME/.phobos-dev ..."
    mv "$HOME/.tcd" "$HOME/.phobos-dev"
fi
if [ ! -d "$HOME/.phobos-dev" ]; then
    echo "Creating $HOME/.phobos-dev ..."
    mkdir -p "$HOME/.phobos-dev"
else
    echo "Found $HOME/.phobos-dev ... Cleaning up old assets ..."
    rm -rf "$HOME/.phobos-dev/docker-compose.yml"
    rm -rf "$HOME/.phobos-dev/torizon-dev-completion.bash"
    rm -rf "$HOME/.phobos-dev/phobos-dev-completion.bash"
fi

# Download docker-compose.yml if missing
if [ ! -f "$__PDEV_COMPOSE_FILE" ]; then
    echo "Downloading docker-compose.yml from GitHub ..."
    wget -q "https://raw.githubusercontent.com/$__PDEV_APOLLOX_REPO/$__PDEV_APOLLOX_BRANCH/scripts/container/docker-compose.yml" -O "$__PDEV_COMPOSE_FILE" || { echo "Warning: Could not download docker-compose.yml"; exit 1; }
fi

# Download bash completion if missing
if [ ! -f "$__PDEV_BASH_COMPLETION_FILE" ]; then
    echo "Downloading bash completion from GitHub ..."
    wget -q "https://raw.githubusercontent.com/$__PDEV_APOLLOX_REPO/$__PDEV_APOLLOX_BRANCH/scripts/bash/phobos-dev-completion.bash" -O "$__PDEV_BASH_COMPLETION_FILE" || true
fi

# If we were invoked through sudo, give ~/.phobos-dev back to the real user so the
# phobos-dev wrapper (which runs unprivileged) can update these files later.
if [ "$(id -u)" -eq 0 ] && [ "$__PDEV_REAL_USER" != "root" ]; then
    chown -R "$__PDEV_REAL_USER": "$HOME/.phobos-dev"
fi

# --- Compute workspace hash for container naming (needed by compose template) ---
myhash=$(echo -n "$PWD" | openssl dgst -sha256 | sed 's/^.* //')
export __PDEV_SHA_DIR=$myhash

# --- Pull the Docker image ---
echo "Pulling the dev image ..."
docker compose -f "$__PDEV_COMPOSE_FILE" pull torizon-dev

# --- Resolve target paths (system-wide, written through sudo) ---
TARGET_BIN="/usr/local/bin/phobos-dev"
TARGET_COMPLETION_FILE="/usr/share/bash-completion/completions/phobos-dev"

if [ -n "$SUDO" ]; then
    echo "Installing system-wide files (you may be asked for your sudo password) ..."
fi

$SUDO mkdir -p "$(dirname "$TARGET_BIN")"
$SUDO mkdir -p "$(dirname "$TARGET_COMPLETION_FILE")"

__PDEV_TMP_BIN="$(mktemp)"
trap 'rm -f "$__PDEV_TMP_BIN"' EXIT

cat > "$__PDEV_TMP_BIN" <<'ENDOFSCRIPT'
#!/usr/bin/env bash

# ============================================================
# phobos-dev — standalone wrapper for the Phobos dev environment
# System-wide installation (installed by phobos-dev-env-setup.sh, requires root)
# Replaces the inline function in phobos-dev-env-setup.sh so you can run
# `phobos-dev` directly from anywhere without sourcing anything.
# ============================================================

# --- Environment variables (must be set before docker commands) ---
__PDEV_COMPOSE_FILE="$HOME/.phobos-dev/docker-compose.yml"
export __PDEV_APOLLOX_REPO="gaiaBuildSystem/vscode-phobos-templates"
export __PDEV_BRANCH="dev"
export __PDEV_APOLLOX_BRANCH="dev"
export __PDEV_UUID=$(id -u 2>/dev/null || echo 0)
export __PDEV_DGID=$(getent group docker | cut -d: -f3 2>/dev/null || echo 100)

# --- Clean mode: remove all phobos-dev containers if --clean is passed ---
CLEAN_MODE=false
CLEAN_ASSUME_YES=false
if [[ "${1:-}" == "--clean" || "${1:-}" == "-c" ]]; then
    CLEAN_MODE=true
    # --yes / -y: remove everything (running containers included) without asking
    if [[ "${2:-}" == "--yes" || "${2:-}" == "-y" ]]; then
        CLEAN_ASSUME_YES=true
    fi
fi

if [ "$CLEAN_MODE" = true ]; then
    echo "=== Cleaning up phobos-dev containers ==="
    # Match containers from both the old torizon-dev and new phobos-dev naming,
    # so a migration leaves nothing behind
    __list_dev_containers() {
        { docker ps -aq -f name="torizon-dev-[a-f0-9]+" 2>/dev/null || true
          docker ps -aq -f name="phobos-dev-[a-f0-9]+" 2>/dev/null || true; } | sort -u
    }

    # List all matching containers
    MATCHING=$(__list_dev_containers)

    if [ -z "$MATCHING" ]; then
        echo "No phobos-dev containers found. Nothing to clean."
        echo ""
        echo "To re-enter a dev environment, run:"
        echo "  phobos-dev              # start fresh for current workspace"
        exit 0
    fi

    # Collect container names and details
    echo "Found the following phobos-dev containers:"
    CONT_LIST=""
    while IFS= read -r cid; do
        [ -z "$cid" ] && continue
        NAME=$(docker inspect --format='{{.Name}}' "$cid" 2>/dev/null || echo "unknown")
        STATE=$(docker inspect --format='{{.State.Status}}' "$cid" 2>/dev/null || echo "unknown")
        CREATED=$(docker inspect --format='{{.Created}}' "$cid" 2>/dev/null || echo "unknown")

        if [ "$STATE" = "running" ]; then
            echo "  ⚠️  $NAME — running (created: $CREATED)"
            if [ "$CLEAN_ASSUME_YES" = true ]; then
                CONFIRM="y"
            else
                # stdin is the container list here, so ask on the terminal
                read -r -p "Stop and remove? [y/N] " CONFIRM < /dev/tty || CONFIRM=""
            fi
            if [[ ! "${CONFIRM,,}" =~ ^y(es)?$ ]]; then
                echo "Aborted. Containers preserved."
                exit 0
            fi
        else
            echo "  ℹ️   $NAME — stopped/missing (created: $CREATED)"
        fi
        CONT_LIST="$CONT_LIST $cid"
    done < <(__list_dev_containers)

    # Stop all running containers first
    for cid in $CONT_LIST; do
        [ -z "$cid" ] && continue
        docker stop "$cid" > /dev/null 2>&1 || true
    done

    # Remove all matching containers
    echo ""
    echo "Removing containers..."
    REMOVED=0
    while IFS= read -r cid; do
        [ -z "$cid" ] && continue
        if docker rm "$cid" > /dev/null 2>&1; then
            echo "  ✅ Removed $cid"
            REMOVED=$((REMOVED + 1))
        else
            echo "  ❌ Failed to remove $cid"
        fi
    done < <(__list_dev_containers)

    echo ""
    if [ "$REMOVED" -gt 0 ]; then
        echo "✅ Removed $REMOVED phobos-dev container(s)."
    else
        echo "ℹ️   No containers were removed."
    fi

    # Clean up any leftover ~/.phobos-dev docker-compose references for these
    # containers (the compose file is workspace-specific, no need to touch it)

    exit 0
fi

# --- Update mode: refresh compose file and pull the latest image ---
if [[ "${1:-}" == "--update" || "${1:-}" == "-u" ]]; then
    echo "=== Updating the phobos-dev environment image ==="

    mkdir -p "$HOME/.phobos-dev"

    # The compose template interpolates this, so it must be set even though
    # we are not creating a container here
    export __PDEV_SHA_DIR=$(echo -n "$PWD" | openssl dgst -sha256 | sed 's/^.* //')

    # Refresh docker-compose.yml, it may point to a new image tag
    __PDEV_COMPOSE_TMP="$(mktemp)"
    if wget -q "https://raw.githubusercontent.com/$__PDEV_APOLLOX_REPO/$__PDEV_APOLLOX_BRANCH/scripts/container/docker-compose.yml" -O "$__PDEV_COMPOSE_TMP" 2>/dev/null; then
        mv "$__PDEV_COMPOSE_TMP" "$__PDEV_COMPOSE_FILE"
        echo "Refreshed $__PDEV_COMPOSE_FILE"
    else
        rm -f "$__PDEV_COMPOSE_TMP"
        if [ ! -f "$__PDEV_COMPOSE_FILE" ]; then
            echo "Error: Could not download docker-compose.yml"
            exit 1
        fi
        echo "Warning: Could not refresh docker-compose.yml, using the existing one"
    fi

    echo "Pulling the dev image ..."
    docker compose -f "$__PDEV_COMPOSE_FILE" pull torizon-dev || { echo "Error: Failed to pull the dev image"; exit 1; }

    # Existing containers keep running the image they were created from,
    # so point out the ones that are now outdated
    __PDEV_IMAGE=$(docker compose -f "$__PDEV_COMPOSE_FILE" config --images torizon-dev 2>/dev/null | head -n1)
    __PDEV_IMAGE_ID=$(docker image inspect --format='{{.Id}}' "$__PDEV_IMAGE" 2>/dev/null || true)
    OUTDATED=""
    while IFS= read -r cid; do
        [ -z "$cid" ] && continue
        CONT_IMAGE_ID=$(docker inspect --format='{{.Image}}' "$cid" 2>/dev/null || true)
        if [ -n "$__PDEV_IMAGE_ID" ] && [ "$CONT_IMAGE_ID" != "$__PDEV_IMAGE_ID" ]; then
            OUTDATED="$OUTDATED $(docker inspect --format='{{.Name}}' "$cid" 2>/dev/null | sed 's|^/||')"
        fi
    done < <({ docker ps -aq -f name="torizon-dev-[a-f0-9]+" 2>/dev/null || true
               docker ps -aq -f name="phobos-dev-[a-f0-9]+" 2>/dev/null || true; } | sort -u)

    echo ""
    echo "✅ The dev image is up to date."
    if [ -n "$OUTDATED" ]; then
        echo ""
        echo "⚠️  The following containers still use the previous image:"
        for name in $OUTDATED; do
            echo "  - $name"
        done
        echo ""
        echo "To recreate them with the new image, run:"
        echo "  phobos-dev --clean      # then run phobos-dev again in each workspace"
    fi

    exit 0
fi

# --- Compute container name hash (only needed for normal operation) ---
myhash=$(echo -n "$PWD" | openssl dgst -sha256 | sed 's/^.* //')
export __PDEV_SHA_DIR=$myhash

# --- Continue with normal operation only if not in clean mode ---

# --- Ensure ~/.phobos-dev directory exists ---
if [ ! -d "$HOME/.phobos-dev" ]; then
    mkdir -p "$HOME/.phobos-dev"
fi

__PDEV_BASH_COMPLETION_FILE="$HOME/.phobos-dev/phobos-dev-completion.bash"

# Download docker-compose.yml if missing (vars are now set above)
if [ ! -f "$__PDEV_COMPOSE_FILE" ]; then
    set +e
    wget -q "https://raw.githubusercontent.com/$__PDEV_APOLLOX_REPO/$__PDEV_APOLLOX_BRANCH/scripts/container/docker-compose.yml" -O "$__PDEV_COMPOSE_FILE" 2>/dev/null || { echo "Warning: Could not download docker-compose.yml"; exit 1; }
    set -e
fi

# Refresh a compose file cached from the pre-rename era: its __TCD_*
# interpolation would no longer resolve with the renamed variables
if [ -f "$__PDEV_COMPOSE_FILE" ] && grep -q '__TCD_' "$__PDEV_COMPOSE_FILE"; then
    echo "Refreshing stale docker-compose.yml ..."
    __PDEV_COMPOSE_TMP="$(mktemp)"
    if wget -q "https://raw.githubusercontent.com/$__PDEV_APOLLOX_REPO/$__PDEV_APOLLOX_BRANCH/scripts/container/docker-compose.yml" -O "$__PDEV_COMPOSE_TMP" 2>/dev/null; then
        mv "$__PDEV_COMPOSE_TMP" "$__PDEV_COMPOSE_FILE"
        echo "Refreshed $__PDEV_COMPOSE_FILE"
    else
        rm -f "$__PDEV_COMPOSE_TMP"
        echo "Warning: stale docker-compose.yml could not be refreshed, container creation may fail"
    fi
fi

# Download bash completion if missing (local copy)
if [ ! -f "$__PDEV_BASH_COMPLETION_FILE" ]; then
    wget -q "https://raw.githubusercontent.com/$__PDEV_APOLLOX_REPO/$__PDEV_APOLLOX_BRANCH/scripts/bash/phobos-dev-completion.bash" -O "$__PDEV_BASH_COMPLETION_FILE" 2>/dev/null || true
fi

# --- WSL support ---
# On WSL the container must see the Windows drives and the WSL interop
# socket so Windows binaries (powershell.exe, cmd.exe, ...) can be run from
# inside it, and the Windows directories must be in its PATH.
__PDEV_COMPOSE_ARGS=(-f "$__PDEV_COMPOSE_FILE")
__PDEV_IS_WSL=false
if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
    __PDEV_IS_WSL=true
fi

if [ "$__PDEV_IS_WSL" = true ]; then
    # Windows drive mount points (drvfs), e.g. /mnt/c, /mnt/d ...
    __PDEV_WSL_MOUNTS=$(awk '$3 == "drvfs" || ($3 == "9p" && $4 ~ /aname=drvfs/) { print $2 }' /proc/mounts 2>/dev/null | sort -u)

    # The interop socket is per WSL session; if the variable is not set
    # (e.g. shell not started by WSL) use the most recent socket
    if [ -z "${WSL_INTEROP:-}" ]; then
        WSL_INTEROP=$(ls -t /run/WSL/*_interop 2>/dev/null | head -n1)
    fi
    export WSL_INTEROP

    # Compose override with the WSL specific mounts. /mnt is already
    # mounted by the base compose file, so only add drives outside of it
    __PDEV_WSL_COMPOSE_FILE="$HOME/.phobos-dev/docker-compose.wsl.yml"
    {
        echo "services:"
        echo "  torizon-dev:"
        echo "    environment:"
        echo "      - WSL_INTEROP=\${WSL_INTEROP}"
        echo "    volumes:"
        echo "      - /run/WSL:/run/WSL"
        [ -d /usr/lib/wsl ] && echo "      - /usr/lib/wsl:/usr/lib/wsl:ro"
        for mp in $__PDEV_WSL_MOUNTS; do
            case "$mp" in
                /mnt|/mnt/*) ;;
                *) echo "      - \"$mp:$mp\"" ;;
            esac
        done
    } > "$__PDEV_WSL_COMPOSE_FILE"
    __PDEV_COMPOSE_ARGS+=(-f "$__PDEV_WSL_COMPOSE_FILE")

    # Windows PATH entries: the ones from the host PATH that live on a
    # Windows drive, plus the Windows system directories as a fallback
    __PDEV_WSL_PATH=""
    __pdev_add_wsl_path() {
        case ":$__PDEV_WSL_PATH:" in
            *":$1:"*) ;;
            *) __PDEV_WSL_PATH="${__PDEV_WSL_PATH:+$__PDEV_WSL_PATH:}$1" ;;
        esac
    }
    IFS=':' read -r -a __pdev_host_path <<< "$PATH"
    for d in "${__pdev_host_path[@]}"; do
        for mp in $__PDEV_WSL_MOUNTS; do
            case "$d" in
                "$mp"|"$mp"/*) __pdev_add_wsl_path "$d"; break ;;
            esac
        done
    done
    for mp in $__PDEV_WSL_MOUNTS; do
        if [ -d "$mp/Windows/System32" ]; then
            __pdev_add_wsl_path "$mp/Windows/System32"
            __pdev_add_wsl_path "$mp/Windows"
            __pdev_add_wsl_path "$mp/Windows/System32/WindowsPowerShell/v1.0"
        fi
    done

    # Windows binaries translate the current directory to a Windows path
    # (\\wsl.localhost\<distro>\...) and fail with "Invalid argument" when it
    # does not exist on the WSL host. Inside the container that is the case
    # for /workspace, /home/torizon and the zygote scripts folder, and zygote
    # cd's into the latter. So put shims first in the container PATH that
    # move to the workspace (mounted at the same path as on the host) before
    # running the real binary. ~/.phobos-dev is mounted at
    # /home/torizon/.phobos-dev
    __PDEV_WSL_SHIM_DIR="$HOME/.phobos-dev/wsl-bin"
    mkdir -p "$__PDEV_WSL_SHIM_DIR"
    cat > "$__PDEV_WSL_SHIM_DIR/phobos-dev-wsl-exe" <<'ENDOFSHIM'
#!/usr/bin/env bash
# phobos-dev WSL shim, see phobos-dev-env-setup.sh
__name="$(basename "$0")"
__real=""
IFS=':' read -r -a __dirs <<< "${PDEV_WSL_PATH:-}"
for __d in "${__dirs[@]}"; do
    if [ -x "$__d/$__name" ]; then
        __real="$__d/$__name"
        break
    fi
done
if [ -z "$__real" ]; then
    echo "$__name: command not found" >&2
    exit 127
fi
case "$PWD/" in
    "${APOLLOX_WORKSPACE:-/nonexistent}/"*|/mnt/*) ;;
    *) cd "${APOLLOX_WORKSPACE:-/}" 2>/dev/null || cd / ;;
esac
exec "$__real" "$@"
ENDOFSHIM
    chmod 0755 "$__PDEV_WSL_SHIM_DIR/phobos-dev-wsl-exe"
    for exe in powershell.exe pwsh.exe cmd.exe wsl.exe explorer.exe netsh.exe ipconfig.exe clip.exe; do
        ln -sf phobos-dev-wsl-exe "$__PDEV_WSL_SHIM_DIR/$exe"
    done
fi

# --- Container management (mirrors the original wrapper function) ---
if [ "$(docker ps -aq -f name="phobos-dev-$myhash")" ]; then
    # Container exists — check if it's running
    CONT_STATUS=$(docker inspect --format='{{.State.Status}}' "phobos-dev-$myhash" 2>/dev/null || echo "unknown")
    if [ "$CONT_STATUS" != "running" ]; then
        docker start "phobos-dev-$myhash" > /dev/null 2>&1
        echo "Container 'phobos-dev-$myhash' was stopped, starting it..."
    fi

    # Containers created before WSL support was added lack the interop mount
    if [ "$__PDEV_IS_WSL" = true ] && \
        ! docker inspect --format='{{range .Mounts}}{{.Destination}} {{end}}' "phobos-dev-$myhash" 2>/dev/null | grep -qw "/run/WSL"; then
        echo "⚠️  This container was created without the WSL mounts, Windows binaries will not work."
        echo "   Recreate it with:  phobos-dev --clean && phobos-dev"
    fi
else
    # Create a new container for this workspace
    _workspace=$(basename "$PWD")
    echo "Configuring environment for the [$_workspace] workspace ..."
    echo "Please wait ..."

    docker compose "${__PDEV_COMPOSE_ARGS[@]}" run \
        --entrypoint /bin/bash \
        --name "phobos-dev-$myhash" \
        --user root \
        -d torizon-dev > /dev/null 2>&1 || { echo "Error: Failed to create container"; exit 1; }

    # Set up user/group ownership inside the container
    docker exec -it --user root "phobos-dev-$myhash" usermod -u $__PDEV_UUID torizon
    docker exec -it --user root "phobos-dev-$myhash" groupadd -g $__PDEV_DGID docker 2>/dev/null || true
    docker exec -it --user root "phobos-dev-$myhash" usermod -aG $__PDEV_DGID torizon 2>/dev/null || true
    docker exec -it --user root "phobos-dev-$myhash" chown -R torizon:torizon /home/torizon
fi

# --- Execute zygote with any passed arguments ---
if [ "$__PDEV_IS_WSL" = true ]; then
    # WSL_INTEROP changes between WSL sessions, so pass it on every exec.
    # Append the Windows PATH entries to the container PATH, with the cwd
    # shims (see above) in front. Start in the workspace host path for the
    # same cwd reason. The legacy TCD_* names are forwarded too so hosts
    # still exporting them keep working.
    docker exec -it --user torizon -w "$PWD" \
        -e "WSL_INTEROP=$WSL_INTEROP" \
        -e "PDEV_WSL_PATH=$__PDEV_WSL_PATH" \
        -e TCD_WSL_PATH \
        -e PDEV_DEVICE_PASSWORD \
        -e TCD_DEVICE_PASSWORD \
        -e PDEV_DEBUG_STACK \
        -e TDC_DEBUG_STACK \
        "phobos-dev-$myhash" \
        bash -c 'export PATH="/home/torizon/.phobos-dev/wsl-bin:$PATH${PDEV_WSL_PATH:+:$PDEV_WSL_PATH}"; exec zygote "$@"' zygote "$@"
else
    # forward the device password (if set on the host) for "connect cli"
    # start in the workspace host path (mounted as ${PWD}:${PWD}) so tools
    # that spawn sibling containers through the host docker socket (opus,
    # docker compose, ...) bind mount real host paths instead of /workspace
    docker exec -it --user torizon -w "$PWD" \
        -e PDEV_DEVICE_PASSWORD -e TCD_DEVICE_PASSWORD \
        -e PDEV_DEBUG_STACK -e TDC_DEBUG_STACK \
        "phobos-dev-$myhash" zygote "$@"
fi
ENDOFSCRIPT

$SUDO install -m 0755 "$__PDEV_TMP_BIN" "$TARGET_BIN"
echo "Installed phobos-dev script: $TARGET_BIN (system-wide)"

# Older versions installed a per-user copy in ~/.local/bin, which comes first
# in PATH and would shadow the system-wide one. Remove it if it is ours.
__PDEV_OLD_BIN="$HOME/.local/bin/torizon-dev"
if [ -f "$__PDEV_OLD_BIN" ] && grep -q "standalone wrapper for Torizon dev environment" "$__PDEV_OLD_BIN"; then
    rm -f "$__PDEV_OLD_BIN"
    echo "Removed old per-user torizon-dev: $__PDEV_OLD_BIN"
fi
hash -r 2>/dev/null || true

# Install (or refresh) completion in the system-wide location
if [ -f "$__PDEV_BASH_COMPLETION_FILE" ]; then
    $SUDO install -m 0644 "$__PDEV_BASH_COMPLETION_FILE" "$TARGET_COMPLETION_FILE" || true
fi

echo ""
echo "✅ Phobos dev environment installed!"
echo "   Command:  phobos-dev"
echo "   Completions: added to /usr/share/bash-completion/completions/"
echo ""
echo "Next time you open a Phobos project, just run:"
echo "    phobos-dev          # enters the dev container with zygote"
echo ""
echo "To remove all phobos-dev containers:"
echo "    phobos-dev --clean        # asks before removing running containers"
echo "    phobos-dev --clean --yes  # removes all without asking"
echo ""
echo "To update the phobos-dev container image:"
echo "    phobos-dev --update"
