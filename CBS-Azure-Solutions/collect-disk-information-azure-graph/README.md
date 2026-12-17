# Collect Azure VM disk information with Resource Graph

Azure Resource Graph queries that inventory managed disks across every
subscription you can read. Use the output to size an Everpure Cloud (Cloud Block
Store) deployment: which data disks exist, how big they are, what they cost to
run today, and which VNets they would need to be reachable from.

Run these in [Azure Resource Graph Explorer](https://portal.azure.com/#blade/HubsExtension/ArgQueryBlade)
in the Azure portal, then export to CSV.

![Resource Graph Explorer showing the query and results](screenshot.png)

## Which query to run

| File | Scope | Extra data |
| --- | --- | --- |
| `QueryDataDisks` | Data disks only (`diskRole` is `data`) | Subscription name, full resource ID, snapshot rollup, shared disk VMs |
| `QueryAllDisks` | Every managed disk, OS and data | Same columns as `QueryDataDisks` |
| `QueryOrphanedSnapshots` | Snapshots whose source disk no longer exists | Size, SKU, created date, source name |

`QueryDataDisks` is the one you want for sizing. OS disks stay on Azure managed
disks; only data disks are candidates to move to Everpure Cloud, so filtering
them out up front keeps the capacity totals honest.

`QueryAllDisks` is the same query with the `diskRole == 'data'` filter removed. Every other
clause, join and output column is identical. Reach for it when you need a full
disk inventory rather than a migration candidate list.

## Running it

1. Open Resource Graph Explorer in the Azure portal.
2. Set the scope with the **Subscriptions** picker above the editor. It defaults
   to every subscription your account can read, which is usually what you want.
3. Paste the query and select **Run query**.
4. Select **Download as CSV**.

### Permissions

**Reader** on each subscription in scope covers everything below, including the
PowerShell script with `-IncludeMetrics`. Resource Graph only returns resources
you can read, so missing access shows up as blank columns, not errors.

| Permission | Used for | If missing |
| --- | --- | --- |
| `Microsoft.Compute/disks/read` | The disk rows | No rows |
| `Microsoft.Compute/virtualMachines/read` | `diskRole`, `attachedVms`, `vmOsType`, latency LUN | `diskRole` falls back to `osType`, `attachedVms` and `vmOsType` blank |
| `Microsoft.Compute/virtualMachineScaleSets/read` | `vmOsType` and VNet for scale set disks | Blank, `vmss-no-nic-matched` |
| `Microsoft.Network/networkInterfaces/read` | `vnetName`, `subnetName`, `nicNames` | Blank, `no-nic-matched` |
| `Microsoft.Compute/snapshots/read` | Snapshot columns, `QueryOrphanedSnapshots` | Counts read 0 |
| `Microsoft.Resources/subscriptions/read` | `subscriptionName` | Blank |
| `Microsoft.Insights/metrics/read` on disks and VMs | `-IncludeMetrics` only | `metricsStatus` shows an error |

Reader on only the compute resource groups returns the disks but not the NICs,
which shows up as an empty `vnetName`. See the next section. `Monitoring Reader`
also works, since it grants the same `*/read`. A custom role needs the seven
permissions in the table.

## Reading the output

`diskRole` is `os` or `data`, and it is the column to filter on. It comes from
the VM's storage profile: a disk the VM lists as its `osDisk` is `os`, a disk it
lists under `dataDisks` is `data`. Disks no VM lists (unattached disks and disks
on Uniform scale set instances) fall back to `properties.osType`.

`osDisk` is the disk's own `properties.osType`. Azure sets it on OS disks, but a
disk created from an OS disk or OS snapshot keeps it even when it is attached as
a data disk. Older versions of `QueryDataDisks` filtered on it and left those
disks out (9 attached data disks in one test tenant). It is still in the output
under the same name, so expect `Windows` or `Linux` on a few data disk rows.

`maxShares` and `attachedVms` cover shared disks. A disk with `maxShares` above 1
can be attached to several VMs at once, as in a Windows Server Failover Cluster.
`managedBy`, `VmName` and the VNet columns name only one of those VMs, so
`attachedVms` lists every VM whose storage profile references the disk,
separated by semicolons. Each disk is still one row.

`vmOsType` is the operating system of the **VM the disk is attached to**, which
is the column you want when you need to tell Windows and Linux workloads apart.
A data disk carries no OS type of its own, because `properties.osType` is what
Azure uses to mark a disk as an OS disk in the first place. `vmOsType` is read
from the VM resource, or from the scale set's `virtualMachineProfile` for disks
on scale set instances. It is empty only for unattached disks, which have no VM
to read it from.

`diskState` distinguishes an attached disk from one that is provisioned and
billed but connected to nothing. `Unattached` disks bill at full provisioned
capacity and are worth calling out separately in a sizing conversation.

`snapshotBilledCapacityGB` is **not** a billed amount, despite the name. It is
the provisioned size of the disk's full (non-incremental) snapshots. Azure bills
full snapshots on used size and incremental snapshots on changed data, and
Resource Graph exposes neither, so no query here can report what snapshots
actually bill. The column keeps its name because existing reports depend on it.
Read it as "full snapshot provisioned GB". `incrementalSnapshotCount` tells you
how many snapshots it leaves out. `snapshotProvisionedCapacityGB` counts both
kinds at provisioned size, which is the upper bound.

Snapshot columns only count snapshots of disks that still exist. Snapshots left
behind after their disk was deleted are in `QueryOrphanedSnapshots`, below.

`diskIOPS` and `diskBW` are the values the disk resource reports. Premium SSD v2
and Ultra Disk set these explicitly per disk; other SKUs report the tier default
for their size. They are not observed throughput. Pull that from Azure Monitor if
you need it.

### Orphaned snapshots

`QueryOrphanedSnapshots` lists snapshots whose `creationData.sourceResourceId`
points at a disk or snapshot that no longer exists in the scope you can read.
They keep billing after the source is gone and never show up in the disk queries.
In one test tenant this was 1,197 snapshots and 136 TB provisioned. Columns are
`azureRegion`, `subscriptionName`, `resourceGroup`, `resourceId`, `snapshotName`,
`snapshotSku`, `snapshotSizeGB`, `incremental`, `createdDateTime`, `sourceType`
(`disks` or `snapshots`), `sourceName` and `sourceResourceId`.

A source in a subscription outside your scope also looks deleted. Run it with the
same scope as the disk query, and check `sourceResourceId` before deleting anything.

### When vnetName is empty

`vnetName` comes from the subnet ID on the VM's network interface, reached by
joining `disk.managedBy` to `nic.properties.virtualMachine.id`. Several things
break that join, and the old version of this query returned a blank cell for all
of them. `QueryDataDisks` now reports which one applies in `vnetLookupStatus`:

- **`ok`** - a NIC matched. `vnetName`, `subnetName`, and `nicNames` are
  populated. A VM with more than one NIC produces a semicolon-delimited list of
  subnets. A VM cannot span virtual networks, so `vnetName` is effectively always
  single-valued; a semicolon there indicates a stale or duplicated NIC record.
- **`ok-vmss-instance-nic`** - the disk belongs to a Uniform Virtual Machine
  Scale Set instance and its VNet was resolved from the scale set's instance
  NIC. `vmssName` names the scale set. See the note below.
- **`unattached-disk`** - `managedBy` is empty because the disk is not attached
  to anything. There is no VNet to report. Expected.
- **`vmss-no-nic-matched`** - the disk belongs to a scale set instance but no
  instance NIC was readable, usually RBAC on the scale set's resource group.
- **`no-nic-matched`** - a VM ID is present but no NIC matched it. Almost always
  RBAC: you can read the compute resource group but not the network resource
  group holding the NIC. Common in hub-and-spoke tenants where networking is
  owned by a separate team. Widen the subscription scope or get Reader on the
  network resource groups, then rerun.

### Scale set disks

Under **Uniform** orchestration an instance NIC is a child of the scale set, not
a standalone `Microsoft.Network/networkInterfaces` resource, so it never appears
in the `resources` table. It does appear in the `ComputeResources` table as
`microsoft.compute/virtualmachinescalesets/virtualmachines/networkinterfaces`,
which is where these queries read it from.

Two identifier traps are worth knowing if you modify this. The disk's
`managedBy` names the instance by *name* (`myvmss_0`) while the NIC names it by
*index* (`0`), so the two cannot be joined directly. These queries sidestep that
by joining on the scale set path instead of the instance path, which is correct
because every instance in a scale set is stamped from one model and therefore
shares its virtual network. Separately, only disks **explicitly attached** to an
instance become real disk resources; disks declared in the scale set's
`virtualMachineProfile` are implicit and never appear in Resource Graph at all.

Under **Flexible** orchestration instances are ordinary
`Microsoft.Compute/virtualMachines` with standalone NICs, so they resolve
through the normal path and return `ok`.

## PowerShell: same output, optional performance and transactions

`Get-AzDiskInventory.ps1` runs the same query (`QueryDataDisks`, or
`QueryAllDisks` with `-IncludeOsDisks`) and writes a CSV with the same columns
as the portal export. By default that is all it does.

Resource Graph only holds resource properties, so `diskIOPS` and `diskBW` above
are provisioned values, not what the disk actually does. Add `-IncludeMetrics`
to pull observed IOPS, throughput, latency and Standard disk transaction
estimates from Azure Monitor for each attached disk.

Run it in Azure Cloud Shell (PowerShell) or anywhere with PowerShell 7 and the
`Az.Accounts` and `Az.ResourceGraph` modules, after `Connect-AzAccount`. It needs
the same access as the queries (see [Permissions](#permissions)); Reader covers
`-IncludeMetrics` too:

```powershell
./Get-AzDiskInventory.ps1                                   # Resource Graph columns only, all readable subscriptions
./Get-AzDiskInventory.ps1 -IncludeOsDisks                   # OS disks too
./Get-AzDiskInventory.ps1 -IncludeOrphanedSnapshots         # also writes <name>-orphaned-snapshots.csv
./Get-AzDiskInventory.ps1 -IncludeMetrics                   # add IOPS, latency and transactions, last 7 days
./Get-AzDiskInventory.ps1 -SubscriptionId <id> -IncludeMetrics -Days 30 -Interval PT15M
```

It reads the query files from its own folder, or downloads them from this repo
when run on its own, and writes `disk-inventory-<date>.csv`.

![Get-AzDiskInventory.ps1 output with -IncludeOsDisks -IncludeMetrics](powershell-output.png)

| Parameter | Default | |
| --- | --- | --- |
| `-SubscriptionId` | all readable | One or more subscription IDs |
| `-IncludeOsDisks` | off | Use `QueryAllDisks` |
| `-IncludeOrphanedSnapshots` | off | Also run `QueryOrphanedSnapshots` into a second CSV |
| `-IncludeMetrics` | off | Add the Azure Monitor columns below |
| `-Days` | 7 | With `-IncludeMetrics`: 1 to 93, Azure Monitor platform metric retention |
| `-Interval` | PT1H | With `-IncludeMetrics`: PT5M, PT15M, PT30M or PT1H. Averages and peaks are per interval |
| `-ThrottleLimit` | 8 | With `-IncludeMetrics`: parallel Azure Monitor calls |
| `-OutputPath` | `./disk-inventory-<date>.csv` | |

Columns `-IncludeMetrics` adds after the Resource Graph columns:

- `avgIOPS`, `peakIOPS`, `avgMBps`, `peakMBps`: read plus write, from the disk's
  `Composite Disk` metrics. The peak is the busiest interval's average, so a
  shorter `-Interval` shows sharper peaks.
- `avgIOSizeKiB`, `totalIOs`: over the whole window.
- `avgReadLatencyMs`, `avgWriteLatencyMs`, `avgLatencyMs`, `peakLatencyMs`:
  Azure publishes latency on the VM, split by LUN, so the script maps each disk
  to its VM and LUN. OS disks use the VM's `OS Disk Latency` metrics. A shared
  disk uses the VM in `managedBy`.
- `estBillableTransactions`, `estTransactionUnits10k`: Standard HDD and Standard
  SSD only. Each IO up to 256 KiB counts as one transaction and larger IOs as
  several. Azure Monitor only gives the average IO size per interval, so each
  interval's IOs are multiplied by average size / 256 KiB, with a minimum of 1.
  Standard disks bill per 10,000 transactions. Treat it as an estimate: a mix of
  small and large IOs in one interval reads a little low, and it ignores any
  billing caps.
  In a test on a Standard HDD disk with 15 minutes of 4 KiB writes and 15
  minutes of 1 MiB writes, Azure Monitor counted 504,240 and 80,580 IOs, and the
  estimate came to 826,560 transactions: exactly one per small IO and four per
  1 MiB IO. Azure Monitor's IO counts were within 1% of what fio reported.
- `metricsStatus`: `ok`, `unattached-disk`, `no-metric-data (VM deallocated)`,
  `no-metric-data`, `not-found (deleted during run)`, or `error: ...`. Latency is not collected for disks on
  Uniform scale set instances, which shows as `ok (latency not collected ...)`.
- `metricsDays`, `metricsInterval`: the window the numbers cover.

Metrics take roughly one call per disk for performance and one for latency, run
in parallel. In testing, 92 disks took about 2 minutes for 30 days of data, and 865 disks across 23 subscriptions took about 20 minutes for 7 days.
Azure Monitor throttling is retried automatically.

When paging through results with the API, sort the query first. Without a
stable sort these joins return duplicate rows and skip others across pages. The
script appends `| order by resourceId asc` for that reason.

## Limits

CSV export from Resource Graph Explorer stops at **55,000 rows**. This is a
platform cap and cannot be raised through a support ticket. Past that, split the
run by subscription or management group using the scope picker.

Resource Graph limits how many `join` and `union` operations a query may use,
and a non-default table may appear as the right-hand side of a join only once.
These queries reference `ComputeResources` exactly once for that reason;
referencing it twice returns `DisallowedMaxNumberOfRemoteTables`. Both queries
have been run successfully through the Resource Graph REST API as well as
Resource Graph Explorer.

If you extend them, count the operations first. The current shape is five joins
plus two unions, which is **above** the documented ceiling of three combined
`join` and `union` operations. Both queries execute today through Resource Graph
Explorer and the REST API, verified, but that extra headroom is undocumented and
Microsoft could tighten it. If a future change starts returning an operator or
remote-table error, the `vmOsType` join is the one to drop first: it is the only
clause that is nice-to-have rather than load-bearing.

Resource Graph data is eventually consistent. A disk attached or resized in the
last few minutes may not be reflected yet.