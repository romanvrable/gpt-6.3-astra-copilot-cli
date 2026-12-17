<#
.SYNOPSIS
  Configure GitHub Copilot CLI (~/.copilot/providers.json) for GPT-6.3 Astra on Azure OpenAI / Microsoft Foundry.

.DESCRIPTION
  Stores Key 1 in a user-only file under %USERPROFILE%\.copilot\ and configures apiKeyCommand
  in providers.json (no plaintext API key stored inside providers.json).
  Works interactively without Azure CLI, or automatically via -ResourceGroup and -AccountName.

.EXAMPLE
  .\scripts\setup-copilot-cli.ps1

.EXAMPLE
  .\scripts\setup-copilot-cli.ps1 -ResourceGroup rg-gpt63 -AccountName astra-cli-aif-xxxxxxxx
#>
[CmdletBinding()]
param(
  [string]$Endpoint = "",
  [string]$DeploymentName = "gpt-6.3-astra",
  [int]$Capacity = 250,
  [string]$ProviderName = "azure-astra",
  [string]$ResourceGroup = "",
  [string]$AccountName = "",
  [string]$Subscription = "",
  [switch]$SkipTest
)

$ErrorActionPreference = "Stop"

$ApiKey = ""

if ($ResourceGroup -and $AccountName) {
  if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw "Azure CLI (az) is not installed. Run without -ResourceGroup/-AccountName to paste Endpoint and Key interactively."
  }
  $azSubArgs = @()
  if ($Subscription) { $azSubArgs = @("--subscription", $Subscription) }

  $Endpoint = "https://$AccountName.openai.azure.com"
  Write-Host "Fetching Key 1 from Azure resource '$AccountName' in '$ResourceGroup'..."
  $ApiKey = (az cognitiveservices account keys list @azSubArgs -g $ResourceGroup -n $AccountName --query key1 -o tsv --only-show-errors).Trim()

  $depCap = (az cognitiveservices account deployment show @azSubArgs -g $ResourceGroup -n $AccountName --deployment-name $DeploymentName --query sku.capacity -o tsv --only-show-errors 2>$null)
  if ($depCap -match '^\d+$' -and [int]$depCap -gt 0) {
    $Capacity = [int]$depCap
  }
}

if (-not $Endpoint) {
  $Endpoint = (Read-Host "Azure OpenAI Base URL (from deployment Outputs, e.g. https://astra-cli-aif-xxxx.openai.azure.com)").Trim()
}

# Normalize URL: strip trailing slash and any /openai/v1 suffix
$Endpoint = $Endpoint.TrimEnd('/') -replace '/openai/v1$', '' -replace '/openai$', ''
if ($Endpoint -notmatch '^https://') {
  throw "Endpoint must start with https:// (got: $Endpoint)"
}

if (-not $ApiKey) {
  $secureKey = Read-Host "Paste Key 1 from Azure Portal (input hidden)" -AsSecureString
  $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureKey)
  try {
    $ApiKey = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr).Trim()
  } finally {
    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
  }
}

if (-not $ApiKey) {
  throw "API key cannot be empty."
}

# Tune token caps to fit safely inside Azure's upfront (prompt + max_output_tokens) TPM bucket
# and stay below GPT-6.3 Astra's 272K 2x long-context pricing cliff.
if ($Capacity -ge 250) {
  $maxPrompt = 180000
  $maxCtx = 215000
  $maxOut = 32768
} elseif ($Capacity -ge 100) {
  $maxPrompt = 70000
  $maxCtx = 90000
  $maxOut = 16384
} else {
  $maxPrompt = 32000
  $maxCtx = 48000
  $maxOut = 16384
}

$copilotDir = if ($env:COPILOT_HOME) { $env:COPILOT_HOME } else { Join-Path $HOME ".copilot" }
if (-not (Test-Path $copilotDir)) {
  New-Item -ItemType Directory -Path $copilotDir -Force | Out-Null
}

$keyFile = Join-Path $copilotDir "$ProviderName.key"
$providersFile = if ($env:COPILOT_PROVIDERS_CONFIG) { $env:COPILOT_PROVIDERS_CONFIG } else { Join-Path $copilotDir "providers.json" }

# Write key file as UTF-8 without BOM and restrict NTFS ACL to current user only
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($keyFile, $ApiKey, $utf8NoBom)
$ApiKey = ""

$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
icacls $keyFile /inheritance:r /grant:r "${currentUser}:(R,W)" | Out-Null

# Load existing providers.json if present
if ((Test-Path $providersFile) -and ((Get-Item $providersFile).Length -gt 0)) {
  $cfg = Get-Content -Raw -LiteralPath $providersFile | ConvertFrom-Json
} else {
  $cfg = [PSCustomObject]@{ providers = @(); models = @() }
}

$providers = @($cfg.providers | Where-Object { $_.name -ne $ProviderName })
$providers += [ordered]@{
  name          = $ProviderName
  type          = "azure"
  baseUrl       = $Endpoint
  wireApi       = "responses"
  apiKeyCommand = "cmd /c type `"$keyFile`""
  modelProvider = "azure_openai"
}

$models = @($cfg.models | Where-Object { -not ($_.provider -eq $ProviderName -and $_.id -eq $DeploymentName) })
$models += [ordered]@{
  id                     = $DeploymentName
  provider               = $ProviderName
  wireModel              = $DeploymentName
  modelId                = "gpt-6.3-astra"
  name                   = "GPT-6.3 Astra (Azure)"
  maxPromptTokens        = $maxPrompt
  maxContextWindowTokens = $maxCtx
  maxOutputTokens        = $maxOut
  capabilities           = [ordered]@{
    supports = [ordered]@{
      vision           = $true
      toolCalls        = $true
      streaming        = $true
      reasoning_effort = @("low", "medium", "high", "xhigh", "max")
    }
    limits   = [ordered]@{
      max_prompt_tokens         = $maxPrompt
      max_context_window_tokens = $maxCtx
      max_output_tokens         = $maxOut
    }
  }
}

$outObj = [ordered]@{
  providers = $providers
  models    = $models
}

$json = $outObj | ConvertTo-Json -Depth 10
[System.IO.File]::WriteAllText($providersFile, $json + "`n", $utf8NoBom)
icacls $providersFile /inheritance:r /grant:r "${currentUser}:(R,W)" | Out-Null

Write-Host ""
Write-Host "Configured GitHub Copilot CLI:" -ForegroundColor Green
Write-Host "  Key file:       $keyFile (restricted to $currentUser)"
Write-Host "  Providers file: $providersFile"
Write-Host "  Model selector: $ProviderName/$DeploymentName"
Write-Host "  Token caps:     maxPrompt=$maxPrompt, maxContext=$maxCtx, maxOutput=$maxOut (tuned for ${Capacity}K TPM)"

if (-not $SkipTest -and (Get-Command copilot -ErrorAction SilentlyContinue)) {
  Write-Host ""
  Write-Host "Running live smoke test against $ProviderName/$DeploymentName..."
  $res = copilot -p "Reply with exactly the word: OK" --model "$ProviderName/$DeploymentName" --reasoning-effort low --no-custom-instructions --silent 2>&1
  Write-Host "Response: $res"
} else {
  Write-Host ""
  Write-Host "Start Copilot CLI with:"
  Write-Host "  copilot --model $ProviderName/$DeploymentName"
}
