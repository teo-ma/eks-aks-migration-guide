# EKS → AKS 应用迁移指南（基于 Velero）

最后更新时间：2025-12-15

本文基于一次真实完成的迁移演练：将 EKS 上的 WordPress + MySQL（含持久化数据）通过 Velero 备份/转存/恢复迁移到 AKS，并结合过程中踩过的坑给出可复用的操作与排障路径。

> 适用场景
> - 源集群：Amazon EKS（EBS CSI）
> - 目标集群：Azure AKS（Azure Disk CSI，StorageClass 例如 `managed-csi`）
> - 备份与恢复：Velero（对象资源 + 文件级卷备份/恢复，kopia/restic 体系）
> - 对象存储迁移：S3 → Azure Blob（AzCopy）

---

## 0. 你将得到什么

- 在 EKS 侧：只备份你指定的 namespace（例如 `wp-mysql`），并将备份写入 S3。
- 在 Azure 侧：将备份从 S3 转存到 Azure Blob，AKS 上的 Velero 使用该 Blob 作为备份仓库。
- 在 AKS 侧：将资源恢复到 AKS，并通过 **资源修正（Resource Modifier）** 解决 StorageClass 差异。
- 避免/解决最常见的迁移故障：
  - restore 卡住（Deleting / InProgress）
  - resourceModifier ConfigMap 校验失败（FailedValidation）
  - PV/Zone/NodeAffinity 不匹配导致 Pod 长期 Pending 或 Attach 失败
  - `WaitForFirstConsumer` 场景下卷恢复（restore-wait）不触发

---

## 1. 前置条件

- 你拥有：
  - EKS 与 AKS 的 `kubectl` 访问权限
  - AWS S3 访问权限（Velero 备份桶）
  - Azure Storage Account / Container 权限（用于保存备份）
- 本仓库配套文档（推荐按顺序读）：
  - EKS 集群与应用：
    - [setup-eks-cluster.md](setup-eks-cluster.md)
    - [deploy-wordpress-mysql-eks.md](deploy-wordpress-mysql-eks.md)
  - EKS 上安装 Velero 并备份：
    - [setup-velero-backup-eks.md](setup-velero-backup-eks.md)
  - AKS 集群与 Velero：
    - [setup-aks-cluster.md](setup-aks-cluster.md)
    - [setup-velero-aks.md](setup-velero-aks.md)
  - 备份数据转存：
    - [copy-data-using-Azcopy.md](copy-data-using-Azcopy.md)
  - StorageClass 映射与恢复：
    - [map-storageclass-eks-aks.md](map-storageclass-eks-aks.md)
    - [restore-aks-cluster.md](restore-aks-cluster.md)

---

## 2. 迁移总体流程（推荐操作顺序）

1. 在 EKS 上部署业务与持久化存储（EBS CSI）。
2. 在 EKS 上安装 Velero，配置 S3 作为备份仓库。
3. 创建备份（建议只备份业务 namespace）。
4. 在 Azure 创建 Storage Account + Blob Container。
5. 用 AzCopy 将 S3 中的 Velero 备份数据复制到 Azure Blob。
6. 在 AKS 上安装 Velero，配置 Azure Blob 作为备份仓库。
7. 在 AKS 上执行 restore，并通过 Resource Modifier 修正 StorageClass（以及必要时修正 PVC 的 `spec.volumeName`）。
8. 验证 Pod/PVC/PV/Service 状态，访问 WordPress。

---

## 3. EKS：只备份指定 namespace（写入 S3）

示例：只备份 `wp-mysql` 命名空间（资源会写入你在 EKS Velero 中配置的默认 S3 BSL）。

```bash
velero backup create wp-mysql-backup \
  --include-namespaces wp-mysql

velero backup describe wp-mysql-backup --details
velero backup logs wp-mysql-backup
```

可选增强（按需使用）：
- 排除无用资源（让备份更干净）：`--exclude-resources events,events.events.k8s.io,nodes`
- 只备某些资源类型：`--include-resources deployments,services,configmaps,secrets,persistentvolumeclaims`

---

## 4. S3 → Azure Blob：转存备份数据

按仓库文档完成：
- [copy-data-using-Azcopy.md](copy-data-using-Azcopy.md)

关键点（避免踩坑）：
- 保持 Velero 的备份目录结构不变（尤其是 `backups/`、`restores/`、`plugins/` 等前缀）。
- 确保 AKS 侧 Velero 使用的容器/路径与转存目标一致。

---

## 5. AKS：安装 Velero 并连接 Azure Blob

按仓库文档完成：
- [setup-velero-aks.md](setup-velero-aks.md)

安装完成后至少检查：
```bash
kubectl get pods -n velero
velero backup-location get
```

期望：BackupStorageLocation 状态为 `Available`。

---

## 6. AKS：恢复前的关键准备（StorageClass 与 PVC 绑定策略）

EKS 和 AKS 的 StorageClass 名称与 CSI 实现不同，恢复时必须做映射。

- EKS 常见：`gp2` / `gp3`（EBS CSI）
- AKS 常见：`managed-csi`（Azure Disk CSI），且通常是 `volumeBindingMode: WaitForFirstConsumer`

建议先阅读并准备：
- [map-storageclass-eks-aks.md](map-storageclass-eks-aks.md)

### 推荐做法：使用 Velero Resource Modifier

在 `velero` 命名空间创建资源修正 ConfigMap（示例思想）：
- 将 PVC `spec.storageClassName` 替换为 `managed-csi`
- **必要时移除 PVC 的 `spec.volumeName`**（重要：PVC 该字段通常不可变；需要在 restore 阶段通过 modifier 处理）

> 为什么需要移除 `spec.volumeName`？
> 当我们为了避免把 EKS 的 PV（zone/affinity/标签）带进 AKS，而选择 `--exclude-resources persistentvolumes` 时，PVC 如果仍携带旧的 volumeName，就会“绑定到不存在的 PV”，进而导致 PVC/POD 长期 Pending。

本仓库提供了一个可直接使用的 resource modifier ConfigMap：
- [sc-map.yaml](sc-map.yaml)

---

## 7. AKS：执行恢复（Restore）

### 7.1 基本恢复

```bash
velero restore create wp-mysql-restore-aks \
  --from-backup wp-mysql-backup

velero restore describe wp-mysql-restore-aks --details
velero restore logs wp-mysql-restore-aks
```

### 7.2 避免 PV 拓扑/Zone 污染：建议排除 PV

如果你遇到（或想提前规避）EKS→AKS 的 zone/affinity 不兼容问题，推荐：

```bash
velero restore create wp-mysql-restore-aks \
  --from-backup wp-mysql-backup \
  --exclude-resources persistentvolumes \
  --resource-modifier-configmap sc-map
```

配合 Resource Modifier：
- 确保 PVC 不带旧 volumeName
- 确保 PVC storageClass 映射到 `managed-csi`

---

## 8. 验证清单（AKS）

### 8.1 基础健康检查

```bash
kubectl get pods -n wp-mysql -o wide
kubectl get pvc  -n wp-mysql -o wide
kubectl get pv   -o wide | grep pvc-
kubectl get svc  -n wp-mysql -o wide
```

期望：
- `wordpress` 与 `mysql` Pod 为 `Running`
- PVC 为 `Bound`
- `wordpress` Service 为 `LoadBalancer` 并获得 `EXTERNAL-IP`

### 8.2 访问 WordPress

- 浏览器访问：`http://<EXTERNAL-IP>/`

如果看到 302 跳转到 `/wp-admin/install.php`，通常表示数据库里没有 WordPress 表（可能是源环境备份时即为空，或需要单独迁移 SQL）。

---

## 9. 常见问题与本次实战修复路径

### 9.1 Restore 卡住（Deleting / InProgress）

现象：restore 长时间不结束，或删除卡住。

处理思路：
- 先 `velero restore describe ...` 看 phase 与 events
- 如确认是卡 finalizer：清理 restore 对象的 finalizer（谨慎操作，确保已不需要该 restore）

### 9.2 Resource Modifier 校验失败（FailedValidation）

现象：restore phase 变为 `FailedValidation`。

处理思路：
- 核对 ConfigMap 的 schema（字段名、缩进、`groupResource` 是否正确）
- 确认 restore spec 里引用的 ConfigMap 名称正确

### 9.3 Pod 长期 Pending：volume zone / taint / PV NodeAffinity 不匹配

典型事件：
- `no available volume zone`
- `untolerated taint {CriticalAddonsOnly: true}`
- Attach 失败（CSI 报 400/BadRequest 等）

实战结论：
- 从 EKS 带来的 PV topology label / nodeAffinity 在 AKS 上往往不可用且不可改（PV 的某些字段不可变）

推荐修复路径（最稳）：
1. 删除业务 namespace（确保允许丢弃旧 PV/PVC 对象）
2. restore 时排除 `persistentvolumes`
3. 通过 Resource Modifier 移除 PVC `spec.volumeName`，让 AKS 重新动态创建 PV

### 9.4 `restore-wait` init 容器一直等待（done file 不出现）

现象：Pod 处于 Init，日志提示找不到 filesystem restore done file。

根因（在 `WaitForFirstConsumer` 场景常见）：
- restore 执行时 PVC 尚未完成绑定/调度，Velero 可能不会自动创建新的卷恢复任务对象（例如 `PodVolumeRestore`），导致 init 容器一直等。

处理思路：
- 检查是否存在 `PodVolumeRestore`：
  ```bash
  kubectl get podvolumerestores -n velero
  ```
- 如没有为本次 restore 生成对应条目：可以基于备份中的 `PodVolumeBackup`（拿到 `snapshotID`）手动创建对应 `PodVolumeRestore` 触发 kopia 恢复。

---

## 10. 本次迁移的最终状态（落地结果）

- WordPress 与 MySQL 运行在 AKS，PVC/PV 使用 Azure Disk CSI（`disk.csi.azure.com`），对应 Azure Managed Disk。
- WordPress Service 已通过 `LoadBalancer` 获得外部可访问 IP。
- 通过“排除 PV + Resource Modifier 移除 PVC volumeName + StorageClass 映射”的方式，解决了跨云拓扑差异导致的 Pending/Attach 问题。
- 通过补齐卷恢复任务（必要时手动创建 `PodVolumeRestore`），解决了 restore-wait 卡住问题。

---

## 参考

- 仓库总览入口：[README.md](README.md)
- AKS 上 Velero 部署成功过程记录（中文）：[velero-aks-deploy-summary.md](velero-aks-deploy-summary.md)
