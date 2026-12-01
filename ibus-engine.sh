#!/bin/sh
# Launched by ibus-daemon (see /usr/share/ibus/component/dictate.xml)
cd "$(dirname "$(readlink -f "$0")")"
exec /usr/bin/python3 -m dictate.engine "$@" 2>>"${XDG_STATE_HOME:-$HOME/.local/state}/dictate-engine.log"
