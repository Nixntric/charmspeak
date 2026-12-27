#!/usr/bin/env bash
# Charmspeak installer. Safe to re-run: every step skips work that's already done.
#
#   ./install.sh            build everything, download models, install, start
#   ./install.sh --cpu      build without Vulkan (much slower; no GPU needed)
#   ./install.sh --no-start install but don't enable/start the service
set -euo pipefail

APP="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
cd "$APP"

USE_VULKAN=ON
START=1
for arg in "$@"; do
    case "$arg" in
        --cpu) USE_VULKAN=OFF ;;
        --no-start) START=0 ;;
        -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

bold() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
JOBS="$(nproc)"

# Model files: name | URL (pinned revision). Checksums are in models/MODELS.sha256.
MODELS=(
  "ggml-large-v3-turbo-q5_0.bin|https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin"
  "qwen3-4b-instruct-2507-q4_k_m.gguf|https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/a06e946bb6b655725eafa393f4a9745d460374c9/Qwen3-4B-Instruct-2507-Q4_K_M.gguf"
)

# ------------------------------------------------------------------ packages
bold "Checking system packages"
command -v apt-get >/dev/null || die "this installer supports Debian/Ubuntu (apt). See README for manual steps."
PKGS=(build-essential cmake git curl python3-venv python3-gi gir1.2-ibus-1.0 ibus
      libportaudio2 libnotify-bin wl-clipboard)
[ "$USE_VULKAN" = ON ] && PKGS+=(libvulkan-dev glslc spirv-headers mesa-vulkan-drivers)
MISSING=()
for p in "${PKGS[@]}"; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || MISSING+=("$p")
done
if [ ${#MISSING[@]} -gt 0 ]; then
    echo "Missing: ${MISSING[*]}"
    read -rp "Install them now with apt (asks for your password)? [Y/n] " ans
    [[ "${ans:-y}" =~ ^[Yy]$ ]] || die "install the packages above, then re-run."
    pkexec apt-get install -y "${MISSING[@]}"
else
    echo "All present."
fi

# ------------------------------------------------------------------ sources
bold "Fetching llama.cpp and whisper.cpp (pinned submodules)"
if [ -d .git ]; then
    git submodule update --init --depth 1 vendor/llama.cpp vendor/whisper.cpp \
        || git submodule update --init vendor/llama.cpp vendor/whisper.cpp
else
    [ -f vendor/llama.cpp/CMakeLists.txt ] && [ -f vendor/whisper.cpp/CMakeLists.txt ] \
        || die "vendor/ sources missing. Clone the repo with git instead of downloading a zip."
fi

# ------------------------------------------------------------------ build
build() {  # build <dir> <target> <extra cmake args...>
    local dir="$1" target="$2"; shift 2
    local bin="vendor/$dir/build/bin/$target"
    local cache="vendor/$dir/build/CMakeCache.txt"
    if [ -x "$bin" ] && grep -q "GGML_VULKAN:BOOL=$USE_VULKAN" "$cache" 2>/dev/null \
       && grep -qx "CMAKE_HOME_DIRECTORY:INTERNAL=$APP/vendor/$dir" "$cache"; then
        echo "$target already built."
        return
    fi
    # Built somewhere else (folder moved/renamed): cmake can't reuse that build dir.
    if [ -f "$cache" ] && ! grep -qx "CMAKE_HOME_DIRECTORY:INTERNAL=$APP/vendor/$dir" "$cache"; then
        echo "Build folder is from a different location; rebuilding from scratch."
        rm -rf "vendor/$dir/build"
    fi
    cmake -S "vendor/$dir" -B "vendor/$dir/build" -DCMAKE_BUILD_TYPE=Release \
        -DGGML_VULKAN="$USE_VULKAN" -DGGML_NATIVE=ON "$@"
    cmake --build "vendor/$dir/build" -j"$JOBS" --target "$target"
}
bold "Building whisper-server (Vulkan: $USE_VULKAN)"
build whisper.cpp whisper-server -DWHISPER_BUILD_SERVER=ON -DWHISPER_SDL2=OFF
bold "Building llama-server (Vulkan: $USE_VULKAN)"
build llama.cpp llama-server -DLLAMA_BUILD_SERVER=ON -DLLAMA_CURL=OFF

# ------------------------------------------------------------------ python
bold "Python environment"
[ -x .venv/bin/python ] || python3 -m venv .venv
.venv/bin/pip install -q --upgrade pip
.venv/bin/pip install -q -r requirements.txt
echo "OK."

# ------------------------------------------------------------------ models
bold "Models (~3 GB, downloaded once)"
mkdir -p models
for entry in "${MODELS[@]}"; do
    name="${entry%%|*}"; url="${entry#*|}"
    want="$(awk -v n="$name" '$2==n {print $1}' models/MODELS.sha256)"
    if [ -f "models/$name" ]; then
        echo "$name present."
        continue
    fi
    echo "Downloading $name"
    curl -fL --retry 3 -C - -o "models/$name.part" "$url"
    echo "Verifying checksum…"
    got="$(sha256sum "models/$name.part" | cut -d' ' -f1)"
    [ "$got" = "$want" ] || { rm -f "models/$name.part"; die "checksum mismatch for $name"; }
    mv "models/$name.part" "models/$name"
done

# ------------------------------------------------------------------ system files
bold "Installing IBus component and keyboard access rule (asks for your password)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
sed "s|@APP@|$APP|g" packaging/charmspeak.xml.in > "$TMP/charmspeak.xml"
XML=/usr/share/ibus/component/charmspeak.xml
RULE=/etc/udev/rules.d/70-charmspeak-keyboard-uaccess.rules
# Files from before the project was renamed from "dictate"
LEGACY="/usr/share/ibus/component/dictate.xml /etc/udev/rules.d/70-dictate-keyboard-uaccess.rules"
legacy_present=0
for f in $LEGACY; do [ -e "$f" ] && legacy_present=1; done
if cmp -s "$TMP/charmspeak.xml" "$XML" && cmp -s packaging/70-charmspeak-keyboard-uaccess.rules "$RULE" \
   && [ "$legacy_present" = 0 ]; then
    echo "Already installed."
else
    pkexec sh -c "rm -f $LEGACY &&
                  install -Dm644 '$TMP/charmspeak.xml' '$XML' &&
                  install -Dm644 '$APP/packaging/70-charmspeak-keyboard-uaccess.rules' '$RULE' &&
                  udevadm control --reload &&
                  udevadm trigger --subsystem-match=input --action=change"
fi

# ------------------------------------------------------------------ user service
bold "systemd user service"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
mkdir -p "$UNIT_DIR" "${XDG_STATE_HOME:-$HOME/.local/state}"
sed "s|@APP@|$APP|g" packaging/charmspeak.service.in > "$UNIT_DIR/charmspeak.service"
systemctl --user daemon-reload
if [ "$START" = 1 ]; then
    systemctl --user enable charmspeak.service
    systemctl --user restart charmspeak.service
    echo "Started (first start loads the models; give it ~10–30 s)."
else
    echo "Installed but not started (systemctl --user enable --now charmspeak)."
fi

# ------------------------------------------------------------------ input source
bold "Input source"
ibus write-cache >/dev/null 2>&1 || true
ibus restart >/dev/null 2>&1 || true
if command -v gsettings >/dev/null && gsettings list-keys org.gnome.desktop.input-sources >/dev/null 2>&1; then
    python3 - <<'PY'
import ast, subprocess
key = ["org.gnome.desktop.input-sources", "sources"]
cur = ast.literal_eval(subprocess.check_output(["gsettings", "get", *key], text=True)
                       .strip().removeprefix("@a(ss) "))
if ("ibus", "dictate") in cur:  # pre-rename entry: swap it in place
    cur = [("ibus", "charmspeak") if x == ("ibus", "dictate") else x for x in cur]
    cur = list(dict.fromkeys(cur))
    subprocess.check_call(["gsettings", "set", *key, str(cur)])
    print('Replaced the old "Dictate" input source with "English (US) + Charmspeak".')
elif ("ibus", "charmspeak") not in cur:
    subprocess.check_call(["gsettings", "set", *key, str([("ibus", "charmspeak")] + cur)])
    print('Added "English (US) + Charmspeak" as your first input source.')
else:
    print("Already configured.")
PY
    sleep 1
    ibus engine charmspeak >/dev/null 2>&1 || true
else
    echo 'Not GNOME: add "English (US) + Charmspeak" as an input source in your IBus preferences.'
fi

# ------------------------------------------------------------------ load/unload switch
EXT="charmspeak-toggle@nixntric"
if command -v gnome-shell >/dev/null; then
    bold "Load/unload switch in the input source menu"
    EXT_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/$EXT"
    mkdir -p "$EXT_DIR"
    cp "extension/$EXT"/* "$EXT_DIR/"
    python3 - "$EXT" <<'PY'
import ast, subprocess, sys
key = ["org.gnome.shell", "enabled-extensions"]
cur = ast.literal_eval(subprocess.check_output(["gsettings", "get", *key], text=True)
                       .strip().removeprefix("@as "))
if sys.argv[1] not in cur:
    subprocess.check_call(["gsettings", "set", *key, str(cur + [sys.argv[1]])])
PY
    echo "Installed. A new or updated switch appears after you log out and back in."
fi

bold "Done"
cat <<EOF
Hold Right Ctrl, speak, release. Double-tap Right Ctrl for hands-free mode.

  Config:  ~/.config/charmspeak/config.json   (created on first start)
  Logs:    ~/.local/state/charmspeak*.log
  Status:  systemctl --user status charmspeak

If the hotkey does nothing, log out and back in once so the keyboard
access rule applies to your session.
EOF
