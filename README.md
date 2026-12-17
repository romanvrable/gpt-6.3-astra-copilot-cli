# GPT-6.3 Astra on Microsoft Foundry for GitHub Copilot CLI

One-click **Deploy to Azure** Bicep template + setup scripts to deploy **OpenAI `gpt-6.3-astra` (`2026-12-11`)** on Microsoft Foundry and attach it to **GitHub Copilot CLI** (BYOK) in ~3 minutes — no prior Azure experience required.

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Fromanvrable%2Fgpt-6.3-astra-copilot-cli%2Fmain%2Finfra%2Fazuredeploy.json)
[![Validate Bicep](https://github.com/romanvrable/gpt-6.3-astra-copilot-cli/actions/workflows/validate-bicep.yml/badge.svg)](https://github.com/romanvrable/gpt-6.3-astra-copilot-cli/actions/workflows/validate-bicep.yml)

---

## Why this template exists (hard-won learnings baked in)

Setting up `gpt-6.3-astra` with GitHub Copilot CLI has a few non-obvious traps that trigger instant `HTTP 429 rate_limit_exceeded` errors if you use stock defaults. This repo handles all of them out of the box:

1. **Works on Visual Studio Enterprise (VSE) credit subscriptions:** Because `gpt-6.3-astra` is sold directly by Azure (first-party Azure OpenAI), it consumes monthly Visual Studio Enterprise credits — unlike third-party Marketplace models (such as Anthropic Claude on Foundry), which require Pay-As-You-Go billing.
2. **Uses the full 250K TPM default VSE quota:** Deploys on **`GlobalStandard`** with **`capacity = 250`** (250,000 tokens/minute) in `swedencentral` (or `eastus2`). Deploying at lower capacity (e.g. 150K TPM) causes immediate 429s on real coding sessions.
3. **Avoids Azure's upfront TPM reservation trap:** Azure OpenAI's TPM admission check reserves **`prompt_tokens + max_output_tokens`** before a request starts. If Copilot CLI advertises `gpt-6.3-astra`'s full `128,000` max output tokens and `922,000` prompt window, a single large turn exceeds 250K TPM and fails every retry. The setup scripts automatically tune `providers.json` to:
   - **`maxPromptTokens: 180000`**
   - **`maxContextWindowTokens: 215000`**
   - **`maxOutputTokens: 32768`**
   
   This keeps every call inside the 250K TPM ceiling, triggers Copilot CLI auto-compaction *before* Azure rejects requests, and keeps requests below `gpt-6.3-astra`'s **272K 2× long-context pricing cliff** (`$8/$40` per 1M tokens vs `$16/$60` above 272K).
4. **Correct Copilot CLI BYOK protocol:** Uses `"type": "azure"` and `"wireApi": "responses"` against the versionless `https://<resource>.openai.azure.com` host (not `"type": "openai"` and not `"completions"`).
5. **No plaintext API key in `providers.json`:** Stores Key 1 in a user-only key file (`chmod 600` on macOS/Linux, user-only NTFS ACL on Windows) and loads it dynamically via `apiKeyCommand`.

---

## Step 1 — Deploy `gpt-6.3-astra` to Azure (2 minutes, no CLI needed)

Click the button below to open the pre-filled deployment form in the Azure Portal:

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Fromanvrable%2Fgpt-6.3-astra-copilot-cli%2Fmain%2Finfra%2Fazuredeploy.json)

In the Azure Portal form:

1. **Subscription:** Choose your Azure subscription (Visual Studio Enterprise or Pay-As-You-Go).
2. **Resource group:** Click **Create new** (for example `rg-gpt63-astra`) so cleanup later is a single click.
3. **Region:** Keep **`Sweden Central`** (EU) or switch to **`East US 2`** (US).
4. **Deployment Sku & Capacity:** Keep **`GlobalStandard`** and **`250`** (250K TPM).
   - *Only if you need EU/US Data Zone processing:* switch `Deployment Sku` to `DataZoneStandard` and set `Capacity` to **`100`** (default DataZone quota is 100K TPM).
5. Click **Review + create** → **Create** (~30–60 seconds).
6. When deployment finishes, click **Go to deployment** → **Outputs** (left menu) and note two values:
   - **`openaiBaseUrl`** (e.g. `https://astra-cli-aif-xxxxxxxx.openai.azure.com`)
   - Click **`keysPortalUrl`** to jump straight to **Keys and Endpoint** and copy **KEY 1**.

<details>
<summary>Alternative: deploy from the command line with Azure CLI</summary>

```bash
az login
az group create --name rg-gpt63-astra --location swedencentral
az deployment group create \
  --resource-group rg-gpt63-astra \
  --template-file infra/main.bicep \
  --parameters infra/main.parameters.json
```

</details>

---

## Step 2 — Attach to GitHub Copilot CLI (1 minute)

Clone this repo (or download the setup script for your OS) and run it — it prompts for your **`openaiBaseUrl`** and **KEY 1** (hidden input), writes `~/.copilot/providers.json`, and runs a quick `OK` smoke test.

### Windows (PowerShell)

```powershell
git clone https://github.com/romanvrable/gpt-6.3-astra-copilot-cli.git
cd gpt-6.3-astra-copilot-cli
.\scripts\setup-copilot-cli.ps1
```

*(If you have `az` CLI signed in, you can skip copy-pasting from the portal:)*

```powershell
.\scripts\setup-copilot-cli.ps1 -ResourceGroup rg-gpt63-astra -AccountName <foundryAccountName>
```

### macOS / Linux (Bash)

```bash
git clone https://github.com/romanvrable/gpt-6.3-astra-copilot-cli.git
cd gpt-6.3-astra-copilot-cli
./scripts/setup-copilot-cli.sh
```

*(Or auto-fetch via `az` CLI:)*

```bash
./scripts/setup-copilot-cli.sh --resource-group rg-gpt63-astra --account <foundryAccountName>
```

<details>
<summary>Manual configuration (~/.copilot/providers.json) without running a script</summary>

1. Save **KEY 1** to a private file (`~/.copilot/azure-astra.key`, `chmod 600 ~/.copilot/azure-astra.key`).
2. Add the following to `~/.copilot/providers.json` (replace `<your-resource>` and the absolute path to your key file; on Windows use `"apiKeyCommand": "cmd /c type \"C:\\Users\\<you>\\.copilot\\azure-astra.key\""`):

```json
{
  "providers": [
    {
      "name": "azure-astra",
      "type": "azure",
      "baseUrl": "https://<your-resource>.openai.azure.com",
      "wireApi": "responses",
      "apiKeyCommand": "cat \"/path/to/.copilot/azure-astra.key\"",
      "modelProvider": "azure_openai"
    }
  ],
  "models": [
    {
      "id": "gpt-6.3-astra",
      "provider": "azure-astra",
      "wireModel": "gpt-6.3-astra",
      "modelId": "gpt-6.3-astra",
      "name": "GPT-6.3 Astra (Azure)",
      "maxPromptTokens": 180000,
      "maxContextWindowTokens": 215000,
      "maxOutputTokens": 32768,
      "capabilities": {
        "supports": {
          "vision": true,
          "toolCalls": true,
          "streaming": true,
          "reasoning_effort": ["low", "medium", "high", "xhigh", "max"]
        },
        "limits": {
          "max_prompt_tokens": 180000,
          "max_context_window_tokens": 215000,
          "max_output_tokens": 32768
        }
      }
    }
  ]
}
```

</details>

---

## Step 3 — Start using GPT-6.3 Astra in Copilot CLI

Restart Copilot CLI (if it was already open), then either:

- Start a session directly on GPT-6.3 Astra:
  ```bash
  copilot --model azure-astra/gpt-6.3-astra
  ```
- Or inside any Copilot CLI session, run **`/model`** and select **`GPT-6.3 Astra (Azure)`**.

> **Tip when switching mid-session:** If you switch an *already-long* Copilot CLI conversation (>180K tokens) to `azure-astra/gpt-6.3-astra`, run **`/compact`** first (or start a fresh session) so the first request fits under the 250K TPM limit.

---

## Troubleshooting & Operational Notes

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Request failed due to a transient API error. Retrying...` / `rate_limit_exceeded` on first turn | Session history + `maxOutputTokens` exceeds 250K TPM, or you haven't restarted Copilot CLI after updating `providers.json`. | Restart Copilot CLI, run `/compact` in long sessions, and verify `maxPromptTokens` ≤ `180000` and `maxOutputTokens` ≤ `32768` in `~/.copilot/providers.json`. |
| `rate_limit_exceeded` mid-turn during rapid tool loops | Multiple consecutive 40K–60K token calls within 10–60 seconds can still saturate a 250K TPM deployment. *(Note: Azure's Dynamic Quota / `dynamicThrottlingEnabled` is not supported on `GlobalStandard`.)* | Wait ~30–60s and retry, or request a quota bump in **[Microsoft Foundry](https://ai.azure.com)** → **Quota** → `swedencentral` → `gpt-6.3-astra` (`GlobalStandard`) → **Request quota**. |
| `InsufficientQuota` during Azure deployment | Another `gpt-6.3-astra` deployment already consumes part of your subscription-wide 250K `GlobalStandard` quota (or you selected `DataZoneStandard` with `capacity > 100`). | Lower `capacity` to your remaining quota, or set `capacity = 100` for `DataZoneStandard`. |
| `401 Access denied` | Key file has trailing spaces/newlines or wrong endpoint host. | Verify `baseUrl` is `https://<resource>.openai.azure.com` (no `/openai/v1`) and re-run the setup script with **KEY 1**. |
| Cost & credits | On a Visual Studio Enterprise subscription, keep your **Azure spending limit ON** — usage draws from monthly credits and stops automatically instead of billing a card. | Remember `gpt-6.3-astra` is a frontier model (`$8/M` input, `$40/M` output, `$0.40/M` cached input below 272K tokens; 2× above 272K). |

<details>
<summary>Bonus: Using the same deployment with Pi (`~/.pi/agent/models.json` + retry backoff)</summary>

If you also use the **Pi** coding agent (`@earendil-works/pi-coding-agent` / OpenBot), add a provider block to `~/.pi/agent/models.json` using `api: "azure-openai-responses"` and `baseUrl: "https://<your-resource>.services.ai.azure.com/openai/v1"`, with `contextWindow: 215000` and `maxTokens: 32768`.

Also add retry backoff to `~/.pi/agent/settings.json` so `pi` waits out Azure's 60-second TPM refill window during rapid tool loops instead of giving up after its default 14-second retry window:

```json
{
  "retry": {
    "enabled": true,
    "maxRetries": 6,
    "baseDelayMs": 3000,
    "maxAgentDelayMs": 65000
  }
}
```

</details>

---

## Clean Up / Teardown

1. **Azure:** Open the Azure Portal → **Resource groups** → select `rg-gpt63-astra` → **Delete resource group** (stops all potential token usage immediately; pay-per-token deployments cost **$0/mo** when idle).
2. **Local machine:** Remove the `azure-astra` entries from `~/.copilot/providers.json` and delete `~/.copilot/azure-astra.key`.
