# Charmspeak

Local, offline voice typing for Linux. Hold **Right Ctrl**, speak, let go, and
cleaned-up text appears at your cursor in any app.

Speech is transcribed by [whisper.cpp](https://github.com/ggml-org/whisper.cpp)
(Whisper large-v3-turbo), then tidied by a small local LLM via
[llama.cpp](https://github.com/ggml-org/llama.cpp) (Qwen3-4B-Instruct): filler
words dropped, self-corrections applied, punctuation fixed. Nothing leaves
your machine, and text is typed through a
custom IBus input method.

- **Hold** Right Ctrl (≥ 0.3 s) → records while held, types when you let go.
  Pressing another key during the hold cancels it (you were doing a shortcut).
- **Double-tap** Right Ctrl → hands-free mode; tap again to finish, **Esc** to cancel.
- Live status at the cursor: 🎙 Listening… → Transcribing… → Cleaning up…
- Say **"new line"** / **"new paragraph"** for line breaks; say punctuation
  ("comma", "question mark") to insert it.
- **Spoken prompts:** say **"hest"**, an instruction, then **"slake"** to talk to
  the cleanup model directly. Nothing from "hest" to "slake" is typed; the
  model follows the instruction instead. Handy for emojis, formatting, special
  characters or unusual spellings. Without "slake", the prompt runs to the end.
  *"See you then, hest put a sunglasses emoji here slake hope all is well"* →
  "See you then 😎. Hope all is well."
- **Styles** (click 🎙 in the top bar → *Dictation style*): Normal,
  Iambic pentameter 🪶, Shakespeare 🎭, or Pirate 🏴‍☠️. Just for fun.
- If no text field is focused, the text is copied to the clipboard instead and
  a notification tells you.

Typical latency on a mid-range GPU: ~0.7 s for transcription plus ~0.3 s for cleanup.

## Requirements

- Linux with **IBus**. Developed on Ubuntu with GNOME (Wayland); other
  Debian/Ubuntu GNOME setups should work. Other desktops work if they use IBus,
  but you'll add the input source yourself.
- A GPU with **Vulkan** support (AMD, Intel or NVIDIA) and ~4 GB of free VRAM.
  A CPU-only build is possible but much slower.
- ~5 GB of disk: ~3 GB of models plus build output.
- A microphone.

## Install

```bash
git clone --recurse-submodules --shallow-submodules https://github.com/Nixntric/charmspeak.git ~/Apps/charmspeak
cd ~/Apps/charmspeak
./install.sh
```

The installer:

1. Offers to install any missing apt packages (build tools, Vulkan headers,
   PortAudio, IBus bindings).
2. Builds `whisper-server` and `llama-server` from the pinned submodules in `vendor/`.
3. Creates a Python venv and installs `requirements.txt`.
4. Downloads both models from Hugging Face (pinned revisions, SHA-256 verified).
5. Installs two system files (asks for your password once):
   - `/usr/share/ibus/component/charmspeak.xml`: registers the input method.
   - `/etc/udev/rules.d/70-charmspeak-keyboard-uaccess.rules`: lets your user read
     keyboard events, so the hotkey works in every app.
6. Installs and starts the `charmspeak` systemd user service.
7. Adds **"English (US) + Charmspeak"** as your first GNOME input source.
   Your existing layouts stay; switch with Super+Space.

8. On GNOME, adds a switch to the 🎙 menu that loads and unloads the models (log
   out and back in once to see it).

Options: `./install.sh --cpu` (no Vulkan), `./install.sh --no-start`.
Re-running it is safe; finished steps are skipped.

The repo can live anywhere; the installer writes its real path into the system
files. If you move it, run `./install.sh` again.

## Loading and unloading the models

The models stay in memory (about 3.5 GB) so dictation is quick. To free it,
click 🎙 in the top bar and turn off **Charmspeak loaded**; turn it back on to
load them again. While they are unloaded, the hotkey does nothing. The switch is
in GNOME's input source menu, so it's there whichever source is selected.

It stops and starts the `charmspeak` service, so
`systemctl --user stop charmspeak` does the same. Charmspeak loads again at the
next login.

## Configuration

`~/.config/charmspeak/config.json` is created on first start. Restart after
editing: `systemctl --user restart charmspeak`.

| Key | Default | Meaning |
|---|---|---|
| `hotkey` | `"KEY_RIGHTCTRL"` | Any evdev key name |
| `min_hold_s` | `0.3` | Shorter presses count as taps |
| `double_tap_s` | `0.35` | Max gap between taps for hands-free mode |
| `vulkan_device` | `0` | Which GPU to use (`vulkaninfo --summary` lists them). On hybrid laptops the discrete GPU is usually `1` |
| `wake_gpu_path` | `""` | See *Hybrid-GPU laptops* below |
| `cleanup` | `true` | `false` skips the LLM: raw Whisper output, faster, less VRAM |
| `language` | `"en"` | Whisper language code |
| `vocabulary` | `[]` | Names and jargon to spell correctly, e.g. `["Kubernetes", "PostgreSQL"]`. Keep it short: Whisper treats it as a hint. Don't put a person's name (or anything that sounds like one) first: Whisper can mistake the first entry for something you said and type it, or a garbled version, before your sentence. |
| `replacements` | `{}` | Fixed corrections for words Whisper always mishears the same way (whole words, any case), e.g. `{"clawed": "Claude"}` |
| `whisper_model`, `llm_model` | files in `models/` | Paths relative to the repo, or absolute |
| `whisper_port`, `llm_port` | `8771`, `8772` | Local ports for the two model servers |

### Hybrid-GPU laptops

A discrete GPU that runtime-suspends when idle can take ~1 s to wake, which
adds to every dictation. Set `wake_gpu_path` to its render node and Charmspeak
opens it the moment you press the hotkey, so the GPU wakes while you talk:

```bash
ls -l /dev/dri/by-path/   # pick the *-render entry for the discrete GPU
```

```json
"vulkan_device": 1,
"wake_gpu_path": "/dev/dri/by-path/pci-0000:03:00.0-render"
```

## How it works

```
 keyboard ──evdev──▶ charmspeak/daemon.py ──mic──▶ whisper-server ──▶ llama-server
                          │  (venv)                (Vulkan)         (Vulkan)
                          │
                          └──Unix socket──▶ charmspeak/engine.py ──IBus commit──▶ focused app
                                             (IBus engine, system python3)
```

- `charmspeak/daemon.py` watches the hotkey on every keyboard via evdev, records
  16 kHz audio, and runs both model servers on localhost.
- `charmspeak/engine.py` is the IBus engine. It behaves as a plain US layout and
  commits the final text (and the inline status) to the focused field. It runs
  under the system `python3` because it needs the IBus GObject bindings.
- `charmspeak/styles.py` holds the style prompts and the syllable/stress scorer
  used to pick the best iambic candidate (CMU Pronouncing Dictionary).

## Troubleshooting

- **Logs:** `~/.local/state/charmspeak.log` (daemon), `charmspeak-whisper.log`,
  `charmspeak-llm.log`, `charmspeak-engine.log`. They hold timings and errors only, never what you said.
- **Hotkey does nothing:** check `charmspeak.log` for `keyboard: /dev/input/…`
  lines. If there are none, log out and back in so the udev access rule
  applies, and make sure "English (US) + Charmspeak" is the active input source
  (🎙 in the top bar).
- **Text doesn't appear in Electron/Chromium apps:** apps running native
  Wayland need `--enable-wayland-ime` to receive input-method text. Under
  XWayland they work as-is.
- **Out of GPU memory:** set `"cleanup": false`, or point `vulkan_device` at the GPU with more VRAM.
- **After editing `engine.py`:** run `ibus restart`, then `ibus engine charmspeak`
  (GNOME doesn't reselect it by itself; pressing Super+Space twice also works).
- **Spacing:** Charmspeak uses the app's surrounding text when the app reports it
  (GTK apps). Elsewhere (e.g. terminals) it remembers the last key you typed
  and adds a leading space unless that key was whitespace or an opening
  bracket, so an empty terminal prompt may get one leading space.

## Updating

```bash
git pull --recurse-submodules
rm -rf vendor/*/build     # only if the submodules changed
./install.sh
```

## Uninstall

```bash
./uninstall.sh
```

This removes the service, the system files and the input source. The repo
folder (with its models) and `~/.config/charmspeak` are left for you to delete.

## Credits & licences

Charmspeak is MIT-licensed (see `LICENSE`). It builds on
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) and
[llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT), OpenAI's
[Whisper](https://github.com/openai/whisper) large-v3-turbo weights (MIT), and
[Qwen3-4B-Instruct-2507](https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507)
(Apache 2.0, GGUF by [Unsloth](https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF)).
