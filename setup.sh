#!/bin/bash
set -Eeuo pipefail

RED='\033[0;91m'
GREEN='\033[0;92m'
RESET='\033[0m'

DIR="/home/Minecraft"
SERVER="$DIR/server"
UA="Minecraft-Installer/1.0 (https://github.com/bzwliam/Minecraft-Installer)"
MANIFEST="https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"

exec 3</dev/tty

error() {
    echo -e "${RED}$*${RESET}" >&2
    exit 1
}

status() {
    echo -e "${GREEN}$*${RESET}"
}

fetch() {
    curl -fsSL --retry 3 -A "$UA" "$1"
}

menu() {
    PS3="Select an option: "
    select option in "$@"; do
        if [[ -n "$option" ]]; then
            SELECTED="$option"
            break
        fi
    done <&3
}

[[ $EUID -eq 0 ]] || error "Please run as root."

clear
echo -e "${GREEN}"
echo "========================================"
echo "       MINECRAFT SERVER INSTALLER"
echo "========================================"
echo -e "${RESET}"

menu "Install Minecraft" "Update Minecraft" "Exit"

ACTION="$SELECTED"
[[ "$ACTION" != "Exit" ]] || exit 0

status "Installing required packages..."
apt-get update
apt-get install -y curl jq screen ca-certificates

if [[ "$ACTION" == "Install Minecraft" ]]; then

    [[ ! -e "$DIR" ]] || error "Server directory already exists."

    menu "Paper" "Vanilla" "Folia" "Purpur" "Fabric" "Velocity"

    TYPE="${SELECTED,,}"

    read -rp "Minecraft version (or latest): " VERSION <&3
    VERSION="${VERSION:-latest}"

    read -rp "Maximum RAM in GB [4]: " RAM <&3
    RAM="${RAM:-4}"

    [[ "$RAM" =~ ^[1-9][0-9]*$ ]] || error "Invalid RAM."

    if [[ "$TYPE" != "velocity" ]]; then
        echo "Minecraft EULA: https://aka.ms/MinecraftEULA"
        read -rp "Do you accept the EULA? [yes/no]: " ACCEPT <&3
        [[ "$ACCEPT" == "yes" ]] || exit 0
    fi

else
    [[ -f "$DIR/settings.conf" ]] || error "No installation found."
    read -r TYPE VERSION RAM < "$DIR/settings.conf"
fi

[[ "$VERSION" =~ ^[a-zA-Z0-9._-]+$ ]] || error "Invalid version."

META="$(fetch "$MANIFEST")"

if [[ "$VERSION" == "latest" && "$TYPE" != "velocity" ]]; then
    VERSION="$(jq -er '.latest.release' <<< "$META")"
fi

status "Finding official server download..."

case "$TYPE" in
    vanilla)
        INFO="$(jq -er --arg v "$VERSION" \
            '.versions[] | select(.id == $v) | .url' <<< "$META")"

        DATA="$(fetch "$INFO")"
        URL="$(jq -er '.downloads.server.url' <<< "$DATA")"
        ;;

        paper|folia|velocity)
        API="https://fill.papermc.io/v3/projects/$TYPE"

        URL=""

        if [[ "$VERSION" == "latest" ]]; then
            VERSIONS="$(fetch "$API" | jq -r \
                '.versions[][]' | sort -Vr)"
        else
            VERSIONS="$VERSION"
        fi

        for V in $VERSIONS; do
            DATA="$(fetch "$API/versions/$V/builds")" || continue

            URL="$(jq -r '
                [.[] | select(
                    .channel == "STABLE" or
                    .channel == "RECOMMENDED"
                )][0].downloads."server:default".url // empty
            ' <<< "$DATA")" || continue

            if [[ "$URL" == https://* ]]; then
                VERSION="$V"
                break
            fi
        done

        [[ -n "$URL" ]] || error "No stable build found."
        ;;

    purpur)
        URL="https://api.purpurmc.org/v2/purpur/$VERSION/latest/download"
        ;;

    fabric)
        LOADER="$(fetch "https://meta.fabricmc.net/v2/versions/loader/$VERSION" |
            jq -er 'first(.[] | select(.loader.stable == true)).loader.version')"

        INSTALLER="$(fetch "https://meta.fabricmc.net/v2/versions/installer" |
            jq -er 'first(.[] | select(.stable == true)).version')"

        URL="https://meta.fabricmc.net/v2/versions/loader/$VERSION/$LOADER/$INSTALLER/server/jar"
        ;;

    *)
        error "Unsupported server type."
        ;;
esac

[[ "$URL" == https://* ]] || error "No official download available."

JAVA_VERSION=21

if [[ "$TYPE" != "velocity" ]]; then
    INFO="$(jq -er --arg v "$VERSION" \
        '.versions[] | select(.id == $v) | .url' <<< "$META")"

    JAVA_VERSION="$(fetch "$INFO" |
        jq -r '.javaVersion.majorVersion // 8')"
fi

status "Installing Java $JAVA_VERSION..."

ARCH="$(dpkg --print-architecture)"

case "$ARCH" in
    amd64) JAVA_ARCH="x64" ;;
    arm64) JAVA_ARCH="aarch64" ;;
    *) error "Unsupported CPU architecture." ;;
esac

JAVA_DIR="/opt/minecraft-java/$JAVA_VERSION"

if [[ ! -x "$JAVA_DIR/bin/java" ]]; then
    mkdir -p "$JAVA_DIR"

    TMP_JAVA="$(mktemp)"

    curl -fsSL --retry 3 \
        "https://api.adoptium.net/v3/binary/latest/$JAVA_VERSION/ga/linux/$JAVA_ARCH/jdk/hotspot/normal/eclipse" \
        -o "$TMP_JAVA"

    tar -xzf "$TMP_JAVA" --strip-components=1 -C "$JAVA_DIR"
    rm -f "$TMP_JAVA"
fi

status "Downloading $TYPE $VERSION..."

TMP_JAR="$(mktemp)"
curl -fsSL --retry 3 -A "$UA" "$URL" -o "$TMP_JAR"

"$JAVA_DIR/bin/jar" tf "$TMP_JAR" >/dev/null ||
    error "Invalid server archive."

if [[ "$ACTION" == "Update Minecraft" ]]; then
    if runuser -u minecraft -- screen -ls | grep -q '\.minecraft'; then
        error "Stop the server before updating."
    fi
fi

if ! id minecraft >/dev/null 2>&1; then
    useradd --system --create-home --shell /bin/bash minecraft
fi

mkdir -p "$SERVER"

if [[ -f "$SERVER/server.jar" ]]; then
    cp "$SERVER/server.jar" "$SERVER/server.jar.backup"
fi

install -m 644 "$TMP_JAR" "$SERVER/server.jar"
rm -f "$TMP_JAR"

if [[ "$ACTION" == "Install Minecraft" && "$TYPE" != "velocity" ]]; then
    echo "eula=true" > "$SERVER/eula.txt"
fi

printf '%s %s %s\n' "$TYPE" "$VERSION" "$RAM" > "$DIR/settings.conf"

ARGS="nogui"
[[ "$TYPE" != "velocity" ]] || ARGS=""

cat > "$DIR/start.sh" <<EOF
#!/bin/bash
cd "$SERVER" || exit 1
runuser -u minecraft -- screen -dmS minecraft \
    "$JAVA_DIR/bin/java" -Xms1G -Xmx${RAM}G \
    -jar server.jar $ARGS
EOF

cat > "$DIR/stop.sh" <<'EOF'
#!/bin/bash
runuser -u minecraft -- screen -S minecraft -p 0 -X stuff $'stop\r'
EOF

cat > "$DIR/attach.sh" <<'EOF'
#!/bin/bash
runuser -u minecraft -- screen -r minecraft
EOF

chmod 755 "$DIR/start.sh" "$DIR/stop.sh" "$DIR/attach.sh"
chown -R minecraft:minecraft "$SERVER"

if [[ "$ACTION" == "Install Minecraft" ]]; then
    echo "Enable server autostart?"
    menu "Yes" "No"

    if [[ "$SELECTED" == "Yes" ]]; then
        apt-get install -y cron
        echo "@reboot root /bin/bash $DIR/start.sh" > /etc/cron.d/minecraft
        systemctl enable --now cron
    fi
fi

clear
status "Minecraft installation completed!"
echo
echo "Server type: $TYPE"
echo "Version: $VERSION"
echo "RAM: ${RAM}GB"
echo "Directory: $SERVER"
echo
echo "Start:  bash $DIR/start.sh"
echo "Stop:   bash $DIR/stop.sh"
echo "Attach: bash $DIR/attach.sh"
echo
