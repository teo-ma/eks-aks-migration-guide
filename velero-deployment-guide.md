# Velero Deployment Guide (EKS backup to S3)

> [!NOTE]
> This is a deployment/troubleshooting record from a real run. For the end-to-end, cross-cloud migration flow (EKS → AKS) and the final recommended restore strategy (exclude PV + StorageClass mapping), start here: [EKS-AKS-Migration-Guide.md](EKS-AKS-Migration-Guide.md).

This guide captures the steps we used to get Velero running on the EKS cluster with IRSA, file-system backups, and a working S3 backup storage location. It reflects the fixes applied during troubleshooting (service account mismatch, missing CRDs, Helm repo 503, kubectl image tag issues).

## Prerequisites
- EKS cluster reachable via `kubectl` (context set)
- awscli, helm, kubectl installed
- Account ID: `379810014718`, Region: `us-east-2`
- Bucket: `aws-velero-bucket-eksaks-20251211-1`
- Chart archive already pulled locally: `velero-11.1.0.tgz` (used because upstream repo returned 503 during install)

## 1) Create S3 bucket and IAM policy
```bash
BUCKET=aws-velero-bucket-eksaks-20251211-1
REGION=us-east-2
aws s3 mb s3://$BUCKET --region $REGION

cat > velero_policy.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "ec2:DescribeVolumes",
        "ec2:DescribeSnapshots",
        "ec2:CreateTags",
        "ec2:CreateVolume",
        "ec2:CreateSnapshot",
        "ec2:DeleteSnapshot"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "s3:GetObject",
        "s3:DeleteObject",
        "s3:PutObject",
        "s3:AbortMultipartUpload",
        "s3:ListMultipartUploadParts"
      ],
      "Resource": [
        "arn:aws:s3:::${BUCKET}/*"
      ]
    },
    {
      "Effect": "Allow",
      "Action": [
        "s3:ListBucket"
      ],
      "Resource": [
        "arn:aws:s3:::${BUCKET}"
      ]
    }
  ]
}
EOF

POLICY_NAME=VeleroAccessPolicy
aws iam create-policy --policy-name $POLICY_NAME --policy-document file://velero_policy.json
```
> We later updated this policy to version v2 with the bucket name resolved (no placeholders) so `s3:ListBucket` works.

## 2) Create IRSA role (service account is `velero-server`)
```bash
EKS_CLUSTER_NAME=eks-aks-k8s-cluster
NAMESPACE=velero
SERVICE_ACCOUNT=velero-server
VELERO_ROLE=VeleroBackupRole
REGION=us-east-2
ACCOUNT=379810014718
OIDC_PROVIDER=$(aws eks describe-cluster --name $EKS_CLUSTER_NAME --query "cluster.identity.oidc.issuer" --output text | sed 's#https://##')

cat > velero-trust-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::$ACCOUNT:oidc-provider/$OIDC_PROVIDER"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "$OIDC_PROVIDER:sub": "system:serviceaccount:$NAMESPACE:$SERVICE_ACCOUNT",
          "$OIDC_PROVIDER:aud": "sts.amazonaws.com"
        }
      }
    }
  ]
}
EOF

aws iam create-role --role-name $VELERO_ROLE --assume-role-policy-document file://velero-trust-policy.json
aws iam attach-role-policy --role-name $VELERO_ROLE --policy-arn arn:aws:iam::$ACCOUNT:policy/VeleroAccessPolicy
```

## 3) Prepare Helm values (file-system backups, CRD hook off)
`velero-values-eks.yaml` content used:
```yaml
configuration:
  backupStorageLocation:
  - name: default
    bucket: aws-velero-bucket-eksaks-20251211-1
    provider: aws
    default: true
    config:
      region: us-east-2
      s3ForcePathStyle: true
      s3Url: https://s3.us-east-2.amazonaws.com
  volumeSnapshotLocation:
  - name: default
    provider: aws
    config:
      region: us-east-2
credentials:
  useSecret: false
serviceAccount:
  server:
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::379810014718:role/VeleroBackupRole
initContainers:
- name: velero-plugin-for-aws
  image: velero/velero-plugin-for-aws:v1.9.0
  volumeMounts:
  - mountPath: /target
    name: plugins
deployNodeAgent: true
snapshotsEnabled: false
upgradeCRDs: false
kubectl:
  image:
    repository: lachlanevenson/k8s-kubectl
    tag: "v1.30.2"
```
Key decisions:
- `snapshotsEnabled: false` + `deployNodeAgent: true` gives file-level backups (kopia) instead of CSI snapshots.
- `upgradeCRDs: false` because we applied CRDs manually (see next step) to avoid helm hook image-pull issues.
- IRSA annotation points to `velero-server` service account (not plain `velero`).

## 4) Apply CRDs manually (from local chart)
```bash
tar -xzf velero-11.1.0.tgz velero/crds
kubectl apply -f velero/crds
```

## 5) Install Velero from local chart (handles upstream 503)
```bash
helm upgrade --install velero ./velero-11.1.0.tgz \
  --namespace velero --create-namespace \
  -f velero-values-eks.yaml \
  --set configuration.defaultVolumesToFsBackup=true
```
If you hit image pull issues on the CRD job, ensure `kubectl.image.repository/tag` in values points to an existing tag (we used `lachlanevenson/k8s-kubectl:v1.30.2`).

## 6) Fix S3 access (if BSL shows Unavailable)
- Update trust to `velero-server` (already in step 2) and ensure the IAM policy has the real bucket ARN (no `${BUCKET}` placeholders).
- After updating the policy, set it as default version and restart the deployment:
```bash
aws iam create-policy-version --policy-arn arn:aws:iam::$ACCOUNT:policy/VeleroAccessPolicy \
  --policy-document file://velero_policy.json --set-as-default
kubectl rollout restart deploy/velero -n velero
```
- Verify:
```bash
kubectl get backupstoragelocations -n velero -o wide   # should be Available
kubectl get pods -n velero                             # all pods Running
```

## 7) Create a backup (file-level, all volumes)
```bash
cat <<'EOF' | kubectl apply -f -
apiVersion: velero.io/v1
kind: Backup
metadata:
  name: wp-mysql-backup
  namespace: velero
spec:
  includedNamespaces:
    - wp-mysql
  defaultVolumesToFsBackup: true
  storageLocation: default
  ttl: 168h
EOF

kubectl get backups -n velero
kubectl get podvolumebackups -n velero
```

## 8) What was backed up
- Kubernetes objects in namespace `wp-mysql` (Deployments/Services/PVCs, etc.).
- Persistent volume data via kopia (two PodVolumeBackups observed).
- Container images themselves are **not** backed up; target cluster must be able to pull them.

## Notes for restoring to AKS
- Velero will replay PVC specs; update storageClass during restore (JSONPatch) to an AKS class (e.g., `managed-csi`) or create a compatibly named SC.
- Ensure AKS can pull the same container images.
- Use the same S3 bucket as source or copy to Azure Blob as per the AKS restore flow.
