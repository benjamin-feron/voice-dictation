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

MODEL_NAME=ggml-large-v3-turbo-q8_0.bin
MODEL_URL=https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$MODEL_NAME
MODEL_SHA256=317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1
MODEL=$PROJECT_DIR/models/$MODEL_NAME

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
    for cmd in git cmake g++ glslc curl sha256sum pw-record wl-copy gdbus; do
        command -v "$cmd" >/dev/null || missing+=("$cmd")
    done
    if (( ${#missing[@]} )); then
        die "missing commands: ${missing[*]}
On Debian: sudo apt install git cmake g++ glslc libvulkan-dev spirv-headers curl pipewire-bin wl-clipboard libglib2.0-bin"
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

model_is_valid() {
    printf '%s  %s\n' "$MODEL_SHA256" "$1" | sha256sum --check --status
}

fetch_model() {
    if [[ -f $MODEL ]]; then
        model_is_valid "$MODEL" \
            || die "$MODEL does not match its checksum: delete it and run again"
        info "Model already present and valid"
        return
    fi
    info "Downloading the model ($MODEL_NAME, about 870 MB)"
    mkdir -p "$PROJECT_DIR/models"
    # Download to a temporary name, so that an interrupted download is never
    # taken for the model.
    curl -fL --progress-bar -o "$MODEL.part" "$MODEL_URL"
    if ! model_is_valid "$MODEL.part"; then
        rm -f "$MODEL.part"
        die "the downloaded model does not match its checksum"
    fi
    mv "$MODEL.part" "$MODEL"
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
        fetch_model
        link_command
        info "Done: bind a global shortcut to the 'voice-dictation' command"
        ;;
    --uninstall) uninstall ;;
    -h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac
