import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {CharmspeakService} from './service.js';

const LABEL = 'Charmspeak loaded';
const BUSY = {activating: 'Charmspeak loading…', deactivating: 'Charmspeak unloading…'};

// Where the switch belongs: on while loading too, so it can be flipped to cancel.
const isOn = state => state === 'active' || state === 'activating';

// Adds a "Charmspeak loaded" switch to GNOME's input source menu, the one that
// opens from Charmspeak's 🎙 in the top bar.
export default class CharmspeakToggleExtension extends Extension {
    enable() {
        const menu = Main.panel.statusArea.keyboard?.menu;
        if (!menu)
            return;
        this._separator = new PopupMenu.PopupSeparatorMenuItem();
        this._item = new PopupMenu.PopupSwitchMenuItem(LABEL, false);
        // Also emitted when _show() moves the switch to match the service.
        this._item.connect('toggled', (_item, on) => {
            if (on !== isOn(this._service.state))
                this._service.toggle();
        });

        // Below the input sources and the style menu, above "Show Keyboard Layout".
        const at = menu._getMenuItems().indexOf(Main.panel.statusArea.keyboard._propSection);
        menu.addMenuItem(this._separator, at < 0 ? undefined : at + 1);
        menu.addMenuItem(this._item, at < 0 ? undefined : at + 2);

        this._service = new CharmspeakService(
            state => this._show(state),
            message => {
                this._show(this._service.state);  // undo the flipped switch
                Main.notifyError('Charmspeak', message);
            });
    }

    _show(state) {
        // Not setStatus(): it hides the switch mid-animation, leaving the knob stuck.
        this._item.setToggleState(isOn(state));
        this._item.label.text = BUSY[state] ?? LABEL;
    }

    disable() {
        this._service?.destroy();
        this._item?.destroy();
        this._separator?.destroy();
        this._service = this._item = this._separator = null;
    }
}
