# EKS → AKS 迁移指南（WordPress + MySQL，Velero）

本仓库沉淀了一个已验证可用的迁移路径：在 EKS 侧做 Velero 备份（含卷数据的文件级备份），将备份从 S3 转存到 Azure Blob，然后在 AKS 上恢复并解决跨云存储拓扑差异。

## 首选阅读（权威入口）

- [EKS-AKS-Migration-Guide.md](EKS-AKS-Migration-Guide.md)（最新版端到端指南，含排障与最终落地方案）

## 分步骤文档（按顺序执行）

- Step 1: [setup-eks-cluster.md](setup-eks-cluster.md)
- Step 2: [deploy-wordpress-mysql-eks.md](deploy-wordpress-mysql-eks.md)
- Step 3: [setup-velero-backup-eks.md](setup-velero-backup-eks.md)
- Step 4: [setup-aks-cluster.md](setup-aks-cluster.md)
- Step 5: [setup-velero-aks.md](setup-velero-aks.md)
- Step 6: [copy-data-using-Azcopy.md](copy-data-using-Azcopy.md)
- Step 7: [map-storageclass-eks-aks.md](map-storageclass-eks-aks.md)
- Step 8: [restore-aks-cluster.md](restore-aks-cluster.md)

## 资源与配置文件

- [sc-map.yaml](sc-map.yaml)：Velero resource modifier（恢复时映射 StorageClass，并清理 PVC `spec.volumeName`）
- [velero-values-eks.yaml](velero-values-eks.yaml)：EKS 侧 Helm values（示例）
- [velero-values-aks.yaml](velero-values-aks.yaml)：AKS 侧 Helm values（安全模板，不含真实密钥）

## 实战记录（可选）

这些是“过程记录/排障笔记”，不作为主流程的唯一依据：

- [velero-deployment-guide.md](velero-deployment-guide.md)（EKS 侧 Velero 部署记录）
- [velero-aks-deploy-summary.md](velero-aks-deploy-summary.md)（AKS 侧 Velero 部署精要版）

