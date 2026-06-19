# Azure vs AWS - Architecture Mapping

## Service Mapping

| Azure Service | Azure Resource | AWS Equivalent | AWS Resource | Notes |
|---|---|---|---|---|
| **Compute** | Virtual Machine | EC2 Instance | `aws_instance` | Same OS images available |
| **Networking** | Virtual Network | VPC | `aws_vpc` | Similar CIDR concepts |
| **Subnets** | Subnet | Subnet | `aws_subnet` | Same functionality |
| **Network Access** | Network Security Group | Security Group | `aws_security_group` | Rules are very similar |
| **Public Access** | Azure Bastion | EC2 Instance Connect | `aws_ec2_instance_connect` | Bastion no longer needed |
| **Internet Access** | NAT Gateway | NAT Gateway | `aws_nat_gateway` | Nearly identical |
| **Storage** | Storage Account | S3 Bucket | `aws_s3_bucket` | Different service model (object vs blob) |
| **Logging** | Boot Diagnostics | CloudWatch Logs | `aws_cloudwatch_log_group` | Better integrated in AWS |
| **VM Auto-Shutdown** | Dev Test Labs Schedule | EventBridge + Lambda | (Removed for cost) | Removed per requirements |
| **Identity & Access** | Azure AD / RBAC | IAM | `aws_iam_role` | More granular in AWS |

## Configuration Differences

### Resource Naming
- **Azure**: `{resource-type}-{purpose}-{region}` (often constrained)
  ```
  rg-ailab-sathish
  vnet-ailab
  nsg-app
  ```
- **AWS**: Name tags + resource prefix for uniqueness
  ```
  vpc-ailab-sathish
  sg-app-sathish (auto-generated prefix for safety)
  ec2-app-sathish (via tags)
  ```

### Instance Types
| Azure | Size | AWS Equivalent | Size | Notes |
|---|---|---|---|---|
| Standard_B2ms | 2 vCPU, 8 GB RAM | t3.medium | 2 vCPU, 4 GB RAM | t3 is burstable, slightly less memory |
| Standard_B2s | 2 vCPU, 4 GB RAM | t3.small | 2 vCPU, 2 GB RAM | Good for non-critical workloads |

### Networking

**Azure Approach**:
- Virtual Network with explicit subnets
- Network Security Groups with allow/deny rules
- Azure Bastion for secure access
- Static private IPs
```
rg-ailab-sathish (Resource Group)
├── vnet-ailab
    ├── snet-app (10.0.1.0/24)
    ├── snet-db (10.0.2.0/24)
    └── AzureBastionSubnet (10.0.3.0/27)
```

**AWS Approach**:
- VPC with public/private subnets
- Security Groups (stateful, more like firewalls)
- EC2 Instance Connect (no Bastion needed)
- Dynamic IPs via DHCP (though can be static)
```
vpc-ailab-sathish (10.0.0.0/16)
├── subnet-public (10.0.0.0/24)
│   └── NAT Gateway
├── subnet-app (10.0.1.0/24)
└── subnet-db (10.0.2.0/24)
```

### Security

**Azure NSG Example**:
```hcl
security_rule {
  name                       = "AllowPostgres"
  priority                   = 100
  direction                  = "Inbound"
  access                     = "Allow"
  protocol                   = "Tcp"
  source_address_prefix      = "10.0.1.0/24"
  destination_address_prefix = "*"
  destination_port_range     = "5432"
}
```

**AWS Security Group Equivalent**:
```hcl
resource "aws_vpc_security_group_ingress_rule" "db_postgres" {
  security_group_id = aws_security_group.db.id
  description       = "PostgreSQL from app subnet"
  from_port         = 5432
  to_port           = 5432
  ip_protocol       = "tcp"
  cidr_ipv4         = "10.0.1.0/24"
}
```

**Key Differences**:
- AWS security groups are stateful (no explicit egress rules needed for responses)
- AWS uses separate ingress/egress rules (Azure is more granular with direction)
- AWS requires explicit outbound rules to deny all (default allow)
- AWS supports both resource-based and VPC rules

### Access Methods

| Method | Azure | AWS |
|--------|-------|-----|
| Console | Azure Bastion (required for private VMs) | EC2 Instance Connect (built-in) |
| CLI | `az vm run-command` | `aws ec2-instance-connect send-ssh-public-key` or `aws ssm start-session` |
| Protocol | RDP/SSH via Bastion | RDP/SSH via Instance Connect or Session Manager |
| No Public IP? | Requires Bastion | Can still use Instance Connect |
| Windows Access | RDP via Bastion | Session Manager (SSM) or RDP |

### Storage

**Azure**:
```hcl
resource "azurerm_storage_account" "lab" {
  account_tier             = "Standard"
  account_replication_type = "LRS"
  account_kind             = "StorageV2"
  blob_properties {
    delete_retention_policy { days = 7 }
  }
}
```

**AWS** (S3):
```hcl
resource "aws_s3_bucket" "lab" { }

resource "aws_s3_bucket_versioning" "lab" {
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "lab" {
  rule {
    noncurrent_version_expiration { noncurrent_days = 7 }
  }
}
```

### Logging & Diagnostics

**Azure**:
- Stores boot diagnostics in Storage Account (blob)
- No native log aggregation per instance
- Manual CloudWatch equivalent via Azure Monitor

**AWS**:
- CloudWatch Logs (centralized logging)
- CloudWatch Agent deployed on instances
- Native metrics and alarms
- Log retention managed per log group

### Tags & Metadata

**Azure**:
```hcl
tags = {
  owner = "training"
}
```

**AWS** (more flexible):
```hcl
tags = merge(
  local.common_tags,
  { Name = "vpc-ailab-sathish" }
)
# Allows Name tag + other tags
```

## Cost Comparison

### Monthly Estimate (Continuous Running)

| Component | Azure | AWS | Difference |
|-----------|-------|-----|-----------|
| 2x B2ms VMs | ~$60 | ~$60 (t3.medium) | Similar |
| 1x B2s VM | ~$25 | ~$18 (t3.small) | AWS cheaper |
| Bastion | ~$4 | $0 (Instance Connect) | AWS wins |
| NAT Gateway | ~$32 | ~$32 | Similar |
| Storage (100GB) | ~$2 | ~$2.30 | Similar |
| **Total** | **~$123** | **~$112** | **~10% cheaper** |

**Notes**:
- Azure pricing varies by region
- AWS t3 instances are cheaper but burstable (may hit performance limits)
- NAT Gateway data transfer charges can be significant
- Reserved Instances/Savings Plans reduce costs significantly for long-term

## Migration Checklist

- [x] Converted Azure Resource Group concept to AWS tags
- [x] Migrated VNet to VPC with proper subnet layout
- [x] Replaced NSGs with Security Groups
- [x] Removed Bastion, added Instance Connect
- [x] Migrated Linux and Windows VMs to EC2
- [x] Added IAM roles for permissions
- [x] Replaced Storage Account with S3
- [x] Added CloudWatch Logs for diagnostics
- [x] Removed auto-shutdown (per requirements)
- [x] Kept same OS versions and PostgreSQL setup

## Post-Migration Checklist

- [ ] Test SSH/RDP access via Instance Connect
- [ ] Verify PostgreSQL connectivity from app to db server
- [ ] Configure CloudWatch Agent on instances
- [ ] Set up CloudWatch alarms for monitoring
- [ ] Test database backup/recovery procedures
- [ ] Review and tighten security groups for production
- [ ] Set up auto-scaling if needed
- [ ] Configure automated backups using AWS Backup
- [ ] Document any custom configurations
- [ ] Perform load and failover testing

## FAQ

**Q: Why no Bastion in AWS?**
A: EC2 Instance Connect provides secure, ephemeral SSH access without maintaining a Bastion host. More secure and lower cost.

**Q: Can I keep static IP addresses?**
A: Yes, but it's not AWS-native. DHCP with DNS is recommended. You can assign fixed private IPs at the ENI level if needed.

**Q: Is Windows Server 2022 available?**
A: Yes, via Amazon's official AMI. User is `Administrator`. Pricing includes Windows licensing.

**Q: Can I use Reserved Instances?**
A: Yes! Purchasing RIs for 1-3 years provides 30-70% discount. Good for long-term environments.

**Q: How do I monitor costs?**
A: Use AWS Cost Explorer, set up billing alerts, and review the Cost Anomaly Detection feature.

**Q: Can I migrate data from Azure to AWS?**
A: Yes, use AWS DataSync, S3 Transfer Acceleration, or AWS Database Migration Service (DMS) for the database.
