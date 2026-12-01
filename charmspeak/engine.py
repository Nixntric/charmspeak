"""IBus engine for Charmspeak.

A pass-through US keyboard engine that also accepts commands from the
charmspeak daemon over a Unix socket:

    {"op": "preedit", "text": "..."}   show inline status text at the cursor
    {"op": "clear"}                    remove it
    {"op": "commit", "text": "..."}    type text into the focused field

Each request gets a one-line JSON reply: {"ok": bool, "focused": bool}.
Runs under the system python3 (needs gi + IBus typelib).
"""
import json
import os
import socket
import sys

import gi

gi.require_version("IBus", "1.0")
from gi.repository import GLib, GObject, IBus  # noqa: E402

from . import styles  # noqa: E402

SOCK = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "charmspeak-ibus.sock")

MODIFIER_KEYS = {IBus.KEY_Control_L, IBus.KEY_Control_R, IBus.KEY_Shift_L, IBus.KEY_Shift_R,
                 IBus.KEY_Alt_L, IBus.KEY_Alt_R, IBus.KEY_Super_L, IBus.KEY_Super_R,
                 IBus.KEY_Meta_L, IBus.KEY_Meta_R, IBus.KEY_ISO_Level3_Shift, IBus.KEY_Caps_Lock}

focused = None          # the CharmspeakEngine instance with focus, if any
preedit_text = ""       # status text to show while dictating


def log(*a):
    print("[charmspeak-engine]", *a, file=sys.stderr, flush=True)


def _text(s):
    return IBus.Text.new_from_string(s)


def style_props():
    """The style menu shown under the 🎙 input source in the top bar.

    GNOME shows a property keyed "InputMode" as the indicator's symbol, so the
    top-bar icon changes with the style (🎙 / 🪶 / 🎭 / 🏴‍☠️).
    """
    mode = styles.load_mode()
    label, symbol, _ = styles.MODES[mode]
    sub = IBus.PropList()
    for key, (lbl, _sym, _status) in styles.MODES.items():
        sub.append(IBus.Property(
            key="style." + key, prop_type=IBus.PropType.RADIO, label=_text(lbl),
            state=IBus.PropState.CHECKED if key == mode else IBus.PropState.UNCHECKED))
    props = IBus.PropList()
    props.append(IBus.Property(
        key="InputMode", prop_type=IBus.PropType.MENU, label=_text(f"Dictation style: {label}"),
        symbol=_text(symbol), sub_props=sub))
    return props


class CharmspeakEngine(IBus.Engine):
    __gtype_name__ = "CharmspeakEngine"

    # Last character known to be before the cursor, for apps that don't report
    # surrounding text (terminals, many Electron apps). None = unknown.
    last_char = None

    def do_process_key_event(self, keyval, keycode, state):
        if not (state & IBus.ModifierType.RELEASE_MASK):
            if keyval in MODIFIER_KEYS:
                pass                      # e.g. the Right Ctrl hotkey itself
            elif state & (IBus.ModifierType.CONTROL_MASK | IBus.ModifierType.MOD1_MASK
                          | IBus.ModifierType.SUPER_MASK):
                self.last_char = None     # shortcut (paste, undo...): unknown
            elif keyval in (IBus.KEY_Return, IBus.KEY_KP_Enter):
                self.last_char = "\n"
            elif keyval == IBus.KEY_Tab:
                self.last_char = "\t"
            else:
                ch = IBus.keyval_to_unicode(keyval) or ""
                self.last_char = ch if len(ch) == 1 and ch.isprintable() else None
        return False  # never consume keys: behave like a plain layout

    def do_focus_in(self):
        global focused
        focused = self
        self.register_properties(style_props())
        if preedit_text:
            self.show_status(preedit_text)

    def do_focus_out(self):
        global focused
        if focused is self:
            focused = None
        self.hide_preedit_text()

    def do_property_activate(self, prop_name, prop_state):
        # GNOME sends CHECKED for the picked item and UNCHECKED for the others.
        if prop_name.startswith("style.") and prop_state == IBus.PropState.CHECKED:
            mode = prop_name.removeprefix("style.")
            if mode in styles.MODES:
                styles.save_mode(mode)
                log("style:", mode)
                self.register_properties(style_props())

    def do_enable(self):
        self.register_properties(style_props())
        # Ask the client for surrounding text so we can space smartly.
        try:
            self.get_surrounding_text()
        except Exception:
            pass

    def do_destroy(self):
        global focused
        if focused is self:
            focused = None
        IBus.Engine.do_destroy(self)

    # helpers -------------------------------------------------------------
    def show_status(self, text):
        t = IBus.Text.new_from_string(text)
        t.append_attribute(IBus.AttrType.FOREGROUND, 0x888888, 0, len(text))
        self.update_preedit_text(t, len(text), True)

    def char_before_cursor(self):
        """'' = start of field, None = app doesn't tell us."""
        try:
            if not (self.client_capabilities & IBus.Capabilite.SURROUNDING_TEXT):
                return None
            text, cursor, _anchor = self.get_surrounding_text()
            s = text.get_text()
            if cursor > len(s):
                return None
            return s[cursor - 1] if cursor > 0 else ""
        except Exception:
            return None

    def commit(self, text):
        self.hide_preedit_text()
        prev = self.char_before_cursor()
        if prev is None:
            prev = self.last_char
        # Unknown counts as "after a word": a stray leading space beats words run together.
        needs_space = prev is None or (prev != "" and not prev.isspace() and prev not in "([{\"'“‘/")
        if needs_space and text[:1].isalnum():
            text = " " + text
        self.commit_text(IBus.Text.new_from_string(text))
        self.last_char = text[-1:] or self.last_char


# Claude-Code-style spinner: monochrome glyphs that "grow" and shrink back.
SPINNER = ["·", "✢", "✳", "✶", "✻", "✽", "✻", "✶", "✳", "✢"]
spin_label = None   # text after the spinner glyph, or None when not spinning
spin_frame = 0
spin_timer = 0


def _spin_tick():
    global spin_frame, preedit_text
    if spin_label is None:
        return False
    spin_frame = (spin_frame + 1) % len(SPINNER)
    preedit_text = f"{SPINNER[spin_frame]} {spin_label}"
    if focused:
        focused.show_status(preedit_text)
    return True


def stop_spin():
    global spin_label, spin_timer
    spin_label = None
    if spin_timer:
        GLib.source_remove(spin_timer)
        spin_timer = 0


def handle(msg):
    global preedit_text, spin_label, spin_timer
    op = msg.get("op")
    if op == "preedit":
        if msg.get("spin"):
            spin_label = msg.get("text", "")
            preedit_text = f"{SPINNER[spin_frame]} {spin_label}"
            if not spin_timer:
                spin_timer = GLib.timeout_add(120, _spin_tick)
        else:
            stop_spin()
            preedit_text = msg.get("text", "")
        if focused:
            focused.show_status(preedit_text)
    elif op == "clear":
        stop_spin()
        preedit_text = ""
        if focused:
            focused.hide_preedit_text()
    elif op == "commit":
        stop_spin()
        preedit_text = ""
        if focused:
            focused.commit(msg.get("text", ""))
        else:
            return {"ok": False, "focused": False}
    elif op == "ping":
        pass
    else:
        return {"ok": False, "error": "unknown op"}
    return {"ok": True, "focused": focused is not None}


def serve():
    try:
        os.unlink(SOCK)
    except FileNotFoundError:
        pass
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(SOCK)
    os.chmod(SOCK, 0o600)
    srv.listen(4)
    srv.setblocking(False)

    def on_client(conn):
        buf = b""

        def on_data(fd, cond):
            nonlocal buf
            try:
                chunk = conn.recv(65536)
            except BlockingIOError:
                return True
            except OSError:
                chunk = b""
            if not chunk:
                conn.close()
                return False
            buf += chunk
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                try:
                    reply = handle(json.loads(line))
                except Exception as e:  # keep serving on bad input
                    reply = {"ok": False, "error": str(e)}
                try:
                    conn.sendall((json.dumps(reply) + "\n").encode())
                except OSError:
                    pass
            return True

        conn.setblocking(False)
        GLib.io_add_watch(conn.fileno(), GLib.IO_IN | GLib.IO_HUP, on_data)

    def on_accept(fd, cond):
        try:
            conn, _ = srv.accept()
            on_client(conn)
        except BlockingIOError:
            pass
        return True

    GLib.io_add_watch(srv.fileno(), GLib.IO_IN, on_accept)
    return srv


def main():
    IBus.init()
    bus = IBus.Bus()
    if not bus.is_connected():
        log("cannot connect to ibus-daemon")
        sys.exit(1)
    loop = GLib.MainLoop()
    bus.connect("disconnected", lambda *_: loop.quit())

    factory = IBus.Factory.new(bus.get_connection())
    factory.add_engine("charmspeak", GObject.type_from_name("CharmspeakEngine"))

    if "--ibus" in sys.argv:
        bus.request_name("org.freedesktop.IBus.Charmspeak", 0)
    else:  # manual run for testing
        comp = IBus.Component(name="org.freedesktop.IBus.Charmspeak", description="Charmspeak",
                              version="0.1", license="MIT", author="Charmspeak",
                              homepage="", textdomain="charmspeak")
        comp.add_engine(IBus.EngineDesc(name="charmspeak", longname="English (US) + Charmspeak",
                                        description="Charmspeak", language="en", license="MIT",
                                        author="Charmspeak", icon="", layout="us"))
        bus.register_component(comp)

    serve()
    log("ready on", SOCK)
    loop.run()


if __name__ == "__main__":
    main()
