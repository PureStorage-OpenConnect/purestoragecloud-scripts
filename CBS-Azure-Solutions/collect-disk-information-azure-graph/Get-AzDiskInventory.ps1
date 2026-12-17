<#
    Get-AzDiskInventory.ps1 -
    Version:        1.1.0
    Author:         David Stamen @ Everpure
.SYNOPSIS
    Managed disk inventory from Azure Resource Graph. With -IncludeMetrics, observed performance,
    latency and transaction estimates from Azure Monitor are added to every row.
.DESCRIPTION
    Runs the same Resource Graph query as the portal (QueryDataDisks, or QueryAllDisks with
    -IncludeOsDisks), so every column matches the CSV you would export from Resource Graph Explorer.
    By default that is all it does. With -IncludeMetrics it also adds Azure Monitor metrics for each
    attached disk over the last -Days days:
    - observed IOPS and MB/s (average and peak interval average)
    - read, write and overall latency in milliseconds (VM metric, per LUN)
    - billable transaction estimate for Standard HDD and Standard SSD disks
    Resource Graph has no metrics, which is why these come from Azure Monitor.
.PARAMETER SubscriptionId
    One or more subscription IDs to query. Defaults to every subscription you can read in the tenant.
.PARAMETER Days
    With -IncludeMetrics, how many days of metrics to collect. 1 to 93 (Azure Monitor platform metric retention). Default 7.
.PARAMETER Interval
    Metric granularity used for averages and peaks. PT5M, PT15M, PT30M or PT1H. Default PT1H.
.PARAMETER IncludeOsDisks
    Use QueryAllDisks (OS and data disks) instead of QueryDataDisks.
.PARAMETER IncludeOrphanedSnapshots
    Also run QueryOrphanedSnapshots and write snapshots whose source disk no longer exists to a
    second CSV next to -OutputPath (<name>-orphaned-snapshots.csv).
.PARAMETER IncludeMetrics
    Add Azure Monitor columns: IOPS, MB/s, IO size, latency and Standard disk transaction estimates.
    Off by default, so a plain run gives the same columns as the portal CSV.
.PARAMETER ThrottleLimit
    Parallel Azure Monitor calls. Default 8.
.PARAMETER OutputPath
    CSV file to write. Defaults to ./disk-inventory-<yyyyMMdd-HHmm>.csv
.PARAMETER QueryPath
    Folder holding QueryDataDisks, QueryAllDisks and QueryOrphanedSnapshots. Defaults to this script's folder, then GitHub.
.EXAMPLE
    ./Get-AzDiskInventory.ps1
.EXAMPLE
    ./Get-AzDiskInventory.ps1 -IncludeMetrics
.EXAMPLE
    ./Get-AzDiskInventory.ps1 -SubscriptionId 00000000-0000-0000-0000-000000000000 -IncludeMetrics -Days 30 -Interval PT15M
#>
<#
.DISCLAIMER
The sample script and documentation are provided AS IS and are not supported by the author or the author's employer, unless otherwise agreed in writing. You bear all risk relating to the use or performance of the sample script and documentation.
The author and the author's employer disclaim all express or implied warranties (including, without limitation, any warranties of merchantability, title, infringement or fitness for a particular purpose). In no event shall the author, the author's employer or anyone else involved in the creation, production, or delivery of the scripts be liable for any damages whatsoever arising out of the use or performance of the sample script and documentation (including, without limitation, damages for loss of business profits, business interruption, loss of business information, or other pecuniary loss), even if such person has been advised of the possibility of such damages.
#>
#Requires -Version 7.0
#Requires -Modules Az.Accounts, Az.ResourceGraph
[CmdletBinding()]
param (
  [string[]]$SubscriptionId,

  [ValidateRange(1, 93)]
  [int]$Days = 7,

  [ValidateSet('PT5M', 'PT15M', 'PT30M', 'PT1H')]
  [string]$Interval = 'PT1H',

  [switch]$IncludeOsDisks,

  [switch]$IncludeOrphanedSnapshots,

  [switch]$IncludeMetrics,

  [ValidateRange(1, 32)]
  [int]$ThrottleLimit = 8,

  [string]$OutputPath = (Join-Path (Get-Location) ("disk-inventory-{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmm'))),

  [string]$QueryPath = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'
$ScriptVersion = '1.1.0'

function Write-Stage {
  param([string]$Message)
  Write-Host "[$(Get-Date -Format HH:mm:ss)] $Message"
}

function Get-QueryText {
  param([string]$Name)
  $local = if ($QueryPath) { Join-Path $QueryPath $Name } else { $null }
  if ($local -and (Test-Path $local)) {
    return Get-Content -Path $local -Raw
  }
  # Run on its own (e.g. downloaded into Cloud Shell): use the published query so the columns still match
  $url = "https://raw.githubusercontent.com/PureStorage-OpenConnect/purestoragecloud-scripts/main/CBS-Azure-Solutions/collect-disk-information-azure-graph/$Name"
  Write-Stage "Query file '$Name' not found next to the script, downloading it from GitHub"
  return (Invoke-WebRequest -Uri $url -UseBasicParsing).Content
}

function Invoke-GraphQuery {
  param([string]$Query, [string]$OrderBy)
  # Paging through Resource Graph needs a stable sort. Without one, this join-heavy query returned
  # duplicate rows and skipped others across pages (865 rows, 732 unique, in testing).
  $Query = $Query.TrimEnd() + "`n| order by $OrderBy asc"
  $rows = [System.Collections.Generic.List[object]]::new()
  $skipToken = $null
  do {
    $params = @{ Query = $Query; First = 1000 }
    if ($SubscriptionId) { $params.Subscription = $SubscriptionId } else { $params.UseTenantScope = $true }
    if ($skipToken) { $params.SkipToken = $skipToken }
    $page = Search-AzGraph @params
    foreach ($row in $page.Data) { $rows.Add($row) }
    $skipToken = $page.SkipToken
    if ($skipToken) { Write-Stage "  $($rows.Count) rows so far..." }
  } while ($skipToken)
  return $rows
}

function Get-ArmToken {
  $t = Get-AzAccessToken -ResourceUrl $script:armUrl -WarningAction SilentlyContinue
  if ($t.Token -is [securestring]) { return ($t.Token | ConvertFrom-SecureString -AsPlainText) }
  return $t.Token
}

Write-Host @"
------------------------------------------------------------
    Everpure Cloud - Azure Disk Inventory v$ScriptVersion
------------------------------------------------------------
"@

$context = Get-AzContext
if (-not $context) {
  throw 'Not signed in to Azure. Run Connect-AzAccount first.'
}
$script:armUrl = $context.Environment.ResourceManagerUrl.TrimEnd('/')

# 1/ Inventory from Resource Graph, same query as the portal
####################
$queryName = if ($IncludeOsDisks) { 'QueryAllDisks' } else { 'QueryDataDisks' }
Write-Stage "Running Resource Graph query $queryName ($(if ($SubscriptionId) { "$($SubscriptionId.Count) subscription(s)" } else { 'all readable subscriptions' }))"
$disks = Invoke-GraphQuery -Query (Get-QueryText $queryName) -OrderBy resourceId
Write-Stage "Found $($disks.Count) disks"

if ($disks.Count -eq 0) {
  Write-Warning 'No disks returned. Check the subscription scope and that you have Reader access.'
  return
}

$metricColumns = 'metricsStatus', 'metricsDays', 'metricsInterval',
'avgIOPS', 'peakIOPS', 'avgMBps', 'peakMBps', 'avgIOSizeKiB',
'avgReadLatencyMs', 'avgWriteLatencyMs', 'avgLatencyMs', 'peakLatencyMs',
'totalIOs', 'estBillableTransactions', 'estTransactionUnits10k'

if (-not $IncludeMetrics) {
  Write-Stage 'Resource Graph columns only. Add -IncludeMetrics for IOPS, latency and transaction estimates'
  $results = $disks
} else {
  # 2/ VM and LUN for every attached data disk. Latency is a VM metric split by LUN,
  # and the main query is already at the Resource Graph join limit, so this is a separate query.
  ####################
  Write-Stage 'Mapping data disks to VM and LUN for latency metrics'
  $lunQuery = @'
resources
| where type =~ 'microsoft.compute/virtualmachines'
| mv-expand dd = properties.storageProfile.dataDisks
| where isnotempty(dd.managedDisk.id)
| project diskId = tolower(tostring(dd.managedDisk.id)), vmId = tolower(id), lun = tostring(dd.lun)
'@
  # A shared disk (maxShares > 1) has one row per VM. Keep them all and prefer the VM in managedBy.
  $lunMap = @{}
  foreach ($row in (Invoke-GraphQuery -Query $lunQuery -OrderBy diskId)) {
    if (-not $lunMap.ContainsKey($row.diskId)) { $lunMap[$row.diskId] = [System.Collections.Generic.List[object]]::new() }
    $lunMap[$row.diskId].Add($row)
  }

  # 3/ Build one work item per disk
  ####################
  $end = (Get-Date).ToUniversalTime()
  $start = $end.AddDays(-$Days)
  $timespan = '{0:yyyy-MM-ddTHH:mm:ssZ}/{1:yyyy-MM-ddTHH:mm:ssZ}' -f $start, $end
  $intervalSeconds = [System.Xml.XmlConvert]::ToTimeSpan($Interval).TotalSeconds

  $work = foreach ($disk in $disks) {
    $diskId = [string]$disk.resourceId
    $managedBy = [string]$disk.managedBy
    # diskRole comes from the VM's storage profile. osType alone is wrong for data disks made from an OS disk.
    $isOs = if ($disk.PSObject.Properties.Name -contains 'diskRole') { $disk.diskRole -eq 'os' } else { -not [string]::IsNullOrEmpty([string]$disk.osDisk) }
    $latency = $null
    $note = $null
    if ($managedBy) {
      if ($isOs) {
        $latency = @{ ResourceId = $managedBy; Metrics = 'OS Disk Read Latency,OS Disk Write Latency,OS Disk Latency'; Filter = $null }
      } elseif ($lunMap.ContainsKey($diskId)) {
        $m = $lunMap[$diskId] | Where-Object vmId -eq $managedBy.ToLower() | Select-Object -First 1
        if (-not $m) { $m = $lunMap[$diskId][0] }
        $latency = @{ ResourceId = $m.vmId; Metrics = 'Data Disk Read Latency,Data Disk Write Latency,Data Disk Latency'; Filter = "LUN eq '$($m.lun)'" }
      } elseif ($managedBy -match '/virtualMachineScaleSets/') {
        $note = 'latency not collected for scale set instances'
      } else {
        $note = 'latency not collected, VM or LUN not readable'
      }
    }
    [pscustomobject]@{
      DiskId   = $diskId
      Attached = [bool]$managedBy
      Sku      = [string]$disk.diskType
      Latency  = $latency
      Note     = $note
    }
  }

  $attachedCount = @($work | Where-Object Attached).Count
  Write-Stage "Collecting $Days days of Azure Monitor metrics at $Interval for $attachedCount attached disks ($ThrottleLimit in parallel)"

  # 4/ Azure Monitor REST calls in parallel. Plain HTTP with a bearer token, so the
  # parallel runspaces do not depend on Az module state. Tokens are refreshed per batch.
  ####################
  $metricsById = @{}
  $batchSize = 200
  $attached = @($work | Where-Object Attached)
  $done = 0
  for ($b = 0; $b -lt $attached.Count; $b += $batchSize) {
    $batch = $attached[$b..([math]::Min($b + $batchSize, $attached.Count) - 1)]
    $token = Get-ArmToken
    $armUrl = $script:armUrl

    $batchResults = $batch | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
      $item = $_
      $token = $using:token
      $armUrl = $using:armUrl
      $timespan = $using:timespan
      $interval = $using:Interval
      $secs = $using:intervalSeconds

      function Get-Metrics {
        param([string]$ResourceId, [string]$Names, [string]$Filter)
        $q = "metricnames=$([uri]::EscapeDataString($Names))&timespan=$([uri]::EscapeDataString($timespan))&interval=$interval&aggregation=Average,Maximum&api-version=2023-10-01"
        if ($Filter) { $q += "&`$filter=$([uri]::EscapeDataString($Filter))" }
        $uri = "$armUrl$ResourceId/providers/Microsoft.Insights/metrics?$q"
        for ($attempt = 1; $attempt -le 5; $attempt++) {
          try {
            return Invoke-RestMethod -Uri $uri -Headers @{ Authorization = "Bearer $token" } -Method Get
          } catch {
            $status = [int]$_.Exception.Response.StatusCode
            if ($status -eq 429 -or $status -ge 500) {
              $wait = 5 * $attempt
              $retryAfter = $_.Exception.Response.Headers.RetryAfter.Delta
              if ($retryAfter) { $wait = [math]::Ceiling($retryAfter.TotalSeconds) }
              Start-Sleep -Seconds $wait
              continue
            }
            throw
          }
        }
        throw "Azure Monitor kept throttling requests for $ResourceId"
      }

      function Get-Series {
        param($Response, [string]$Name)
        $metric = $Response.value | Where-Object { $_.name.value -eq $Name } | Select-Object -First 1
        if (-not $metric -or -not $metric.timeseries) { return @() }
        return @($metric.timeseries[0].data)
      }

      $out = [ordered]@{ DiskId = $item.DiskId; Status = 'ok'; Note = $item.Note }
      try {
        $perf = Get-Metrics -ResourceId $item.DiskId -Names 'Composite Disk Read Operations/sec,Composite Disk Write Operations/sec,Composite Disk Read Bytes/sec,Composite Disk Write Bytes/sec'
        $rOps = Get-Series $perf 'Composite Disk Read Operations/sec'
        $wOps = Get-Series $perf 'Composite Disk Write Operations/sec'
        $rB = Get-Series $perf 'Composite Disk Read Bytes/sec'
        $wB = Get-Series $perf 'Composite Disk Write Bytes/sec'

        # Line the four series up by timestamp; only intervals that reported data count
        $byTime = @{}
        foreach ($pair in @(@($rOps, 'ro'), @($wOps, 'wo'), @($rB, 'rb'), @($wB, 'wb'))) {
          foreach ($p in $pair[0]) {
            if ($null -eq $p.average) { continue }
            if (-not $byTime.ContainsKey($p.timeStamp)) { $byTime[$p.timeStamp] = @{ ro = 0.0; wo = 0.0; rb = 0.0; wb = 0.0 } }
            $byTime[$p.timeStamp][$pair[1]] = [double]$p.average
          }
        }

        if ($byTime.Count -eq 0) {
          $out.Status = 'no-metric-data'
        } else {
          $iops = @(); $mbps = @(); $totalIOs = 0.0; $totalBytes = 0.0; $txn = 0.0
          foreach ($v in $byTime.Values) {
            $ops = $v.ro + $v.wo
            $bytes = $v.rb + $v.wb
            $iops += $ops
            $mbps += $bytes / 1MB
            $intervalIOs = $ops * $secs
            $intervalBytes = $bytes * $secs
            $totalIOs += $intervalIOs
            $totalBytes += $intervalBytes
            # Standard HDD/SSD bill each IO up to 256 KiB as one transaction; larger IOs count as several.
            # Metrics only give the average IO size, so scale by avg/256 KiB (minimum 1). Rounding the
            # average up overcounts: 1 MiB writes report about 1026 KiB, which would round up to 5, not 4.
            $avgIO = if ($intervalIOs -gt 0) { $intervalBytes / $intervalIOs } else { 0 }
            $txn += $intervalIOs * [math]::Max(1, $avgIO / 256KB)
          }
          $out.avgIOPS = [math]::Round(($iops | Measure-Object -Average).Average, 1)
          $out.peakIOPS = [math]::Round(($iops | Measure-Object -Maximum).Maximum, 1)
          $out.avgMBps = [math]::Round(($mbps | Measure-Object -Average).Average, 2)
          $out.peakMBps = [math]::Round(($mbps | Measure-Object -Maximum).Maximum, 2)
          $out.avgIOSizeKiB = if ($totalIOs -gt 0) { [math]::Round($totalBytes / $totalIOs / 1KB, 1) } else { $null }
          $out.totalIOs = [math]::Round($totalIOs)
          if ($item.Sku -match '^Standard(SSD)?_') {
            $out.estBillableTransactions = [math]::Round($txn)
            $out.estTransactionUnits10k = [math]::Round($txn / 10000, 2)
          }
        }

        if ($item.Latency) {
          $lat = Get-Metrics -ResourceId $item.Latency.ResourceId -Names $item.Latency.Metrics -Filter $item.Latency.Filter
          $names = $item.Latency.Metrics -split ','
          $avg = {
            param($series)
            $vals = @($series | Where-Object { $null -ne $_.average } | ForEach-Object { [double]$_.average })
            if ($vals.Count) { [math]::Round(($vals | Measure-Object -Average).Average, 2) } else { $null }
          }
          $out.avgReadLatencyMs = & $avg (Get-Series $lat $names[0])
          $out.avgWriteLatencyMs = & $avg (Get-Series $lat $names[1])
          $all = Get-Series $lat $names[2]
          $out.avgLatencyMs = & $avg $all
          $maxVals = @($all | Where-Object { $null -ne $_.maximum } | ForEach-Object { [double]$_.maximum })
          $out.peakLatencyMs = if ($maxVals.Count) { [math]::Round(($maxVals | Measure-Object -Maximum).Maximum, 2) } else { $null }
        }
      } catch {
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) {
          # Resource Graph listed it, but the disk or its VM was deleted before metrics were read
          $out.Status = 'not-found (deleted during run)'
        } else {
          $msg = (($_.Exception.Message -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
          if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) + '...' }
          $out.Status = "error: $msg"
        }
      }
      [pscustomobject]$out
    }

    foreach ($r in $batchResults) { $metricsById[$r.DiskId] = $r }
    $done += $batch.Count
    Write-Stage "  metrics collected for $done of $($attached.Count) attached disks"
  }

  # 5/ Merge: portal columns first, metric columns appended
  ####################
  $results = foreach ($disk in $disks) {
    $row = [ordered]@{}
    foreach ($p in $disk.PSObject.Properties) { $row[$p.Name] = $p.Value }
    $m = $metricsById[[string]$disk.resourceId]
    foreach ($c in $metricColumns) { $row[$c] = $null }
    $row.metricsDays = $Days
    $row.metricsInterval = $Interval
    if (-not $disk.managedBy) {
      $row.metricsStatus = 'unattached-disk'
    } elseif ($m) {
      $row.metricsStatus = if ($m.Note -and $m.Status -eq 'ok') {
        "ok ($($m.Note))"
      } elseif ($m.Status -eq 'no-metric-data' -and $disk.diskState -eq 'Reserved') {
        # Reserved = attached to a deallocated VM, so there was no IO to measure
        'no-metric-data (VM deallocated)'
      } else {
        $m.Status
      }
      foreach ($c in $metricColumns) {
        if ($c -in 'metricsStatus', 'metricsDays', 'metricsInterval') { continue }
        if ($m.PSObject.Properties.Name -contains $c) { $row[$c] = $m.$c }
      }
    }
    [pscustomobject]$row
  }
}

# 6/ Export and summary
####################
$results | Export-Csv -Path $OutputPath -Encoding utf8
Write-Stage "Wrote $(@($results).Count) rows to $OutputPath"

$summary = $results | Group-Object diskType | Sort-Object Name | ForEach-Object {
  [pscustomobject]@{
    DiskType = $_.Name
    Disks    = $_.Count
    TotalGB  = [int64]($_.Group | ForEach-Object { [double]$_.diskSize } | Measure-Object -Sum).Sum
  }
}
$summary | Format-Table -AutoSize

if ($IncludeOrphanedSnapshots) {
  Write-Stage 'Running Resource Graph query QueryOrphanedSnapshots'
  $orphans = Invoke-GraphQuery -Query (Get-QueryText 'QueryOrphanedSnapshots') -OrderBy resourceId
  $orphanPath = [System.IO.Path]::ChangeExtension($OutputPath, $null).TrimEnd('.') + '-orphaned-snapshots.csv'
  $orphans | Export-Csv -Path $orphanPath -Encoding utf8
  $orphanGB = [int64]($orphans | ForEach-Object { [double]$_.snapshotSizeGB } | Measure-Object -Sum).Sum
  Write-Stage "Wrote $(@($orphans).Count) snapshots whose source disk no longer exists ($orphanGB GB provisioned) to $orphanPath"
}

if ($IncludeMetrics) {
  $statusSummary = $results | Group-Object metricsStatus | Sort-Object Count -Descending |
    ForEach-Object { "$($_.Name)=$($_.Count)" }
  Write-Stage "Metrics status: $($statusSummary -join ', ')"
}
