#!/bin/sh
# Launched by ibus-daemon (see /usr/share/ibus/component/charmspeak.xml)
cd "$(dirname "$(readlink -f "$0")")"
exec /usr/bin/python3 -m charmspeak.engine "$@" 2>>"${XDG_STATE_HOME:-$HOME/.local/state}/charmspeak-engine.log"
