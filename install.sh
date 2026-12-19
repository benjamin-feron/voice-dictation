#!/usr/bin/env bash
# Install voice-dictation for the current user, or uninstall it.
#
#   ./install.sh              build whisper.cpp, fetch the model, link the command
#   ./install.sh --uninstall  remove the command link (build/ and models/ are kept)
#
# Safe to run again: each step is skipped or redone as needed. Run it again
# after pulling a new version, to rebuild whisper.cpp.
set -euo pipefail

PROJECT_DIR=$(dirname "$(readlink -f "$0")")
BIN_DIR=${XDG_BIN_HOME:-$HOME/.local/bin}
LINK=$BIN_DIR/voice-dictation
TARGET=$PROJECT_DIR/voice-dictation

MODELS_DIR=$PROJECT_DIR/models
# Speech recognition model, from the official whisper.cpp model repository.
MODEL_NAME=ggml-large-v3-turbo-q8_0.bin
MODEL_URL=https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$MODEL_NAME
MODEL_SHA256=317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1
# Voice activity detection model (Silero), from the repository used by
# whisper.cpp's models/download-vad-model.sh.
VAD_MODEL_NAME=ggml-silero-v6.2.0.bin
VAD_MODEL_URL=https://huggingface.co/ggml-org/whisper-vad/resolve/main/$VAD_MODEL_NAME
VAD_MODEL_SHA256=2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987

info() { printf '==> %s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,8s/^# \{0,1\}//p' "$0"
}

# True when $LINK is a symbolic link to this project's script.
link_is_ours() {
    [[ -L $LINK && $(readlink -f "$LINK") == "$TARGET" ]]
}

uninstall() {
    if link_is_ours; then
        rm "$LINK"
        info "Removed $LINK"
    elif [[ -e $LINK || -L $LINK ]]; then
        die "$LINK does not point to this project: left untouched"
    else
        info "$LINK is not installed"
    fi
    info "build/ and models/ are kept: delete them by hand to free the space"
}

check_commands() {
    local missing=() cmd
    for cmd in git cmake cc g++ glslc wayland-scanner curl sha256sum pw-record gdbus; do
        command -v "$cmd" >/dev/null || missing+=("$cmd")
    done
    if (( ${#missing[@]} )); then
        die "missing commands: ${missing[*]}
On Debian: sudo apt install git cmake gcc g++ glslc libvulkan-dev spirv-headers libwayland-dev curl pipewire-bin libglib2.0-bin"
    fi
}

build_whisper() {
    info "Checking out the whisper.cpp submodule"
    git -C "$PROJECT_DIR" submodule update --init
    info "Building whisper-cli with Vulkan"
    # -Wno-deprecated: whisper.cpp's own CMake files trigger deprecation
    # warnings that are not ours to fix.
    cmake -S "$PROJECT_DIR/whisper.cpp" -B "$PROJECT_DIR/build" -Wno-deprecated \
        -DGGML_VULKAN=ON -DCMAKE_BUILD_TYPE=Release \
        -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF >/dev/null
    cmake --build "$PROJECT_DIR/build" -j "$(nproc)" --target whisper-cli >/dev/null
}

# Build clipboard-copy, which keeps dictations out of the clipboard history.
build_clipboard_copy() {
    local protocol=$PROJECT_DIR/protocols/wlr-data-control-unstable-v1.xml
    local generated=$PROJECT_DIR/build/protocols
    info "Building clipboard-copy"
    mkdir -p "$generated"
    wayland-scanner client-header "$protocol" \
        "$generated/wlr-data-control-unstable-v1-client-protocol.h"
    wayland-scanner private-code "$protocol" \
        "$generated/wlr-data-control-unstable-v1-protocol.c"
    cc -std=c11 -O2 -Wall -Wextra -Werror -I "$generated" \
        -o "$PROJECT_DIR/build/clipboard-copy" \
        "$PROJECT_DIR/src/clipboard-copy.c" \
        "$generated/wlr-data-control-unstable-v1-protocol.c" \
        -lwayland-client
}

# file_is_valid FILE SHA256
file_is_valid() {
    printf '%s  %s\n' "$2" "$1" | sha256sum --check --status
}

# fetch_model NAME URL SHA256 SIZE: download a model into models/ if missing,
# and check it against its SHA-256 checksum.
fetch_model() {
    local name=$1 url=$2 sha256=$3 size=$4
    local file=$MODELS_DIR/$name
    if [[ -f $file ]]; then
        file_is_valid "$file" "$sha256" \
            || die "$file does not match its checksum: delete it and run again"
        info "Model $name already present and valid"
        return
    fi
    info "Downloading the model $name ($size)"
    mkdir -p "$MODELS_DIR"
    # Download to a temporary name, so that an interrupted download is never
    # taken for the model.
    curl -fL --progress-bar -o "$file.part" "$url"
    if ! file_is_valid "$file.part" "$sha256"; then
        rm -f "$file.part"
        die "the downloaded model $name does not match its checksum"
    fi
    mv "$file.part" "$file"
}

link_command() {
    mkdir -p "$BIN_DIR"
    if link_is_ours; then
        info "$LINK already installed"
    elif [[ -e $LINK || -L $LINK ]]; then
        die "$LINK already exists and does not point to this project: left untouched"
    else
        ln -s "$TARGET" "$LINK"
        info "Linked $LINK"
    fi
    case ":$PATH:" in
        *":$BIN_DIR:"*) ;;
        *) info "Warning: $BIN_DIR is not in PATH" ;;
    esac
}

case ${1:-} in
    "")
        check_commands
        build_whisper
        build_clipboard_copy
        fetch_model "$MODEL_NAME" "$MODEL_URL" "$MODEL_SHA256" "about 870 MB"
        fetch_model "$VAD_MODEL_NAME" "$VAD_MODEL_URL" "$VAD_MODEL_SHA256" "about 1 MB"
        link_command
        info "Done: bind a global shortcut to the 'voice-dictation' command"
        ;;
    --uninstall) uninstall ;;
    -h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac
