#!/usr/bin/env bash
set -euo pipefail

# Configure GitHub Copilot CLI (~/.copilot/providers.json) for GPT-6.3 Astra on Azure OpenAI / Microsoft Foundry.
# Stores the API key in a 0600 file referenced via apiKeyCommand (no plaintext secret in providers.json).

PROVIDER_NAME="azure-astra"
DEPLOYMENT_NAME="gpt-6.3-astra"
ENDPOINT=""
CAPACITY=250
RESOURCE_GROUP=""
ACCOUNT_NAME=""
SUBSCRIPTION=""
SKIP_TEST=0

usage() {
  cat <<'EOF'
Usage:
  ./scripts/setup-copilot-cli.sh [options]

Interactive mode (no Azure CLI required — just paste Endpoint & Key from Azure Portal):
  ./scripts/setup-copilot-cli.sh

Auto-fetch from Azure CLI:
  ./scripts/setup-copilot-cli.sh --resource-group rg-gpt63 --account astra-cli-aif-xxxxxxxx [--subscription <id>]

Options:
  --endpoint <url>          Azure OpenAI base URL (e.g. https://<resource>.openai.azure.com)
  --deployment <name>       Deployment name (default: gpt-6.3-astra)
  --capacity <int>          Provisioned TPM in thousands (default: 250; use 100 for DataZoneStandard)
  --provider-name <name>    Provider name in providers.json (default: azure-astra)
  --resource-group <rg>     Fetch endpoint & Key 1 via Azure CLI from this resource group
  --account <name>          Foundry / Cognitive Services account name (used with --resource-group)
  --subscription <id>       Optional Azure subscription ID/name for Azure CLI lookup
  --skip-test               Skip the live `copilot -p` smoke test at the end
  -h, --help                Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --endpoint) ENDPOINT="$2"; shift 2 ;;
    --deployment) DEPLOYMENT_NAME="$2"; shift 2 ;;
    --capacity) CAPACITY="$2"; shift 2 ;;
    --provider-name) PROVIDER_NAME="$2"; shift 2 ;;
    --resource-group) RESOURCE_GROUP="$2"; shift 2 ;;
    --account) ACCOUNT_NAME="$2"; shift 2 ;;
    --subscription) SUBSCRIPTION="$2"; shift 2 ;;
    --skip-test) SKIP_TEST=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if ! command -v python3 >/dev/null 2>&1; then
  echo "Error: python3 is required to safely merge ~/.copilot/providers.json." >&2
  exit 1
fi

API_KEY=""

if [ -n "$RESOURCE_GROUP" ] && [ -n "$ACCOUNT_NAME" ]; then
  if ! command -v az >/dev/null 2>&1; then
    echo "Error: Azure CLI (az) is not installed. Run without --resource-group/--account to paste Endpoint and Key interactively." >&2
    exit 1
  fi
  AZ_SUB_ARGS=()
  if [ -n "$SUBSCRIPTION" ]; then
    AZ_SUB_ARGS=(--subscription "$SUBSCRIPTION")
  fi
  ENDPOINT="https://${ACCOUNT_NAME}.openai.azure.com"
  echo "Fetching Key 1 from Azure resource '${ACCOUNT_NAME}' in '${RESOURCE_GROUP}'..."
  API_KEY="$(az cognitiveservices account keys list "${AZ_SUB_ARGS[@]}" -g "$RESOURCE_GROUP" -n "$ACCOUNT_NAME" --query key1 -o tsv --only-show-errors | tr -d '\r\n')"
  DEP_CAP="$(az cognitiveservices account deployment show "${AZ_SUB_ARGS[@]}" -g "$RESOURCE_GROUP" -n "$ACCOUNT_NAME" --deployment-name "$DEPLOYMENT_NAME" --query sku.capacity -o tsv --only-show-errors 2>/dev/null || true)"
  if [[ "$DEP_CAP" =~ ^[0-9]+$ ]] && [ "$DEP_CAP" -gt 0 ]; then
    CAPACITY="$DEP_CAP"
  fi
fi

if [ -z "$ENDPOINT" ]; then
  printf 'Azure OpenAI Base URL (from deployment Outputs, e.g. https://astra-cli-aif-xxxx.openai.azure.com): '
  read -r ENDPOINT
fi

# Normalize endpoint: strip trailing slash and any /openai/v1 suffix so type="azure" constructs the path cleanly
ENDPOINT="$(printf '%s' "$ENDPOINT" | sed -E 's#/$##; s#/openai/v1$##; s#/openai$##')"
if [[ ! "$ENDPOINT" =~ ^https:// ]]; then
  echo "Error: Endpoint must start with https:// (got: $ENDPOINT)" >&2
  exit 1
fi

if [ -z "$API_KEY" ]; then
  printf 'Paste Key 1 from Azure Portal (input hidden): '
  read -rs API_KEY
  printf '\n'
fi

API_KEY="$(printf '%s' "$API_KEY" | tr -d '\r\n')"
if [ -z "$API_KEY" ]; then
  echo "Error: API key cannot be empty." >&2
  exit 1
fi

if ! [[ "$CAPACITY" =~ ^[0-9]+$ ]]; then
  echo "Error: --capacity must be a positive integer (e.g. 250 or 100)." >&2
  exit 1
fi

# Tune token budgets to fit safely inside Azure's upfront (prompt + max_output_tokens) TPM bucket
# and stay below GPT-6.3 Astra's 272K 2x long-context pricing cliff.
if [ "$CAPACITY" -ge 250 ]; then
  MAX_PROMPT=180000
  MAX_CTX=215000
  MAX_OUT=32768
elif [ "$CAPACITY" -ge 100 ]; then
  MAX_PROMPT=70000
  MAX_CTX=90000
  MAX_OUT=16384
else
  MAX_PROMPT=32000
  MAX_CTX=48000
  MAX_OUT=16384
fi

COPILOT_DIR="${COPILOT_HOME:-$HOME/.copilot}"
KEY_FILE="${COPILOT_DIR}/${PROVIDER_NAME}.key"
PROVIDERS_FILE="${COPILOT_PROVIDERS_CONFIG:-${COPILOT_DIR}/providers.json}"

mkdir -p "$COPILOT_DIR"
umask 077
printf '%s' "$API_KEY" > "$KEY_FILE"
chmod 600 "$KEY_FILE"
unset API_KEY

python3 - "$PROVIDERS_FILE" "$PROVIDER_NAME" "$ENDPOINT" "$KEY_FILE" "$DEPLOYMENT_NAME" "$MAX_PROMPT" "$MAX_CTX" "$MAX_OUT" <<'PYEOF'
import json, os, sys

providers_file, provider_name, endpoint, key_file, deployment, max_prompt, max_ctx, max_out = sys.argv[1:]
max_prompt, max_ctx, max_out = int(max_prompt), int(max_ctx), int(max_out)

cfg = {"providers": [], "models": []}
if os.path.exists(providers_file) and os.path.getsize(providers_file) > 0:
    with open(providers_file, "r", encoding="utf-8") as f:
        cfg = json.load(f)

providers = [p for p in (cfg.get("providers") or []) if p.get("name") != provider_name]
providers.append({
    "name": provider_name,
    "type": "azure",
    "baseUrl": endpoint,
    "wireApi": "responses",
    "apiKeyCommand": f'cat "{key_file}"',
    "modelProvider": "azure_openai",
})

models = [
    m for m in (cfg.get("models") or [])
    if not (m.get("provider") == provider_name and m.get("id") == deployment)
]
models.append({
    "id": deployment,
    "provider": provider_name,
    "wireModel": deployment,
    "modelId": "gpt-6.3-astra",
    "name": "GPT-6.3 Astra (Azure)",
    "maxPromptTokens": max_prompt,
    "maxContextWindowTokens": max_ctx,
    "maxOutputTokens": max_out,
    "capabilities": {
        "supports": {
            "vision": True,
            "toolCalls": True,
            "streaming": True,
            "reasoning_effort": ["low", "medium", "high", "xhigh", "max"],
        },
        "limits": {
            "max_prompt_tokens": max_prompt,
            "max_context_window_tokens": max_ctx,
            "max_output_tokens": max_out,
        },
    },
})

cfg["providers"] = providers
cfg["models"] = models

tmp_file = providers_file + ".tmp"
with open(tmp_file, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
os.chmod(tmp_file, 0o600)
os.replace(tmp_file, providers_file)
PYEOF

echo ""
echo "Configured GitHub Copilot CLI:"
echo "  Key file:       ${KEY_FILE} (mode 600)"
echo "  Providers file: ${PROVIDERS_FILE} (mode 600)"
echo "  Model selector: ${PROVIDER_NAME}/${DEPLOYMENT_NAME}"
echo "  Token caps:     maxPrompt=${MAX_PROMPT}, maxContext=${MAX_CTX}, maxOutput=${MAX_OUT} (tuned for ${CAPACITY}K TPM)"

if [ "$SKIP_TEST" -eq 0 ] && command -v copilot >/dev/null 2>&1; then
  echo ""
  echo "Running live smoke test against ${PROVIDER_NAME}/${DEPLOYMENT_NAME}..."
  RESULT="$(copilot -p "Reply with exactly the word: OK" --model "${PROVIDER_NAME}/${DEPLOYMENT_NAME}" --reasoning-effort low --no-custom-instructions --silent 2>&1 || true)"
  echo "Response: ${RESULT}"
else
  echo ""
  echo "Start Copilot CLI with:"
  echo "  copilot --model ${PROVIDER_NAME}/${DEPLOYMENT_NAME}"
fi
