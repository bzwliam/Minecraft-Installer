
#!/usr/bin/env bash

set -Eeuo pipefail

BASE="/home/Minecraft"
UA="Minecraft-Installer/2.0 (https://github.com/bzwliam/Minecraft-Installer)"
API="https://fill.papermc.io/v3/projects"
MANIFEST="https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"

GREEN='\033[1;32m'
RED='\033[1;31m'
NC='\033[0m'

exec 3</dev/tty
exec 4>/dev/tty

LOG="$(mktemp)"
WORK="$(mktemp -d)"

cleanup() {
    rm -rf "$WORK"
    rm -f "$LOG"
}

trap cleanup EXIT

header() {
    clear >&4
    printf "${GREEN}" >&4
    cat >&4 <<'EOF'
============================================
         MINECRAFT SERVER INSTALLER
                   v2.0
============================================
EOF
    printf "${NC}\n" >&4
}

fail() {
    header
    printf "${RED}ERROR: %s${NC}\n" "$1" >&4

    if [[ -s "$LOG" ]]; then
        tail -n 25 "$LOG" >&4
    fi

    exit 1
}

trap 'fail "Unexpected error on line $LINENO"' ERR

fetch() {
    curl -fsSL \
        --retry 3 \
        --connect-timeout 15 \
        -A "$UA" "$1"
}

task() {
    local message="$1"
    shift

    header
    printf "${GREEN}%s${NC}\n" "$message" >&4

    if ! "$@" >"$LOG" 2>&1; then
        fail "$message failed."
    fi

    header
}

menu() {
    local prompt="$1"
    shift

    header

    CHOICE=$(whiptail \
        --title "Minecraft Installer" \
        --menu "$prompt" \
        22 72 12 \
        "$@" \
        3>&1 1>&4 2>&3 <&3) || exit 0

    header
}

input() {
    header

    ANSWER=$(whiptail \
        --title "Minecraft Installer" \
        --inputbox "$1" \
        10 70 "$2" \
        3>&1 1>&4 2>&3 <&3) || exit 0

    header
}

confirm() {
    header

    if whiptail \
        --title "Minecraft Installer" \
        --yesno "$1" 12 70 <&3 >&4; then
        header
        return 0
    fi

    header
    return 1
}

[[ "$EUID" -eq 0 ]] ||
    fail "Please run this installer as root."

[[ -f /etc/debian_version ]] ||
    fail "Debian or Ubuntu is required."

if ! command -v whiptail >/dev/null ||
   ! command -v jq >/dev/null ||
   ! command -v tmux >/dev/null; then

    task "Updating package lists..." \
        apt-get update

    task "Installing required packages..." \
        apt-get install -y \
        curl jq tmux whiptail \
        ca-certificates tar gzip
fi

menu "What do you want to do?" \
    install "Install Minecraft" \
    update "Update Minecraft" \
    exit "Do nothing"

ACTION="$CHOICE"

[[ "$ACTION" != "exit" ]] || exit 0

if [[ "$ACTION" == "install" ]]; then

    menu "Select your server software:" \
        paper "Paper" \
        vanilla "Vanilla" \
        folia "Folia" \
        purpur "Purpur" \
        fabric "Fabric" \
        velocity "Velocity Proxy"

    TYPE="$CHOICE"

    input "Server name:" "$TYPE"
    NAME="$ANSWER"

    [[ "$NAME" =~ ^[a-zA-Z0-9_-]+$ ]] ||
        fail "Invalid server name."

    DIR="$BASE/$NAME"

    [[ ! -e "$DIR" ]] ||
        fail "This server already exists."

else

    OPTIONS=()

    for CONF in "$BASE"/*/settings.conf; do
        [[ -f "$CONF" ]] || continue
        NAME="$(basename "$(dirname "$CONF")")"
        OPTIONS+=("$NAME" "Installed server")
    done

    [[ ${#OPTIONS[@]} -gt 0 ]] ||
        fail "No installed servers found."

    menu "Select a server to update:" "${OPTIONS[@]}"

    NAME="$CHOICE"
    DIR="$BASE/$NAME"

    read -r TYPE VERSION RAM JAVA_VERSION \
        < "$DIR/settings.conf"

    if runuser -u minecraft -- \
        tmux has-session -t "=$NAME" 2>/dev/null; then

        fail "Stop the server before updating."
    fi
fi

header
echo "Loading available versions..." >&4

case "$TYPE" in

    paper|folia|velocity)

        DATA="$(fetch "$API/$TYPE")" ||
            fail "PaperMC API unavailable."

        VERSIONS="$(jq -er '
            [.versions[][] | strings]
            | map(select(test("SNAPSHOT"; "i") | not))
            | unique[]
        ' <<< "$DATA" | sort -Vr)"

        ;;

    vanilla)

        DATA="$(fetch "$MANIFEST")" ||
            fail "Mojang API unavailable."

        VERSIONS="$(jq -er '
            .versions[]
            | select(.type == "release")
            | .id
        ' <<< "$DATA")"

        ;;

    purpur)

        DATA="$(fetch \
            "https://api.purpurmc.org/v2/purpur")" ||
            fail "Purpur API unavailable."

        VERSIONS="$(jq -er \
            '.versions[]' <<< "$DATA" | sort -Vr)"

        ;;

    fabric)

        DATA="$(fetch \
            "https://meta.fabricmc.net/v2/versions/game")" ||
            fail "Fabric API unavailable."

        VERSIONS="$(jq -er '
            .[]
            | select(.stable == true)
            | .version
        ' <<< "$DATA")"

        ;;

    *)
        fail "Unsupported server software."
        ;;

esac

OPTIONS=()

while IFS= read -r V; do
    [[ -n "$V" ]] || continue
    OPTIONS+=("$V" "")
done <<< "$VERSIONS"

[[ ${#OPTIONS[@]} -gt 0 ]] ||
    fail "No versions available."

if [[ "$ACTION" == "update" ]]; then

    menu "Select update version:" \
        "$VERSION" "Current Minecraft version" \
        latest "Latest available release"

    if [[ "$CHOICE" == "latest" ]]; then
        VERSION="${OPTIONS[0]}"
    fi

else

    menu "Select a version:" "${OPTIONS[@]}"
    VERSION="$CHOICE"

    menu "Select maximum server RAM:" \
        1 "1 GB" \
        2 "2 GB" \
        3 "3 GB" \
        4 "4 GB" \
        6 "6 GB" \
        8 "8 GB" \
        12 "12 GB" \
        16 "16 GB" \
        custom "Custom amount"

    RAM="$CHOICE"

    if [[ "$RAM" == "custom" ]]; then
        input "Enter RAM in GB:" "4"
        RAM="$ANSWER"
    fi

    [[ "$RAM" =~ ^[1-9][0-9]*$ ]] ||
        fail "Invalid RAM amount."

    if [[ "$TYPE" != "velocity" ]]; then

        confirm "Do you accept the Minecraft EULA?

https://aka.ms/MinecraftEULA" || exit 0

    fi

fi

[[ "$VERSION" =~ ^[a-zA-Z0-9._+-]+$ ]] ||
    fail "Invalid version."

header
echo "Finding official server download..." >&4

URL=""
CHECKSUM=""

case "$TYPE" in

    paper|folia|velocity)

        DATA="$(fetch \
            "$API/$TYPE/versions/$VERSION/builds")" ||
            fail "Unable to load builds."

        BUILD="$(jq -c '
            [
                .[]
                | select(
                    .channel == "STABLE" or
                    .channel == "RECOMMENDED"
                )
                | select(
                    .downloads."server:default".url != null
                )
            ]
            | sort_by(.id)
            | last // empty
        ' <<< "$DATA")"

        if [[ -z "$BUILD" ]]; then

            confirm "No stable build is available.

Do you want to install an official experimental build?" ||
                exit 0

            BUILD="$(jq -c '
                [
                    .[]
                    | select(
                        .downloads."server:default".url != null
                    )
                ]
                | sort_by(.id)
                | last // empty
            ' <<< "$DATA")"

        fi

        [[ -n "$BUILD" ]] ||
            fail "No downloadable build found."

        URL="$(jq -er \
            '.downloads."server:default".url' \
            <<< "$BUILD")"

        CHECKSUM="$(jq -r \
            '.downloads."server:default".checksums.sha256 // empty' \
            <<< "$BUILD")"

        ;;

    vanilla)

        META="$(fetch "$MANIFEST")"

        INFO="$(jq -er --arg v "$VERSION" '
            .versions[]
            | select(.id == $v)
            | .url
        ' <<< "$META")"

        DATA="$(fetch "$INFO")"

        URL="$(jq -er \
            '.downloads.server.url' <<< "$DATA")"

        ;;

    purpur)

        URL="https://api.purpurmc.org/v2/purpur/$VERSION/latest/download"

        ;;

    fabric)

        LOADER="$(fetch \
            "https://meta.fabricmc.net/v2/versions/loader/$VERSION" |
            jq -er '
                first(.[] | select(.loader.stable == true))
                .loader.version
            ')"

        INSTALLER="$(fetch \
            "https://meta.fabricmc.net/v2/versions/installer" |
            jq -er '
                first(.[] | select(.stable == true))
                .version
            ')"

        URL="https://meta.fabricmc.net/v2/versions/loader/$VERSION/$LOADER/$INSTALLER/server/jar"

        ;;

esac

[[ "$URL" == https://* ]] ||
    fail "Invalid download URL."

JAVA_VERSION=21

if [[ "$TYPE" != "velocity" ]]; then

    META="$(fetch "$MANIFEST")"

    INFO="$(jq -r --arg v "$VERSION" '
        .versions[]
        | select(.id == $v)
        | .url
    ' <<< "$META")"

    if [[ -n "$INFO" ]]; then

        JAVA_VERSION="$(fetch "$INFO" |
            jq -r '.javaVersion.majorVersion // 8')"

    fi

    if [[ "$TYPE" == "paper" ||
          "$TYPE" == "folia" ||
          "$TYPE" == "purpur" ]] &&
       (( JAVA_VERSION < 21 )); then

        JAVA_VERSION=21

    fi

fi

case "$(dpkg --print-architecture)" in
    amd64) ARCH="x64" ;;
    arm64) ARCH="aarch64" ;;
    *) fail "Unsupported architecture." ;;
esac

JAVA_DIR="/opt/minecraft-java/$JAVA_VERSION"

if [[ ! -x "$JAVA_DIR/bin/java" ]]; then

    task "Downloading Java $JAVA_VERSION..." \
        curl -fsSL --retry 3 \
        "https://api.adoptium.net/v3/binary/latest/$JAVA_VERSION/ga/linux/$ARCH/jdk/hotspot/normal/eclipse" \
        -o "$WORK/java.tar.gz"

    mkdir -p "$JAVA_DIR"

    task "Installing Java $JAVA_VERSION..." \
        tar -xzf "$WORK/java.tar.gz" \
        --strip-components=1 \
        -C "$JAVA_DIR"

fi

task "Downloading $TYPE $VERSION..." \
    curl -fsSL --retry 3 \
    -A "$UA" \
    "$URL" \
    -o "$WORK/server.jar"

if [[ -n "$CHECKSUM" ]]; then

    printf '%s  %s\n' \
        "$CHECKSUM" "$WORK/server.jar" |
        sha256sum -c --status ||
        fail "Server checksum verification failed."

fi

task "Validating server archive..." \
    "$JAVA_DIR/bin/jar" tf "$WORK/server.jar"

if ! id minecraft >/dev/null 2>&1; then
    useradd --system \
        --create-home \
        --shell /bin/bash minecraft
fi

mkdir -p "$DIR/server"

if [[ -f "$DIR/server/server.jar" ]]; then

    cp "$DIR/server/server.jar" \
        "$DIR/server/server.jar.backup"

fi

install -m 644 \
    "$WORK/server.jar" \
    "$DIR/server/server.jar"

if [[ "$ACTION" == "install" &&
      "$TYPE" != "velocity" ]]; then

    echo "eula=true" > "$DIR/server/eula.txt"

fi

printf '%s %s %s %s\n' \
    "$TYPE" "$VERSION" "$RAM" "$JAVA_VERSION" \
    > "$DIR/settings.conf"

ARGS="nogui"
STOP="stop"

if [[ "$TYPE" == "velocity" ]]; then
    ARGS=""
    STOP="shutdown"
fi

cat > "$DIR/start.sh" <<EOF
#!/bin/bash

if runuser -u minecraft -- tmux has-session -t "=$NAME" 2>/dev/null; then
    echo "Server is already running."
    exit 1
fi

cd "$DIR/server" || exit 1

runuser -u minecraft -- tmux new-session \
    -d -s "$NAME" \
    "$JAVA_DIR/bin/java -Xms512M -Xmx${RAM}G -jar server.jar $ARGS"

echo "Server started."
EOF

cat > "$DIR/stop.sh" <<EOF
#!/bin/bash
runuser -u minecraft -- tmux send-keys \
    -t "=$NAME" "$STOP" Enter
EOF

cat > "$DIR/attach.sh" <<EOF
#!/bin/bash
runuser -u minecraft -- tmux attach-session \
    -t "=$NAME"
EOF

chmod 755 \
    "$DIR/start.sh" \
    "$DIR/stop.sh" \
    "$DIR/attach.sh"

chown -R minecraft:minecraft "$DIR/server"

if [[ "$ACTION" == "install" ]]; then

    if confirm "Enable automatic server startup?"; then

        cat > "/etc/systemd/system/minecraft-$NAME.service" <<EOF
[Unit]
Description=Minecraft Server ($NAME)
After=network.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash $DIR/start.sh
ExecStop=/bin/bash $DIR/stop.sh

[Install]
WantedBy=multi-user.target
EOF

        task "Configuring automatic startup..." \
            systemctl daemon-reload

        task "Enabling automatic startup..." \
            systemctl enable "minecraft-$NAME.service"

    fi

fi

if confirm "Installation completed.

Start the server now?"; then

    task "Starting server..." \
        bash "$DIR/start.sh"

fi

header

echo -e "${GREEN}Installation completed successfully!${NC}"
echo
echo "Server:    $NAME"
echo "Software:  $TYPE"
echo "Version:   $VERSION"
echo "Java:      $JAVA_VERSION"
echo "RAM:       ${RAM} GB"
echo "Directory: $DIR"
echo
echo "Start:"
echo "  bash $DIR/start.sh"
echo
echo "Stop:"
echo "  bash $DIR/stop.sh"
echo
echo "Console:"
echo "  bash $DIR/attach.sh"
echo
