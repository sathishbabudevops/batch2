# AWS Terraform Lab - Quick Start Guide

## Overview

This folder contains the AWS equivalent of the Azure infrastructure from the parent `tflab` folder. The infrastructure deploys:
- **3 EC2 Instances**: 1 app server (Linux), 1 database server (Linux with PostgreSQL), 1 Windows server
- **VPC with Private Networking**: Secure architecture with NAT Gateway for outbound access
- **IAM Roles & Policies**: For EC2 Instance Connect and CloudWatch logging
- **S3 Bucket**: For diagnostics and log storage
- **Security Groups**: Restrictive rules replacing Azure NSGs

## Prerequisites

1. **AWS Account** with appropriate credentials
2. **AWS CLI** configured:
   ```bash
   aws configure
   ```
3. **Terraform** installed (v1.0+):
   ```bash
   terraform version
   ```

## Quick Start

### 1. Update Variables
Edit `terraform.tfvars`:
```hcl
participant_name = "your-name"  # Change this
aws_region       = "us-east-1"  # Or your preferred region
```

### 2. Initialize Terraform
```bash
cd tflab-aws
terraform init
```

### 3. Review the Plan
```bash
terraform plan -out=tfplan
```

### 4. Deploy
```bash
terraform apply tfplan
```

This will take ~5-10 minutes. You'll see outputs showing instance IDs and private IPs.

## Accessing Your Instances

### Linux Instances (App & DB)

**Option 1: AWS Console (Easiest)**
1. Go to EC2 > Instances
2. Select the instance
3. Click "EC2 Instance Connect" tab
4. Click "Connect"
5. Browser-based terminal opens

**Option 2: AWS CLI**
```bash
# First, generate a key pair
aws ec2-instance-connect send-ssh-public-key \
  --instance-id i-xxxxxxxxx \
  --instance-os-user ec2-user \
  --ssh-public-key-file ~/.ssh/id_rsa.pub \
  --region us-east-1

# Then SSH
ssh -i ~/.ssh/id_rsa ec2-user@<instance-private-ip>
```

### Windows Instance

**Option 1: AWS Systems Manager Session Manager**
```bash
aws ssm start-session --target i-xxxxxxxxx --region us-east-1
```

**Option 2: AWS Console RDP**
1. EC2 > Instances > Select Windows instance
2. Right-click > "Connect"
3. Select "RDP client" tab
4. Download RDP file and decrypt password via Systems Manager

## Verifying the Deployment

After deployment, check:

```bash
# Get instance details
aws ec2 describe-instances --region us-east-1 \
  --filters "Name=tag:environment,Values=lab" \
  --query 'Reservations[*].Instances[*].[InstanceId,PrivateIpAddress,InstanceType,State.Name]' \
  --output table

# Check security groups
aws ec2 describe-security-groups --region us-east-1 \
  --filters "Name=tag:owner,Values=training" \
  --output table

# Verify S3 bucket
aws s3 ls | grep ailab
```

## Important Notes

### Database Configuration
The PostgreSQL server (`ec2-db`) is configured to:
- Listen on `10.0.2.10:5432` (check if IP changes with DHCP)
- Accept connections from app subnet `10.0.1.0/24`
- User: `labuser` / Password: `Lab@2024!`
- Database: `labdb`

To connect from app server:
```bash
psql -h 10.0.2.10 -U labuser -d labdb
```

### Networking
- **Public Subnet**: 10.0.0.0/24 (contains NAT Gateway only)
- **App Subnet**: 10.0.1.0/24 (Linux app + Windows servers)
- **DB Subnet**: 10.0.2.0/24 (PostgreSQL server)
- **NAT Gateway**: Provides internet access for private subnets

### Security
- All instances use IMDSv2 (enforced, more secure)
- Security groups allow SSH and RDP from anywhere (restrict in production!)
- Database access restricted to app subnet only
- S3 bucket has versioning and 7-day retention on old versions

## Cleanup

To destroy all resources:
```bash
terraform destroy
```

⚠️ **WARNING**: This will delete all instances, databases, and the S3 bucket. Backup any important data first!

## Cost Estimation

Using AWS Pricing Calculator (as of 2024):
- **t3.medium**: ~$0.042/hour (app + db)
- **t3.small**: ~$0.026/hour (windows)
- **NAT Gateway**: ~$0.045/GB processed + ~$0.32/hour
- **S3 Storage**: ~$0.023/GB/month
- **Data Transfer**: Free within region, ~$0.09/GB out of region

**Estimated monthly cost**: $150-200 (with continuous running and typical usage)

## Troubleshooting

### Can't connect via EC2 Instance Connect
- Ensure instance has correct IAM role (EC2InstanceConnect policy)
- Check security group allows port 22 (SSH)
- Verify instance is in running state

### PostgreSQL connection fails
- Check if db instance is fully running (give it 2-3 minutes after launch)
- Verify app server can ping db server: `ping 10.0.2.10`
- Check DB security group allows 5432 from 10.0.1.0/24
- Verify cloud-init script ran: `cloud-init status` on db instance

### Windows instance won't connect
- Ensure Systems Manager Agent is running (it's default on Amazon Windows AMI)
- Check IAM role has SSM permissions
- Windows startup can take 5+ minutes

## Next Steps

1. Test database connectivity from app server to db server
2. Deploy your application to the app server
3. Configure CloudWatch Logs for monitoring
4. Set up automated backups for critical data
5. Review and tighten security group rules for production use

## Support

For issues or questions:
- Check [AWS documentation](https://docs.aws.amazon.com/)
- Review [Terraform AWS provider documentation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)
- Compare with the original Azure deployment in parent folder's `tflab`
