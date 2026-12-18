#!/bin/bash
set -euo pipefail
# Default timezone to America/Vancouver. TZINFO is accepted for backward compatibility with older docs.
TZ="${TZ:-${TZINFO:-America/Vancouver}}"
export TZ
if [ -f "/usr/share/zoneinfo/${TZ}" ]; then
    echo "Setting timezone to ${TZ}"
    ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime
    echo "${TZ}" > /etc/timezone
else
    echo "WARNING: Unknown timezone '${TZ}'. Leaving the container clock on UTC."
fi
#setting bash variables
FACTORIO_BIN="/opt/factorio/bin/x64/factorio"
SAVE_DIR="/opt/factorio/saves"
CONFIG_DIR="/opt/factorio/config"
MODS_DIR="/opt/factorio/mods"
LOG_DIR="/opt/factorio/log"
function initial_setup () {
echo "****************************************************************************";
echo "****************************************************************************";
echo "                                                                      ";
echo "    ███████╗ █████╗  ██████╗████████╗ ██████╗ ██████╗ ██╗ ██████╗     ";
echo "    ██╔════╝██╔══██╗██╔════╝╚══██╔══╝██╔═══██╗██╔══██╗██║██╔═══██╗    ";
echo "    █████╗  ███████║██║        ██║   ██║   ██║██████╔╝██║██║   ██║    ";
echo "    ██╔══╝  ██╔══██║██║        ██║   ██║   ██║██╔══██╗██║██║   ██║    ";
echo "    ██║     ██║  ██║╚██████╗   ██║   ╚██████╔╝██║  ██║██║╚██████╔╝    ";
echo "    ╚═╝     ╚═╝  ╚═╝ ╚═════╝   ╚═╝    ╚═════╝ ╚═╝  ╚═╝╚═╝ ╚═════╝     ";
echo "                                                                      ";
echo "███████╗██████╗  █████╗  ██████╗███████╗     █████╗  ██████╗ ███████╗ ";
echo "██╔════╝██╔══██╗██╔══██╗██╔════╝██╔════╝    ██╔══██╗██╔════╝ ██╔════╝ ";
echo "███████╗██████╔╝███████║██║     █████╗      ███████║██║  ███╗█████╗   ";
echo "╚════██║██╔═══╝ ██╔══██║██║     ██╔══╝      ██╔══██║██║   ██║██╔══╝   ";
echo "███████║██║     ██║  ██║╚██████╗███████╗    ██║  ██║╚██████╔╝███████╗ ";
echo "╚══════╝╚═╝     ╚═╝  ╚═╝ ╚═════╝╚══════╝    ╚═╝  ╚═╝ ╚═════╝ ╚══════╝ ";
echo "                                                                      ";
echo "        ███████╗███████╗██████╗ ██╗   ██╗███████╗██████╗              ";
echo "        ██╔════╝██╔════╝██╔══██╗██║   ██║██╔════╝██╔══██╗             ";
echo "        ███████╗█████╗  ██████╔╝██║   ██║█████╗  ██████╔╝             ";
echo "        ╚════██║██╔══╝  ██╔══██╗╚██╗ ██╔╝██╔══╝  ██╔══██╗             ";
echo "        ███████║███████╗██║  ██║ ╚████╔╝ ███████╗██║  ██║             ";
echo "        ╚══════╝╚══════╝╚═╝  ╚═╝  ╚═══╝  ╚══════╝╚═╝  ╚═╝             ";
echo "                                                                      ";
echo "****************************************************************************";
echo "****************************************************************************";  
echo "Server Name: ${SERVER_NAME}"
echo "Description: ${SERVER_DESCRIPTION}"
echo "Tags: ${TAGS}"
echo "Ports: ${PORT}, ${RCON_PORT}"
echo "Host User ID: ${UID}"
echo "Host User Group ID: ${GID}"
echo "Version: ${FACTORIO_VERSION}"
echo "Timezone: ${TZ}"
echo ""
echo "****************************************************************************";

groupmod -g ${GID} factorio \
&& usermod -u ${UID} -g ${GID} factorio

echo "Aligning container directory permissions to the host user UID:GID ${UID}:${GID}..."
# Data folders (often host bind mounts with their own owner) are always aligned.
for dir in /opt/factorio/saves /opt/factorio/mods /opt/factorio/config /opt/factorio/log /opt/factorio/scenarios /opt/factorio/script-output; do
    if [ -e "${dir}" ]; then
        chown -R "${UID}:${GID}" "${dir}"
    fi
done
# The game install is already owned by the image default (845:845). Re-own it only when the host UID/GID differ:
# chown on image files copies each one into the container's writable layer (a second full copy of the game).
if [ "$(stat -c '%u:%g' /opt/factorio)" != "${UID}:${GID}" ]; then
    echo "Host UID/GID differ from the image default, re-owning the full game install (one-time per container)..."
    chown -R "${UID}:${GID}" /opt/factorio
fi
echo "Permissions aligned."
echo "****************************************************************************"; 
}
# helper function to generate config.json based on runtime environment variables
function server_config () {
    echo "Begin generating configuration files..."
    # checks for config directory, creates if it doesn't exist
    echo "Creating config directory (if it already does not exist)...Done"
    if [ ! -e "/opt/factorio/config" ]; then
            mkdir -p /opt/factorio/config
    fi
    # load secrets from Docker Secrets if they exist
    echo "Checking for and loading Docker Secrets..."
    if [ -f "/run/secrets/FACTORIO_TOKEN" ]; then
        FACTORIO_TOKEN=$(cat /run/secrets/FACTORIO_TOKEN)
        echo "FACTORIO_TOKEN loaded from your Docker Secret!"
    else
        FACTORIO_TOKEN=""
        echo "FACTORIO_TOKEN Docker Secret not found, using FACTORIO_PASSWORD."
    fi
    if [ -f "/run/secrets/FACTORIO_USERNAME" ]; then
        FACTORIO_USERNAME=$(cat /run/secrets/FACTORIO_USERNAME)
        echo "FACTORIO_USERNAME loaded from your Docker Secret!"
    else
        FACTORIO_USERNAME=""
        echo "FACTORIO_USERNAME Docker Secret not found, implement Docker Secrets!"
    fi
    # Using openssl to generate a random 32 character string if the password is empty
    # Base64 encoding ensures there is no weird characters in the password that could mess up this script
    # Secret values are never echoed: docker logs are retained and shipped (Portainer, log aggregators).
    if [ -f "/run/secrets/RCON_PASSWORD" ]; then
        RCON_PASSWORD=$(cat /run/secrets/RCON_PASSWORD)
        echo "RCON_PASSWORD loaded from your Docker Secret!"
    elif [ -n "${RCON_PASSWORD:-}" ]; then
        echo "RCON_PASSWORD Docker Secret not found, using RCON_PASSWORD from the environment (value not shown)."
    else
        RCON_PASSWORD=$(openssl rand -base64 24)
        echo "RCON_PASSWORD Docker Secret not found, generated a random RCON password for this run (value not shown)."
    fi

    # No hard-coded fallback password. A public server must have a game password secret.
    if [ -f "/run/secrets/FACTORIO_GAME_PASSWORD" ]; then
        FACTORIO_GAME_PASSWORD=$(cat /run/secrets/FACTORIO_GAME_PASSWORD)
        echo "FACTORIO_GAME_PASSWORD loaded from your Docker Secret!"
    else
        FACTORIO_GAME_PASSWORD=""
        echo "FACTORIO_GAME_PASSWORD Docker Secret not found."
    fi
    if [ -z "${FACTORIO_GAME_PASSWORD}" ]; then
        if [ "${IS_PUBLIC:-false}" = "true" ]; then
            echo "ERROR: IS_PUBLIC=true but the FACTORIO_GAME_PASSWORD secret is missing or empty."
            echo "Refusing to publish a server anyone in the public browser could join."
            echo "Put a password in .secrets/FACTORIO_GAME_PASSWORD.txt (mapped in docker-compose.yml) or set IS_PUBLIC=false."
            exit 1
        fi
        echo "WARNING: No game password set. LAN-only server: anyone on your network can join."
    fi
    # create server-settings.json file
    if [ -f "/opt/factorio/config/server-settings.json" ]; then
        echo "Overwriting PREVIOUS server-settings.json..."
    else
        echo "Creating NEW server-settings.json..."
    fi
    # ALLOW_COMMANDS is canonical; ALLOWCOMMANDS (Dockerfile ENV and older docs) is still honored.
    ALLOW_COMMANDS="${ALLOW_COMMANDS:-${ALLOWCOMMANDS:-admins-only}}"
    case "${ALLOW_COMMANDS}" in
        true|false|admins-only) ;;
        *) echo "ERROR: ALLOW_COMMANDS must be true, false or admins-only (got '${ALLOW_COMMANDS}')."; exit 1 ;;
    esac
    # Validate booleans/integers up front so a typo fails with a clear message instead of a JSON parse error.
    for var in IS_PUBLIC IS_LAN REQUIRE_USER_VERIFICATION AUTOSAVE_SERVER_ONLY AUTO_PAUSE \
               AUTO_PAUSE_WHEN_PLAYERS_CONNECT ONLY_ADMINS_CAN_PAUSE IGNORE_PLAYER_LIMIT_FOR_RETURNING_PLAYERS; do
        case "${!var}" in
            true|false) ;;
            *) echo "ERROR: ${var} must be true or false (got '${!var}')."; exit 1 ;;
        esac
    done
    for var in MAX_PLAYERS AUTOSAVE_INTERVAL AUTOSAVE_SLOTS AFK_AUTOKICK_INTERVAL; do
        if ! [[ "${!var}" =~ ^[0-9]+$ ]]; then
            echo "ERROR: ${var} must be a whole number (got '${!var}')."; exit 1
        fi
    done
    # jq handles all escaping, so quotes, apostrophes and backslashes in names/descriptions/passwords are safe.
    # TAGS stays a comma-separated list; blanks are dropped and whitespace trimmed.
    # File is created owner-only because it holds the token and game password.
    (
    umask 077
    jq -n \
        --arg name "${SERVER_NAME}" \
        --arg description "${SERVER_DESCRIPTION}" \
        --arg tags "${TAGS}" \
        --argjson max_players "${MAX_PLAYERS}" \
        --argjson is_public "${IS_PUBLIC}" \
        --argjson is_lan "${IS_LAN}" \
        --argjson require_user_verification "${REQUIRE_USER_VERIFICATION}" \
        --arg allow_commands "${ALLOW_COMMANDS}" \
        --argjson autosave_interval "${AUTOSAVE_INTERVAL}" \
        --argjson autosave_slots "${AUTOSAVE_SLOTS}" \
        --argjson autosave_only_on_server "${AUTOSAVE_SERVER_ONLY}" \
        --argjson afk_autokick_interval "${AFK_AUTOKICK_INTERVAL}" \
        --argjson auto_pause "${AUTO_PAUSE}" \
        --argjson auto_pause_when_players_connect "${AUTO_PAUSE_WHEN_PLAYERS_CONNECT}" \
        --argjson only_admins_can_pause "${ONLY_ADMINS_CAN_PAUSE}" \
        --argjson ignore_player_limit "${IGNORE_PLAYER_LIMIT_FOR_RETURNING_PLAYERS}" \
        --arg token "${FACTORIO_TOKEN}" \
        --arg username "${FACTORIO_USERNAME}" \
        --arg game_password "${FACTORIO_GAME_PASSWORD}" \
        '{
            name: $name,
            description: $description,
            tags: ($tags | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))),
            max_players: $max_players,
            visibility: { public: $is_public, lan: $is_lan },
            require_user_verification: $require_user_verification,
            allow_commands: $allow_commands,
            autosave_interval: $autosave_interval,
            autosave_slots: $autosave_slots,
            autosave_only_on_server: $autosave_only_on_server,
            afk_autokick_interval: $afk_autokick_interval,
            auto_pause: $auto_pause,
            auto_pause_when_players_connect: $auto_pause_when_players_connect,
            only_admins_can_pause_the_game: $only_admins_can_pause,
            ignore_player_limit_for_returning_players: $ignore_player_limit,
            token: $token,
            username: $username,
            game_password: $game_password,
            minimum_segment_size: 25,
            minimum_segment_size_peer_count: 20,
            maximum_segment_size: 100,
            maximum_segment_size_peer_count: 10,
            minimum_latency_in_ticks: 2,
            max_heartbeats_per_second: 60,
            max_upload_slots: 0,
            max_upload_in_kilobytes_per_second: 0
        }' > /opt/factorio/config/server-settings.json
    )
    echo "COMPLETED -- Configuration JSON file created at /opt/factorio/config."
    echo "Aligning Factorio Config directory permissions to UID:GID ${UID}:${GID}..."
    chown -R "${UID}:${GID}" /opt/factorio/config
    echo "COMPLETED -- Configuration JSON file permissions now aligned!"
    echo "****************************************************************************";
    echo "Begin save file handling..."
    echo "****************************************************************************";
}
# Creates a brand-new map. Runs as the factorio user so the file is owned correctly.
function create_new_save () {
    echo "Creating a new map at ${1}..."
    gosu factorio "${FACTORIO_BIN}" --create "${1}"
    echo "Created new save at ${1}"
}
# Newest *.zip in the saves folder (uploads and autosaves alike), or empty if there are none.
function newest_save () {
    find "${SAVE_DIR}" -maxdepth 1 -type f -name '*.zip' -printf '%T@\t%p\n' | sort -rn | awk -F'\t' 'NR==1 {print $2}'
}
# Save selection, in order:
#   1. SAVE_NAME set   -> load exactly that file; refuse to start if it's missing (never create over it).
#   2. LOAD_LATEST_SAVE=true  -> load the newest *.zip in the saves folder.
#   3. LOAD_LATEST_SAVE=false -> load _autosave1.zip.
# A new map is only created when the saves folder has no save to load.
function save_file_handler () {
    LOAD_LATEST_SAVE=${LOAD_LATEST_SAVE:-true}
    mkdir -p "${SAVE_DIR}"
    chown "${UID}:${GID}" "${SAVE_DIR}"
    if [[ -n "${SAVE_NAME:-}" ]]; then
        LOAD_SAVE="${SAVE_DIR}/${SAVE_NAME}"
        if [[ ! -f "${LOAD_SAVE}" ]]; then
            echo "ERROR: SAVE_NAME=${SAVE_NAME} was not found in ${SAVE_DIR}. Saves present (newest first):"
            find "${SAVE_DIR}" -maxdepth 1 -type f -name '*.zip' -printf '%T@\t%f\n' | sort -rn | awk -F'\t' '{print "  " $2} END {if (NR == 0) print "  (none)"}'
            echo "Refusing to start so an existing world is never replaced by a new map."
            echo "Fix SAVE_NAME, upload the save, or clear SAVE_NAME to load the newest save (or create one if the folder is empty)."
            exit 1
        fi
        echo "Loading save named by SAVE_NAME: ${LOAD_SAVE}"
    elif [[ "${LOAD_LATEST_SAVE}" == "true" ]]; then
        LOAD_SAVE=$(newest_save)
        if [[ -z "${LOAD_SAVE}" ]]; then
            echo "No saves found in ${SAVE_DIR}."
            LOAD_SAVE="${SAVE_DIR}/_autosave1.zip"
            create_new_save "${LOAD_SAVE}"
        else
            echo "Loading newest save: ${LOAD_SAVE}"
        fi
    else
        LOAD_SAVE="${SAVE_DIR}/_autosave1.zip"
        if [[ ! -f "${LOAD_SAVE}" ]]; then
            create_new_save "${LOAD_SAVE}"
        fi
        echo "Loading ${LOAD_SAVE}"
    fi

echo "Aligning Factorio Saves directory permissions to UID:GID ${UID}:${GID}..."
chown -R "${UID}:${GID}" /opt/factorio/saves
echo "COMPLETED -- Permissions aligned!"
}
# function to build a complete the Factorio server command line argument and run it.
function rungame () {
    echo "Building commandline to start Factorio server..."
    SERVER_CMD=("${FACTORIO_BIN}" \
    "--start-server" "${LOAD_SAVE}" \
    "--server-settings" "${CONFIG_DIR}/server-settings.json" \
    "--port" "${PORT}" \
    "--rcon-port" "${RCON_PORT}" \
    "--rcon-password" "${RCON_PASSWORD}" \
    "--console-log" "${LOG_DIR}/console.log" 
    ) # Close the array FIRST
# Then add conditional elements AFTER

if [[ -f "${CONFIG_DIR}/server-whitelist.json" ]]; then
    SERVER_CMD+=("--server-whitelist" "${CONFIG_DIR}/server-whitelist.json")
fi

if [[ -f "${CONFIG_DIR}/server-banlist.json" ]]; then
    SERVER_CMD+=("--server-banlist" "${CONFIG_DIR}/server-banlist.json")
fi

if [[ -f "${CONFIG_DIR}/server-adminlist.json" ]]; then
    SERVER_CMD+=("--server-adminlist" "${CONFIG_DIR}/server-adminlist.json")
fi

##_comment out the following line because it'll expose the secrets in logs, uncomment for debugging only.
##echo "Command built: ${SERVER_CMD[*]}"
echo "Starting Factorio server..."
    exec gosu factorio "${SERVER_CMD[@]}" 
echo "****************************************************************************";
echo "Factorio Server Running."
echo "****************************************************************************";
echo ░█▀▀░█░░░█▀█░█▀█░░░▀░█▀▀░█▄█░░░█░█░█▀█░█
echo ░▀▀█░█░░░█░█░█▀▀░░░░░█▀▀░█░█░░░█░█░█▀▀░▀
echo ░▀▀▀░▀▀▀░▀▀▀░▀░░░░░░░▀▀▀░▀░▀░░░▀▀▀░▀░░░▀  
echo "****************************************************************************";
}

#================================
# Main script execution
initial_setup
server_config
save_file_handler
rungame

#================================

