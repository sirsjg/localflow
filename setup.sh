#!/bin/zsh
# One-time setup: installs whisper.cpp, downloads the speech models, and pulls the local
# cleanup model. Safe to re-run; anything already present is skipped.
#   --skip-speech   don't install whisper.cpp or its models (you'll use an external speech service)
#   --skip-cleanup  don't pull the Ollama model (you'll use Claude or an OpenAI-compatible service)
set -euo pipefail

SPEECH=1 CLEANUP=1
for arg in "$@"; do
  case $arg in
    --skip-speech) SPEECH=0 ;;
    --skip-cleanup) CLEANUP=0 ;;
    *) echo "usage: $0 [--skip-speech] [--skip-cleanup]"; exit 2 ;;
  esac
done

MODELS="$HOME/Library/Application Support/LocalFlow/models"
WHISPER_MODEL=ggml-large-v3-turbo.bin
VAD_MODEL=ggml-silero-v5.1.2.bin
OLLAMA_MODEL=qwen3:4b-instruct

step() { print -P "%F{blue}==>%f $1"; }
fail() { print -P "%F{red}error:%f $1"; exit 1; }

[[ "$(uname -m)" == arm64 ]] || print -P "%F{yellow}warning:%f LocalFlow is built for Apple silicon; Intel Macs will be slow."

step "Checking Swift toolchain"
xcrun --find swift >/dev/null 2>&1 || fail "Xcode or the Command Line Tools are required. Run: xcode-select --install"

if (( SPEECH )); then
  step "Checking Homebrew"
  command -v brew >/dev/null || fail "Homebrew is required: https://brew.sh"

  step "Installing whisper.cpp"
  brew list whisper-cpp >/dev/null 2>&1 || brew install whisper-cpp

  step "Downloading speech models to $MODELS"
  mkdir -p "$MODELS"
  download() {
    local name=$1 url=$2
    if [[ -s "$MODELS/$name" ]]; then
      echo "  $name already present"
    else
      curl -L --fail --progress-bar -o "$MODELS/$name.part" "$url"
      mv "$MODELS/$name.part" "$MODELS/$name"
    fi
  }
  download $WHISPER_MODEL "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$WHISPER_MODEL"
  download $VAD_MODEL "https://huggingface.co/ggml-org/whisper-vad/resolve/main/$VAD_MODEL"
fi

if (( CLEANUP )); then
  step "Setting up the local cleanup model"
  if command -v ollama >/dev/null; then
    ollama pull $OLLAMA_MODEL
  else
    print -P "%F{yellow}Ollama not found.%f Install it from https://ollama.com and run: ollama pull $OLLAMA_MODEL"
    echo "  (Or skip it and use Claude or an OpenAI-compatible service for cleanup; see the README.)"
  fi
fi

step "Done. Next: ./build.sh && open ~/Applications/LocalFlow.app"
