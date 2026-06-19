# Azure Resilience Testing: Technical Architecture & Deep Dive

## Environment Architecture Overview

```
┌─────────────────────────────────────────────────────────────┐
│                      Azure Region: eastus                   │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  ┌────────────────────────────────────────────────────┐    │
│  │   Virtual Network: vnet-ailab (10.0.0.0/16)       │    │
│  │                                                    │    │
│  │  ┌──────────────────┐  ┌───────────────────────┐ │    │
│  │  │ App Subnet       │  │ DB Subnet             │ │    │
│  │  │ 10.0.1.0/24      │  │ 10.0.2.0/24           │ │    │
│  │  │                  │  │                       │ │    │
│  │  │ ┌──────────────┐ │  │ ┌─────────────────┐ │ │    │
│  │  │ │  vm-app      │ │  │ │  vm-db          │ │ │    │
│  │  │ │  10.0.1.10   │ │  │ │  10.0.2.10      │ │ │    │
│  │  │ │ Standard_B2ms│ │  │ │ Standard_B2ms   │ │ │    │
│  │  │ │ Ubuntu 22.04 │ │  │ │ Ubuntu 22.04    │ │ │    │
│  │  │ │              │ │  │ │ PostgreSQL 14   │ │ │    │
│  │  │ │ Payment Svc  │ │  │ │ max_conn=20     │ │ │    │
│  │  │ └──────────────┘ │  │ └─────────────────┘ │ │    │
│  │  │                  │  │ NSG: Allow from     │ │    │
│  │  │ ┌──────────────┐ │  │ 10.0.1.0/24 :5432  │ │    │
│  │  │ │  vm-win      │ │  │                     │ │    │
│  │  │ │  10.0.1.20   │ │  │ Port 5432 (TCP)     │ │    │
│  │  │ │ Standard_B2s │ │  └─────────────────────┘ │    │
│  │  │ │ Windows 2022 │ │                          │    │
│  │  │ │              │ │                          │    │
│  │  │ │ Reporting    │ │                          │    │
│  │  │ │ IIS/Port 80  │ │                          │    │
│  │  │ └──────────────┘ │                          │    │
│  │  │                  │                          │    │
│  │  │ NSG: Allow from  │                          │    │
│  │  │ Bastion :22/3389 │                          │    │
│  │  │ Port 22 (SSH)    │                          │    │
│  │  │ Port 3389 (RDP)  │                          │    │
│  │  └──────────────────┘                          │    │
│  │                                                    │    │
│  │  ┌──────────────────────────────────────────┐    │    │
│  │  │ Bastion Subnet: 10.0.3.0/27              │    │    │
│  │  │ (AzureBastionSubnet)                     │    │    │
│  │  │                                          │    │    │
│  │  │  ┌────────────────────────────────────┐ │    │    │
│  │  │  │  Azure Bastion Basic               │ │    │    │
│  │  │  │  bastion-ailab                     │ │    │    │
│  │  │  │  Public IP: pip-bastion (Static)   │ │    │    │
│  │  │  │  → Secure access to all VMs        │ │    │    │
│  │  │  └────────────────────────────────────┘ │    │    │
│  │  └──────────────────────────────────────────┘    │    │
│  │                                                    │    │
│  └────────────────────────────────────────────────────┘    │
│                          ↑                                  │
│                          │                                  │
│                    No Public IPs on VMs                     │
│                 Bastion is only access path                 │
│                                                              │
│  ┌──────────────────────────────────────────────────────┐  │
│  │ Storage Account: stailab{participant_name}           │  │
│  │ • Standard LRS (no redundancy)                        │  │
│  │ • Hot Tier                                           │  │
│  │ • Soft-delete enabled (7-day retention)              │  │
│  │ • Boot diagnostics for all VMs                       │  │
│  └──────────────────────────────────────────────────────┘  │
│                                                              │
│  ┌──────────────────────────────────────────────────────┐  │
│  │ Auto-shutdown Schedules                              │  │
│  │ • vm-app: Daily @ 13:00 UTC                          │  │
│  │ • vm-db: (not configured in Terraform)               │  │
│  │ • vm-win: (not configured in Terraform)              │  │
│  └──────────────────────────────────────────────────────┘  │
│                                                              │
└─────────────────────────────────────────────────────────────┘
```

---

## Network Security Configuration

### NSG: nsg-app (attached to App Subnet: 10.0.1.0/24)

| Priority | Name | Direction | Access | Protocol | Source | Dest Port | Effect |
|----------|------|-----------|--------|----------|--------|-----------|---------|
| 100 | AllowSSH | Inbound | Allow | TCP | 10.0.3.0/27 (Bastion) | 22 | Secure remote access to vm-app & vm-win |
| 110 | AllowRDP | Inbound | Allow | TCP | 10.0.3.0/27 (Bastion) | 3389 | Secure remote access to vm-win |
| 65000 | AllowVnetInbound | Inbound | Allow | * | VirtualNetwork | * | Internal VNet communication |
| 65001 | AllowAzureLoadBalancerInbound | Inbound | Allow | * | AzureLoadBalancer | * | Azure infrastructure |
| 65500 | DenyAllInbound | Inbound | Deny | * | * | * | Deny all other inbound (implicit) |

**Key Point:** Only Bastion subnet (10.0.3.0/27) can SSH/RDP to app VMs. No direct internet access.

### NSG: nsg-db (attached to DB Subnet: 10.0.2.0/24)

| Priority | Name | Direction | Access | Protocol | Source | Dest Port | Effect |
|----------|------|-----------|--------|----------|--------|-----------|---------|
| 100 | AllowPostgres | Inbound | Allow | TCP | 10.0.1.0/24 (App Subnet) | 5432 | VM-app can reach PostgreSQL |
| 65000 | AllowVnetInbound | Inbound | Allow | * | VirtualNetwork | * | Internal VNet communication |
| 65001 | AllowAzureLoadBalancerInbound | Inbound | Allow | * | AzureLoadBalancer | * | Azure infrastructure |
| 65500 | DenyAllInbound | Inbound | Deny | * | * | * | Deny all other inbound (implicit) |

**Key Point:** Only app subnet (10.0.1.0/24) can connect to PostgreSQL port 5432. DB has zero direct internet exposure.

---

## Storage Subsystem Analysis

### OS Disk Configuration

```
VM              Size (GB)    Type          Caching   Storage Account
─────────────────────────────────────────────────────────────────────
vm-app          30          Standard_LRS  ReadWrite  stailab{name}
vm-db           30          Standard_LRS  ReadWrite  stailab{name}
vm-win          128         Standard_LRS  ReadWrite  stailab{name}
```

**Implications for Testing:**
- **No Premium SSD** → Lower IOPS (baseline 300-500 IOPS per disk)
- **Standard_LRS only** → No replication; single copy in single AZ
- **Soft-delete enabled** → Accidental deletion recoverable within 7 days
- **ReadWrite cache** → Faster boot and general I/O, but higher risk if VM crashes during write

### Disk Fill Scenario (C) Technical Details

**Capacity Analysis:**
```
vm-app:
├─ Total: 30 GB
├─ Used (typical): 3-4 GB (OS + applications)
├─ Available: ~26 GB
└─ Test fill: 20 GB → Leaves ~6 GB buffer

Risk Level: MEDIUM
├─ 6 GB buffer is sufficient for:
│  ├─ Temporary files
│  ├─ Log rotation
│  └─ Application cleanup
└─ NOT sufficient for:
   ├─ Large memory dumps
   ├─ Uncontrolled log growth
   └─ Backup operations
```

**What happens at different fill levels:**
- **70% (21 GB used):** Applications start warning; logging may rotate
- **80% (24 GB used):** Most write operations fail with ENOSPC ("No space on device")
- **90%+ (27 GB+ used):** System becomes unstable; SSH may fail; VM unrecoverable without intervention

**Why test is SAFE:**
- dd file is in `/tmp` (easily deleted)
- Not in `/` filesystem critical areas (`/bin`, `/sbin`, `/etc`, `/root`)
- 6 GB buffer allows system to stay responsive enough for cleanup
- **Never fill above 80%** to maintain safety margin

---

## Database Configuration Deep Dive

### PostgreSQL 14 Configuration (from cloud-init)

```yaml
Service:
  - postgresql-14 (installed)
  - Port: 5432 (TCP)
  - Listen Address: 10.0.2.10 (private subnet only)

Database:
  - labdb: Main application database
  - Owner: labuser

User:
  - labuser: Application user
  - Password: Lab@2024! (configured in cloud-init)
  - Permissions: Full access to labdb

Connection Pool Settings:
  - max_connections: 20 (⚠️ Critical — very restrictive)
  - listen_addresses: 10.0.2.10 (no localhost; no replication)

Client Authentication (pg_hba.conf):
  - Rule: host labdb labuser 10.0.1.0/24 md5
  - Effect: App subnet can connect via password auth
```

### Why max_connections = 20?

**Reasoning (for test scenario):**
- **Small lab environment** (3 VMs total)
- **Payment service probably uses connection pooling** (typical: 3-5 persistent connections)
- **Windows reporting service** (separate connection: 1-2)
- **Monitoring/tooling** (occasional: 1-2)
- **Safety margin** → 20 allows ~10x normal load before exhaustion

**What happens at max_connections:**
```
PostgreSQL behavior:
1. Active connections (< 20): Accepted immediately
2. Connection 20: Last regular connection
3. Connection 21+: PostgreSQL rejects with:
   "FATAL: remaining connection slots are reserved for non-replication superuser connections"
4. Recovery: Must kill idle connections via pg_terminate_backend()
```

### Test Scenario B Technical Details

**Connection leak simulation:**
```bash
# 20 parallel pg_sleep(300) processes
# Each holds 1 connection for 5 minutes (300 sec)
# Simulates application not releasing connections

for i in {1..20}; do
  (psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT pg_sleep(300);" &)
done
```

**Why this is SAFE:**
- `pg_sleep(300)` = idle transaction (no locks)
- No data written; no blocking
- Predictable timeout (300 sec)
- Can be forcefully terminated with zero data impact
- PostgreSQL will auto-clean connections on DB restart if needed

---

## Compute Sizing & Performance Expectations

### VM Specifications

```
Standard_B2ms (vm-app, vm-db):
├─ vCPU: 2 (burstable, baseline 60%)
├─ Memory: 4 GB
├─ Network Bandwidth: 1,000 Mbps (up to)
├─ Disk Throughput: 60 MB/s per disk
├─ Typical Use: Testing, low-traffic apps

Standard_B2s (vm-win):
├─ vCPU: 2 (burstable, baseline 60%)
├─ Memory: 4 GB
├─ Network Bandwidth: 1,000 Mbps (up to)
├─ Typical Use: Testing, IIS/small web services
```

**Burstable VM Behavior:**
- Baseline CPU: 60% (20% of 2 cores continuously available)
- Burst capacity: 100% (both cores, temporary)
- Credits accumulate when under baseline; consumed when above
- **Important for Test A (CPU Exhaustion):** stress-ng will exhaust credits within 2-3 minutes

### CPU Exhaustion Test (A) Technical Analysis

**stress-ng load profile:**
```
Baseline Capacity: 0.6 vCPU (20% × 2 cores)
Stress Load: 2 vCPU (100% × 2 cores)
Overload: 2 × baseline (3.33x oversubscription)

Timeline:
├─ T=0s: stress-ng starts; credits abundant
├─ T=30s: CPU pegged at 100%; credits depleting
├─ T=2-3m: Credits exhausted; CPU throttles to baseline (0.6)
├─ T=5m: stress-ng timeout triggers; load ends
└─ T+30s: CPU normalizes to 5-10% (after cooldown)
```

**Why application responds slowly during test:**
1. Query latency increases (CPU can't service requests fast)
2. PostgreSQL connection pool may fill (slow query execution)
3. HTTP request timeouts occur (typical app timeout: 30 sec)
4. Payment transactions fail or retry

**Recovery mechanics:**
- Killing stress-ng immediately frees CPU
- Processes queued on CPU resume execution
- Application can service requests again within 10-15 seconds

---

## Application Connectivity Flow

### Typical Request Path: Payment Service (vm-app) → Database (vm-db)

```
vm-app (Payment Service)
│
├─ 1. App initiated: curl POST http://localhost:8080/api/pay
│
├─ 2. Application Code
│    └─ Checks connection pool: acquire_connection()
│
├─ 3. Network Stack (Linux kernel)
│    ├─ Source: 10.0.1.10:RANDOM (ephemeral port)
│    ├─ Destination: 10.0.2.10:5432
│    ├─ Network Interface: nic-app (managed by Azure)
│    └─ Packet routing: Azure fabric network
│
├─ 4. Azure Virtual Network Layer
│    ├─ NSG Check: nsg-app (outbound — default allow)
│    ├─ NSG Check: nsg-db (inbound — "AllowPostgres" rule)
│    ├─ Route Table: Direct path (same VNet)
│    └─ ARP resolution: 10.0.2.10 MAC address
│
├─ 5. Physical Network
│    └─ Azure SDN switches packet to vm-db NIC
│
├─ 6. vm-db Network Stack
│    ├─ Receives on nic-db (10.0.2.10)
│    └─ Forwards to PostgreSQL (port 5432)
│
├─ 7. PostgreSQL Server
│    ├─ Accepts connection from 10.0.1.10
│    ├─ Checks pg_hba.conf: "host labdb labuser 10.0.1.0/24 md5"
│    ├─ Authenticates labuser
│    ├─ Returns connection handle
│    └─ Executes SQL query
│
└─ 8. Response Path
   └─ (Reverse of above; response packet sent back)

Total Latency: 1-2 ms (typical for Azure VNet on same AZ)
```

### How Each Test Scenario Breaks This Flow

| Scenario | Breaking Point | Effect |
|----------|----------------|--------|
| **A: CPU Exhaustion** | Step 7 (PostgreSQL slow to execute) | Queries timeout; connection pool fills |
| **B: Conn Pool Exhaust** | Step 3 (no available connections to acquire) | App gets connection refused immediately |
| **C: Disk Fill** | Step 7 (PostgreSQL write fails) | Transaction logs can't write; queries fail |
| **D: Network Misconfiguration** | Step 4 (NSG deny rule) | Packet dropped; timeout (30+ sec) |
| **E: IIS Service Failure** | N/A (Windows service, not app-to-db) | Only reporting is impacted; payment unaffected |

---

## Failure Mode Analysis

### Failure Mode Effect Analysis (FMEA) Table

| Failure Mode | Severity | Detectability | RPN | Comments |
|--------------|----------|----------------|-----|----------|
| **A: CPU 100%** | MEDIUM (slowness) | HIGH (metric alert) | 12 | Recovers automatically when load stops |
| **B: Conn Pool Exhausted** | HIGH (service outage) | HIGH (connection refused) | 8 | Requires manual intervention to clear |
| **C: Disk Full** | HIGH (write failure) | MEDIUM (threshold alert) | 15 | Risk of data corruption if not caught |
| **D: Network Blocked** | HIGH (complete isolation) | LOW (hard to diagnose) | 20 | Often misattributed to app failure |
| **E: Service Crash** | HIGH (service unavailable) | MEDIUM (HTTP timeout) | 10 | Auto-restart may hide root cause |

**RPN = Severity × Detectability**
- **RPN > 16:** Critical; should have monitoring
- **RPN 12-16:** High; needs alerting
- **RPN < 12:** Medium; standard monitoring adequate

---

## Resilience Maturity Assessment

### Current State (Pre-Testing)

```
Resilience Dimension              Rating    Notes
─────────────────────────────────────────────────────────────
1. Redundancy
   ├─ Compute: None (1 vm-app, 1 vm-db, 1 vm-win)    🔴 CRITICAL
   ├─ Storage: LRS only (no geo-redundancy)          🔴 CRITICAL
   ├─ Network: Single VNet (no failover region)      🔴 CRITICAL
   └─ Assessment: No high availability                ⚠️ Lab only

2. Fault Detection
   ├─ Health Checks: Manual only                      🟡 BASIC
   ├─ Monitoring: Azure Monitor available             🟢 GOOD
   ├─ Alerting: Not configured in Terraform          🟡 BASIC
   └─ Assessment: Can detect; cannot auto-respond    ⚠️ Requires setup

3. Recovery Automation
   ├─ Auto-restart VMs: Not configured               🔴 CRITICAL
   ├─ Auto-failover DB: N/A (no replica)             🔴 CRITICAL
   ├─ Auto-scale: Not configured                     🔴 CRITICAL
   └─ Assessment: All manual recovery                 ⚠️ RTO depends on humans

4. Data Protection
   ├─ Backups: Manual (pre-test backup done)         🟡 BASIC
   ├─ Replication: None                              🔴 CRITICAL
   ├─ Soft-delete: 7-day retention enabled           🟢 GOOD
   └─ Assessment: Recovery possible but slow          ⚠️ RTO 10-30 min

5. Security Isolation
   ├─ Network: NSGs properly configured              🟢 GOOD
   ├─ No Public IPs: Enforced via Bastion            🟢 GOOD
   ├─ Access Control: SSH/RDP from Bastion only      🟢 GOOD
   └─ Assessment: Strong network security             ✅ GOOD

OVERALL RESILIENCE SCORE: 4/10
└─ Suitable for: Development/Testing ONLY
└─ Not suitable for: Production workloads
```

---

## Recommendations for Production Deployment

| Issue | Current State | Production Requirement | Solution |
|-------|---------------|------------------------|----------|
| **VM Redundancy** | Single instance | 2+ instances per tier | Deploy 2×vm-app, 2×vm-db with load balancing |
| **DB High Availability** | Standalone PostgreSQL | Primary + Standby | Enable streaming replication; set up failover |
| **Storage Redundancy** | Standard LRS | GRS or GZRS | Change replication type in Terraform |
| **Auto-Recovery** | None | Sub-5-min RTO | Enable VM auto-restart; add IIS auto-recovery |
| **Monitoring** | Manual checks | 24/7 automated alerts | Configure Azure Monitor action groups |
| **Backups** | Manual pre-test | Automated hourly | Add Azure Backup with retention policy |
| **Disaster Recovery** | None | <30-min RTO, <1hr RPO | Set up replica region; test failover quarterly |
| **Scaling** | Fixed size | Dynamic | Enable VMSS with autoscale policies |

---

## Test Data Preservation

### Database Backup/Restore Procedures

**Backup (for pre-test safety):**
```bash
# Full database dump
ssh labadmin@10.0.2.10
sudo -u postgres pg_dump -d labdb -Fc -f /tmp/labdb_backup_$(date +%s).dump
ls -lh /tmp/labdb_backup_*.dump

# Backup file size: typically 1-50 MB for lab DB
```

**Restore (if test goes wrong):**
```bash
# Stop active connections
sudo -u postgres psql -d labdb -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='labdb';"

# Drop and recreate DB
sudo -u postgres dropdb labdb
sudo -u postgres createdb -O labuser labdb

# Restore from backup
sudo -u postgres pg_restore -d labdb /tmp/labdb_backup_XXXXXXXXX.dump

# Verify
sudo -u postgres psql -d labdb -c "SELECT count(*) FROM information_schema.tables;"
```

---

## Monitoring & Observability Setup

### Azure Monitor Queries (KQL — Kusto Query Language)

**CPU Utilization Spike Detection:**
```kusto
Perf
| where ObjectName == "Processor" and CounterName == "% Processor Time"
| where Computer == "vm-app"
| where TimeGenerated > ago(15m)
| summarize AvgCPU=avg(CounterValue), MaxCPU=max(CounterValue) by bin(TimeGenerated, 30s)
| render timechart
```

**Memory Pressure:**
```kusto
Perf
| where ObjectName == "Memory" and CounterName == "Available MBytes"
| where Computer == "vm-db"
| render timechart
```

**PostgreSQL Connection Pool:**
```kusto
Event
| where Source == "PostgreSQL" and EventID == 17006
| where TimeGenerated > ago(1h)
| summarize ConnectionCount=count() by Computer
```

---

## VM OS Details

### vm-app & vm-db (Ubuntu 22.04 LTS)

```
Distribution: Ubuntu 22.04 Jammy Jellyfish
Kernel: Linux 5.15+ (latest)
Package Manager: apt-get (Debian)
Init System: systemd
Default Shell: bash

Pre-installed for lab:
├─ PostgreSQL 14 (vm-db only)
├─ PostgreSQL Client (both)
├─ Standard utilities (curl, wget, net-tools)
└─ Azure agent (for monitoring)

Not pre-installed (available via apt):
├─ stress-ng (used for Test A)
├─ atop/iotop (monitoring tools)
├─ sysstat (performance tools)
└─ netcat/socat (network diagnostics)
```

### vm-win (Windows Server 2022 — Azure Edition)

```
Edition: Windows Server 2022 Datacenter (Azure Edition)
Language: English
Updates: Latest patches (auto-applied)
RDP: Enabled by default (port 3389)
Firewall: Enabled (manages inbound rules via NSG)
WinRM: Enabled for Azure management

Pre-installed for lab:
├─ IIS (Web Server role, basic config)
├─ .NET Framework 4.8+
├─ PowerShell 5.1+
└─ Azure agent (for monitoring)

NOT pre-installed (can install if needed):
├─ Application-specific services
├─ Third-party monitoring agents
└─ Additional roles/features
```

---

## Conclusion: Environment Readiness

**This test environment is:**
- ✅ **Adequate for**: Training, learning, disaster recovery drills
- ✅ **Suitable for**: Chaos engineering / resilience testing
- ✅ **Good for**: Demonstrating failure detection and recovery procedures

**This environment is NOT suitable for:**
- ❌ Production workloads (no redundancy)
- ❌ High-availability requirements (no failover)
- ❌ Compliance-heavy workloads (no audit trails, limited backups)

**To make production-ready:**
- Add redundancy (2+ instances per tier)
- Enable replication (DB) and GRS (storage)
- Automate recovery (auto-restart, health checks)
- Enhance monitoring (24/7 alerts, auto-remediation)
- Test in staged environment first
