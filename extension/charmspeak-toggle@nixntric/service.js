// Watches and controls the charmspeak systemd user service over D-Bus.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

const UNIT = 'charmspeak.service';
const BUS = 'org.freedesktop.systemd1';
const MANAGER_PATH = '/org/freedesktop/systemd1';
const MANAGER = 'org.freedesktop.systemd1.Manager';
const UNIT_IFACE = 'org.freedesktop.systemd1.Unit';

export class CharmspeakService {
    // onState(state) gets systemd's ActiveState: active, activating,
    // deactivating, inactive or failed. onError(message) gets failed requests.
    constructor(onState, onError) {
        this.state = 'inactive';
        this._onState = onState;
        this._onError = onError;
        this._cancel = new Gio.Cancellable();
        this._signal = 0;
        this._watch().catch(e => this._fail(e));
    }

    _call(path, iface, method, args) {
        return new Promise((resolve, reject) => {
            Gio.DBus.session.call(BUS, path, iface, method, args, null,
                Gio.DBusCallFlags.NONE, -1, this._cancel, (bus, res) => {
                    try {
                        resolve(bus.call_finish(res));
                    } catch (e) {
                        reject(e);
                    }
                });
        });
    }

    async _watch() {
        // Without Subscribe, systemd doesn't send unit change signals.
        // The shell's bus connection stays subscribed after the lock screen
        // disables the extension, so being subscribed already is fine.
        try {
            await this._call(MANAGER_PATH, MANAGER, 'Subscribe', null);
        } catch (e) {
            if (Gio.DBusError.get_remote_error(e) !== `${BUS}.AlreadySubscribed`)
                throw e;
        }
        const reply = await this._call(MANAGER_PATH, MANAGER, 'LoadUnit',
            new GLib.Variant('(s)', [UNIT]));
        if (this._cancel.is_cancelled())
            return;
        const [path] = reply.deepUnpack();
        this._signal = Gio.DBus.session.signal_subscribe(BUS,
            'org.freedesktop.DBus.Properties', 'PropertiesChanged', path, UNIT_IFACE,
            Gio.DBusSignalFlags.NONE, (_c, _s, _p, _i, _n, params) => {
                const changed = params.deepUnpack()[1];
                if (changed.ActiveState)
                    this._set(changed.ActiveState.deepUnpack());
            });
        const got = await this._call(path, 'org.freedesktop.DBus.Properties', 'Get',
            new GLib.Variant('(ss)', [UNIT_IFACE, 'ActiveState']));
        this._set(got.deepUnpack()[0].deepUnpack());
    }

    _set(state) {
        if (this._cancel.is_cancelled())
            return;
        this.state = state;
        this._onState(state);
    }

    _fail(e) {
        if (!this._cancel.is_cancelled())
            this._onError(e.message);
    }

    // Loaded or still loading -> unload; otherwise load.
    toggle() {
        const stop = this.state === 'active' || this.state === 'activating';
        return this._call(MANAGER_PATH, MANAGER, stop ? 'StopUnit' : 'StartUnit',
            new GLib.Variant('(ss)', [UNIT, 'replace'])).catch(e => this._fail(e));
    }

    destroy() {
        this._cancel.cancel();
        if (this._signal)
            Gio.DBus.session.signal_unsubscribe(this._signal);
        this._signal = 0;
    }
}
