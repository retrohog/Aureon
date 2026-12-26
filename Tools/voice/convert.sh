#!/bin/bash
# Converts the vocal separation model to Core ML, tests it and zips it. Run on an Apple silicon Mac:  bash Tools/voice/convert.sh
# Everything it installs stays in ~/Downloads/aureon-voice; delete that folder to remove it. Safe to run again.
set -euo pipefail

DIR="$HOME/Downloads/aureon-voice"
HERE="$(cd "$(dirname "$0")" && pwd)"
UV_VERSION=0.14.0
UV_SHA=9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1
PYTHON_VERSION=3.12.16
MODEL=mel-roformer.fp16.onnx
MODEL_URL="https://huggingface.co/audiojs/mel-roformer/resolve/main/$MODEL"
MODEL_SHA=adcbbb826f12453fbb86652b503242d565a9c81cdef1bca2fe0e54752eba91ef
PACKAGE=MelBandRoformerVocals.mlpackage

[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || { echo "This script needs an Apple silicon Mac."; exit 1; }
mkdir -p "$DIR"
chmod 700 "$DIR"
LOG="$DIR/convert.log"
exec > >(tee "$LOG") 2>&1

echo "Downloads on the first run, about 630 MB in all:"
echo "  uv $UV_VERSION (15 MB), its own Python $PYTHON_VERSION (23 MB), Python packages (125 MB), the model (464 MB)."
echo "Allow about 3 GB of free disk. Folder: $DIR"

check() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$2" ]; }
fetch() { # url file sha256
    check "$2" "$3" && return 0
    echo "downloading $(basename "$2")"
    check "$2.part" "$3" || curl -fL --retry 3 -C - -o "$2.part" "$1"
    check "$2.part" "$3" || { rm -f "$2.part"; echo "SHA-256 mismatch: $1"; exit 1; }
    mv "$2.part" "$2"
}

fetch "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-aarch64-apple-darwin.tar.gz" "$DIR/uv.tar.gz" "$UV_SHA"
tar -xzf "$DIR/uv.tar.gz" -C "$DIR"
UV="$DIR/uv-aarch64-apple-darwin/uv"
export UV_CACHE_DIR="$DIR/cache" UV_PYTHON_INSTALL_DIR="$DIR/python" UV_NO_CONFIG=1

# The Command Line Tools Python is older than the packages need, so a private one is used and the system one is left alone.
"$UV" python install --no-bin "$PYTHON_VERSION"
[ -x "$DIR/venv/bin/python" ] || "$UV" venv --python "$PYTHON_VERSION" --python-preference only-managed "$DIR/venv"

cat > "$DIR/requirements.txt" <<'LIST'
attrs==26.1.0
cattrs==26.2.1
coloredlogs==15.0.1
coremltools==9.0
filelock==4.7.0
flatbuffers==26.12.11
fsspec==2026.9.0
humanfriendly==10.1
jinja2==3.1.6
markupsafe==3.0.4
ml-dtypes==0.7.0
mpmath==1.3.0
networkx==3.7
numpy==2.2.6
onnx==1.19.1
onnxruntime==1.23.2
packaging==26.4
protobuf==7.37.1
pyaml==26.7.0
pyyaml==6.0.5
setuptools==84.2.1
sympy==1.14.0
torch==2.7.0
tqdm==4.70.2
typing-extensions==4.16.0
LIST
"$UV" pip install --python "$DIR/venv/bin/python" --only-binary :all: -r "$DIR/requirements.txt"

fetch "$MODEL_URL" "$DIR/$MODEL" "$MODEL_SHA"

cd "$DIR"
rm -rf "$PACKAGE" "$PACKAGE.zip"
"$DIR/venv/bin/python" -I "$HERE/convert_to_coreml.py" --onnx "$DIR/$MODEL" --out "$DIR/$PACKAGE" "$@"

ditto -c -k --keepParent "$PACKAGE" "$PACKAGE.zip"
echo "zip: $DIR/$PACKAGE.zip"
echo "size: $(stat -f %z "$PACKAGE.zip") bytes"
echo "SHA-256: $(shasum -a 256 "$PACKAGE.zip" | cut -d' ' -f1)"
echo "log: $LOG"
