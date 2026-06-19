# Azure Network Post-Deployment Readiness Checklist
**Lab Environment:** tflab (Terraform-provisioned)  
**Participant:** sathish | **Date:** Pre-Validation  
**Network Engineer Sign-off:** _________________ | **Date:** _________

---

## EXECUTIVE SUMMARY
This checklist validates network layer security, connectivity, and operational readiness for a three-tier Azure environment with Bastion-only access. All checks are sequential; SECURITY validations must PASS before CONNECTIVITY tests.

---

## SECURITY CHECKS

### Check 1: NSG - App Subnet Inbound Rules Locked to Bastion
**Category:** SECURITY | **Priority:** CRITICAL  
**Check:** Verify NSG (nsg-app) allows SSH/RDP only from Bastion subnet (10.0.3.0/27)

**Commands:**
```bash
# Retrieve app NSG rules
az network nsg rule list \
  --resource-group rg-ailab-sathish \
  --nsg-name nsg-app \
  --query "[?direction=='Inbound'].{name:name, protocol:protocol, sourcePort:sourcePortRange, destPort:destinationPortRange, sourcePrefix:sourceAddressPrefix, destPrefix:destinationAddressPrefix, access:access, priority:priority}" \
  --output table
```

**Expected Result:**
```
Name       Protocol  SourcePort  DestPort  SourcePrefix    DestPrefix  Access  Priority
---------  --------  ----------  --------  ---------------  ----------  ------  --------
AllowSSH   Tcp       *           22        10.0.3.0/27      *           Allow   100
AllowRDP   Tcp       *           3389      10.0.3.0/27      *           Allow   110
```
No other inbound rules permitting ports 22/3389.

**Tower Note:** Network isolation is the foundation of zero-trust architecture. Port 22/3389 exposed to internet or broader subnets creates direct attack surface. Bastion-only access enforces jump-host pattern, enabling audit logs and session recording without public endpoints.

---

### Check 2: NSG - DB Subnet Inbound Rules Restrict PostgreSQL Source
**Category:** SECURITY | **Priority:** CRITICAL  
**Check:** Verify NSG (nsg-db) allows PostgreSQL (port 5432) only from app subnet (10.0.1.0/24)

**Commands:**
```bash
# Retrieve db NSG rules
az network nsg rule list \
  --resource-group rg-ailab-sathish \
  --nsg-name nsg-db \
  --query "[?direction=='Inbound'].{name:name, protocol:protocol, sourcePrefix:sourceAddressPrefix, destPort:destinationPortRange, access:access}" \
  --output table
```

**Expected Result:**
```
Name              Protocol  SourcePrefix  DestPort  Access
----------------  --------  -------  -------  ------
AllowPostgres     Tcp       10.0.1.0/24   5432      Allow
```
No direct PostgreSQL access from Bastion or other subnets.

**Tower Note:** Database tier isolation prevents lateral movement if app tier is compromised. Restricting port 5432 source to app subnet enforces segmentation and prevents direct database access from administrative interfaces.

---

### Check 3: NSG - Verify No Unrestricted Outbound Rules
**Category:** SECURITY | **Priority:** HIGH  
**Check:** Confirm NSGs don't have overly permissive outbound rules (>default deny pattern)

**Commands:**
```bash
# Check app NSG outbound rules
az network nsg rule list \
  --resource-group rg-ailab-sathish \
  --nsg-name nsg-app \
  --query "[?direction=='Outbound']" \
  --output json

# Check db NSG outbound rules
az network nsg rule list \
  --resource-group rg-ailab-sathish \
  --nsg-name nsg-db \
  --query "[?direction=='Outbound']" \
  --output json
```

**Expected Result:**
- Empty array `[]` or only explicit deny rules (deny-all default behavior)
- If rules exist, verify they're restricted to required services (not `*` source/dest)

**Tower Note:** Egress filtering prevents data exfiltration and command-control callback channels. Default-deny outbound forces intentional allow rules, reducing blast radius of compromised VMs.

---

### Check 4: VM Network Interfaces - Accelerated Networking Status
**Category:** SECURITY / PERFORMANCE | **Priority:** MEDIUM  
**Check:** Verify NICs support Accelerated Networking (required for security appliances, monitoring)

**Commands:**
```bash
# Check each NIC for Accelerated Networking capability
az network nic list \
  --resource-group rg-ailab-sathish \
  --query "[].{name:name, vmSize:virtualMachine.id, acceleratedNetworking:enableAcceleratedNetworking}" \
  --output table
```

**Expected Result:**
```
Name       VmSize              AcceleratedNetworking
---------  ------------------  ----------
nic-app    Standard_B2ms       true
nic-db     Standard_B2ms       true
nic-win    Standard_B2s        true
```

**Tower Note:** Accelerated Networking provides DPDK-based packet processing, reducing CPU overhead. Essential for DDoS mitigation, IDS/IPS, and high-throughput monitoring without compromising VM performance.

---

### Check 5: Azure Bastion - Verify Secure Configuration
**Category:** SECURITY / CONNECTIVITY | **Priority:** CRITICAL  
**Check:** Confirm Bastion deployment is Basic SKU, in correct subnet, with public IP

**Commands:**
```bash
# Retrieve Bastion configuration
az network bastion list \
  --resource-group rg-ailab-sathish \
  --query "[].{name:name, sku:sku.name, subnet:ipConfigurations[0].subnet.id, publicIp:ipConfigurations[0].publicIpAddress.id}" \
  --output table

# Get Bastion public IP details
az network public-ip show \
  --resource-group rg-ailab-sathish \
  --name pip-bastion \
  --query "{ipAddress:ipAddress, sku:sku.name, allocationMethod:publicIpAllocationMethod}" \
  --output json
```

**Expected Result:**
```
Name              Sku     Subnet                              PublicIp
-----------       -------  ------  ------
bastion-ailab     Basic   /subscriptions/.../AzureBastionSubnet  /subscriptions/.../pip-bastion

{
  "ipAddress": "<static-ip>",
  "sku": "Standard",
  "allocationMethod": "Static"
}
```
- Bastion SKU: Basic (as specified)
- Public IP: Static allocation (prevents DNS drift)
- Subnet: AzureBastionSubnet (10.0.3.0/27) — exact name required by Azure

**Tower Note:** Azure Bastion eliminates public IPs on compute VMs, removes SSH/RDP exposure, and provides centralized jump-host logging. Static IP prevents Bastion DNS flapping during scale events. Basic SKU is audit-compliant for this scale.

---

### Check 6: Private Link DNS Resolution - VNet Integration
**Category:** SECURITY | **Priority:** MEDIUM  
**Check:** Verify VNet DNS configuration for Azure-managed services (Storage, KeyVault future integration)

**Commands:**
```bash
# Check VNet DNS settings
az network vnet show \
  --resource-group rg-ailab-sathish \
  --name vnet-ailab \
  --query "{dhcpOptions:dhcpOptions, tags:tags}" \
  --output json
```

**Expected Result:**
```json
{
  "dhcpOptions": {
    "dnsServers": []  // Empty = Azure default DNS (168.63.129.16)
  },
  "tags": {"owner": "training"}
}
```
- DHCP options empty (uses Azure DNS 168.63.129.16)
- Private DNS zones configured for future Storage/KeyVault endpoints

**Tower Note:** Azure DNS resolver enables Private Endpoint connectivity without public IP exposure. Critical for future compliance: customers can't reach Storage/KeyVault via public Internet from this VNet once Private Links are enforced.

---

## CONNECTIVITY CHECKS

### Check 7: VM Network Interface - Static IP Assignment Verification
**Category:** CONNECTIVITY | **Priority:** CRITICAL  
**Check:** Confirm all VMs have correct static private IPs as per architecture

**Commands:**
```bash
# Retrieve all NIC private IPs
az network nic list \
  --resource-group rg-ailab-sathish \
  --query "[].{nic:name, vmName:virtualMachine.id | split('/')[8], subnet:ipConfigurations[0].subnet.id | split('/')[10], privateIp:ipConfigurations[0].privateIpAddress, allocationMethod:ipConfigurations[0].privateIpAllocationMethod}" \
  --output table

# Detailed IP info per VM
for vm in vm-app vm-db vm-win; do
  echo "=== $vm ==="
  az vm show --resource-group rg-ailab-sathish --name $vm \
    --query "networkProfile.networkInterfaces[0].id" -o tsv | \
    xargs -I {} az network nic ip-config list \
      --resource-group rg-ailab-sathish \
      --nic-name $(echo {} | rev | cut -d'/' -f1 | rev) \
      --query "[].{ipAddress:privateIpAddress, subnet:subnet.id | split('/')[10]}" \
      --output table
done
```

**Expected Result:**
```
Nic        VmName   Subnet   PrivateIp    AllocationMethod
---------  -------  -------  -----------  ----------------
nic-app    vm-app   snet-app 10.0.1.10    Static
nic-db     vm-db    snet-db  10.0.2.10    Static
nic-win    vm-win   snet-app 10.0.1.20    Static

=== vm-app ===
IpAddress    Subnet
-----------  -------
10.0.1.10    snet-app

=== vm-db ===
IpAddress    Subnet
-----------  -------
10.0.2.10    snet-db

=== vm-win ===
IpAddress    Subnet
-----------  -------
10.0.1.20    snet-app
```

**Tower Note:** Static IP assignment is mandatory for production workloads — DNS records, firewall rules, and backup policies depend on consistent IP. Dynamic allocation causes routing drift and breaks monitoring baselines.

---

### Check 8: Subnet Route Table - Verify No Custom Routes Breaking Default Behavior
**Category:** CONNECTIVITY | **Priority:** HIGH  
**Check:** Confirm subnets use default system routes (no unexpected UDRs or black holes)

**Commands:**
```bash
# Check app subnet effective routes
az network nic show-effective-route-table \
  --resource-group rg-ailab-sathish \
  --name nic-app \
  --output table

# Check db subnet effective routes
az network nic show-effective-route-table \
  --resource-group rg-ailab-sathish \
  --name nic-db \
  --output table

# Check Bastion NIC routes
az network nic show-effective-route-table \
  --resource-group rg-ailab-sathish \
  --name $(az network bastion list --resource-group rg-ailab-sathish --query "[0].ipConfigurations[0].id" -o tsv | sed 's|.*nics/\([^/]*\)/.*|\1|') \
  --output table
```

**Expected Result:**
```
Source    State    AddressPrefix       NextHopType       NextHopIpAddress
--------  -------  ----------------    --------          --------
System    Active   10.0.0.0/16         VnetLocal         
System    Active   0.0.0.0/0           Internet          
```
- VNetLocal (10.0.0.0/16): routes internally via VNet backbone
- Internet (0.0.0.0/0): default gateway for Internet egress
- No custom route tables overriding VNet routes

**Tower Note:** Misconfigured UDRs (User-Defined Routes) silently break East-West connectivity. VNetLocal must have highest priority (System source); if overridden, app-to-db communication fails without error messages in packet captures.

---

### Check 9: Cross-Subnet Connectivity - Ping Test (App → DB)
**Category:** CONNECTIVITY | **Priority:** CRITICAL  
**Check:** Verify Layer 3 reachability between app tier and database tier

**Commands:**
```bash
# From vm-app (via Bastion session), test connectivity to vm-db
# Step 1: Connect to vm-app via Bastion in portal, or use az bastion ssh
az bastion ssh \
  --name bastion-ailab \
  --resource-group rg-ailab-sathish \
  --target-resource-id $(az vm show --resource-group rg-ailab-sathish --name vm-app -d --query id -o tsv) \
  --auth-type password \
  --username labadmin

# (Inside vm-app session)
ping -c 4 10.0.2.10
echo "Exit: $?"
```

**Expected Result:**
```
PING 10.0.2.10 (10.0.2.10) 56(84) bytes of data.
64 bytes from 10.0.2.10: icmp_seq=1 ttl=64 time=2.1 ms
64 bytes from 10.0.2.10: icmp_seq=2 ttl=64 time=1.9 ms
64 bytes from 10.0.2.10: icmp_seq=3 ttl=64 time=2.0 ms
64 bytes from 10.0.2.10: icmp_seq=4 ttl=64 time=1.8 ms

--- 10.0.2.10 statistics ---
4 packets transmitted, 4 received, 0% packet loss, time 3004ms

Exit: 0
```
All packets received, 0% loss, latency 1-3ms typical for same region.

**Tower Note:** ICMP ping is Layer 3 reachability baseline. If ping fails, NSG or network topology is broken before application layer is tested. TTL (Time-To-Live) of 64 indicates Azure backbone (not exceeding hops). Loss indicates congestion or NSG drops.

---

### Check 10: PostgreSQL Port Connectivity (App → DB)
**Category:** CONNECTIVITY | **Priority:** CRITICAL  
**Check:** Verify TCP port 5432 (PostgreSQL) is reachable from app tier

**Commands:**
```bash
# From vm-app (via Bastion), test PostgreSQL port reachability
az bastion ssh \
  --name bastion-ailab \
  --resource-group rg-ailab-sathish \
  --target-resource-id $(az vm show --resource-group rg-ailab-sathish --name vm-app -d --query id -o tsv) \
  --auth-type password \
  --username labadmin

# (Inside vm-app session)
sudo apt-get update && sudo apt-get install -y netcat-openbsd

nc -zv -w 5 10.0.2.10 5432
echo "TCP Port Status: $?"
```

**Expected Result:**
```
Connection to 10.0.2.10 5432 port [tcp/postgresql] succeeded!
TCP Port Status: 0
```
Success exit code (0) with "succeeded" message confirms port is open and listening.

**Tower Note:** Port-level connectivity test confirms NSG rule is correctly applied and database service is listening. If ICMP passed but TCP fails, NSG is blocking specific port (rule priority or destination port mismatch). netcat (nc) doesn't require SQL client installation.

---

### Check 11: SSH Access to VMs via Bastion — Baseline Connectivity
**Category:** CONNECTIVITY | **Priority:** HIGH  
**Check:** Confirm SSH/RDP to all VMs is accessible only via Bastion (no direct public access)

**Commands:**
```bash
# Test SSH to vm-app via Bastion
az bastion ssh \
  --name bastion-ailab \
  --resource-group rg-ailab-sathish \
  --target-resource-id $(az vm show --resource-group rg-ailab-sathish --name vm-app -d --query id -o tsv) \
  --auth-type password \
  --username labadmin \
  --command "echo 'SSH Connection Successful' && hostname && uname -a"

# Test RDP to vm-win via Bastion (requires native client or browser)
az network bastion rdp \
  --name bastion-ailab \
  --resource-group rg-ailab-sathish \
  --target-resource-id $(az vm show --resource-group rg-ailab-sathish --name vm-win -d --query id -o tsv) \
  --auth-type password \
  --username labadmin

# Verify NO public IPs are assigned to VMs
az vm list-ip-addresses \
  --resource-group rg-ailab-sathish \
  --query "[].{vmName:virtualMachines[0].name, publicIps:virtualMachines[0].publicIps, privateIps:virtualMachines[0].privateIps}" \
  --output table
```

**Expected Result:**
```
SSH Connection Successful
vm-app
Linux vm-app 5.15.0-1021-azure #26-Ubuntu SMP Fri Nov 11 20:23:53 UTC 2022 x86_64 x86_64 x86_64 GNU/Linux

# VM IP list output:
VmName   PublicIps         PrivateIps
-------  -----             ----------
vm-app   []                ['10.0.1.10']
vm-db    []                ['10.0.2.10']
vm-win   []                ['10.0.1.20']
```
- SSH/RDP session succeeds through Bastion
- Hostname/uname returns correct VM metadata
- **PublicIps: Empty array (no public endpoints)**

**Tower Note:** "No public IPs" is zero-trust requirement. PublicIps array must be empty; if populated, VMs are exposed to Internet scanning, brute-force SSH, and ransomware propagation. Bastion is only approved access path.

---

### Check 12: Bastion Subnet Isolation — Verify No VM Placement
**Category:** CONNECTIVITY / SECURITY | **Priority:** MEDIUM  
**Check:** Confirm AzureBastionSubnet (10.0.3.0/27) contains ONLY Bastion, no VMs or other resources

**Commands:**
```bash
# List all resources in Bastion subnet
az resource list \
  --resource-group rg-ailab-sathish \
  --query "[?contains(id, 'AzureBastionSubnet')].{id:id, type:type, name:name}" \
  --output table

# Alternative: Query NIC assignments to Bastion subnet
az network nic list \
  --resource-group rg-ailab-sathish \
  --query "[?contains(ipConfigurations[0].subnet.id, 'AzureBastionSubnet')].{nicName:name, vmId:virtualMachine.id}" \
  --output table

# Verify Bastion is the only resource in subnet
az network bastion list \
  --resource-group rg-ailab-sathish \
  --query "[].name" \
  --output tsv
```

**Expected Result:**
```
# Bastion subnet resources:
bastion-ailab (and internal Bastion NICs only)

# No other VMs or NICs in Bastion subnet
NicName    VmId
--------   ----
(empty - only Bastion's internal NICs)

# Bastion deployment confirms:
bastion-ailab
```

**Tower Note:** Azure Bastion subnet is reserved; VM placement in /27 subnet wastes CIDR space and violates Azure design pattern. Only 32 IPs total; Bastion requires 5+ for itself. Mixing VMs creates routing conflicts.

---

## MONITORING & OBSERVABILITY CHECKS

### Check 13: Boot Diagnostics Storage Account — Connectivity & Configuration
**Category:** MONITORING | **Priority:** HIGH  
**Check:** Verify VMs are writing diagnostics to Storage account; confirm soft-delete is enabled

**Commands:**
```bash
# Get storage account name from Terraform state or portal
az storage account list \
  --resource-group rg-ailab-sathish \
  --query "[].{name:name, kind:kind, sku:sku.name, tier:sku.tier}" \
  --output table

# Verify storage account has soft-delete enabled
STORAGE_ACCOUNT=$(az storage account list --resource-group rg-ailab-sathish --query "[0].name" -o tsv)

az storage blob service-properties delete-policy show \
  --account-name $STORAGE_ACCOUNT \
  --query "{enabled:enabled, days:retentionDays}" \
  --output json

# Confirm boot diagnostic blobs exist (within 5 min of VM creation)
az storage blob list \
  --account-name $STORAGE_ACCOUNT \
  --container-name "bootdiagnostics-$(az vm list --resource-group rg-ailab-sathish --query '[0].name' -o tsv | cut -c1-9)" \
  --query "[0:5].{name:name, created:properties.creationTime}" \
  --output table
```

**Expected Result:**
```
Storage Account List:
Name                        Kind       Sku              Tier
--                          ------     ----             ----
stailab<random>             StorageV2  Standard_LRS     Hot

Soft-Delete Policy:
{
  "enabled": true,
  "retentionDays": 7
}

Boot Diagnostic Blobs:
Name                                              Created
----                                              -------
BootDiagnostics-vm-app/vm-app.vhd                2024-XX-XX ...
BootDiagnostics-vm-app/serial0.log                2024-XX-XX ...
```

**Tower Note:** Boot diagnostics capture OS-level errors, serial console output, and BIOS-level failures. Standard_LRS (Local Redundant Storage) is sufficient for lab; soft-delete (7-day retention) prevents accidental VM corruption from deleting diagnostic evidence during troubleshooting.

---

### Check 14: VNet Flow Logs — Network Monitoring Baseline
**Category:** MONITORING | **Priority:** MEDIUM  
**Check:** Verify NSG Flow Logs are enabled for traffic analysis (future troubleshooting)

**Commands:**
```bash
# Check if NSG flow logs are enabled (may be optional for lab, but recommended)
az network watcher flow-log list \
  --resource-group rg-ailab-sathish \
  --query "[].{name:name, nsgName:targetResourceId | split('/')[8], enabled:enabled, location:location}" \
  --output table

# If not configured, check Network Watcher status
az network watcher list \
  --resource-group NetworkWatcherRG \
  --query "[?location=='eastus'].{name:name, enabled:provisioning_state}" \
  --output table
```

**Expected Result (Ideal):**
```
Flow Logs Enabled:
Name           NsgName    Enabled    Location
----           -------    -------    --------
nsg-app-log    nsg-app    true       eastus
nsg-db-log     nsg-db     true       eastus
```

**Expected Result (Acceptable for Lab):**
```
Name           NsgName    Enabled    Location
----           -------    -------    --------
(No flow logs configured initially — candidate for Check 15)
```

**Tower Note:** NSG Flow Logs record traffic 5-tuple (source IP, dest IP, source port, dest port, protocol) for forensics. In production, these enable DDoS attack analysis and unauthorized access investigation. Lab-scale can defer until incident response plan is required.

---

### Check 15: Network Interface — Detailed Metrics Availability
**Category:** MONITORING | **Priority:** MEDIUM  
**Check:** Verify NICs expose metrics in Azure Monitor for throughput, packets, drops

**Commands:**
```bash
# Check NIC metrics available in Monitor
az monitor metrics list \
  --resource $(az network nic show --resource-group rg-ailab-sathish --name nic-app --query id -o tsv) \
  --metric "BytesIn" \
  --start-time 2024-01-01T00:00:00Z \
  --interval PT5M \
  --aggregation Total \
  --output table

# List all available NIC metrics
az monitor metrics list-definitions \
  --resource $(az network nic show --resource-group rg-ailab-sathish --name nic-app --query id -o tsv) \
  --query "[].name.value" \
  --output table
```

**Expected Result:**
```
Metric Name Definitions:
BytesIn
BytesOut
PacketsIn
PacketsOut
PacketsInDropped
PacketsOutDropped
BytesSentOnPublicInterface (if public IP existed)
```

**Tower Note:** Packet drop metrics alert to NSG rules blocking traffic, link saturation, or VM network stack exhaustion. Baseline these metrics during normal operation to detect DoS attacks (spike in drops) or misconfigured routes.

---

## BACKUP & DISASTER RECOVERY CHECKS

### Check 16: VM Disk Backup Readiness — Snapshot Capability
**Category:** BACKUP | **Priority:** HIGH  
**Check:** Verify OS and data disks support snapshots (no exclusions, encryption-compatible)

**Commands:**
```bash
# List all disks for VMs and their encryption status
for vm in vm-app vm-db vm-win; do
  echo "=== $vm Disks ==="
  az vm show --resource-group rg-ailab-sathish --name $vm \
    --query "storageProfile.osDisk.{name:name, caching:caching, managedDisk:managedDisk.id}" \
    --output json
  
  # Get OS disk details
  DISK_ID=$(az vm show --resource-group rg-ailab-sathish --name $vm \
    --query "storageProfile.osDisk.managedDisk.id" -o tsv)
  az disk show --ids $DISK_ID \
    --query "{name:name, sku:sku.name, tier:sku.tier, encryption:encryption.type}" \
    --output json
done

# Verify no disks are set to read-only (would prevent snapshotting)
az disk list \
  --resource-group rg-ailab-sathish \
  --query "[].{name:name, readOnly:readOnly, tier:sku.tier}" \
  --output table
```

**Expected Result:**
```
=== vm-app Disks ===
{
  "name": "vm-app_OsDisk_1_xxx",
  "caching": "ReadWrite",
  "managedDisk": {
    "id": "/subscriptions/.../disks/vm-app_OsDisk_1_xxx"
  }
}
{
  "name": "vm-app_OsDisk_1_xxx",
  "sku": "Premium_LRS",
  "tier": "P10",
  "encryption": "EncryptionAtRestWithPlatformKey"
}

Disk List:
Name                  ReadOnly    Tier
----                  --------    ----
vm-app_OsDisk_1_xxx   false       P10
vm-db_OsDisk_1_xxx    false       P10
vm-win_OsDisk_1_xxx   false       S4
```

**Tower Note:** Premium_LRS disks provide higher IOPS than Standard, reducing snapshot overhead. ReadWrite caching on OS disks is standard (data durability handled by Azure). Platform-managed keys are acceptable for lab; production would enforce customer-managed keys (CMK).

---

### Check 17: Cross-Region Disaster Recovery — Geo-Redundancy Planning
**Category:** BACKUP / DISASTER RECOVERY | **Priority:** MEDIUM  
**Check:** Validate current region, storage replication policy, and failover readiness

**Commands:**
```bash
# Confirm deployment region
az resource group show \
  --name rg-ailab-sathish \
  --query "{name:name, location:location}" \
  --output json

# Check storage account replication (LRS vs GRS)
az storage account show \
  --name $(az storage account list --resource-group rg-ailab-sathish --query "[0].name" -o tsv) \
  --query "{name:name, skuName:sku.name, primaryLocation:primaryLocation, secondaryLocation:secondaryLocation}" \
  --output json

# List all resources by region (verify no split regions)
az resource list \
  --resource-group rg-ailab-sathish \
  --query "[].location" | sort | uniq -c
```

**Expected Result:**
```
Region Confirmation:
{
  "name": "rg-ailab-sathish",
  "location": "eastus"
}

Storage Replication:
{
  "name": "stailab...",
  "skuName": "Standard_LRS",
  "primaryLocation": "eastus",
  "secondaryLocation": null
}

Resource Location Summary:
2 eastus
1 eastus
(all resources in single region: eastus)
```

**Tower Note:** LRS (Local Redundant Storage) provides single-region durability; acceptable for lab, non-production. Production would use GRS (Geo-Redundant Storage) for cross-region failover. All resources must be in same region to avoid latency variance and cross-region egress costs.

---

## COMPLIANCE & OPERATIONAL READINESS

### Check 18: Tag Compliance — Verify Ownership & Cost Allocation
**Category:** MONITORING / COMPLIANCE | **Priority:** MEDIUM  
**Check:** Confirm all resources have required tags (owner, environment, cost-center)

**Commands:**
```bash
# List all resources and their tags
az resource list \
  --resource-group rg-ailab-sathish \
  --query "[].{name:name, type:type, tags:tags}" \
  --output json

# Count resources with/without 'owner' tag
TOTAL=$(az resource list --resource-group rg-ailab-sathish --query "length([])") 
TAGGED=$(az resource list --resource-group rg-ailab-sathish --query "[?tags.owner!=null] | length([])")
echo "Resources with 'owner' tag: $TAGGED / $TOTAL"
```

**Expected Result:**
```json
[
  {
    "name": "rg-ailab-sathish",
    "type": "Microsoft.Resources/resourceGroups",
    "tags": {"owner": "training"}
  },
  {
    "name": "vnet-ailab",
    "type": "Microsoft.Network/virtualNetworks",
    "tags": {"owner": "training"}
  }
]

Resources with 'owner' tag: 8 / 8 (100%)
```

**Tower Note:** Tags enable cost allocation, compliance audits, and automation (auto-cleanup of untagged resources). "Owner" tag identifies point-of-contact for incident response and change management.

---

## PERFORMANCE BASELINE CHECKS

### Check 19: VM Network Throughput Baseline — MTU & TCP Window Size
**Category:** PERFORMANCE | **Priority:** MEDIUM  
**Check:** Verify MTU (Maximum Transmission Unit) is optimized, TCP window scaling enabled

**Commands:**
```bash
# Connect to vm-app and check network settings
az bastion ssh \
  --name bastion-ailab \
  --resource-group rg-ailab-sathish \
  --target-resource-id $(az vm show --resource-group rg-ailab-sathish --name vm-app -d --query id -o tsv) \
  --auth-type password \
  --username labadmin \
  --command "ip link show | grep mtu && sysctl -a | grep net.ipv4.tcp"

# Detailed MTU check
az bastion ssh \
  --name bastion-ailab \
  --resource-group rg-ailab-sathish \
  --target-resource-id $(az vm show --resource-group rg-ailab-sathish --name vm-app -d --query id -o tsv) \
  --auth-type password \
  --username labadmin \
  --command "ip link | grep eth0"
```

**Expected Result:**
```
eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500

net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_slow_start_after_idle = 1
net.ipv4.tcp_sack = 1
```
- MTU 1500 (standard Ethernet frame size, no Azure-specific overhead in this config)
- TCP window scaling enabled (allows >64KB windows for high-bandwidth flows)
- SACK (Selective Acknowledgment) enabled (efficient retransmission)

**Tower Note:** Azure VNet doesn't require jumbo frames (MTU 9000) for this tier. MTU 1500 is universal compatibility. TCP window scaling is essential for >1Gbps sustained throughput; misconfigured, it caps bandwidth at ~64Mbps.

---

### Check 20: Latency Baseline — App Tier to DB Tier (Important for Application SLA)
**Category:** PERFORMANCE | **Priority:** HIGH  
**Check:** Measure and document East-West latency between app and db subnets

**Commands:**
```bash
# Install netcat and iperf3 for testing (optional, baseline with ping first)
az bastion ssh \
  --name bastion-ailab \
  --resource-group rg-ailab-sathish \
  --target-resource-id $(az vm show --resource-group rg-ailab-sathish --name vm-app -d --query id -o tsv) \
  --auth-type password \
  --username labadmin \
  --command "
    # Ping latency (Layer 3)
    ping -c 10 -W 2 10.0.2.10 | tail -1
    
    # TCP connect latency (Layer 4) — requires open port
    ( echo >/dev/tcp/10.0.2.10/5432 ) 2>&1 && echo 'Port 5432: Open'
  "

# Alternative: Use Azure CLI diagnostics (requires VM Agent)
az network nic check-network-security-group-rules \
  --network-interface-name nic-app \
  --resource-group rg-ailab-sathish \
  --destination-port 5432 \
  --destination-address 10.0.2.10 \
  --direction Outbound
```

**Expected Result:**
```
rtt min/avg/max/stddev = 1.2/1.8/2.4/0.4 ms

Port 5432: Open

(NSG rule check)
Network security rule: Allow (priority 100)
```
- **Ping RTT:** 1-3ms (same Azure region, typical)
- **Variance:** <1ms (consistent intra-region fabric)
- **No timeouts:** Confirms NSG allows ICMP

**Tower Note:** Sub-3ms latency is expected within a region; higher latencies (>10ms) indicate routing loops, cross-region traffic, or congestion. Baseline this early; future performance complaints must reference this baseline to isolate network vs. application issues.

---

## FINAL VALIDATION & SIGN-OFF

| Check # | Category | Status | Reviewed By | Notes |
|---------|----------|--------|-------------|-------|
| 1 | SECURITY | ☐ PASS ☐ FAIL | | NSG app/bastion isolation |
| 2 | SECURITY | ☐ PASS ☐ FAIL | | NSG db/app isolation |
| 3 | SECURITY | ☐ PASS ☐ FAIL | | Egress filtering |
| 4 | SECURITY/PERF | ☐ PASS ☐ FAIL | | Accelerated networking |
| 5 | SECURITY/CONN | ☐ PASS ☐ FAIL | | Bastion config |
| 6 | SECURITY | ☐ PASS ☐ FAIL | | DNS/Private Link readiness |
| 7 | CONNECTIVITY | ☐ PASS ☐ FAIL | | Static IPs assigned |
| 8 | CONNECTIVITY | ☐ PASS ☐ FAIL | | Route table validation |
| 9 | CONNECTIVITY | ☐ PASS ☐ FAIL | | ICMP cross-subnet |
| 10 | CONNECTIVITY | ☐ PASS ☐ FAIL | | PostgreSQL port reachability |
| 11 | CONNECTIVITY | ☐ PASS ☐ FAIL | | Bastion SSH/RDP access |
| 12 | CONNECTIVITY/SEC | ☐ PASS ☐ FAIL | | Bastion subnet isolation |
| 13 | MONITORING | ☐ PASS ☐ FAIL | | Boot diagnostics storage |
| 14 | MONITORING | ☐ PASS ☐ FAIL | | VNet Flow Logs setup |
| 15 | MONITORING | ☐ PASS ☐ FAIL | | NIC metrics availability |
| 16 | BACKUP | ☐ PASS ☐ FAIL | | Snapshot readiness |
| 17 | BACKUP/DR | ☐ PASS ☐ FAIL | | Geo-redundancy planning |
| 18 | COMPLIANCE | ☐ PASS ☐ FAIL | | Tag compliance |
| 19 | PERFORMANCE | ☐ PASS ☐ FAIL | | MTU & TCP tuning |
| 20 | PERFORMANCE | ☐ PASS ☐ FAIL | | Latency baseline |

---

## CRITICAL PATH REMEDIATION

**If Check 1, 2, 5, 7, 9, or 10 FAILS:**  
Network is not operational. Stop further testing.  
→ Escalate to Azure Platform Engineering (NSG rules, subnet routing)

**If Check 11 FAILS:**  
Bastion deployment incomplete. No remediation path without re-provisioning.

**If Check 13 or 14 FAILS:**  
Alerting/diagnostics unavailable. Provisioning issue (IAM, storage account naming).

**All other checks:** Non-blocking; document findings for optimization phase.

---

## NEXT STEPS (Post-Readiness)

1. **Application Deployment** → Install PostgreSQL, configure replication if multi-region planned
2. **Monitoring Enablement** → Configure Azure Monitor alerts on NSG drops, latency
3. **Backup Policy** → Enable Azure Backup for daily snapshots (Check 16)
4. **Network Flow Logs** → Enable NSG Flow Logs to Storage for forensics (Check 14)
5. **Bastion Audit Logging** → Enable session recording (not in Terraform; portal config)

---

**Document Version:** 1.0 | **Lab:** tflab (Terraform) | **Date Created:** 2024-Q1  
**Azure Region:** eastus | **Terraform Version Required:** ≥1.3  
**Last Updated By:** Network Engineering | **Next Review:** Post-first-incident
