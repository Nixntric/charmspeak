import Clutter from 'gi://Clutter';
import GObject from 'gi://GObject';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';

import {CharmspeakService} from './service.js';

// ActiveState -> [icon, opacity, accessible name]
const LOOKS = {
    active: ['audio-input-microphone-symbolic', 255, 'Charmspeak loaded. Click to unload'],
    activating: ['content-loading-symbolic', 255, 'Charmspeak loading. Click to cancel'],
    deactivating: ['content-loading-symbolic', 130, 'Charmspeak unloading'],
};
const UNLOADED = ['microphone-disabled-symbolic', 130, 'Charmspeak unloaded. Click to load'];

const Toggle = GObject.registerClass(
class CharmspeakToggle extends PanelMenu.Button {
    _init() {
        super._init(0.5, 'Charmspeak', true);  // true: a plain button, no menu
        this._icon = new St.Icon({style_class: 'system-status-icon'});
        this.add_child(this._icon);
        this._look('inactive');
        this._service = new CharmspeakService(
            state => this._look(state),
            message => Main.notifyError('Charmspeak', message));
    }

    _look(state) {
        const [icon, opacity, name] = LOOKS[state] ?? UNLOADED;
        this._icon.icon_name = icon;
        this._icon.opacity = opacity;
        this.accessible_name = name;
    }

    vfunc_event(event) {
        const type = event.type();
        const key = type === Clutter.EventType.KEY_PRESS &&
            [Clutter.KEY_Return, Clutter.KEY_KP_Enter, Clutter.KEY_space].includes(event.get_key_symbol());
        const click = type === Clutter.EventType.BUTTON_PRESS &&
            event.get_button() === Clutter.BUTTON_PRIMARY;
        if (key || click || type === Clutter.EventType.TOUCH_BEGIN) {
            this._service.toggle();
            return Clutter.EVENT_STOP;
        }
        return Clutter.EVENT_PROPAGATE;
    }

    destroy() {
        this._service.destroy();
        super.destroy();
    }
});

export default class CharmspeakToggleExtension extends Extension {
    enable() {
        this._button = new Toggle();
        Main.panel.addToStatusArea(this.uuid, this._button);
    }

    disable() {
        this._button?.destroy();
        this._button = null;
    }
}
