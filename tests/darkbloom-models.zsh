#!/bin/zsh
# Darkbloom model discovery: the HF hub also caches ASR/audio models (parakeet, whisper);
# only generative LLMs must be offered in Darkbloom's available-models list.
set -u
script=${0:A:h:h}/bin/serve-mode
source <(sed '/^case \${1:-} in/,$d' "$script") 2>/dev/null

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
home="$tmpdir/home"
hub="$home/.cache/huggingface/hub"

mk_model() {
	local dir=$1 id=$2 cfg=$3
	local snap="$hub/models--$id/snapshots/s1"
	mkdir -p "$snap"
	print -r -- "$cfg" > "$snap/config.json"
	# 600 MB sparse weight file so the >0.5 GiB heuristic passes without real disk use.
	python3 -c 'import sys; f=open(sys.argv[1],"wb"); f.truncate(600*1024*1024)' "$snap/weights.safetensors"
}

# Audio/ASR caches: must NOT show up under Darkbloom.
mk_model parakeet "mlx-community/parakeet-tdt-0.6b-v3" '{"encoder":{"x":1},"decoder":{"x":1},"preprocessor":{"x":1}}'
mk_model whisper "mlx-community/whisper-large-v3-turbo" '{"model_type":"whisper"}'
mk_model asr "mlx-community/Qwen3-ForcedAligner-0.6B-8bit" '{"model_type":"qwen3_asr","architectures":["Qwen3ASRForConditionalGeneration"]}'

# Generative LLMs: must show up.
mk_model gpt "gpt-oss-20b" '{"model_type":"gpt_oss","architectures":["GptOssForCausalLM"]}'
mk_model gemma "gemma-4-26b-qat-4bit" '{"model_type":"gemma4","text_config":{"model_type":"gemma4"},"architectures":["Gemma4ForConditionalGeneration"]}'

got=$(python3 -c "$_MODELS_CATALOG_PY"$'\n'"import sys; d = discover_models_catalog(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], '', ''); print(' '.join(sorted(m['id'] for m in d['available']['darkbloom'])))" \
	"$home" "$home/provider.toml" "$home/selected.json" "$home/sizes.json")
want="gemma-4-26b-qat-4bit gpt-oss-20b"
[[ $got == $want ]] || { print "FAIL: darkbloom models want '$want', got '$got'"; exit 1; }
print "PASS: Darkbloom discovery lists only generative LLMs (parakeet/whisper/asr filtered)"
