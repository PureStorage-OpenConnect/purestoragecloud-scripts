# Collect Azure Managed Disk information using Az PowerShell SDK

> **Deprecated.** Use [`Get-AzDiskInventory.ps1`](../collect-disk-information-azure-graph/README.md#powershell-same-output-optional-performance-and-transactions) in the Azure Graph folder instead. It returns the same columns as the Resource Graph queries across every subscription you can read. With `-IncludeMetrics` it adds observed IOPS, MB/s, latency and Standard HDD/SSD transaction estimates from Azure Monitor. These scripts are kept for reference and are no longer updated.

Follow the below step to collect Azure VM data disk information.

1. Open `shell.azure.com`
2. copy the script Get-AzDataDisk-Storage-IO-BW.ps1
3. On Azure CloudShell, open the editor and paste the script, then save it.

```bash
code Get-AzDataDisk-Storage-IO-BW.ps1
```

4. Execute the script. 

```powershell
.\Get-AzDataDisk-Storage-IO-BW.ps1 -subscriptionId <Your scoped subscription ID> -resourceGroup <Your scoped resource group name>
```

`-subscriptionId` (REQUIRED) if the ID is not within the signed-in Azure Tenet, the script fails.

`-resourceGroup` (OPTIONAL) If selected only the virtual machine within the resource group will be scoped for the info collection. 

## Output Screenshot

1. Display the data disk information as a table on the terminal
![screenshot_1](/CBS-Azure-Solutions/collect-disk-information-powershell/output_example.jpg)

2. Save the information as a CSV
![screenshot_2](/CBS-Azure-Solutions/collect-disk-information-powershell/CSV_Screenshot.jpg)
