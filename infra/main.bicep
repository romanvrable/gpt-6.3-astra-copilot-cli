targetScope = 'resourceGroup'

@allowed([
  'swedencentral'
  'eastus2'
])
@description('Azure region where GPT-6.3 Astra (2026-12-11) is generally available in Microsoft Foundry. Sweden Central (EU) or East US 2 (US) are recommended.')
param location string = 'swedencentral'

@minLength(3)
@maxLength(14)
@description('Short lowercase prefix combined with a unique resource-group hash to name your Microsoft Foundry resource (letters, numbers, hyphens).')
param namePrefix string = 'astra-cli'

@allowed([
  'GlobalStandard'
  'DataZoneStandard'
])
@description('Deployment SKU. GlobalStandard gives 250K TPM default quota on Visual Studio Enterprise subscriptions; DataZoneStandard gives 100K TPM with EU/US data-zone processing.')
param deploymentSku string = 'GlobalStandard'

@minValue(10)
@maxValue(1000)
@description('Tokens-per-minute capacity in thousands (e.g., 250 = 250K TPM). Use 250 for GlobalStandard (recommended for Copilot CLI) or 100 if you choose DataZoneStandard.')
param capacity int = 250

@minLength(2)
@maxLength(64)
@description('Deployment name passed as the model/wireModel in Copilot CLI. Keeping the default "gpt-6.3-astra" makes configuration effortless.')
param deploymentName string = 'gpt-6.3-astra'

@description('GPT-6.3 Astra model version to deploy.')
param modelVersion string = '2026-12-11'

@description('Keep false (default) to authenticate Copilot CLI with an API key out of the box without Entra RBAC setup. Set true only if your organization policy requires keyless Entra ID authentication.')
param disableLocalAuth bool = false

var suffix = substring(uniqueString(resourceGroup().id, namePrefix), 0, 8)
var cleanPrefix = toLower(replace(namePrefix, '_', '-'))
var foundryName = take('${cleanPrefix}-aif-${suffix}', 32)

// Scale Copilot CLI token caps to the deployment's TPM ceiling so upfront
// (prompt + max_output_tokens) admission checks do not trigger immediate 429s
// and sessions stay below the 272K 2x long-context pricing threshold.
var recommendedMaxPromptTokens = capacity >= 250 ? 180000 : (capacity >= 100 ? 70000 : 32000)
var recommendedMaxContextWindowTokens = capacity >= 250 ? 215000 : (capacity >= 100 ? 90000 : 48000)
var recommendedMaxOutputTokens = capacity >= 250 ? 32768 : 16384

resource foundry 'Microsoft.CognitiveServices/accounts@2024-10-01' = {
  name: foundryName
  location: location
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: foundryName
    publicNetworkAccess: 'Enabled'
    disableLocalAuth: disableLocalAuth
  }
}

resource gpt63Astra 'Microsoft.CognitiveServices/accounts/deployments@2024-10-01' = {
  parent: foundry
  name: deploymentName
  sku: {
    name: deploymentSku
    capacity: capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: 'gpt-6.3-astra'
      version: modelVersion
    }
    versionUpgradeOption: 'OnceNewDefaultVersionAvailable'
  }
}

@description('Name of the created Microsoft Foundry (AIServices) resource.')
output foundryAccountName string = foundry.name

@description('Resource group containing the deployment.')
output resourceGroupName string = resourceGroup().name

@description('Azure OpenAI baseUrl for GitHub Copilot CLI providers.json (type: "azure", wireApi: "responses").')
output openaiBaseUrl string = 'https://${foundry.name}.openai.azure.com'

@description('Microsoft Foundry services base URL (for Pi / Azure AI Inference clients).')
output foundryBaseUrl string = 'https://${foundry.name}.services.ai.azure.com'

@description('Deployment name to use as wireModel and id.')
output deploymentName string = gpt63Astra.name

@description('Provisioned TPM capacity in thousands of tokens per minute.')
output capacityKTokensPerMin int = capacity

@description('Recommended maxPromptTokens for Copilot CLI providers.json based on your provisioned TPM.')
output recommendedMaxPromptTokens int = recommendedMaxPromptTokens

@description('Recommended maxContextWindowTokens for Copilot CLI providers.json based on your provisioned TPM.')
output recommendedMaxContextWindowTokens int = recommendedMaxContextWindowTokens

@description('Recommended maxOutputTokens for Copilot CLI providers.json based on your provisioned TPM.')
output recommendedMaxOutputTokens int = recommendedMaxOutputTokens

@description('Direct Azure Portal link to copy Key 1 safely (keys are never emitted in ARM deployment outputs).')
output keysPortalUrl string = 'https://portal.azure.com/#@/resource${foundry.id}/keys'
