## Map the storage class of your EKS to AKS

As AKS and EKS use different `storageClassName` values for PersistentVolumeClaims, we need to translate the source StorageClass to a valid AKS StorageClass during restore.

For AKS, a common default is `managed-csi` (Azure Disk CSI). Since EKS often uses `gp2` (or `gp3`) for EBS, create a mapping so PVCs restored from EKS will request `managed-csi` on AKS.

You can use the ready-to-apply ConfigMap in this repo: [sc-map.yaml](sc-map.yaml)

If you prefer to write your own, create a ConfigMap like this:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  # any name can be used; Velero uses the labels (below)
  # to identify it rather than the name
  name: change-storage-class-config
  # must be in the velero namespace
  namespace: velero
  # the below labels should be used verbatim in your
  # ConfigMap.
  labels:
    # this value-less label identifies the ConfigMap as
    # config for a plugin (i.e. the built-in restore item action plugin)
    velero.io/plugin-config: ""
    # this label identifies the name and kind of plugin
    # that this ConfigMap is for.
    velero.io/change-storage-class: RestoreItemAction
data:
  # add 1+ key-value pairs here, where the key is the old
  # storage class name and the value is the new storage
  # class name.
  gp2: managed-csi
  gp3: managed-csi
```
Apply the configMap to your AKS cluster with the following command.

```bash
kubectl apply -f configMap.yaml -n velero
```

Another option is to create a StorageClass on AKS with the same name as the EKS one (for example `gp2`) so restore does not need to rewrite `storageClassName`.

```bash
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: gp2
provisioner: disk.csi.azure.com
parameters:
  skuName: StandardSSD_LRS
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

### Next Step
[Restore the backup to AKS cluster](restore-aks-cluster.md)
