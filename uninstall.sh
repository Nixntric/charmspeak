#!/usr/bin/env bash
# Removes Charmspeak's service, IBus component, udev rule and input source.
# Leaves this folder (code, builds, models) and ~/.config/charmspeak alone;
# delete those by hand if you want them gone too.
set -uo pipefail

UNIT="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/charmspeak.service"
systemctl --user disable --now charmspeak.service 2>/dev/null
rm -f "$UNIT"
systemctl --user daemon-reload

if command -v gsettings >/dev/null && gsettings list-keys org.gnome.desktop.input-sources >/dev/null 2>&1; then
    python3 - <<'PY'
import ast, subprocess
key = ["org.gnome.desktop.input-sources", "sources"]
cur = ast.literal_eval(subprocess.check_output(["gsettings", "get", *key], text=True)
                       .strip().removeprefix("@a(ss) "))
new = [s for s in cur if s != ("ibus", "charmspeak")]
if new != cur:
    if not new:
        new = [("xkb", "us")]
    subprocess.check_call(["gsettings", "set", *key, str(new)])
PY
fi

EXT="charmspeak-toggle@nixntric"
EXT_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/$EXT"
if [ -d "$EXT_DIR" ]; then
    gnome-extensions disable "$EXT" 2>/dev/null
    rm -rf "$EXT_DIR"
fi

XML=/usr/share/ibus/component/charmspeak.xml
RULE=/etc/udev/rules.d/70-charmspeak-keyboard-uaccess.rules
if [ -e "$XML" ] || [ -e "$RULE" ]; then
    echo "Removing system files (asks for your password)…"
    pkexec sh -c "rm -f '$XML' '$RULE' && udevadm control --reload"
fi
ibus write-cache >/dev/null 2>&1 || true
ibus restart >/dev/null 2>&1 || true
echo "Charmspeak uninstalled."
