# AWS Terraform Lab - Best Practices & Troubleshooting

## Best Practices for AWS Infrastructure

### 1. Security Best Practices

#### ✅ Implemented in This Configuration:
- **IMDSv2 Enforcement**: Instances use IMDSv2 which requires authentication (more secure than IMDSv1)
- **IAM Roles**: Instances use roles instead of hard-coded credentials
- **Security Groups**: Restrictive ingress rules, explicit egress rules
- **No SSH Keys in Code**: Using EC2 Instance Connect (ephemeral credentials)
- **VPC Isolation**: Private subnets with NAT Gateway for internet access

#### 🔒 Additional Security Recommendations:
```hcl
# 1. Enable VPC Flow Logs (for monitoring)
resource "aws_flow_log" "vpc" {
  iam_role_arn = aws_iam_role.vpc_flow_logs.arn
  log_destination = aws_cloudwatch_log_group.vpc_flow_logs.arn
  traffic_type = "ALL"
  vpc_id = aws_vpc.lab.id
}

# 2. Enable AWS Config for compliance monitoring
# 3. Use AWS Secrets Manager for sensitive passwords
# 4. Enable EBS encryption by default
# 5. Enable S3 bucket encryption
# 6. Use HTTPS/TLS for all communications
# 7. Implement least privilege IAM policies
```

### 2. Operational Best Practices

#### Infrastructure as Code (IaC) Standards:
```hcl
# Use workspaces for different environments
terraform workspace new production
terraform workspace new staging
terraform workspace select production

# Use remote state (not local):
# Store state in S3 with versioning and DynamoDB locking
terraform {
  backend "s3" {
    bucket         = "my-terraform-state"
    key            = "ailab/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "terraform-locks"
  }
}

# Use variable files for different environments
# terraform apply -var-file="production.tfvars"
```

#### Naming Conventions:
```hcl
# Use consistent prefixes
variable "environment_prefix" {
  type = string
  default = "ailab"  # Keep short but meaningful
}

# All resources follow: {type}-{purpose}-{environment}-{region}
name_prefix = "${var.environment_prefix}-app-${var.environment}-${var.aws_region}"
```

### 3. Cost Optimization

#### Instance Sizing:
- **t3 instances**: Good for variable workloads, CPU credits system
- **Consider**: Use `t3.medium` only if you need sustained CPU
- **Alternative**: `t4g` instances (Graviton2, ~20% cheaper)

#### Cost-Saving Tips:
```bash
# 1. Use AWS Compute Optimizer
aws compute-optimizer get-ec2-instance-recommendations

# 2. Enable detailed monitoring only when needed
# 3. Use EBS gp3 instead of gp2 (better value)
# 4. Set up AWS Budgets and Cost Anomaly Detection
# 5. Use Savings Plans (31-72% discount)
# 6. Right-size instances based on actual usage
```

#### Estimated Cost Reduction Strategies:
| Strategy | Potential Savings |
|----------|---|
| 1-year Reserved Instances | 25-30% |
| 3-year Reserved Instances | 40-50% |
| Compute Savings Plans | 30-40% |
| Spot Instances (non-critical) | 70-90% |
| Using t4g instead of t3 | ~20% |

### 4. Monitoring & Observability

#### CloudWatch Metrics (Built-in):
```bash
# Query metrics
aws cloudwatch get-metric-statistics \
  --namespace AWS/EC2 \
  --metric-name CPUUtilization \
  --dimensions Name=InstanceId,Value=i-xxxxx \
  --start-time 2024-01-01T00:00:00Z \
  --end-time 2024-01-02T00:00:00Z \
  --period 300 \
  --statistics Average,Maximum
```

#### Deploy CloudWatch Agent:
```bash
# On EC2 instance:
wget https://s3.amazonaws.com/amazoncloudwatch-agent/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb
sudo dpkg -i -E ./amazon-cloudwatch-agent.deb

# Configure and start:
sudo /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config \
  -m ec2 \
  -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
```

#### Recommended CloudWatch Alarms:
```bash
# High CPU utilization
aws cloudwatch put-metric-alarm \
  --alarm-name high-cpu-alarm \
  --alarm-description "Alert if CPU > 80%" \
  --metric-name CPUUtilization \
  --namespace AWS/EC2 \
  --statistic Average \
  --period 300 \
  --threshold 80 \
  --comparison-operator GreaterThanThreshold \
  --evaluation-periods 2

# Low disk space (requires CloudWatch Agent)
# Network issues
# Database connection errors
```

## Troubleshooting Guide

### Common Issues & Solutions

#### 1. Can't Connect via EC2 Instance Connect

**Symptom**: "Unable to connect" error in AWS Console

**Diagnosis**:
```bash
# Check instance has correct IAM role:
aws ec2 describe-instances --instance-ids i-xxxxx \
  --query 'Reservations[0].Instances[0].IamInstanceProfile'

# Check instance is running:
aws ec2 describe-instances --instance-ids i-xxxxx \
  --query 'Reservations[0].Instances[0].State'

# Check security group rules:
aws ec2 describe-security-groups --group-ids sg-xxxxx
```

**Solutions**:
```hcl
# 1. Verify IAM role has EC2InstanceConnect policy:
resource "aws_iam_role_policy_attachment" "ec2_instance_connect" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/EC2InstanceConnect"
}

# 2. Ensure security group allows SSH (port 22):
resource "aws_vpc_security_group_ingress_rule" "ssh" {
  from_port   = 22
  to_port     = 22
  ip_protocol = "tcp"
  cidr_ipv4   = "0.0.0.0/0"
}

# 3. Verify instance is fully started (wait 2-3 minutes)

# 4. Check instance metadata:
aws ec2 describe-instances --instance-ids i-xxxxx --output table
```

#### 2. PostgreSQL Connection Fails

**Symptom**: `psql: could not connect to server: Connection refused`

**Common Causes**:

| Cause | Check | Fix |
|-------|-------|-----|
| PostgreSQL not running | `sudo systemctl status postgresql` | `sudo systemctl start postgresql` |
| Wrong IP address | `hostname -I` on DB server | Update connection string |
| DB instance still starting | Check AWS Console | Wait 3-5 minutes |
| Security group blocks traffic | `aws ec2 describe-security-groups --group-ids sg-db` | Allow 5432 from app subnet |
| DB not listening on network | Check `postgresql.conf` | Verify cloud-init ran |
| Wrong credentials | Check `cloud-init-db.yaml` | User: `labuser`, Password: `Lab@2024!` |

**Verification Steps**:
```bash
# From app server, test connectivity:
nc -zv 10.0.2.10 5432  # Should show "succeeded"

# Check PostgreSQL logs:
sudo tail -50 /var/log/postgresql/postgresql-14-main.log

# Test connection:
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT version();"

# Check pg_hba.conf:
sudo cat /etc/postgresql/14/main/pg_hba.conf | grep labdb
```

#### 3. Terraform Apply Fails

**Symptom**: `Error: creating EC2 Instance`

**Common Causes**:

```hcl
# 1. AMI not available in region:
# Solution: Check data.aws_ami filters match your region
aws ec2 describe-images --owners 099720109477 \
  --region us-east-1 \
  --filters "Name=name,Values=ubuntu/images/*22.04*"

# 2. Instance type not available in AZ:
# Solution: Try different instance type or AZ

# 3. VPC or subnet issues:
# Solution: Verify VPC CIDR doesn't conflict with corporate network

# 4. IAM permissions missing:
# Solution: Check user/role has ec2:*, iam:*, s3:* permissions
```

**Recovery**:
```bash
# Check Terraform state for partially created resources:
terraform state list

# Remove problematic resource:
terraform state rm aws_instance.app

# Try applying again:
terraform apply
```

#### 4. Windows Instance Won't Start RDP

**Symptom**: Can't connect to Windows via RDP

**Diagnosis**:
```bash
# Check if instance has Systems Manager access:
aws ssm describe-instance-information \
  --filters "Key=tag:Name,Values=ec2-win*"

# Get Windows password (requires key pair):
# Note: Our config uses password auth instead

# Check RDP port (should be 3389):
aws ec2 describe-security-groups --group-ids sg-app-xxxxx \
  --query 'SecurityGroupRules[?FromPort==3389]'
```

**Solutions**:
```bash
# 1. Use Systems Manager Session Manager instead:
aws ssm start-session --target i-xxxxx

# 2. Verify security group allows RDP:
# Should allow 3389 from your IP

# 3. Wait for instance status checks to pass:
aws ec2 describe-instance-status --instance-ids i-xxxxx

# 4. Check Windows logs (via Systems Manager):
aws ssm start-session --target i-xxxxx
# Then run: Get-EventLog -LogName System -Newest 20
```

#### 5. High Data Transfer Charges

**Symptom**: Unexpected AWS bill with data transfer charges

**Common Causes**:
- NAT Gateway data processing (~$0.045/GB)
- Cross-region data transfer (~$0.02/GB)
- Large logs going to S3

**Optimization**:
```hcl
# 1. Use VPC endpoints for S3 (avoid NAT):
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.lab.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  route_table_ids   = [aws_route_table.private.id]
}

# 2. Use CloudWatch Logs instead of forwarding to S3:
# 3. Compress logs before storing
# 4. Set S3 lifecycle policies
# 5. Use S3 Intelligent-Tiering
```

#### 6. Terraform State Lock

**Symptom**: `Error: Error acquiring the lock`

**Cause**: Previous terraform operation didn't complete

**Solution**:
```bash
# Check lock:
aws dynamodb scan --table-name terraform-locks

# Force unlock (only if you're sure):
terraform force-unlock <LOCK_ID>

# Or delete manually:
aws dynamodb delete-item --table-name terraform-locks \
  --key '{"LockID":{"S":"ailab/terraform.tfstate"}}'
```

### Debugging Commands Cheat Sheet

```bash
# Infrastructure
aws ec2 describe-instances --region us-east-1 --output table
aws ec2 describe-security-groups --region us-east-1 --output table
aws ec2 describe-vpcs --region us-east-1 --output table

# Networking
aws ec2 describe-nat-gateways --region us-east-1 --output table
aws ec2 describe-route-tables --region us-east-1 --output table

# IAM
aws iam list-roles | grep ec2-ailab

# S3
aws s3 ls | grep ailab
aws s3api head-bucket --bucket <bucket-name>

# CloudWatch
aws logs describe-log-groups --log-group-name-prefix "/aws/ec2"
aws logs tail "/aws/ec2/ailab/" --follow

# Systems Manager
aws ssm describe-instance-information --region us-east-1

# Cost & Billing
aws ce get-cost-and-usage --time-period Start=2024-01-01,End=2024-01-31 \
  --granularity DAILY --metrics BlendedCost --group-by Type=SERVICE
```

## Performance Tuning

### t3 Instance CPU Credits

The t3 instances in this setup use a burstable performance model:
- **Baseline**: 20% CPU utilization for unlimited duration
- **Burst**: Can use accumulated CPU credits for higher utilization
- **Monitor**: Check CPU credit balance in CloudWatch

```bash
# Monitor CPU credits:
aws cloudwatch get-metric-statistics \
  --namespace AWS/EC2 \
  --metric-name CPUCreditBalance \
  --dimensions Name=InstanceId,Value=i-xxxxx \
  --start-time 2024-01-01T00:00:00Z \
  --end-time 2024-01-02T00:00:00Z \
  --period 300 \
  --statistics Average
```

### Disk I/O Optimization

```hcl
# Use GP3 instead of GP2 (already configured):
root_block_device {
  volume_type = "gp3"  # ← Better performance/cost
  # vs "gp2" = older standard
  
  # GP3 specific tuning:
  iops      = 3000   # Baseline
  throughput = 125   # MB/s baseline
}

# Can be increased if needed:
# iops up to 16,000
# throughput up to 1,000 MB/s
```

## Disaster Recovery

### Automated Backups

```hcl
# Create snapshots daily
resource "aws_dlm_lifecycle_policy" "ebs_backups" {
  description        = "Daily EBS snapshots"
  execution_role_arn = aws_iam_role.dlm_role.arn
  state              = "ENABLED"
  
  policy_details {
    policy_type = "EBS_SNAPSHOT_MANAGEMENT"
    
    schedule {
      name = "Daily Snapshot"
      
      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["03:00"]
      }
      
      retain_rule {
        count = 7  # Keep 7 days of snapshots
      }
      
      tags_to_add = {
        Name        = "daily-snapshot"
        Environment = "lab"
      }
    }
  }
}
```

### Database Backups

```bash
# Manual PostgreSQL backup:
ssh -i key.pem ec2-user@app-server-ip

# From app server, connect and backup:
pg_dump -h 10.0.2.10 -U labuser -d labdb > labdb_backup.sql

# Store in S3:
aws s3 cp labdb_backup.sql s3://ailab-bucket/backups/

# Restore from backup:
psql -h 10.0.2.10 -U labuser -d labdb < labdb_backup.sql
```

## Next Steps & Recommendations

1. **Implement CloudWatch Alarms**: Monitor CPU, disk, network, database connections
2. **Setup Log Aggregation**: Forward logs to CloudWatch or centralized logging solution
3. **Configure Backup Strategy**: Implement automated snapshots and database backups
4. **Security Hardening**: 
   - Restrict SSH/RDP to specific IPs
   - Enable AWS GuardDuty for threat detection
   - Use AWS Security Hub for compliance monitoring
5. **Cost Management**:
   - Enable AWS Compute Optimizer
   - Set up billing alerts
   - Evaluate Reserved Instances or Savings Plans
6. **Performance Testing**:
   - Load test the app server
   - Stress test the database
   - Monitor under load conditions
7. **Documentation**:
   - Document any custom configurations
   - Maintain runbooks for common operations
   - Update this guide with lessons learned

