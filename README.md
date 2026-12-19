# voice-dictation

Offline voice dictation for a Linux desktop, bound to a single key.

Press the key once to start recording, speak, press it again: the speech is transcribed locally with [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and the text is copied to the clipboard, ready to paste with Ctrl+V. Desktop notifications show the progress.

Nothing leaves the machine: no cloud service, no daemon, no extra privileges (no `input` group, no access to `/dev/uinput`).

## How it works

- `voice-dictation` is a Bash script that toggles between two states:
  - not recording: start `pw-record` (16 kHz mono, the format whisper.cpp expects) and show a "recording" notification;
  - recording: stop it, run `whisper-cli` on the audio, copy the text to the clipboard with `clipboard-copy` and update the notification with a preview.
- The recording lives in `$XDG_RUNTIME_DIR/voice-dictation/` (in RAM, private to the user) and is deleted right after the transcription.
- Notifications are sent over D-Bus with `gdbus` (`org.freedesktop.Notifications`); each step updates the same popup.
- A lock ignores key presses during a transcription.
- `clipboard-copy` (`src/clipboard-copy.c`) replaces `wl-copy`: it also offers the `x-kde-passwordManagerHint` MIME type with the value `secret`, so that Klipper leaves dictations out of its history. Like `wl-copy`, it stays in the background to serve the text until something else is copied.
- whisper.cpp is a git submodule pinned to a release tag, built with the Vulkan backend so that the transcription runs on the GPU (an Intel iGPU through Mesa works well).

## Requirements

Tested on Debian 13 (trixie) with KDE Plasma 6 on Wayland.

- Runtime: `pipewire-bin` (`pw-record`), `libglib2.0-bin` (`gdbus`), a Vulkan driver (`mesa-vulkan-drivers` for Intel/AMD), a compositor supporting the wlr data-control protocol (KWin, wlroots-based compositors).
- Build: `gcc`, `g++`, `git`, `cmake`, `glslc`, `libvulkan-dev`, `spirv-headers`, `libwayland-dev`.

```sh
sudo apt install cmake glslc libvulkan-dev spirv-headers libwayland-dev
```

## Compatibility

Only KDE Plasma 6 on Wayland has been tested. The other rows are deduced from what the script relies on.

| Environment | Status |
|---|---|
| KDE Plasma 6, Wayland | tested: works, and Klipper leaves dictations out of its history |
| Sway, Hyprland and other wlroots-based compositors | expected to work, with a notification daemon (mako, dunst…); whether the clipboard manager honours the history hint depends on it |
| GNOME, Wayland | not supported: Mutter does not offer the wlr data-control protocol, so the copy fails with an "Échec de la copie" notification |
| X11 sessions | not supported: `clipboard-copy` needs Wayland, so the copy fails with an "Échec de la copie" notification |

In any environment:

- recording needs PipeWire (`pw-record`);
- without a usable Vulkan driver, whisper.cpp should fall back to the CPU, about twice as slow (measured with `--no-gpu`);
- the global shortcut is set with each desktop's own tools: only the KDE way is described below.

## Installation

```sh
git clone --recurse-submodules https://github.com/benjamin-feron/voice-dictation.git
cd voice-dictation
./install.sh
```

`install.sh` can be run again at any time, for example after pulling a new version. It:

1. checks that the required commands are installed;
2. checks out the whisper.cpp submodule at the recorded version;
3. builds `whisper-cli` with Vulkan, out of the submodule tree (in `build/`, so that the submodule stays clean), and `clipboard-copy`;
4. downloads the models into `models/` if they are missing, and checks their SHA-256 checksums: Whisper large-v3-turbo, 8-bit quantized (874 MB), from the official whisper.cpp model repository, and the Silero voice activity detection model (1 MB), from the repository used by whisper.cpp's own download script;
5. links the command as `~/.local/bin/voice-dictation` (`$XDG_BIN_HOME` if set). The script follows the link to find `build/` and `models/`, so the project must stay where it was cloned.

An existing file or link that does not point to the project is never overwritten. `build/` and `models/` are ignored by git.

To uninstall, run `./install.sh --uninstall`: it removes the link only, then delete the project directory.

## Usage

Run the command once to start recording and once more to stop and transcribe:

```sh
voice-dictation
```

Bind it to a global shortcut. In KDE Plasma: System Settings > Keyboard > Shortcuts > Add New > Command or Script, enter `voice-dictation`, then press the key. The dictation key of Logitech keyboards (e.g. MX Mechanical) sends Meta+H, the Windows dictation shortcut.

## Settings

Environment variables, all optional:

| Variable | Default | Meaning |
|---|---|---|
| `VOICE_DICTATION_CLI` | `build/bin/whisper-cli` | whisper.cpp command-line tool |
| `VOICE_DICTATION_MODEL` | `models/ggml-large-v3-turbo-q8_0.bin` | model file |
| `VOICE_DICTATION_VAD_MODEL` | `models/ggml-silero-v6.2.0.bin` | voice activity detection model |
| `VOICE_DICTATION_LANGUAGE` | `fr` | spoken language |
| `VOICE_DICTATION_THREADS` | `8` | CPU threads |
| `VOICE_DICTATION_KEEP_AUDIO` | `0` | `1` keeps a copy of the last recording as `last-recording.wav` in the state directory, to replay it with other settings |

The variable must be set on the call that stops the recording, which is the one that transcribes.

## Voice activity detection

Given silence, Whisper does not return nothing: it writes text it often saw over silent parts of its training data, such as subtitle credits ("Sous-titrage Société Radio-Canada", "Sous-titres réalisés par la communauté d'Amara.org"). The script therefore runs whisper.cpp with `--vad`: the Silero model first keeps only the parts with speech, and a recording without speech gives no text at all.

## Encoder window

Whisper always encodes a 30-second window (1500 units of 20 ms), however short the recording. The script shrinks it with `--audio-ctx` to 1.5 times the recording length, with a minimum of 512 units (10.24 s); from 20 s of audio on, it keeps the full window.

Measured on French dictations, with the default model on an Intel Arrow Lake iGPU:

| Recording | Window | Time | Text |
|---|---|---|---|
| 4.4 s | 256 | 7.4 s | sentence repeated three times |
| 4.4 s | 512 | 2.5 s | correct |
| 4.4 s | 1500 (full) | 6.1 s | correct |
| 15.4 s | 1152 (1.5×) | 5.5 s | correct |
| 15.4 s | 1500 (full) | 7.8 s | correct |

A window too close to the recording length makes Whisper repeat itself and retry, which is both wrong and slower: do not lower the minimum without measuring again. On the same machine, the CPU alone (`--no-gpu`) was about twice as slow as Vulkan.

## Updating whisper.cpp

```sh
git -C whisper.cpp fetch --tags
git -C whisper.cpp checkout <new-tag>
cmake --build build -j "$(nproc)" --target whisper-cli
git add whisper.cpp
git commit -m "Bump whisper.cpp to <new-tag>"
```

## Troubleshooting

- "Aucun texte reconnu": no speech was detected. Check that the right microphone is the default input.
- Nothing happens on a key press: a transcription may still be running. Otherwise, find the process holding the lock, whose open files include `$XDG_RUNTIME_DIR/voice-dictation/lock`.
- The transcription failed: whisper.cpp's messages are in `$XDG_RUNTIME_DIR/voice-dictation/whisper.log`.

## Design decisions

The choices that shaped the project, with the options considered, are recorded in [docs/decisions](docs/decisions):

- [1. Text output: clipboard rather than typing into the active window](docs/decisions/0001-text-output.md)

## License

MIT, see [LICENSE](LICENSE). whisper.cpp and the Whisper models are distributed under their own licenses (MIT). `protocols/wlr-data-control-unstable-v1.xml` comes from [wlr-protocols](https://gitlab.freedesktop.org/wlroots/wlr-protocols), under the permissive license stated in the file.
