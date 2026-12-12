#!/usr/bin/env bash
# Serve an LLM from the phone's GPU over the standard OpenAI API (and the Anthropic Messages API),
# so any chat app, SDK or tool that talks to OpenAI can use it: MNN's own server, mnncli serve.
# On the phone (installed as llm-serve by the s20fe-llm package) it runs the server in the
# foreground. In the background the package's llm-serve.socket listens on port 8000 and loads
# the model on the first request (llm-serve.service, options in ~/.config/llm-serve.conf:
# LLM_SERVE_ARGS=...), then unloads it after LLM_SERVE_IDLE (15min) without requests.
# On the PC it enables that on the phone with the given options, loads the model once and
# prints the address (make serve ARGS="..."); "stop" unloads it and stops listening.
#
#   llm-serve                        Ornith-1.5-9B-MNN on the GPU at http://<phone>:8000/v1
#   llm-serve -m Qwen3.5-9B-MNN      another model in ~/models on the phone
#   llm-serve -t                     think before answering unless the client says otherwise
#   llm-serve -v                     accept images too (loads the vision encoder: 250 MB more RAM)
#   llm-serve -c                     run on the CPU instead of the GPU
#   llm-serve -p 8000 -H 0.0.0.0     port and address when run by hand (the service: llm-serve.socket)
#   llm-serve -k KEY                 accept only requests with this API key
#   llm-serve -x 8192                longest conversation in tokens (the KV cache shares the RAM)
#   llm-serve -n 2048                longest answer when the client does not ask for a length
#   llm-serve -l                     list the models on the phone
set -euo pipefail
MODEL=Ornith-1.5-9B-MNN BACKEND=opencl THINK=false VISION=false PORT=8000 HOST=0.0.0.0 KEY="" CTX=8192 MAX=2048 LIST=0
usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

if [ "$(uname -m)" != aarch64 ]; then
  HERE="$(cd "$(dirname "$0")/.." && pwd)"
  case "${1:-}" in
    -h) usage ;;
    stop) exec "$HERE/scripts/ssh.sh" "systemctl --user disable -q --now llm-serve.socket; systemctl --user stop llm-serve-proxy llm-serve" ;;
  esac
  [ "${1:-}" = -l ] && exec "$HERE/scripts/ssh.sh" "ls ~/models"
  # the options go to the service as LLM_SERVE_ARGS (systemd splits it at spaces)
  args="$*"
  exec "$HERE/scripts/ssh.sh" "set -e
    mkdir -p ~/.config && printf 'LLM_SERVE_ARGS=%s\n' '$args' > ~/.config/llm-serve.conf
    systemctl --user daemon-reload
    # options changed: unload the running model, the next request loads it with them
    systemctl --user stop llm-serve-proxy llm-serve 2>/dev/null
    systemctl --user enable -q --now llm-serve.socket
    port=\$(systemctl --user show -P Listen llm-serve.socket | sed 's/ .*//; s/.*://')
    echo 'loading the model (1-3 minutes)...'
    curl -sf -m 660 localhost:\$port/v1/models >/dev/null || { journalctl --user -u llm-serve -n 20 --no-pager; exit 1; }
    model=\$(curl -s localhost:\$port/v1/models | python3 -c 'import json,sys; print(json.load(sys.stdin)[\"data\"][0][\"id\"])')
    echo \"serving \$model at http://\$(hostname -I | cut -d' ' -f1):\$port/v1 (OpenAI API; Anthropic API at /v1/messages)\""
fi

while getopts "m:tvcp:H:k:x:n:lh" o; do
  case $o in
    m) MODEL=$OPTARG ;; t) THINK=true ;; v) VISION=true ;; c) BACKEND=cpu ;; p) PORT=$OPTARG ;; H) HOST=$OPTARG ;;
    k) KEY=$OPTARG ;; x) CTX=$OPTARG ;; n) MAX=$OPTARG ;; l) LIST=1 ;; h) usage ;; *) usage 1 ;;
  esac
done
shift $((OPTIND - 1))
[ "$LIST" = 1 ] && { ls ~/models; exit 0; }

MNN=/usr/lib/s20fe-llm
D=~/models/$MODEL
[ -f "$D/config.json" ] || { echo "no model $D (models: $(ls ~/models | tr '\n' ' '))" >&2; exit 1; }
[ -x "$MNN/mnncli" ] || { echo "the LLM server is not installed: sudo apt install s20fe-llm" >&2; exit 1; }
# Two copies of a 9B model do not fit in the phone's 8 GB, and running out of memory freezes it.
if pgrep -x llm_demo >/dev/null || pgrep -x mnncli >/dev/null; then
  echo "another LLM is loaded (llm-chat or llm-serve); stop it first (systemctl --user stop llm-serve)" >&2
  exit 1
fi

# Server config next to the model (MNN resolves the model files relative to the config file).
# prompt_cache + reuse_kv: a chat's next turn prefills only its new tokens instead of the whole
# history. preserve_template matches the cache on the tokens actually evaluated, which Qwen3.5
# templates need (they keep an empty <think></think> in every past answer).
# chunk: prefill in pieces of at most 128 tokens. Without it the GPU buffers grow with the
# longest prompt seen and stay allocated; with it they level off ~300 MB above the weights.
# Text only by default: a multimodal model's llm_config.json (which overrides config.json)
# is copied with is_visual off, so the vision encoder is not loaded.
CFG=$D/serve-$BACKEND.json
python3 - "$D" "$CFG" "$BACKEND" "$THINK" "$MAX" "$CTX" "$VISION" <<'EOF'
import json, os, sys
d, dst, backend, think, mx, ctx, vision = sys.argv[1:]
c = json.load(open(os.path.join(d, "config.json")))
c.update(backend_type=backend, max_new_tokens=int(mx), context_length=int(ctx), chunk=128,
         prompt_cache=True, reuse_kv=True, prompt_cache_preserve_template=True)
c.setdefault("jinja", {}).setdefault("context", {})["enable_thinking"] = think == "true"
m = json.load(open(os.path.join(d, c.get("llm_config", "llm_config.json"))))
if vision != "true" and m.get("is_visual"):
    m["is_visual"] = False
    json.dump(m, open(os.path.join(d, "llm_config-text.json"), "w"), indent=2)
    c["llm_config"] = "llm_config-text.json"
json.dump(c, open(dst, "w"), indent=2)
EOF

# While the model loads, keep its files out of the page cache (see llm-chat: a full page cache
# plus disk reads while RAM fills up is what freezes a core on this phone).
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
ARGS=(serve "${MODEL%-MNN}" --config "$CFG" --host "$HOST" --port "$PORT")
[ -n "$KEY" ] && ARGS+=(--api-key "$KEY")
# CPU runs on the big cores (see llm-chat); the GPU backend needs no pinning.
PIN=(); [ "$BACKEND" = cpu ] && PIN=(taskset -c 4-7)
echo "loading $MODEL ($BACKEND), then serving http://$HOST:$PORT/v1 as model ${MODEL%-MNN}" >&2
cd "$D"
# line-buffered, so the journal shows requests as they come
exec "${PIN[@]}" stdbuf -oL "$MNN/mnncli" "${ARGS[@]}"
