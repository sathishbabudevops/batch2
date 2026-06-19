# Azure to AWS Migration Notes

## Architecture Overview

### Migration Decisions Made
1. **Access Method**: EC2 Instance Connect - No Bastion host required. Connect via AWS Console or AWS CLI with ephemeral SSH keys.
2. **Networking**: Private subnets for app and db servers with NAT Gateway for outbound internet access
3. **Storage**: S3 bucket + CloudWatch Logs (replaces Azure Storage Account + boot diagnostics)
4. **Instance Types**: 
   - App/DB: t3.medium (replaces Azure Standard_B2ms)
   - Windows: t3.small (replaces Azure Standard_B2s)
5. **Auto-shutdown**: Removed (can be added via AWS Config/Automation if needed)
6. **IP Addressing**: DHCP with automatic allocation (more AWS-native than fixed IPs)

## Key Differences from Azure

| Azure | AWS |
|-------|-----|
| Resource Group | VPC + Tags |
| Azure Bastion | EC2 Instance Connect |
| Virtual Network | VPC |
| Network Security Groups | Security Groups |
| Storage Account | S3 Bucket + CloudWatch Logs |
| VM Diagnostics | CloudWatch Agent + S3 |
| Auto VM Shutdown | (Removed) |
| Static Private IPs | DHCP Allocated |

## Network Architecture

```
VPC (10.0.0.0/16)
├── Public Subnet (10.0.0.0/24)
│   └── NAT Gateway (for private subnet internet access)
├── App Subnet (10.0.1.0/24) [Private]
│   ├── ec2-app (Ubuntu 22.04 LTS)
│   └── ec2-win (Windows Server 2022)
└── DB Subnet (10.0.2.0/24) [Private]
    └── ec2-db (Ubuntu 22.04 with PostgreSQL 14)
```

## Security Groups

### App Security Group (sg-app)
- **Inbound**:
  - SSH (22) from 0.0.0.0/0 (EC2 Instance Connect compatible)
  - RDP (3389) from 0.0.0.0/0
- **Outbound**: All traffic (0.0.0.0/0)

### DB Security Group (sg-db)
- **Inbound**:
  - PostgreSQL (5432) from app subnet (10.0.1.0/24)
- **Outbound**: All traffic (0.0.0.0/0)

## IAM Permissions

EC2 instances have roles with:
- EC2InstanceConnect policy (for SSH access)
- CloudWatchAgentServerPolicy (for CloudWatch Logs)
- S3 access to the diagnostics bucket

## CloudWatch Integration

- Log Group: `/aws/ec2/ailab/` with 7-day retention
- S3 bucket versioning enabled with 7-day old version cleanup
- Enhanced monitoring enabled on all instances
- IMDSv2 enforced for security

## PostgreSQL Configuration

The database server (ec2-db) is configured via cloud-init with:
- PostgreSQL 14 installed and enabled
- User: `labuser` with password `Lab@2024!`
- Database: `labdb` owned by labuser
- Listen address: Currently hardcoded to 10.0.2.10 (adjust in cloud-init if using DHCP)
- Max connections: 20
- Network access: From app subnet (10.0.1.0/24)

## Deployment Steps

1. **Prerequisites**:
   - AWS CLI configured with appropriate credentials
   - Terraform installed (>= 1.0)

2. **Initialize Terraform**:
   ```bash
   cd tflab-aws
   terraform init
   ```

3. **Plan the deployment**:
   ```bash
   terraform plan -out=tfplan
   ```

4. **Apply the configuration**:
   ```bash
   terraform apply tfplan
   ```

5. **Access Instances**:
   - Via AWS Console: EC2 > Instances > Select Instance > EC2 Instance Connect
   - Via AWS CLI: `aws ec2-instance-connect send-ssh-public-key --instance-id <id> --instance-os-user ec2-user --ssh-public-key-file ~/.ssh/id_rsa.pub`

## Cost Considerations

- **Compute**: t3 instances are on-demand, use reserved instances or savings plans for production
- **Storage**: S3 bucket with lifecycle policies for cost optimization
- **NAT Gateway**: Charge per GB of data processed (~$0.045/GB)
- **Data Transfer**: Cross-AZ traffic within same region is free

## Post-Deployment Considerations

1. **CloudWatch Agent**: Install and configure on instances to stream logs
2. **Systems Manager**: For Windows, can use Session Manager instead of EC2 Instance Connect
3. **Backup**: Consider EBS snapshots or AWS Backup for data protection
4. **Monitoring**: Set up CloudWatch alarms for CPU, disk space, network
5. **Security**: Review and adjust security group rules based on actual requirements
6. **Database Backup**: Set up automated PostgreSQL backups (e.g., AWS Backup, DMS, or manual)

## Notes

- The `get_password_data` attribute on Windows instance allows retrieving the decrypted password
- Ubuntu AMI user is `ec2-user`, Windows AMI user is `Administrator`
- Metadata service IMDSv2 is enforced for better security
- All instances have detailed monitoring enabled
