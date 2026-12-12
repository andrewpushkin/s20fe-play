#!/usr/bin/env bash
# Chat with an LLM on the phone's GPU (MNN, OpenCL). Works on the PC (runs itself on the phone
# over ssh) and on the phone (installed as llm-chat by the s20fe-llm package).
#
#   llm-chat.sh                      interactive chat with Ornith-1.5-9B-MNN on the GPU
#   llm-chat.sh "question"           one answer, with speed, then exit
#   llm-chat.sh -m Qwen3.5-9B-MNN    another model in ~/models on the phone
#   llm-chat.sh -t                   let the model think before answering (slower)
#   llm-chat.sh -c                   run on the CPU instead of the GPU
#   llm-chat.sh -n 2048              longest answer in tokens (default 1024)
#   llm-chat.sh -l                   list the models on the phone
set -euo pipefail
MODEL=Ornith-1.5-9B-MNN BACKEND=opencl THINK=false MAX=1024 LIST=0
usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

if [ "$(uname -m)" != aarch64 ]; then
  # on the PC: run the installed copy on the phone, with a terminal for interactive chat
  HERE="$(cd "$(dirname "$0")/.." && pwd)"
  tty=""; [ -t 0 ] && tty=-t
  args=""; [ $# -gt 0 ] && args=$(printf '%q ' "$@")
  # phones without the s20fe-llm package may still have the old copy in ~/mnn
  SSH_ARGS="$tty" exec "$HERE/scripts/ssh.sh" \
    "if command -v llm-chat >/dev/null; then exec llm-chat $args; else exec ~/mnn/llm-chat.sh $args; fi"
fi

while getopts "m:ctn:lh" o; do
  case $o in
    m) MODEL=$OPTARG ;; c) BACKEND=cpu ;; t) THINK=true ;; n) MAX=$OPTARG ;; l) LIST=1 ;;
    h) usage ;; *) usage 1 ;;
  esac
done
shift $((OPTIND - 1))
[ "$LIST" = 1 ] && { ls ~/models; exit 0; }

# MNN: next to this script (an old ~/mnn copy), else the s20fe-llm package's
MNN=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
[ -x "$MNN/llm_demo" ] || MNN=/usr/lib/s20fe-llm

D=~/models/$MODEL
[ -f "$D/config.json" ] || { echo "no model $D (models: $(ls ~/models | tr '\n' ' '))" >&2; exit 1; }
[ -x "$MNN/llm_demo" ] || { echo "MNN is not installed: sudo apt install s20fe-llm (or make mnn on the PC)" >&2; exit 1; }
# Two copies of a 9B model do not fit in the phone's 8 GB, and running out of memory freezes it.
if pgrep -x mnncli >/dev/null; then
  echo "llm-serve has a model loaded: use it at http://$(hostname):8000 (any OpenAI client)," >&2
  echo "or stop it first: systemctl --user stop llm-serve" >&2
  exit 1
fi

# per-run config next to the model (MNN resolves the model files relative to the config file)
CFG=$D/chat-$BACKEND-think_$THINK.json
python3 - "$D/config.json" "$CFG" "$BACKEND" "$THINK" "$MAX" <<'EOF'
import json, sys
src, dst, backend, think, mx = sys.argv[1:]
c = json.load(open(src))
c["backend_type"] = backend
c["max_new_tokens"] = int(mx)
c.setdefault("jinja", {}).setdefault("context", {})["enable_thinking"] = think == "true"
json.dump(c, open(dst, "w"), indent=2)
EOF

# While the model loads, keep its files out of the page cache. MNN reads the weights with
# plain buffered reads, so a 5 GB model also lands in the page cache while the loaded copy
# fills RAM. That near-full memory plus disk reads is what freezes a core on this phone
# (README, "Crashes when memory runs out"). The dropper exits after 5 minutes or with us.
python3 - "$D" 300 <<'EOF' &
import os, sys, time
d, end = sys.argv[1], time.time() + float(sys.argv[2])
files = [os.path.join(d, f) for f in os.listdir(d) if os.path.isfile(os.path.join(d, f))]
while time.time() < end and os.getppid() != 1:
    for f in files:
        try:
            fd = os.open(f, os.O_RDONLY)
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
            os.close(fd)
        except OSError:
            pass
    time.sleep(0.25)
EOF

export LD_LIBRARY_PATH=$MNN
# without the OpenCL library preloaded MNN silently falls back to the CPU
[ "$BACKEND" = opencl ] && export LD_PRELOAD=$MNN/libMNN_CL.so
# MNN does not pin its threads on Linux, and the scheduler often leaves them on the slow
# cores (0-3): Ornith-9B then generates 1.8 tokens/s instead of 4.8. Use the big cores.
PIN=(); [ "$BACKEND" = cpu ] && PIN=(taskset -c 4-7)
cd "$D"
if [ $# -eq 0 ]; then
  exec "${PIN[@]}" "$MNN/llm_demo" "$CFG"
fi
# one question: llm_demo reads one prompt per line, so join the arguments into one line
P=$(mktemp); trap 'rm -f "$P"' EXIT
printf '%s\n' "$*" | tr '\n' ' ' > "$P"; echo >> "$P"
"${PIN[@]}" "$MNN/llm_demo" "$CFG" "$P" 2>&1 | sed -n '/^prompt file is/,$p' | sed '1d' \
  | grep -vE '^#+$|^\s*$|vision|pixels_mp|audio|sample time|prompt tokens|decode tokens|prefill time|decode time|Update cache|Rusticl'
