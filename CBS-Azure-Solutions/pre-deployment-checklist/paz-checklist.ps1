<#
    paz-checklist.ps1 -
    Version:        3.2.0
    Author:         Vaclav Jirovsky, Adam Mazouz, David Stamen @ Everpure
.SYNOPSIS
    Checking if the prerequisites required for deploying Everpure Cloud Dedicated are met before create the array on Azure.
.DESCRIPTION
    This script will validate and verify the following:
	- Check if the region where VNET is created is supported for Everpure Cloud Dedicated deployments.
	- Check if the region has enough Ebdsv5 or DSv3 Family vCPU to deploy Everpure Cloud Dedicated.
	- Check if the System Subnet has outbound internet Access.
    - Check if the Signed In User has the required Azure Role Assignment.
.INPUTS
    - Azure Subscription Id.
    - Pure Everpure Cloud Dedicated Model (V20MUR1, V10MUR1, V10MP2R2, V20MP2R2, V50MP2R2).
    - Azure Virtual Network, where Everpure Cloud Dedicated subnets are located.
    - Azure Subnet, designated for Everpure Cloud Dedicated System subnet.
    - (optional) Tags to be assigned for a temporary VM created for connectivity test
.OUTPUTS
    Print out the on console the validation results.
.EXAMPLE
    Option 1: Use Azure Cloud Shell to paste the script and run it
        & paz-checklist.ps1
    Option 2: Or use your local machine to install Azure Powershell Module and make sure to login to Azure first
        Connect-AzAccount
#>
<#
.DISCLAIMER
The sample script and documentation are provided AS IS and are not supported by the author or the author's employer, unless otherwise agreed in writing. You bear all risk relating to the use or performance of the sample script and documentation.
The author and the author's employer disclaim all express or implied warranties (including, without limitation, any warranties of merchantability, title, infringement 	or fitness for a particular purpose). In no event shall the author, the author's employer or anyone else involved in the creation, production, or delivery of the scripts be liable for any damages whatsoever arising out of the use or performance of the sample script and 	documentation (including, without limitation, damages for loss of business profits, business interruption, loss of business information, or other pecuniary loss), even if 	such person has been advised of the possibility of such damages.
#>
param (
  [Parameter(Mandatory = $true, HelpMessage = 'Enter the SubscriptionId where your Resource Group is located')]
  [ValidateNotNullOrEmpty()]
  [ValidateScript(
    { $null -ne (Get-AzSubscription -SubscriptionId $_ -WarningAction silentlyContinue) }
  )]
  [string]
  $subscriptionId,

  [Parameter(Mandatory = $true, HelpMessage = 'Enter Everpure Cloud Dedicated Model (V10MUR1, V20MUR1, V10MP2R2, V20MP2R2, V50MP2R2)')]
  [ValidateNotNullOrEmpty()]
  [ValidateSet('V10MUR1', 'V20MUR1', 'V10MP2R2', 'V20MP2R2','V50MP2R2')]
  [string]
  $Model,

  [Parameter(Mandatory = $true, HelpMessage = 'Enter your vNET name')]
  [ValidateNotNullOrEmpty()]
  [string]
  $VNETName,

  [Parameter(Mandatory = $false, HelpMessage = "Enter your subnet name within vNET used for 'system'")]
  [ValidateNotNullOrEmpty()]
  [string]
  $vnetSystemSubnetName = 'system',

  [Parameter(Mandatory = $false, HelpMessage = 'Enter name for temporary VM created for connectivity tests')]
  [ValidateNotNullOrEmpty()]
  [string]
  $tempVmName = 'ECDedicated-TestVM',

  [Parameter(Mandatory = $false, HelpMessage = "List of tags to be assigned to the temporary VM created for connectivity tests, required by your Azure landing zone (e.g. @{'tag1'='value1';'tag2'='value2'})")]
  [hashtable]
  $tempVmTags = @{},

  [Parameter(Mandatory = $false, HelpMessage = 'VM Size to be Used. Defaults to Standard_B1s')]
  $tempVmSize = 'Standard_B1s',

  [Parameter(Mandatory = $false, HelpMessage = 'VM Operating System to be Used. Choices, Suse, Ubuntu, Redhat. Defaults to Ubuntu')]
  $tempVmOS = 'Ubuntu',

  [Parameter(Mandatory = $false, HelpMessage = 'Minutes to wait for the temporary VM to reach the running state. Defaults to 10')]
  [ValidateRange(1, 60)]
  [int]
  $tempVmStartTimeoutMinutes = 10
)

$finalReportOutput = @()

# Every temporary resource gets this run ID in its name and as a tag, and is recorded in
# $tempResources as soon as it is requested. The finally block removes only what is recorded there,
# so a failed or interrupted run cleans up after itself and never touches resources it did not create.
$runId = -join ((48..57) + (97..122) | Get-Random -Count 6 | ForEach-Object { [char]$_ })
$tempVMName = "$tempVmName-$runId"
$tempResourceTags = @{} + $tempVmTags
$tempResourceTags['paz-checklist-run'] = $runId
$tempResources = [System.Collections.Generic.List[object]]::new()

# Write-Progress bars only show in an interactive console. These lines also reach logs, CI output
# and redirected runs, so a captured run shows where it is.
function Write-Stage {
  param([string]$Message)
  Write-Host "[$(Get-Date -Format HH:mm:ss)] $Message"
}

# Azure error messages can run to pages (an invalid VM size lists every size in the region).
# The report gets the first line, capped; the full text is written with -Verbose.
function Get-ShortError {
  param([System.Management.Automation.ErrorRecord]$ErrorRecord)
  $full = $ErrorRecord.Exception.Message
  Write-Verbose "Full error: $full"
  $first = (($full -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
  if ($null -eq $first) { $first = $full }
  $first = $first.Trim()
  if ($first.Length -gt 300) { $first = $first.Substring(0, 300) + "... (run with -Verbose for the full error)" }
  $first
}

function Add-TempResource {
  param([string]$Type, [string]$Id)
  $script:tempResources.Add([pscustomobject]@{ Type = $Type; Id = $Id })
}

$AcceptableOS = @('Ubuntu', 'RedHat', 'Suse')
if ($tempVmOS -in $AcceptableOS) {

} else {
  Write-Error 'Unknown VM Operating System selected. Please select one of the following: Ubuntu, Suse, Redhat';
  Exit
}

if ($Model-eq 'V10MP2R2' -or $Model-eq 'V20MP2R2') {
  $supportedRegions =
  'australiacentral',
  'australiaeast',
  'brazilsouth',
  'brazilsoutheast',
  'canadacentral',
  'canadaeast',
  'centralindia',
  'centralus',
  'eastasia',
  'eastus',
  'eastus2',
  'francecentral',
  'germanywestcentral',
  'israelcentral',
  'italynorth',
  'japaneast',
  'koreacentral',
  'mexicocentral',
  'northeurope',
  'northcentralus',
  'norwayeast',
  'norwaywest',
  'polandcentral',
  'qatarcentral',
  'southafricanorth',
  'southcentralus',
  'southeastasia',
  'spaincentral',
  'swedencentral',
  'switzerlandnorth',
  'uaenorth',
  'uksouth',
  'ukwest',
  'westeurope',
  'westcentralus',
  'westus',
  'westus2',
  'westus3'
} elseif ($Model-eq 'V10MUR1' -or $Model-eq 'V20MUR1') {
  $supportedRegions =
  'australiacentral',
  'australiaeast',
  'brazilsouth',
  'brazilsoutheast',
  'canadacentral',
  'canadaeast',
  'centralindia',
  'centralus',
  'eastasia',
  'eastus',
  'eastus2',
  'francecentral',
  'germanywestcentral',
  'italynorth',
  'japaneast',
  'koreacentral',
  'koreasouth',
  'northcentralus',
  'northeurope',
  'polandcentral',
  'qatarcentral',
  'southafricanorth',
  'southcentralus',
  'southeastasia',
  'swedencentral',
  'switzerlandnorth',
  'uaenorth',
  'uksouth',
  'ukwest',
  'westeurope',
  'westus',
  'westus2',
  'westus3'
}
elseif ($Model-eq 'V50MP2R2') {
  $supportedRegions =
  'eastus2',
  'centralus',
  'eastus',
  'canadaeast',
  'canadacentral'
}
else {
  Write-Error 'Unknown Everpure Cloud Dedicated Model selected. Please select one of the following: V10MUR1, V20MUR1, V10MP2R2, V20MP2R2';
  exit;
}

$CLI_VERSION = '3.2.0'

Write-Host -ForegroundColor DarkRed @"
  ______
 |  ____|
 | |__ __   _____ _ __ _ __  _   _ _ __ ___
 |  __|\ \ / / _ \ '__| '_ \| | | | '__/ _ \
 | |____\ V /  __/ |  | |_) | |_| | | |  __/
 |______|\_/ \___|_|  | .__/ \__,_|_|  \___|
                      | |
                      |_|
"@

Write-Host  @"
------------------------------------------------------------
    Everpure Cloud Dedicated - Pre-Deployment Check Report
                (c) 2026 Everpure, Inc
                        v$CLI_VERSION
------------------------------------------------------------
"@

try {


  # Select validated subscription
  Select-AzSubscription -SubscriptionId $subscriptionId -WarningAction silentlyContinue | Out-Null

  $PSStyle.Progress.View = 'Classic'
  $endpointsToTest =
  'rest.cloud-support.purestorage.com',
  'ra.cloud-support.purestorage.com',
  'restricted-rest.cloud-support.purestorage.com',
  'restricted-ra.cloud-support.purestorage.com',
  'rest2.cloud-support.purestorage.com',
  'management.azure.com'

  # NTP servers the array must reach over UDP 123
  $ntpEndpointsToTest = @('time.windows.com')

  # Resource_Group
  Write-Progress 'Checking vNET presence' -PercentComplete 0
  Write-Stage 'Checking vNET presence'

  $rg = (Get-AzVirtualNetwork -Name $VNETName).ResourceGroupName
  if ($null -eq $rg) {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'vNET existence'
      Result   = 'FAILED'
      Details  = "vNET '$VNETName' WAS NOT found"
    };

    exit;
  }
  Write-Progress 'Checking vNET presence' -PercentComplete 100

  $finalReportOutput += [pscustomobject]@{
    TestName = 'vNET existence'
    Result   = 'OK'
    Details  = "vNET '$VNETName' was found in RG '$rg'"
  };

  Write-Progress 'Checking subnet presence' -PercentComplete 0

  Write-Stage 'Checking subnet presence'

  $PSvnet = Get-AzVirtualNetwork -Name $VNETName
  $PSSubnet = Get-AzVirtualNetworkSubnetConfig -Name $vnetSystemSubnetName -VirtualNetwork $PSvnet
  if ($null -eq $PSSubnet) {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Subnet existence'
      Result   = 'FAILED'
      Details  = "Subnet '$vnetSystemSubnetName' WAS NOT found"
    };
    exit;
  }

  $finalReportOutput += [pscustomobject]@{
    TestName = 'Subnet existence'
    Result   = 'OK'
    Details  = "Subnet '$vnetSystemSubnetName' was found"
  };

  Write-Progress 'Checking subnet presence' -PercentComplete 100

  Write-Progress 'Checking region support' -PercentComplete 0

  Write-Stage 'Checking region support'
  # REGION
  $region = (Get-AzVirtualNetwork -Name  $VNETName).Location

  ###################
  ## Region Supported ##
  ###################
  if ($region -in $supportedRegions) {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Region support'
      Result   = 'OK'
      Details  = "Region '$region' is declared as supported for deploying a $Model"
    };
  } else {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Region support'
      Result   = 'FAILED'
      Details  = "Region '$region' IS declared as NOT supported for deploying a $Model"
    };
      exit;
  }
  Write-Progress 'Checking region support' -PercentComplete 100
  Write-Progress 'Checking vCPU limits' -PercentComplete 0
  Write-Stage 'Checking vCPU limits'

  ###################
  ##  vCPU Limits  ##
  ###################

  $VCPU = switch ($Model) {
    'V10MUR1' { 64 }
    'V20MUR1' { 128 }
    'V10MP2R2' { 32 }
    'V20MP2R2' { 64 }
    'V50MP2R2' { 256 }
    Default { Write-Host 'Invalid Everpure Cloud Dedicated Model selected.'; exit }
  }

  $vmSize = switch ($Model) {
    'V10MUR1' { 'Standard_D32s_v3' }
    'V20MUR1' { 'Standard_D64s_v3' }
    'V10MP2R2' { 'Standard_E16bds_v5' }
    'V20MP2R2' { 'Standard_E32bds_v5' }
    'V50MP2R2' { 'Standard_D128ds_v6' }
    Default { Write-Host 'Invalid Everpure Cloud Dedicated Model selected.'; exit }
  }

  $diskType = switch ($Model) {
    'V10MUR1' { 'UltraSSD_LRS' }
    'V20MUR1' { 'UltraSSD_LRS' }
    'V10MP2R2' { 'PremiumV2_LRS' }
    'V20MP2R2' { 'PremiumV2_LRS' }
    'V50MP2R2' { 'PremiumV2_LRS' }

    Default { Write-Host 'Invalid Everpure Cloud Dedicated Model selected.'; exit }
  }
  ##################################
  ##  Azure VM Stuff Availability ##
  ##################################

  try {
    $VMFamily = (Get-AzComputeResourceSku -Location $region | Where-Object ResourceType -EQ 'virtualMachines' | Select-Object Name, Family | Where-Object Name -EQ $vmSize | Select-Object -Property Family).Family
  } catch {
    Write-Host "Error retrieving VM Family for $vmSize in $region $_"
    exit;
  }


  $currentLimit = Get-AzVMUsage -Location $region | Where-Object { $_.Name.Value -eq $VMFamily } | Select-Object -ExpandProperty CurrentValue
  Write-Progress 'Checking vCPU limits' -PercentComplete 50
  $limit = Get-AzVMUsage -Location $region | Where-Object { $_.Name.Value -eq $VMFamily } | Select-Object -ExpandProperty Limit

  $vCPUAfterDeploy = $limit - ($VCPU + $currentLimit)
  if (($VCPU + $currentLimit) -le $limit) {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'vCPUs availability (quota)'
      Result   = 'OK'
      Details  = "There is enough $vmSize vCPUs for deploying a $Model($vCPUAfterDeploy after deployment, currently used $currentLimit, total limit $limit)"
    };
  } else {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'vCPUs availability (quota)'
      Result   = 'FAILED'
      Details  = "There IS NOT enough $vmSize vCPUs for deploying a $Model($vCPUAfterDeploy after deployment, currently used $currentLimit, total limit $limit)"
    };
    exit;
  }
  Write-Progress 'Checking vCPU limits' -PercentComplete 100

  Write-Progress 'Checking VM Region/Zone Restrictions limits' -PercentComplete 0

  Write-Stage 'Checking VM Region/Zone Restrictions limits'
  Write-Progress 'Checking VM Region/Zone Restrictions limits' -PercentComplete 50
  try {
    $VMRestrictions = Get-AzComputeResourceSku -Location $region | Where-Object { $_.ResourceType -eq 'virtualMachines' -and $_.Name -eq $vmSize } | Select-Object -ExpandProperty RestrictionInfo
  } catch {
    Write-Host "Error retrieving VM Region/Zone Restrictions: $_"
    exit;
  }
  if ($null -eq $VMRestrictions) {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'VM Region/Zone Restrictions'
      Result   = 'OK'
      Details  = "There is currently no Region/Zone restriction for $vmSize in $region"
    };
  } else {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'VM Region/Zone Restictions'
      Result   = 'FAILED'
      Details  = "There is currently a Region/Zone restriction for $vmSize. Restriction: $VMRestrictions"
    };

    exit;
  }
  Write-Progress 'Checking VM Region/Zone Restrictions limits' -PercentComplete 100

  ###################
  ## Backend Azure Disk Availability ##
  ###################

  Write-Progress 'Checking Managed Disk availability' -PercentComplete 0

  Write-Stage 'Checking Managed Disk availability'
  try {
    $diskSku = Get-AzComputeResourceSku -Location $region | Where-Object { $_.ResourceType -eq 'disks' -and $_.Name -eq $diskType }

    if ($null -eq $diskSku) {
      throw "Disk SKU '$diskType' not found in Azure Resource SKU data for region '$region'"
    }

    $locationInfo = $diskSku.LocationInfo
    $zones = $diskSku.LocationInfo.Zones
  } catch {
    Write-Host "Error retrieving disk SKU availability: $_"
    exit
  }

  if ($null -ne $locationInfo) {
    # Disk SKU is available in this region
    if ($null -ne $zones -and $zones.Count -gt 0) {
      $finalReportOutput += [pscustomobject]@{
        TestName = 'Managed Disks availability'
        Result   = 'OK'
        Details  = "The disk SKU '$diskType' is available in region '$region' in availability zones '$zones' for deploying a $Model"
      };
    } else {
      # No zonal region - disk is available but doesn't have multiple zones
      $finalReportOutput += [pscustomobject]@{
        TestName = 'Managed Disks availability'
        Result   = 'OK'
        Details  = "The disk SKU '$diskType' is available in region '$region' (No Zone Region) for deploying a $Model"
      };
    }
  } else {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Managed Disks availability'
      Result   = 'FAILED'
      Details  = "The disk SKU '$diskType' is NOT available in region '$region' for deploying a $Model"
    };

    Write-Progress 'Checking Managed Disk availability' -PercentComplete 100

    # Print final report and exit since Managed Disks are not available
    Write-Host
    Write-Host -ForegroundColor DarkRed '-----------------------------------------------------'
    Write-Host -ForegroundColor DarkRed 'Final Report'
    Write-Host -ForegroundColor DarkRed '-----------------------------------------------------'
    Write-Host
    $finalReportOutput | Format-Table -AutoSize
    Write-Host
    Write-Error "Cannot continue: Managed disk SKU '$diskType' is not available in region '$region'. This is a critical prerequisite for deploying $Model." -ErrorAction Stop
    exit
  }

  Write-Progress 'Checking Managed Disk availability' -PercentComplete 100

  ####################
  ## Service Endpoint ##
  ####################

  Write-Progress 'Checking Service Endpoints' -PercentComplete 0

  Write-Stage 'Checking Service Endpoints'

  $ServiceEndpoints = (Get-AzVirtualNetworkSubnetConfig -Name $vnetSystemSubnetName -VirtualNetwork $PSvnet).ServiceEndpoints

  Write-Progress 'Checking Service Endpoints' -PercentComplete 33

  if ($ServiceEndpoints.Service -eq 'Microsoft.KeyVault') {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Azure Key Vault Service Endpoint'
      Result   = 'OK'
      Details  = "The service endpoint for KeyVault is attached to the System Subnet '$vnetSystemSubnetName'"
    };
  } else {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Azure KeyVault Service Endpoint'
      Result   = 'FAILED'
      Details  = "The service endpoint for KeyVault is NOT attached to the System Subnet '$vnetSystemSubnetName'"
    };
  }

  Write-Progress 'Checking Service Endpoints' -PercentComplete 65

  if ($ServiceEndpoints.Service -eq 'Microsoft.Storage') {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Azure Storage Service Endpoint'
      Result   = 'OK'
      Details  = "The service endpoint for Storage is attached to the System Subnet '$vnetSystemSubnetName'"
    };
  } else {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Azure Storage Service Endpoint'
      Result   = 'FAILED'
      Details  = "The service endpoint for Storage is NOT attached to the System Subnet '$vnetSystemSubnetName'"
    };
  }

  Write-Progress 'Checking Service Endpoints' -PercentComplete 100

  ####################
  ## Azure IAM Roles ##
  ####################
  Write-Progress 'Checking IAM Role' -PercentComplete 0
  Write-Stage 'Checking IAM Role'
  $currentContext = Get-AzContext
  if ($currentContext.Account.Type -eq 'ManagedService') {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Azure IAM Role'
      Result   = 'SKIPPED'
      Details  = 'Unable to check role assignment for Managed Service Identity (MSI)'
    };
  } else {
    $currentSignInName = $currentContext.Account.Id
    try {
      $listOfAssignedRoles = Get-AzRoleAssignment -SignInName $currentSignInName -ExpandPrincipalGroups | Where-Object Scope -EQ "/subscriptions/$subscriptionId"
    } catch {
      Write-Host "Error retrieving Azure role assignments: $_"
      exit;
    }
    $collections = $listOfAssignedRoles.RoleDefinitionName
    if ($listOfAssignedRoles) {
      if ($collections -like 'Contributor' -or $collections -like 'Owner' -or $collections -like 'Managed Application Contributor Role') {
        $finalReportOutput += [pscustomobject]@{
          TestName = 'Azure IAM Role'
          Result   = 'OK'
          Details  = 'Signed user has at least one of the required role assigned to the subscription'
        };
      } else {
        $finalReportOutput += [pscustomobject]@{
          TestName = 'Azure IAM Role'
          Result   = 'FAILED'
          Details  = "Signed user DOESN'T have any of the required role (Managed Application Contributor/Contributor/Owner) assigned to the subscription"
        };
      }
    }
  }
  Write-Progress 'Checking IAM Role' -PercentComplete 100

  ####################
  ## Connectivity Test ##
  ####################

  # 1/ Create temporary test resources in System Subnet
  ####################

  $region = (Get-AzVirtualNetwork -Name  $VNETName).Location
  $rgId = "/subscriptions/$subscriptionId/resourceGroups/$rg"
  $lbName = "$tempVMName-LB"
  $nsgName = "$tempVMName-NSG"
  $nicName = "$tempVMName-NIC"
  $osDiskName = "$tempVMName-OSDisk"

  try {
    Write-Progress 'Creating a temporary test loadbalancer in System subnet' -PercentComplete 0
    Write-Stage 'Creating a temporary test loadbalancer in System subnet'

    $backendPool = New-AzLoadBalancerBackendAddressPoolConfig -Name myBackendPool
    $frontendIP = New-AzLoadBalancerFrontendIpConfig -Name myFrontendIP -Subnet $PSSubnet
    $lbRule = New-AzLoadBalancerRuleConfig -Name myLoadBalancerRule -FrontendIpConfiguration $frontendIP -BackendAddressPool $backendPool -Protocol Tcp -FrontendPort 80 -BackendPort 80

    Write-Progress 'Creating a temporary test loadbalancer in System subnet' -PercentComplete 50

    Add-TempResource 'Load Balancer' "$rgId/providers/Microsoft.Network/loadBalancers/$lbName"
    $loadBalancer = New-AzLoadBalancer -ResourceGroupName $rg -Name $lbName -Location $region -FrontendIpConfiguration $frontendIP -LoadBalancingRule $lbRule -BackendAddressPool $backendPool -Sku 'Standard' -Tag $tempResourceTags -Force -Confirm:$false -ErrorAction Stop
    if ($null -eq $loadBalancer) {
      throw "LoadBalancer creation returned null. Check resource group '$rg' and name '$lbName' validity."
    }
    $bepool = $loadBalancer.BackendAddressPools[0]

    Write-Progress 'Creating a temporary test loadbalancer in System subnet' -PercentComplete 100

    Write-Progress 'Creating a temporary test VM in System subnet' -PercentComplete 0

    Write-Stage 'Creating a temporary test VM in System subnet'
    ## Define a credential object to store the username and password for the virtual machine
    $UserName = 'azureuser'
    $Password = ConvertTo-SecureString ( -Join ('ABCDabcd&@#$%1234'.tochararray() | Get-Random -Count 10 | ForEach-Object { [char]$_ })) -AsPlainText -Force
    $psCred = New-Object System.Management.Automation.PSCredential($UserName, $Password)

    Write-Stage "Creating temporary NSG and NIC (run $runId)"

    Add-TempResource 'Network Security Group' "$rgId/providers/Microsoft.Network/networkSecurityGroups/$nsgName"
    # The test VM needs no inbound traffic. An explicit deny rule also keeps the rule list non-empty,
    # because landing zone policies written as securityRules[*] conditions deny an NSG with no rules.
    $denyInboundRule = New-AzNetworkSecurityRuleConfig -Name 'DenyAllInbound' -Priority 4096 -Direction Inbound -Access Deny -Protocol '*' -SourceAddressPrefix '*' -SourcePortRange '*' -DestinationAddressPrefix '*' -DestinationPortRange '*'
    $NetworkSG = New-AzNetworkSecurityGroup -ResourceGroupName $rg -Location $region -Name $nsgName -SecurityRules $denyInboundRule -Tag $tempResourceTags -Force -ErrorAction Stop

    Add-TempResource 'Network Interface' "$rgId/providers/Microsoft.Network/networkInterfaces/$nicName"
    $NIC = New-AzNetworkInterface -Name $nicName -ResourceGroupName $rg -Location $region -Subnet $PSSubnet -LoadBalancerBackendAddressPool $bepool -NetworkSecurityGroup $NetworkSG -Tag $tempResourceTags -Force -ErrorAction Stop

    Write-Progress 'Creating a temporary test VM in System subnet' -PercentComplete 20

    ## Set the VM Size and Type
    $VirtualMachine = New-AzVMConfig -VMName $tempVMName -VMSize $tempVmSize -Tags $tempResourceTags
    $VirtualMachine = Set-AzVMOperatingSystem -VM $VirtualMachine -Linux -ComputerName $tempVMName -Credential $psCred
    $VirtualMachine = Add-AzVMNetworkInterface -VM $VirtualMachine -Id $NIC.Id -DeleteOption 'Delete'
    $VirtualMachine = Set-AzVMOSDisk -VM $VirtualMachine -Name $osDiskName -CreateOption FromImage -Linux -DeleteOption 'Delete'
    $VirtualMachine = Set-AzVMBootDiagnostic -VM $VirtualMachine -Disable

    ## Set the VM Source Image
    if ($tempVmOS -eq 'Ubuntu') {
      #get-azvmimage -Location 'EastUS' -PublisherName 'Canonical' -Offer 'ubuntu-24_04-lts' -Skus server
      $VirtualMachine = Set-AzVMSourceImage -VM $VirtualMachine -PublisherName 'Canonical' -Offer 'ubuntu-24_04-lts' -Skus 'server' -Version 'latest'
    } elseif ($tempVmOS -eq 'Suse') {
      #get-azvmimage -Location 'EastUS' -PublisherName 'suse' -Offer 'sles-15-sp5-basic' -Skus 'gen2' -Version latest
      $VirtualMachine = Set-AzVMSourceImage -VM $VirtualMachine -PublisherName 'suse' -Offer 'sles-15-sp5' -Skus 'gen2' -Version 'latest'
    } elseif ($tempVmOS -eq 'Redhat') {
      #get-azvmimage -Location 'EastUS' -PublisherName 'redHat' -Offer 'RHEL' -Skus '87-gen2' -Version latest
      $VirtualMachine = Set-AzVMSourceImage -VM $VirtualMachine -PublisherName 'redhat' -Offer 'RHEL' -Skus '9-lvm-gen2' -Version 'latest'
    }

    Write-Progress 'Creating a temporary test VM in System subnet' -PercentComplete 40
    Update-AzConfig -DisplayBreakingChangeWarning $false -AppliesTo Az.Compute | Out-Null #Temp to Not Break Deployment
    Write-Progress 'Creating a temporary test VM in System subnet' -PercentComplete 50

    # A failed deployment can still leave the VM and its OS disk behind, so record both first
    Write-Stage "Deploying temporary VM '$tempVMName' ($tempVmOS, $tempVmSize)"
    Add-TempResource 'Virtual Machine' "$rgId/providers/Microsoft.Compute/virtualMachines/$tempVMName"
    Add-TempResource 'OS Disk' "$rgId/providers/Microsoft.Compute/disks/$osDiskName"
    try {
      New-AzVM -ResourceGroupName $rg -Location $region -VM $VirtualMachine -WarningAction Stop -ErrorAction Stop | Out-Null
    } finally {
      Update-AzConfig -DisplayBreakingChangeWarning $true -AppliesTo Az.Compute | Out-Null #Temp to Reset Warning
    }

    Write-Progress 'Creating a temporary test VM in System subnet' -PercentComplete 60
    Write-Stage 'Installing the Network Watcher agent on the temporary VM'
    Set-AzVMExtension -ResourceGroupName $rg -Location $region -VMName $tempVMName -Name 'NetworkWatcherAgentLinux' -ExtensionType 'NetworkWatcherAgentLinux' -Publisher 'Microsoft.Azure.NetworkWatcher' -TypeHandlerVersion '1.4' -ErrorAction Stop | Out-Null

    # 2/ Wait for the VM to be running
    ####################
    Write-Stage "Waiting for the VM to start (timeout $tempVmStartTimeoutMinutes min)"
    $vmStartDeadline = (Get-Date).AddMinutes($tempVmStartTimeoutMinutes)
    while ($true) {
      $vmStatuses = (Get-AzVM -Name $tempVMName -ResourceGroupName $rg -Status -ErrorAction Stop).Statuses
      $powerState = ($vmStatuses | Where-Object Code -Like 'PowerState/*').DisplayStatus
      $provisioningState = ($vmStatuses | Where-Object Code -Like 'ProvisioningState/*').Code

      if ($provisioningState -like 'ProvisioningState/failed*') {
        throw "Temporary VM '$tempVMName' failed to provision ($provisioningState)"
      }
      if ($powerState -eq 'VM running') {
        break
      }
      if ((Get-Date) -gt $vmStartDeadline) {
        throw "Timed out after $tempVmStartTimeoutMinutes minutes waiting for temporary VM '$tempVMName' to start (current state: '$powerState')"
      }

      Write-Progress 'Creating a temporary test VM in System subnet' -Status "waiting for VM to start ($powerState)" -PercentComplete 75
      Start-Sleep -Seconds 10
    }
  } catch {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'Temporary test VM'
      Result   = 'FAILED'
      Details  = "Could not create the temporary test resources in subnet '$vnetSystemSubnetName', connectivity tests were not run: $(Get-ShortError $_)"
    };
    Write-Host -ForegroundColor Red "Failed to create the temporary test resources: $(Get-ShortError $_)"
    exit 1
  }

  Write-Progress 'Creating a temporary test VM in System subnet' -PercentComplete 100

  # 3/ TCP 443 reachability through Network Watcher
  ####################
  Write-Progress 'Testing TCP connectivity (approx. 5 mins)' -Status 'starting...' -PercentComplete 0
  Write-Stage 'Testing TCP connectivity (approx. 5 mins)'

  $VM1 = Get-AzVM -ResourceGroupName $rg -Name $tempVMName
  $networkWatcher = Get-AzNetworkWatcher | Where-Object -Property Location -EQ -Value $VM1.Location

  $i = 0;
  foreach ($endpoint in $endpointsToTest) {
    Write-Progress 'Testing TCP connectivity (approx. 5 mins)' -CurrentOperation $endpoint -PercentComplete (($i + 1) * 100 / $endpointsToTest.Count)
    Write-Stage "  TCP 443 -> $endpoint"

    try {
      $TestConnectionStatus = (Test-AzNetworkWatcherConnectivity -NetworkWatcher $networkWatcher -SourceId $VM1.id -DestinationAddress $endpoint -DestinationPort 443 -ErrorAction Stop).ConnectionStatus
      $tcpError = $null
    } catch {
      $TestConnectionStatus = 'Error'
      $tcpError = Get-ShortError $_
    }

    if ($TestConnectionStatus -eq 'Reachable') {
      $finalReportOutput += [pscustomobject]@{
        TestName = "$endpoint TCP 443"
        Result   = 'OK'
        Details  = "TCP connection on port 443 to $endpoint was established (Network Watcher)"
      };
    } else {
      $finalReportOutput += [pscustomobject]@{
        TestName = "$endpoint TCP 443"
        Result   = 'FAILED'
        Details  = if ($tcpError) { "Network Watcher test to $endpoint on port 443 could not run: $tcpError" } else { "TCP connection on port 443 to $endpoint was NOT established (status: $TestConnectionStatus)" }
      };
    }

    $i++;
  }

  Write-Progress 'Testing TCP connectivity (approx. 5 mins)' -PercentComplete 100

  # 4/ HTTPS and NTP checks run inside the VM
  ####################
  # Network Watcher only proves TCP reachability. curl inside the VM confirms DNS, TLS with
  # certificate validation and an HTTP response. Any HTTP status (401/403/404 included) means the
  # HTTPS path works. NTP is UDP 123, which Network Watcher cannot test, so a single SNTP query is sent.
  Write-Progress 'Testing HTTPS and NTP from the temporary VM (approx. 2 mins)' -PercentComplete 0
  Write-Stage 'Testing HTTPS and NTP from the temporary VM (approx. 2 mins)'

  $inVmScript = @'
#!/bin/bash
for ep in __HTTPS_ENDPOINTS__; do
  if ! command -v curl >/dev/null 2>&1; then
    echo "HTTPS|$ep|127|000|curl is not installed"
    continue
  fi
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 10 --max-time 30 "https://$ep/" 2>/tmp/paz_curl_err)
  rc=$?
  err=$(tr '\n|' '  ' </tmp/paz_curl_err)
  echo "HTTPS|$ep|$rc|$code|$err"
done
rm -f /tmp/paz_curl_err

PY=$(command -v python3 || ls /usr/libexec/platform-python 2>/dev/null)
if [ -z "$PY" ]; then
  for ep in __NTP_ENDPOINTS__; do echo "NTP|$ep|SKIP|python3 is not available on the test VM"; done
  exit 0
fi
"$PY" - __NTP_ENDPOINTS__ <<'PYEOF'
import socket, struct, sys, time
for host in sys.argv[1:]:
    try:
        addr = socket.getaddrinfo(host, 123, socket.AF_INET, socket.SOCK_DGRAM)[0][4]
    except Exception as e:
        print("NTP|%s|DNS|%s" % (host, e))
        continue
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(5)
    err = "timeout"
    ok = False
    for attempt in range(3):
        try:
            s.sendto(b"\x1b" + 47 * b"\0", addr)
            data, _ = s.recvfrom(512)
            if len(data) >= 48:
                secs = struct.unpack("!I", data[40:44])[0] - 2208988800
                print("NTP|%s|OK|reply from %s, offset %.1fs" % (host, addr[0], secs - time.time()))
                ok = True
                break
        except Exception as e:
            err = str(e)
    if not ok:
        print("NTP|%s|FAIL|no reply from %s on UDP 123 (%s)" % (host, addr[0], err))
    s.close()
PYEOF
'@
  $inVmScript = $inVmScript.Replace('__HTTPS_ENDPOINTS__', ($endpointsToTest -join ' ')).Replace('__NTP_ENDPOINTS__', ($ntpEndpointsToTest -join ' ')) -replace "`r", ''

  $curlErrors = @{
    5  = 'proxy could not be resolved'
    6  = 'DNS resolution failed'
    7  = 'TCP connection failed'
    28 = 'timed out'
    35 = 'TLS handshake failed'
    51 = 'TLS certificate validation failed'
    58 = 'TLS client certificate problem'
    60 = 'TLS certificate validation failed'
    77 = 'CA certificate bundle problem on the test VM'
    83 = 'TLS certificate validation failed'
    127 = 'curl is not installed on the test VM'
  }

  $inVmScriptPath = Join-Path ([System.IO.Path]::GetTempPath()) "paz-checklist-$runId.sh"
  try {
    Set-Content -Path $inVmScriptPath -Value $inVmScript -NoNewline -ErrorAction Stop
    Write-Progress 'Testing HTTPS and NTP from the temporary VM (approx. 2 mins)' -PercentComplete 20
    $runCommandResult = Invoke-AzVMRunCommand -ResourceGroupName $rg -VMName $tempVMName -CommandId 'RunShellScript' -ScriptPath $inVmScriptPath -ErrorAction Stop
    $resultLines = ($runCommandResult.Value | ForEach-Object Message) -split "`n" | Where-Object { $_ -match '^(HTTPS|NTP)\|' }

    foreach ($endpoint in $endpointsToTest) {
      $line = $resultLines | Where-Object { $_ -like "HTTPS|$endpoint|*" } | Select-Object -First 1
      if (-not $line) {
        $finalReportOutput += [pscustomobject]@{
          TestName = "$endpoint HTTPS"
          Result   = 'FAILED'
          Details  = "No HTTPS result was returned from the test VM for $endpoint"
        };
        continue
      }
      $parts = $line.TrimEnd() -split '\|', 5
      $curlExit = [int]$parts[2]
      $httpCode = $parts[3]
      $curlMessage = $parts[4]
      if ($curlExit -eq 0) {
        $finalReportOutput += [pscustomobject]@{
          TestName = "$endpoint HTTPS"
          Result   = 'OK'
          Details  = "HTTPS to $endpoint works: DNS, TLS with a valid certificate, HTTP $httpCode response"
        };
      } elseif ($curlExit -in 35, 56 -and $curlMessage -match 'certificate required|reason\(1116\)|alert number 116') {
        # Pure cloud-support endpoints use mutual TLS. The server certificate was validated and the
        # server then asked for a client certificate, which the array presents and the test VM does not.
        $finalReportOutput += [pscustomobject]@{
          TestName = "$endpoint HTTPS"
          Result   = 'OK'
          Details  = "HTTPS to $endpoint works: DNS, TLS with a valid certificate, endpoint requires a client certificate (expected, the array presents one)"
        };
      } else {
        $reason = if ($curlErrors.ContainsKey($curlExit)) { $curlErrors[$curlExit] } else { "curl error $curlExit" }
        $finalReportOutput += [pscustomobject]@{
          TestName = "$endpoint HTTPS"
          Result   = 'FAILED'
          Details  = "HTTPS to $endpoint did NOT work: $reason. $($parts[4].Trim())"
        };
      }
    }

    foreach ($endpoint in $ntpEndpointsToTest) {
      $line = $resultLines | Where-Object { $_ -like "NTP|$endpoint|*" } | Select-Object -First 1
      $parts = if ($line) { $line.TrimEnd() -split '\|', 4 } else { @('NTP', $endpoint, 'FAIL', 'no result was returned from the test VM') }
      $finalReportOutput += [pscustomobject]@{
        TestName = "$endpoint NTP (UDP 123)"
        Result   = switch ($parts[2]) { 'OK' { 'OK' } 'SKIP' { 'SKIPPED' } default { 'FAILED' } }
        Details  = switch ($parts[2]) {
          'OK' { "NTP to $endpoint works: $($parts[3])" }
          'SKIP' { "NTP to $endpoint was not tested: $($parts[3])" }
          'DNS' { "NTP to $endpoint did NOT work: DNS resolution failed ($($parts[3]))" }
          default { "NTP to $endpoint did NOT work: $($parts[3])" }
        }
      };
    }
  } catch {
    $finalReportOutput += [pscustomobject]@{
      TestName = 'HTTPS and NTP tests'
      Result   = 'FAILED'
      Details  = "Could not run the HTTPS and NTP tests on the temporary VM: $(Get-ShortError $_)"
    };
  } finally {
    Remove-Item -Path $inVmScriptPath -Force -ErrorAction SilentlyContinue
  }

  Write-Progress 'Testing HTTPS and NTP from the temporary VM (approx. 2 mins)' -PercentComplete 100

  # A completed HTTPS session from the VM proves TCP 443 works. Network Watcher connectivity checks
  # can fail transiently, so a failed TCP row for an endpoint whose HTTPS check passed is a warning.
  foreach ($endpoint in $endpointsToTest) {
    $httpsRow = $finalReportOutput | Where-Object { $_.TestName -eq "$endpoint HTTPS" -and $_.Result -eq 'OK' }
    $tcpRow = $finalReportOutput | Where-Object { $_.TestName -eq "$endpoint TCP 443" -and $_.Result -eq 'FAILED' }
    if ($httpsRow -and $tcpRow) {
      $tcpRow.Result = 'WARNING'
      $tcpRow.Details = "$($tcpRow.Details). HTTPS from the test VM to $endpoint succeeded, so TCP 443 works; the Network Watcher result is likely transient"
    }
  }
}

finally {
    # Remove every temporary resource this run recorded, whether the run finished, failed or was
    # interrupted. VM first, then what depends on it. One failure does not stop the others.
    if ($tempResources.Count -gt 0) {
        $cleanupOrder = 'Virtual Machine', 'OS Disk', 'Network Interface', 'Network Security Group', 'Load Balancer'
        $cleanupFailures = @()
        $step = 0
        foreach ($type in $cleanupOrder) {
            $step++
            Write-Stage "Cleanup: removing $type"
            Write-Progress 'Removing temporary test resources' -CurrentOperation $type -PercentComplete ($step * 100 / $cleanupOrder.Count)
            foreach ($resource in ($tempResources | Where-Object Type -EQ $type)) {
                $lastError = $null
                for ($attempt = 1; $attempt -le 3; $attempt++) {
                    try {
                        Remove-AzResource -ResourceId $resource.Id -Force -ErrorAction Stop | Out-Null
                        $lastError = $null
                        break
                    } catch {
                        if ($_.Exception.Message -match 'NotFound|could not be found|was not found') {
                            # Never created, or already removed with the VM
                            $lastError = $null
                            break
                        }
                        $lastError = Get-ShortError $_
                        if ($attempt -lt 3) { Start-Sleep -Seconds 30 }
                    }
                }
                if ($lastError) {
                    $cleanupFailures += [pscustomobject]@{ Type = $resource.Type; Id = $resource.Id; Error = $lastError }
                }
            }
        }
        Write-Progress 'Removing temporary test resources' -Completed

        if ($cleanupFailures.Count -eq 0) {
            $finalReportOutput += [pscustomobject]@{
                TestName = 'Temporary resource cleanup'
                Result   = 'OK'
                Details  = "All temporary test resources were removed (tag paz-checklist-run=$runId)"
            };
        } else {
            foreach ($failure in $cleanupFailures) {
                $finalReportOutput += [pscustomobject]@{
                    TestName = 'Temporary resource cleanup'
                    Result   = 'FAILED'
                    Details  = "Could not remove $($failure.Type) $($failure.Id), remove it manually: $($failure.Error)"
                };
            }
        }
    }

    Write-Output ""
    Write-Output "-----------------------------------------------------"
    Write-Output "                   Final Report                      "
    write-Output "-----------------------------------------------------"

    Write-Output $finalReportOutput | Format-Table @{
        Label      = 'TestName'
        Expression =
        {
            switch ($_.TestName) {
                { $_ } { $color = "$($PSStyle.Foreground.FromRGB(255,255,49))" }
            }
            "$color$($_.TestName)$($PSStyle.Reset)"
        }
    },
    @{
        Label      = 'Result'
        Expression =
        {
            switch ($_.Result) {
                { $_ -eq "OK" } { $color = "$($PSStyle.Foreground.Green)" }
                { $_ -in "WARNING", "SKIPPED" } { $color = "$($PSStyle.Foreground.Yellow)" }
                { $_ -notin "OK", "WARNING", "SKIPPED" } { $color = "$($PSStyle.Foreground.Red)$($PSStyle.Blink)" }
            }
            "$color$($_.Result)$($PSStyle.Reset)"
        }

    },
    @{
        Label      = 'Details'
        Expression =
        {
            "$color$($_.Details)$($PSStyle.Reset)"
        }

    } -Wrap
}
