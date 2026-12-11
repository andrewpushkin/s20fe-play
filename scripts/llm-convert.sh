#!/usr/bin/env bash
# Convert a Hugging Face LLM to MNN (4-bit) for the phone's GPU and install it in ~/models.
# Runs on the host in Docker; needs scripts/mnn-build.sh to have run once.
#
#   scripts/llm-convert.sh ornith-ai/Ornith-1.5-9B          -> ~/models/Ornith-1.5-9B-MNN
#   scripts/llm-convert.sh Qwen/Qwen3.5-0.8B MyName-MNN      choose the name on the phone
#
# Files: work/llm/<name>/hf (original weights, about 2 bytes per parameter: 19 GB for 9B)
#        work/llm/<name>/mnn (the converted model, about 0.75 bytes per parameter)
# Memory: the export loads the whole model in bf16; a 9B model used 7 GB RAM + 10 GB swap.
# Env: HF_TOKEN (gated models), QUANT_BIT=4, QUANT_BLOCK=64, HQQ=1 (better 4-bit, slower export),
#      NO_INSTALL=1 (convert only), DELETE_HF=1 (remove the original weights afterwards)
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="${1:?usage: llm-convert.sh <huggingface-repo> [name-on-phone]}"
NAME="${2:-${REPO##*/}-MNN}"
W="$HERE/work/llm/$NAME"
M="$HERE/work/mnn"
QUANT_BIT=${QUANT_BIT:-4} QUANT_BLOCK=${QUANT_BLOCK:-64} HQQ=${HQQ:-1}
EXPORT_IMAGE=s20fe-mnn-export
log() { printf '\033[1;32m[*]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
[ -x "$M/build-x86/MNNConvert" ] && docker image inspect "$EXPORT_IMAGE" >/dev/null 2>&1 \
  || die "run scripts/mnn-build.sh first"
AUTH=(); [ -n "${HF_TOKEN:-}" ] && AUTH=(-H "Authorization: Bearer $HF_TOKEN")

# ---- 1. download (resumable; sizes checked against the Hub) ----
mkdir -p "$W/hf"
log "listing $REPO"
curl -fsS "${AUTH[@]}" "https://huggingface.co/api/models/$REPO/tree/main?recursive=true" > "$W/hf/.files.json" \
  || die "cannot list $REPO (wrong name, or gated: set HF_TOKEN)"
python3 -c '
import json, sys
for f in json.load(open(sys.argv[1])):
    if f["type"] == "file": print(f["size"], f["path"])' "$W/hf/.files.json" > "$W/hf/.files.txt"
grep -q '\.safetensors$' "$W/hf/.files.txt" || die "$REPO has no .safetensors weights"
log "downloading $(awk '{s+=$1} END {printf "%.1f GB", s/1e9}' "$W/hf/.files.txt") to work/llm/$NAME/hf"
while read -r size path; do
  f="$W/hf/$path"
  [ -f "$f" ] && [ "$(stat -c %s "$f")" = "$size" ] && continue
  mkdir -p "$(dirname "$f")"
  echo "  $path"
  curl -fL -sS "${AUTH[@]}" -C - -o "$f.part" "https://huggingface.co/$REPO/resolve/main/$path"
  [ "$(stat -c %s "$f.part")" = "$size" ] || die "$path: size mismatch after download"
  mv "$f.part" "$f"
done < "$W/hf/.files.txt"

# ---- 2. export ----
log "exporting to MNN ${QUANT_BIT}-bit, block $QUANT_BLOCK$([ "$HQQ" = 1 ] && echo ', HQQ')"
rm -rf "$W/mnn"
args=(--path /w/hf --export mnn --dst_path /w/mnn
      --quant_bit "$QUANT_BIT" --quant_block "$QUANT_BLOCK" --lm_quant_bit "$QUANT_BIT" --lm_quant_block "$QUANT_BLOCK"
      --mnnconvert /m/build-x86/MNNConvert)
[ "$HQQ" = 1 ] && args+=(--hqq)
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
  -e LD_LIBRARY_PATH=/m/build-x86:/m/build-x86/express:/m/build-x86/tools/converter \
  -v "$W:/w" -v "$M:/m" -w /m/src/transformers/llm/export "$EXPORT_IMAGE" \
  python llmexport.py "${args[@]}" > "$W/export.log" 2>&1 \
  || { tail -20 "$W/export.log" | tr '\r' '\n' | tail -8; die "export failed, see work/llm/$NAME/export.log"; }

# the weights must reach every offset the graph refers to (a mismatched converter writes a stub)
python3 - "$W/mnn" <<'EOF' || die "llm.mnn.weight is incomplete: the export is broken"
import json, os, sys
d = sys.argv[1]
need = 0
for op in json.load(open(os.path.join(d, "llm.mnn.json")))["oplists"]:
    def walk(x):
        global need
        if isinstance(x, dict):
            e = x.get("external")
            if isinstance(e, list) and len(e) > 1:
                need = max(need, e[0] + sum(e[1:]))
            for v in x.values(): walk(v)
        elif isinstance(x, list):
            for v in x: walk(v)
    walk(op.get("main"))
have = os.path.getsize(os.path.join(d, "llm.mnn.weight"))
print(f"  llm.mnn.weight {have/1e9:.2f} GB, graph needs {need/1e9:.2f} GB")
sys.exit(have < need)
EOF
du -sh "$W/mnn"

# ---- 3. install ----
if [ "${NO_INSTALL:-0}" != 1 ]; then
  log "installing to ~/models/$NAME on the phone"
  tar -C "$W/mnn" --exclude=llm.mnn.json --exclude=onnx -cf - . \
    | "$HERE/scripts/ssh.sh" "mkdir -p ~/models/$NAME && tar -C ~/models/$NAME -xf - && du -sh ~/models/$NAME"
  log "done: scripts/llm-chat.sh -m $NAME"
fi
[ "${DELETE_HF:-0}" = 1 ] && { log "removing the original weights"; rm -rf "$W/hf"; }
true
