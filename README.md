# purestoragecloud-scripts
---
Sample scripts for Everpure Cloud Azure Native and Everpure Cloud Dedicated, formerly known as Pure Storage Cloud and Cloud Block Store.

## Azure

| Folder | What it does |
| --- | --- |
| [pre-deployment-checklist](CBS-Azure-Solutions/pre-deployment-checklist) | Checks a subscription and VNet are ready for an Everpure Cloud Dedicated deployment |
| [collect-disk-information-azure-graph](CBS-Azure-Solutions/collect-disk-information-azure-graph) | Managed disk inventory with Resource Graph, plus a PowerShell script that adds IOPS, latency and transaction estimates |
| [collect-disk-information-powershell](CBS-Azure-Solutions/collect-disk-information-powershell) | Deprecated, use collect-disk-information-azure-graph |
| [deploy-cbs-using-PowerShell](CBS-Azure-Solutions/deploy-cbs-using-PowerShell) | Deploy Everpure Cloud Dedicated with Az PowerShell |
| [cross-region-disaster-recovery-Azure](CBS-Azure-Solutions/cross-region-disaster-recovery-Azure) | Cross-region VM disaster recovery with Azure Site Recovery |
| [forward-to-azure-monitor](CBS-Azure-Solutions/forward-to-azure-monitor) | Forward array metrics to Azure Monitor |
| [vm-insights-disk-performance](CBS-Azure-Solutions/vm-insights-disk-performance) | VM disk capacity and performance report |
| [px-csi-driver](CBS-Azure-Solutions/px-csi-driver) | Multipath config for the Portworx CSI driver on AKS |

## AWS

| Folder | What it does |
| --- | --- |
| [auto-scaling-group-with-cbs](CBS-AWS-Solutions/auto-scaling-group-with-cbs) | Provision storage for an Auto Scaling group |
| [cbs-dark-site-deploy-with-Terraform](CBS-AWS-Solutions/cbs-dark-site-deploy-with-Terraform) | Dark site deployment with Terraform |
| [collect-aws-ebs-disk-information](CBS-AWS-Solutions/collect-aws-ebs-disk-information) | EBS volume inventory with AWS PowerShell |
| [lambda-python-sample](CBS-AWS-Solutions/lambda-python-sample) | AWS Lambda Python samples |
| [linux-vm-migration-with-aws-mgn](CBS-AWS-Solutions/linux-vm-migration-with-aws-mgn) | Linux migration with AWS Application Migration Service |

## Other

| Folder | What it does |
| --- | --- |
| [cbs-initiator-scripts](cbs-initiator-scripts) | Add iSCSI sessions per controller on Windows hosts in Azure or AWS |
| [tagging-graffiti-solution](tagging-graffiti-solution) | Add customer tags to a CloudFormation template |

Learn more at our Support Site on [Everpure Cloud](https://support.purestorage.com/category/m_pure_storage_cloud)
