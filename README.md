# voice-dictation

Offline voice dictation for a Linux desktop, bound to a single key.

Press the key once to start recording, speak, press it again: the speech is transcribed locally with [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and the text is copied to the clipboard, ready to paste with Ctrl+V. Desktop notifications show the progress.

Nothing leaves the machine: no cloud service, no daemon, no extra privileges (no `input` group, no access to `/dev/uinput`).

## How it works

- `voice-dictation` is a Bash script that toggles between two states:
  - not recording: start `pw-record` (16 kHz mono, the format whisper.cpp expects) and show a "recording" notification;
  - recording: stop it, run `whisper-cli` on the audio, copy the text with `wl-copy` and update the notification with a preview.
- The recording lives in `$XDG_RUNTIME_DIR/voice-dictation/` (in RAM, private to the user) and is deleted right after the transcription.
- Notifications are sent over D-Bus with `gdbus` (`org.freedesktop.Notifications`); each step updates the same popup.
- A lock ignores key presses during a transcription.
- whisper.cpp is a git submodule pinned to a release tag, built with the Vulkan backend so that the transcription runs on the GPU (an Intel iGPU through Mesa works well).

## Requirements

Tested on Debian 13 (trixie) with KDE Plasma 6 on Wayland.

- Runtime: `pipewire-bin` (`pw-record`), `wl-clipboard`, `libglib2.0-bin` (`gdbus`), a Vulkan driver (`mesa-vulkan-drivers` for Intel/AMD).
- Build: `g++`, `git`, `cmake`, `glslc`, `libvulkan-dev`, `spirv-headers`.

```sh
sudo apt install cmake glslc libvulkan-dev spirv-headers
```

## Installation

Clone with the submodule:

```sh
git clone --recurse-submodules https://github.com/benjamin-feron/voice-dictation.git
cd voice-dictation
```

Build `whisper-cli` with Vulkan, out of the submodule tree (in `build/`, so that the submodule stays clean):

```sh
cmake -S whisper.cpp -B build -DGGML_VULKAN=ON -DCMAKE_BUILD_TYPE=Release \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF
cmake --build build -j "$(nproc)" --target whisper-cli
```

Download the model into `models/` and check it. The default is Whisper large-v3-turbo, 8-bit quantized (874 MB), from the official whisper.cpp model repository:

```sh
mkdir -p models
curl -fL -o models/ggml-large-v3-turbo-q8_0.bin \
    https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin
echo "317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1  models/ggml-large-v3-turbo-q8_0.bin" \
    | sha256sum -c -
```

`build/` and `models/` are ignored by git.

## Usage

Run the script once to start recording and once more to stop and transcribe:

```sh
./voice-dictation
```

Bind it to a global shortcut. In KDE Plasma: System Settings > Keyboard > Shortcuts > Add New > Command or Script, enter the absolute path of `voice-dictation`, then press the key. The dictation key of Logitech keyboards (e.g. MX Mechanical) sends Meta+H, the Windows dictation shortcut.

## Settings

Environment variables, all optional:

| Variable | Default | Meaning |
|---|---|---|
| `VOICE_DICTATION_CLI` | `build/bin/whisper-cli` | whisper.cpp command-line tool |
| `VOICE_DICTATION_MODEL` | `models/ggml-large-v3-turbo-q8_0.bin` | model file |
| `VOICE_DICTATION_LANGUAGE` | `fr` | spoken language |
| `VOICE_DICTATION_THREADS` | `8` | CPU threads |
| `VOICE_DICTATION_KEEP_AUDIO` | `0` | `1` keeps a copy of the last recording as `last-recording.wav` in the state directory, to replay it with other settings |

The variable must be set on the call that stops the recording, which is the one that transcribes.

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

- The transcription is only "..." or empty: Whisper heard no speech. Check that the right microphone is the default input.
- Nothing happens on a key press: a transcription may still be running. Otherwise, find the process holding the lock, whose open files include `$XDG_RUNTIME_DIR/voice-dictation/lock`.
- The transcription failed: whisper.cpp's messages are in `$XDG_RUNTIME_DIR/voice-dictation/whisper.log`.

## License

MIT, see [LICENSE](LICENSE). whisper.cpp and the Whisper models are distributed under their own licenses (MIT).
