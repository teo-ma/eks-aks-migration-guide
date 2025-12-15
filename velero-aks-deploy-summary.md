# Velero 在 Azure 部署成功指南（精要版）

> [!NOTE]
> 本文为“部署成功过程的精要记录”。如需端到端迁移步骤（含跨云 PV/拓扑差异的推荐恢复策略与排障），以 [EKS-AKS-Migration-Guide.md](EKS-AKS-Migration-Guide.md) 为准。

> 本指南基于仓库中的实际步骤，概括在 AKS 上成功部署 Velero 并准备从 EKS 迁移恢复的关键动作。

## 前提条件
- 已登录 Azure：`az login`，并 `az account set -s <SUBSCRIPTION_ID>`。
- 已有目标资源组 `<RESOURCE_GROUP>` 和 AKS 集群 kubeconfig（恢复上下文）。
- 已安装 Velero CLI（与集群版本兼容）。

## 准备存储与身份
1) 创建用于备份数据的存储账户与容器
```azcli
$RESOURCE_GROUP="<RESOURCE_GROUP>"
$AZURE_STORAGE_ACCOUNT_ID="<storage_account_name>"
$BLOB_CONTAINER="velero"
az storage account create --name $AZURE_STORAGE_ACCOUNT_ID \
  --resource-group $RESOURCE_GROUP --sku Standard_GRS \
  --encryption-services blob --https-only true --kind BlobStorage --access-tier Hot
az storage container create -n $BLOB_CONTAINER --public-access off --account-name $AZURE_STORAGE_ACCOUNT_ID
```
2) 创建 Service Principal（示例使用订阅级 Contributor，可按需改成自定义最小权限）
```azcli
$AZURE_SUBSCRIPTION_ID=$(az account list --query '[?isDefault].id' -o tsv)
$AZURE_TENANT_ID=$(az account list --query '[?isDefault].tenantId' -o tsv)
$AZURE_CLIENT_SECRET=$(az ad sp create-for-rbac --name "azvelerosp" --role "Contributor" --query 'password' -o tsv --scopes /subscriptions/$AZURE_SUBSCRIPTION_ID)
$AZURE_CLIENT_ID=$(az ad sp list --display-name "azvelerosp" --query '[0].appId' -o tsv)
```
3) 生成安装凭据文件（供 Velero 使用）
```bash
cat > credentials-velero.txt <<EOF
AZURE_SUBSCRIPTION_ID=$AZURE_SUBSCRIPTION_ID
AZURE_TENANT_ID=$AZURE_TENANT_ID
AZURE_CLIENT_ID=$AZURE_CLIENT_ID
AZURE_CLIENT_SECRET=$AZURE_CLIENT_SECRET
AZURE_RESOURCE_GROUP=$RESOURCE_GROUP
AZURE_CLOUD_NAME=AzurePublicCloud
EOF
```

## 在 AKS 安装 Velero（含 Azure 插件与 node-agent）
```bash
velero install \
  --provider azure \
  --plugins velero/velero-plugin-for-microsoft-azure:v1.5.0 \
  --bucket $BLOB_CONTAINER \
  --secret-file ./credentials-velero.txt \
  --backup-location-config resourceGroup=$RESOURCE_GROUP,storageAccount=$AZURE_STORAGE_ACCOUNT_ID,subscriptionId=$AZURE_SUBSCRIPTION_ID \
  --uploader-type restic \
  --use-volume-snapshots \
  --use-node-agent
```

## 部署后验证
- 检查 Pod：`kubectl -n velero get pods`（velero 与 node-agent 均应 Running）。
- 检查存储位置：`velero backup-location get`（PHASE 应为 Available）。
- 查看日志：`kubectl logs deploy/velero -n velero`。

## 备份/恢复要点（迁移场景）
 先将 AWS S3 备份数据复制到上述 Blob 容器：见 [AzCopy 复制步骤](copy-data-using-Azcopy.md)。
```bash
velero restore create <restore-name> --from-backup <backup-name> --resource-modifier-configmap sc-map --exclude-namespaces kube-system
```

## 验证业务工作负载
- 核查命名空间资源：`kubectl get all,cm,secret,pv,pvc -n <namespace>`。
- PV/PVC 应使用目标 StorageClass（如 `managed-csi`）。
- Service/Ingress 生成的 External-IP 可用于业务连通性验证。

## 故障排查速记
- FailedValidation：多因 resourceModifier ConfigMap 格式或命名错误；修正后重试。
- InProgress 卡住：检查 Velero/agent 日志、PVR 状态，必要时清理挂起的 Restore CR（移除 finalizer 后重建）。
- 存储访问问题：确认 storage account key/权限，`backup-location` 状态应为 Available。

更多细节可参考仓库文档：`setup-velero-aks.md` 与 `restore-aks-cluster.md`。
