#!/bin/bash

# AWS凭证配置脚本
echo "请输入您的AWS访问密钥信息："

read -p "AWS Access Key ID: " ACCESS_KEY_ID
read -s -p "AWS Secret Access Key: " SECRET_ACCESS_KEY
echo

# 创建凭证文件
mkdir -p ~/.aws

cat > ~/.aws/credentials << EOF
[default]
aws_access_key_id = $ACCESS_KEY_ID
aws_secret_access_key = $SECRET_ACCESS_KEY
EOF

cat > ~/.aws/config << EOF
[default]
region = us-west-2
output = json
EOF

echo "AWS凭证配置完成！"
echo "验证配置..."
aws sts get-caller-identity