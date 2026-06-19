# Azure Environment Resilience Test Plan
**Environment:** rg-ailab-{participant_name} | **Region:** eastus  
**Date Created:** 2026-06-16 | **Target RTO:** ≤5 minutes per scenario | **Data Loss Tolerance:** Zero

---

## Executive Summary
This plan tests resilience of a 3-tier Azure infrastructure (app, database, reporting) running on Standard_B2ms/B2s VMs with PostgreSQL 14 and no public IPs. All tests are **reversible within 5 minutes** and **protect against data loss**.

**Infrastructure Snapshot:**
- **vm-app** (10.0.1.10): Ubuntu 22.04, Standard_B2ms, payment service host
- **vm-db** (10.0.2.10): Ubuntu 22.04, Standard_B2ms, PostgreSQL 14 (max_connections=20)
- **vm-win** (10.0.1.20): Windows Server 2022, Standard_B2s, reporting service (IIS)
- **Access:** Azure Bastion only (10.0.3.0/27)
- **Storage:** Standard LRS with 7-day soft-delete

---

## Pre-Test Safety Checklist (GO/NO-GO)

**⚠️ MUST COMPLETE BEFORE ANY TEST BEGINS**

- [ ] Backup verification complete for vm-db PostgreSQL database
  ```bash
  # ON VM-DB: Verify backup path exists
  sudo -u postgres pg_dump -d labdb -Fc -f /tmp/labdb_backup_pretest.dump
  ls -lh /tmp/labdb_backup_pretest.dump
  ```

- [ ] Snapshot created for vm-app OS disk (optional but recommended)
  ```powershell
  # FROM YOUR WORKSTATION: Create snapshot before testing
  az snapshot create \
    --resource-group rg-ailab-{participant_name} \
    --name snap-vm-app-pretest-$(date +%s) \
    --source /subscriptions/{subscription}/resourceGroups/rg-ailab-{participant_name}/providers/Microsoft.Compute/disks/vm-app_OsDisk_xxx
  ```

- [ ] Azure Bastion session active and tested
  ```bash
  # Test connectivity to all VMs through Bastion
  # vm-app: hostname  (should return vm-app)
  # vm-db: hostname   (should return vm-db)
  # vm-win: hostname  (should return VM-WIN)
  ```

- [ ] Monitoring dashboards open in separate window
  - Azure Monitor > vm-app CPU, Memory, Disk metrics
  - Azure Monitor > vm-db CPU, Memory, Network (In/Out)
  - PostgreSQL query log: `tail -f /var/log/postgresql/postgresql-14-main.log`

- [ ] Participant roles confirmed
  - **Test Driver:** Executes commands
  - **Monitor:** Watches metrics/logs
  - **Recovery Lead:** Ready to reverse test
  - **Observer/Validator:** Confirms recovery complete

- [ ] Communication channel ready
  - Slack/Teams channel for status updates
  - Rollback hotline (escalation contact)

- [ ] All RTO timers visible (5-minute countdown per test)

---

## Test Scenario A: VM-APP CPU EXHAUSTION (Payment Service Under Load)

**Scenario Name:** Payment Service Load Spike  
**Failure Being Simulated:** CPU-bound workload saturates Compute causing payment processing timeouts

### 1. Scenario Description
Payment service receives unexpected spike in transaction requests. CPU hits 100% sustained load, causing transaction timeouts and potential order loss if recovery isn't fast.

### 2. Failure Simulation

**Trigger Command (on vm-app via Bastion):**
```bash
# SSH to vm-app (10.0.1.10) first via Bastion
# Create sustained CPU load (safe, reversible)
stress-ng --cpu 2 --timeout 5m --verbose &
STRESS_PID=$!
echo "CPU stress test PID: $STRESS_PID"
```

**Verification the test is running:**
```bash
ps aux | grep stress-ng | grep -v grep
top -b -n 1 | head -20  # Should show 2 stress-ng processes at ~100% CPU each
cat /proc/loadavg  # Load average should spike to 2.0+
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-app** | CPU 100%, slow response | Process listing shows stress-ng at top; `top` confirms 2 cores maxed |
| **Payment Service** | 30-60 sec response time; potential timeouts | curl/API calls timeout after 30s; application logs show slow queries |
| **App-to-DB Connection** | Delayed queries queue up | PostgreSQL log shows connection waiting; connection count rises |
| **vm-db** | Elevated CPU (queries queuing); no data impact | vm-db CPU 15-25% (handling queued requests); no disk I/O spike |
| **Windows VM** | No impact | vm-win metrics stable |

### 4. Recovery Command

**STOP CPU STRESS (on vm-app):**
```bash
# Kill the stress-ng process
kill $STRESS_PID
# Or force kill if needed:
killall -9 stress-ng
# Verify it's stopped:
ps aux | grep stress-ng | grep -v grep  # Should return nothing
```

**Alternative (if unaware of PID):**
```bash
# Kill all stress-ng processes
sudo pkill -f stress-ng
# Or stop cleanly:
sudo systemctl restart  # if stress was started as service
```

### 5. Validation Command (Confirms Recovery)

```bash
# 1. Verify stress-ng is gone
ps aux | grep stress-ng | grep -v grep  # Should be empty

# 2. Monitor CPU return to baseline (wait 30 sec)
while true; do 
  cpu=$(top -b -n 1 | grep "Cpu(s)" | awk '{print $2}' | cut -d'%' -f1)
  echo "CPU User: ${cpu}%"
  [ "$cpu" -lt 10 ] && echo "✓ CPU back to baseline" && break
  sleep 5
done

# 3. Test app connectivity
curl -I http://10.0.1.10:8080 2>&1 | head -5  # Should get 200/301/302 (not timeout)

# 4. Check PostgreSQL connection pool
sudo -u postgres psql -d labdb -c "SELECT count(*) as active_connections FROM pg_stat_activity;"
# Should be back to normal (typically 2-5 connections)
```

### 6. RTO Target
- **Trigger:** 30 seconds (stress-ng load ramps up)
- **Detection:** 10 seconds (monitoring alert fires)
- **Recovery Time:** 15 seconds (killall stress-ng)
- **Validation:** 30 seconds (metrics normalize)
- **Total RTO: ~2 minutes** ✓ (Well under 5-min target)

### 7. Go/No-Go Check Before Test A
```
⚠️ PRE-TEST CHECKLIST:
- [ ] stress-ng installed on vm-app? 
  (If not: sudo apt-get update && sudo apt-get install -y stress-ng)
- [ ] Payment service/API running and responding to healthchecks?
- [ ] PostgreSQL connection limit confirmed at 20?
- [ ] Monitor window showing vm-app CPU metric?
- [ ] Timer (5 min) running?
```

---

## Test Scenario B: DATABASE CONNECTION POOL EXHAUSTION

**Scenario Name:** Database Connection Leak  
**Failure Being Simulated:** Application leaks connections, exhausts PostgreSQL max_connections=20

### 1. Scenario Description
Memory leak or misconfigured connection pool causes app to hold open idle connections. DB reaches max_connections limit; new connection requests from payment service are rejected. Partial service degradation or total outage.

### 2. Failure Simulation

**Trigger Command (on vm-db via Bastion):**
```bash
# Create 20 idle connections to exhaust the pool
# This simulates app connection leak
for i in {1..20}; do
  (psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT pg_sleep(300);" &)
  echo "Spawned connection $i"
done
wait
# These connections will hold for 5 minutes (300 sec)
```

**Verification:**
```bash
# Check active connections
sudo -u postgres psql -d labdb -c "SELECT count(*) as active_connections FROM pg_stat_activity;"
# Should return 20+ (at max_connections limit or very close)

# Check rejected connections
sudo -u postgres psql -d labdb -c "SELECT datname, count(*) FROM pg_stat_activity GROUP BY datname;"
# May show error: "FATAL: remaining connection slots are reserved"
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-db** | Connection limit reached; new queries rejected | PostgreSQL log: "remaining connection slots reserved" |
| **vm-app** | Connection timeouts; payment requests fail | Application error log: "could not connect to server" |
| **Payment API** | 100% failure rate for DB-dependent operations | All transactions returning 503 Service Unavailable |
| **vm-win** | May attempt reconnect; logs show connection errors | Event Viewer shows failed login attempts |
| **Network** | No saturation; only connection state exhaustion | No unusual traffic patterns |

### 4. Recovery Command

**CLOSE IDLE CONNECTIONS (on vm-db):**
```bash
# Terminate all idle connections (safe — doesn't kill active sessions)
sudo -u postgres psql -d labdb << 'EOF'
SELECT pg_terminate_backend(pid) 
FROM pg_stat_activity 
WHERE datname = 'labdb' 
  AND state = 'idle' 
  AND pid <> pg_backend_pid();
EOF

# If still at max, forcefully terminate old connections
sudo -u postgres psql -d labdb << 'EOF'
SELECT pg_terminate_backend(pid) 
FROM pg_stat_activity 
WHERE datname = 'labdb' 
  AND pid <> pg_backend_pid() 
LIMIT 10;
EOF
```

**Verify pool cleared:**
```bash
sudo -u postgres psql -d labdb -c "SELECT count(*) FROM pg_stat_activity;"
# Should drop to 1-3 (background processes only)
```

### 5. Validation Command (Confirms Recovery)

```bash
# 1. Verify connection count is low
sudo -u postgres psql -d labdb -c "SELECT count(*) as connections FROM pg_stat_activity;"
# Should be < 5

# 2. Test new connections work
for i in {1..3}; do
  psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT version();" && echo "✓ Connection $i OK" || echo "✗ Connection $i FAILED"
done

# 3. Check PostgreSQL is accepting connections (not in recovery mode)
sudo -u postgres psql -d labdb -c "SELECT pg_is_in_recovery();"
# Should return 'f' (not in recovery)

# 4. Verify no replication lag (if replication configured)
sudo -u postgres psql -d labdb -c "SELECT slot_name, active FROM pg_replication_slots;"
```

### 6. RTO Target
- **Trigger:** 10 seconds (20 connections spawn)
- **Detection:** 15 seconds (app fails to get connection)
- **Recovery Time:** 20 seconds (pg_terminate_backend closes idle conns)
- **Validation:** 30 seconds (new connections tested)
- **Total RTO: ~2 minutes** ✓ (Well under 5-min target)

### 7. Go/No-Go Check Before Test B
```
⚠️ PRE-TEST CHECKLIST:
- [ ] PostgreSQL max_connections confirmed = 20?
  (Verify: sudo -u postgres psql -c "SHOW max_connections;")
- [ ] Current connection count < 10 (room for test load)?
- [ ] Test user (labuser) can connect successfully?
- [ ] PostgreSQL logs accessible for monitoring?
- [ ] Timer (5 min) running?
```

---

## Test Scenario C: DISK FILL ON VM-APP (Production Write Failures)

**Scenario Name:** Disk Space Exhaustion  
**Failure Being Simulated:** Application logs / temp files fill root partition; writes fail; service stops

### 1. Scenario Description
Uncontrolled log growth or temp file accumulation fills vm-app root disk (30 GB). New writes fail including payment transaction logs. Service becomes unstable. Must be reversed before disk fills completely and VM becomes unrecoverable.

### 2. Failure Simulation

**Trigger Command (on vm-app via Bastion):**
```bash
# Fill ~20 GB of the 30 GB disk with test file (reversible)
# Leaves 10 GB free so system stays functional for cleanup
dd if=/dev/zero of=/tmp/diskfill.bin bs=1M count=20000 conv=notrunc 2>&1 | tail -5
# This takes ~1-2 minutes to complete

# Verify disk usage
df -h /  # Should show ~20 GB used in /tmp

# Check inodes aren't exhausted
df -i /  # inode percentage should be <10%
```

**Alternative faster method (if above is too slow):**
```bash
# Create sparse file (faster, still fills reported disk space)
dd if=/dev/zero of=/tmp/diskfill.bin bs=1M seek=19999 count=1 2>&1
sync  # Force filesystem to recognize space
du -sh /tmp/diskfill.bin  # Verify it exists
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-app Disk** | Root partition 67-70% full (9-10 GB free) | `df -h /` shows free space <10% |
| **Application Logs** | New log entries may fail; app may rotate/fail | Application stderr shows "No space left on device" |
| **Payment Service** | Write-dependent operations slow/fail | Timeouts on transaction logging; HTTP 503 responses |
| **vm-db** | No impact (separate partition) | vm-db disk usage unchanged |
| **Bastion/Network** | No impact | Connectivity unchanged |

### 4. Recovery Command

**DELETE FILL FILE (on vm-app):**
```bash
# Remove the test file
rm -f /tmp/diskfill.bin
sync  # Force sync to filesystem

# Verify space freed
df -h /  # Should show 20 GB freed immediately

# Force cache drop (optional, makes recovery instant)
sudo sync && sudo sysctl -w vm.drop_caches=3
```

### 5. Validation Command (Confirms Recovery)

```bash
# 1. Verify disk space recovered
df -h /
# Should show root partition < 50% full; free space > 20 GB

# 2. Verify diskfill.bin is gone
ls -la /tmp/diskfill.bin 2>&1 | grep "No such file"  # Should say file doesn't exist

# 3. Test write capability
dd if=/dev/zero of=/tmp/test_write.txt bs=1M count=100 && rm /tmp/test_write.txt
# Should complete without "No space" error

# 4. Check application logs are being written
tail -5 /var/log/syslog  # Should show recent entries
# (or application-specific log location)

# 5. Test payment API write operation
curl -X POST http://10.0.1.10:8080/api/transactions \
  -H "Content-Type: application/json" \
  -d '{"amount": 1.00}' 2>&1 | grep -v "No space"
# Should complete without disk-space error
```

### 6. RTO Target
- **Trigger:** 90-120 seconds (dd fill completes)
- **Detection:** 10 seconds (monitoring alert on disk full)
- **Recovery Time:** 5 seconds (rm diskfill.bin; sync)
- **Validation:** 30 seconds (write test + log check)
- **Total RTO: ~3 minutes** ✓ (Well under 5-min target)

### 7. Go/No-Go Check Before Test C
```
⚠️ PRE-TEST CHECKLIST:
- [ ] Current disk free space on vm-app > 25 GB?
  (Verify: df -h / | tail -1)
- [ ] /tmp is on root partition (not separate mount)?
  (Verify: mount | grep /tmp)
- [ ] Disk monitoring alert threshold set to 70% (so alert fires during test)?
- [ ] Application logs monitored and accessible?
- [ ] Timer (10 min) running? (This test takes longer)
```

---

## Test Scenario D: NETWORK ROUTING MISCONFIGURATION (App Cannot Reach DB)

**Scenario Name:** Database Network Isolation  
**Failure Being Simulated:** NSG rule change blocks app-to-db traffic; connectivity fails but VMs remain healthy

### 1. Scenario Description
NSG on db subnet is misconfigured or accidentally updated. Traffic from app subnet (10.0.1.0/24) to DB port 5432 is blocked. Application can reach other services but DB queries timeout. Simulates common network troubleshooting scenario.

### 2. Failure Simulation

**Trigger Command (PowerShell on your workstation — NOT on VM):**
```powershell
# NOTE: Run this from your Azure CLI workstation, not from a VM
$resourceGroup = "rg-ailab-{participant_name}"
$nsgName = "nsg-db"

# Block app subnet traffic to PostgreSQL (add deny rule with higher priority)
az network nsg rule create \
  --resource-group $resourceGroup \
  --nsg-name $nsgName \
  --name "DenyAppPostgres" \
  --priority 50 \
  --direction Inbound \
  --access Deny \
  --protocol Tcp \
  --source-address-prefixes "10.0.1.0/24" \
  --destination-address-prefixes "*" \
  --destination-port-ranges 5432 \
  --description "Test: simulate network misconfiguration"

echo "✗ App subnet blocked from DB PostgreSQL port"
```

**Verification:**
```bash
# On vm-app, try to connect to DB (should timeout or be rejected)
timeout 5 psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT 1;" 2>&1
# Should show: "timeout" or "connection refused" or "No route to host"

# Or use nc (netcat) for quicker test
nc -zv 10.0.2.10 5432
# Should timeout or show "Connection refused"
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-app to vm-db Traffic** | All TCP 5432 connections blocked | `timeout 5 psql -h 10.0.2.10 -U labuser -d labdb` returns timeout |
| **Payment Service** | DB queries timeout (after 30+ seconds) | HTTP 504 Gateway Timeout responses |
| **vm-app Health** | VM itself is healthy; only app traffic blocked | CPU/Memory normal; connectivity issue only |
| **vm-db Health** | VM is healthy; receives no traffic from app | PostgreSQL running fine; no connections from app subnet |
| **Monitoring Alerts** | Application availability alert fires | Uptime monitoring shows "host unreachable" |

### 4. Recovery Command

**REMOVE DENY RULE (PowerShell on your workstation):**
```powershell
# Delete the blocking rule
$resourceGroup = "rg-ailab-{participant_name}"
$nsgName = "nsg-db"
$ruleName = "DenyAppPostgres"

az network nsg rule delete \
  --resource-group $resourceGroup \
  --nsg-name $nsgName \
  --name $ruleName \
  --yes

echo "✓ Deny rule removed; connectivity restored"
```

**Or restore the original NSG state:**
```powershell
# If prefer to be ultra-safe, recreate NSG with original rules only
# (See original Terraform for "AllowPostgres" rule definition)
# This is slower but guaranteed clean state

# For now, the delete above is sufficient
```

### 5. Validation Command (Confirms Recovery)

```bash
# On vm-app, verify connectivity restored:

# 1. Quick connectivity test (timeout 5 sec)
timeout 5 psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT 1 as connected;"
# Should return: "connected | 1"

# 2. Verify NSG rule is gone (from Azure CLI)
az network nsg rule list \
  --resource-group rg-ailab-{participant_name} \
  --nsg-name nsg-db \
  --query "[?name=='DenyAppPostgres']"
# Should return empty list (rule deleted)

# 3. Test application connectivity (if app listening on 8080)
curl -I http://10.0.1.10:8080 2>&1
# Should get 200/301/302 (not 504/timeout)

# 4. Check connection pool recovered
sudo -u postgres psql -d labdb -c "SELECT count(*) FROM pg_stat_activity WHERE datname='labdb';"
# Should see app reconnecting (connection count increases)
```

### 6. RTO Target
- **Trigger:** 10 seconds (NSG rule created)
- **Detection:** 15 seconds (first query timeout detected)
- **Recovery Time:** 10 seconds (NSG rule deleted)
- **Validation:** 30 seconds (connectivity tested)
- **Total RTO: ~2 minutes** ✓ (Well under 5-min target)

### 7. Go/No-Go Check Before Test D
```
⚠️ PRE-TEST CHECKLIST:
- [ ] Azure CLI available and authenticated on your workstation?
  (Verify: az account show | grep name)
- [ ] NSG "nsg-db" exists and has "AllowPostgres" rule?
- [ ] Resource group name correct in command?
- [ ] App can currently connect to DB (baseline test)?
- [ ] Network monitoring showing baseline app-to-db traffic?
- [ ] Timer (5 min) running?
```

---

## Test Scenario E: WINDOWS IIS SERVICE FAILURE (Reporting Service Down)

**Scenario Name:** Critical Service Crash  
**Failure Being Simulated:** IIS/Windows application service crashes; reporting endpoints return 503; manual restart or auto-recovery needed

### 1. Scenario Description
Windows reporting service (running in IIS on vm-win) crashes due to unhandled exception or resource exhaustion. HTTP requests return 503 Service Unavailable. Tests both manual recovery (service restart) and auto-recovery mechanisms.

### 2. Failure Simulation

**Trigger Command (on vm-win via Bastion — RDP):**

Option A: **Stop IIS Service (simulates graceful service failure):**
```powershell
# Open RDP session to vm-win (10.0.1.20) via Bastion
# Then run:

# Stop World Wide Web Publishing Service
Stop-Service -Name W3SVC -Force
# Verify it stopped
Get-Service W3SVC | Select-Object Status, DisplayName
# Should show "Stopped"

# Alternative: Use appcmd to stop specific app pool
C:\Windows\System32\inetsrv\appcmd.exe stop apppool /apppool.name:"DefaultAppPool"
```

Option B: **Simulate crash (unhandled exception):**
```powershell
# Kill IIS worker process (simulates app crash)
Get-Process | Where-Object {$_.ProcessName -like "w3wp"} | Stop-Process -Force
# This kills the w3wp.exe process(es) running IIS apps

# Verify:
Get-Process w3wp -ErrorAction SilentlyContinue
# Should return nothing
```

**Verification (test from vm-app):**
```bash
# From vm-app via Bastion:
curl -I http://10.0.1.20:80 2>&1
# Should return: "Connection refused" or "HTTP 503 Service Unavailable"

# Or check remote port:
nc -zv 10.0.1.20 80
# Should timeout or show connection refused
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-win IIS Service** | Stopped / Crashed | HTTP port 80 not responding; process gone |
| **Reporting API** | Completely unavailable; all requests fail | All `/reports/*` endpoints return 503 or connection refused |
| **Client Dashboards** | Reporting data unavailable | Web browser shows "Service Unavailable" or blank page |
| **vm-app** | No impact to payment service | Payment transactions continue; only reporting affected |
| **vm-db** | No impact; reporting queries not executed | PostgreSQL load normal; only app-driven queries run |
| **Logs** | Application logs show crash stack trace | Windows Event Viewer shows "World Wide Web Publishing Service terminated" |

### 4. Recovery Command

**RESTART IIS SERVICE (on vm-win):**

Option A: **Start service back (simple restart):**
```powershell
# Start the IIS service
Start-Service -Name W3SVC
# Verify it started
Get-Service W3SVC | Select-Object Status, DisplayName
# Should show "Running"

# OR if using appcmd to stop:
C:\Windows\System32\inetsrv\appcmd.exe start apppool /apppool.name:"DefaultAppPool"
```

Option B: **Restart entire IIS (more aggressive):**
```powershell
# Restart all IIS services
iisreset.exe /restart
# This command takes 10-30 seconds to complete
```

Option C: **Enable Auto-Recovery (preventive):**
```powershell
# Set app pool to auto-recycle on crash
C:\Windows\System32\inetsrv\appcmd.exe set apppool "DefaultAppPool" /autoStart:true
# Set rapid-fail protection (restart after X failures in Y minutes)
C:\Windows\System32\inetsrv\appcmd.exe set config /section:applicationPool `
  -[add name="RapidFailProtection" enabled="true" rapidFailProtection.loadBalancerCapabilities="TcpLevel" rapidFailProtection.maxFailures="5" rapidFailProtection.rapidFailProtectionInterval="01:00:00"]
```

### 5. Validation Command (Confirms Recovery)

```powershell
# 1. Verify service is running
Get-Service W3SVC | Select-Object Status, DisplayName
# Should show "Running"

# 2. Verify IIS worker process is alive
Get-Process w3wp
# Should list at least one w3wp.exe process

# 3. Test HTTP endpoint (from vm-win)
try {
  $response = Invoke-WebRequest -Uri "http://localhost:80" -UseBasicParsing -TimeoutSec 5
  Write-Host "HTTP Status: $($response.StatusCode)"
} catch {
  Write-Host "Error: $_"
}
# Should get 200/301/302, not 503/timeout

# 4. Check app pool health
C:\Windows\System32\inetsrv\appcmd.exe list apppool
# DefaultAppPool should show "Started" state

# 5. Verify from vm-app (test cross-VM communication)
# On vm-app:
curl -I http://10.0.1.20:80
# Should return: "HTTP/1.1 200 OK" or similar (not 503)
```

### 6. RTO Target
- **Trigger:** 5 seconds (W3SVC stop or process kill)
- **Detection:** 10 seconds (monitoring alert on service down)
- **Recovery Time:** 15 seconds (Start-Service W3SVC; service initializes)
- **Validation:** 30 seconds (HTTP test + service status check)
- **Total RTO: ~90 seconds** ✓ (Well under 5-min target)

### 7. Go/No-Go Check Before Test E
```
⚠️ PRE-TEST CHECKLIST:
- [ ] RDP session open to vm-win (10.0.1.20) via Bastion?
- [ ] IIS/W3SVC service is currently running and responsive?
  (Verify: Get-Service W3SVC)
- [ ] Test HTTP endpoint accessible before test?
  (Verify: curl -I http://10.0.1.20:80)
- [ ] Windows Event Viewer open for monitoring service state?
- [ ] Application logs location known (for post-recovery check)?
- [ ] Timer (5 min) running?
```

---

## Test Scenario F: JVM HEAP EXHAUSTION (Payment Service Near-OOM)

**Scenario Name:** Payment Service Memory Pressure  
**Failure Being Simulated:** JVM heap approaches -Xmx4g limit; GC thrashes; payment transactions degrade then OOM-kill

### 1. Scenario Description
The payment service JVM is configured with `-Xmx4g` on a Standard_B2ms (8 GB RAM, 2 vCPU). A memory leak, large query result set, or request burst causes heap usage to approach 4 GB. The JVM enters GC thrash — spending more time collecting than executing. Response times spike from <100 ms to 30+ seconds. If heap is fully exhausted, the JVM receives an OOM kill. This is a realistic failure for Java payment services processing bulk transaction reports.

### 2. Failure Simulation

**Go/No-Go Check Before Test F:**
```bash
# On vm-app: confirm current memory state
free -h
# REQUIRED: Available memory > 3 GB BEFORE triggering (JVM already holds ~4 GB)
# If available < 2 GB — DO NOT RUN; system already under memory pressure

# Find the JVM heap headroom
ps aux --sort=-%mem | head -8
# Confirm payment service JVM is the top process

# Verify stress-ng is available
which stress-ng || (sudo apt-get update && sudo apt-get install -y stress-ng)
```

**Trigger Command (on vm-app via Bastion):**
```bash
# Allocate 5 GB anonymous memory — starves JVM of OS pages, forcing GC pressure
# stress-ng --vm 1 --vm-bytes 5G fills RAM beyond what's available after JVM heap claim
stress-ng --vm 1 --vm-bytes 5G --vm-keep --timeout 3m &
STRESS_PID=$!
echo "Memory stress PID: $STRESS_PID"

# Watch memory pressure build (run in separate Bastion session):
watch -n 2 'free -h && echo "---" && cat /proc/$(pgrep -f java | head -1)/status | grep -E "VmRSS|VmSwap"'
```

**Verification the test is running:**
```bash
free -h  # "available" column should drop to < 500 MB
ps aux --sort=-%mem | head -5  # stress-ng should appear near top
# If payment service is running, check its GC log:
sudo journalctl -u payment -n 5 --no-pager 2>/dev/null | grep -i "GC\|heap\|memory" || \
  cat /var/log/payment*.log 2>/dev/null | tail -5 || true
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-app RAM** | Available memory collapses to <500 MB | `free -h` shows near-zero available |
| **JVM Heap** | GC overhead >80%; heap nearly full | JVM GC log: "GC overhead limit exceeded"; `top` shows java at 400%+ CPU (GC threads) |
| **Payment Service** | Response times degrade from <100ms to 15-60s | `curl -I http://10.0.1.10:8080/health` times out; HTTP 503 or 504 |
| **Swap** | Kernel pages JVM heap pages to swap disk | `/proc/meminfo` shows `SwapUsed` rising |
| **vm-db** | Not directly impacted; sees long-running or abandoned queries | PostgreSQL log shows connections sitting idle; query timeouts fire |
| **vm-win** | No impact | Metrics stable |

### 4. Recovery Command

```bash
# Kill the memory stressor
kill $STRESS_PID
# Or if PID unknown:
sudo pkill -f stress-ng

# Force OS to reclaim memory (drop page cache)
sudo sync && sudo sysctl -w vm.drop_caches=3

# Verify memory freed
free -h  # "available" should return to 3+ GB within 30 sec

# If JVM OOM-killed, restart payment service:
sudo systemctl restart payment 2>/dev/null || \
  sudo systemctl restart java-payment 2>/dev/null || true
```

### 5. Validation Command (Confirms Recovery)

```bash
# 1. Memory returned to normal
free -h
# "available" must be > 2 GB

# 2. No stress-ng running
ps aux | grep stress-ng | grep -v grep
# Should return nothing

# 3. Payment service process alive
ps aux | grep java | grep -v grep
# Should show JVM process

# 4. Service responding
curl -I http://10.0.1.10:8080 2>&1 | head -3
# Should return HTTP 200 or 301, not timeout

# 5. DB connection pool healthy (GC-paused app may have dropped connections)
sudo -u postgres psql -d labdb -c \
  "SELECT count(*) as active FROM pg_stat_activity WHERE datname='labdb';"
# Should be > 0 (app reconnected)
```

### 6. RTO Target
- **Trigger:** 15 seconds (memory allocation ramps up)
- **Detection:** 20 seconds (GC overhead alert; response time alert fires)
- **Recovery Time:** 15 seconds (pkill stress-ng + drop_caches)
- **Validation:** 45 seconds (service health check + memory check)
- **Total RTO: ~2 minutes** ✓ (Well under 5-min target)

---

## Test Scenario G: AUTO-SHUTDOWN MISCONFIGURATION (Scheduled Outage at 13:00 UTC)

**Scenario Name:** Scheduled Shutdown During Business Hours  
**Failure Being Simulated:** Auto-shutdown fires at wrong time, killing all VMs mid-business-day

> ⚠️ **CRITICAL CONFIGURATION FINDING:** The Terraform code configures `daily_recurrence_time = "1300"` (13:00 UTC = **1:00 PM UTC = 9:00 AM US Eastern**) on ALL three VMs. This is not 20:00 UTC as documented. All payment, database, and reporting services will hard-stop every weekday at 1 PM UTC — during peak business hours for US East Coast customers. This scenario validates and corrects that misconfiguration.

### 1. Scenario Description
Azure Dev/Test auto-shutdown sends a 15-minute warning notification (if configured), then issues a hard VM stop at the scheduled time — equivalent to pulling the power. PostgreSQL receives no graceful shutdown signal; WAL recovery will run on next start. The payment service loses all in-flight transactions. Bastion stays running (it is not a VM resource). This is not a failure to trigger — it is a misconfiguration to detect, verify, and permanently fix.

### 2. Failure Simulation

**Go/No-Go Check (Verify the Misconfiguration):**
```bash
# From Azure Cloud Shell or workstation with az CLI:
RG="rg-ailab-{participant_name}"

# Check ALL three VM shutdown schedules
for VM in vm-app vm-db vm-win; do
  echo -n "=== $VM shutdown time: "
  az vm auto-shutdown show \
    --resource-group $RG \
    --name $VM \
    --query "properties.dailyRecurrence.time" -o tsv 2>/dev/null || echo "NOT SET"
done
# Expected output if misconfigured:
# === vm-app shutdown time: 1300
# === vm-db shutdown time: 1300
# === vm-win shutdown time: 1300
```

**Trigger (Passive — Confirm Impact, Do NOT Wait for It):**
```bash
# Calculate time until next shutdown (do not wait — just verify the risk)
TZ=UTC date
# If current time is 12:45-13:00 UTC, shutdown is imminent — START RECOVERY NOW

# Alternatively, observe a controlled shutdown by temporarily setting shutdown 3 minutes ahead:
# (Use ONLY in a dedicated test window with no other work running)
az vm auto-shutdown update \
  --resource-group $RG \
  --name vm-app \
  --time $(TZ=UTC date -d '+3 minutes' +%H%M)
echo "⚠ vm-app will shut down in ~3 minutes. Watch for confirmation."
```

**Expected Impact:**
```
T+0:00   Auto-shutdown triggers hard stop on vm-app, vm-db, vm-win simultaneously
T+0:05   vm-app (payment service) goes offline — all in-flight transactions lost
T+0:05   vm-db (PostgreSQL) hard stops — WAL required on next boot
T+0:05   vm-win (IIS/reporting) goes offline
T+0:10   Azure Bastion still running; portal accessible
T+0:15   All three VMs in "Stopped (deallocated)" state
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-app** | Hard stop; payment service process killed | Portal shows "Stopped (deallocated)"; SSH hangs |
| **vm-db** | Hard stop; PostgreSQL performs WAL recovery on restart | Portal deallocated; first-boot startup slower (WAL replay) |
| **vm-win** | Hard stop; IIS loses session state | Portal deallocated; RDP hangs |
| **In-flight transactions** | **Lost** — not committed to DB | Payment service logs truncated; no graceful shutdown messages |
| **Bastion** | Unaffected (not a VM) | Portal still accessible; Bastion tunnel available |
| **Storage account** | Unaffected | Boot diagnostic logs preserved |

### 4. Recovery Command

```bash
# STEP 1: Start all VMs (takes 2-3 minutes)
RG="rg-ailab-{participant_name}"

az vm start --resource-group $RG --name vm-app --no-wait
az vm start --resource-group $RG --name vm-db --no-wait
az vm start --resource-group $RG --name vm-win --no-wait

echo "VMs starting... wait 3 minutes then verify."

# STEP 2 (PERMANENT FIX): Correct shutdown time to 20:00 UTC on ALL VMs
az vm auto-shutdown update --resource-group $RG --name vm-app --time 2000
az vm auto-shutdown update --resource-group $RG --name vm-db  --time 2000
az vm auto-shutdown update --resource-group $RG --name vm-win --time 2000

echo "✓ Shutdown time corrected to 20:00 UTC on all VMs"

# STEP 3: Wait for VMs to boot, then verify PostgreSQL WAL recovery
sleep 180
az vm run-command invoke --resource-group $RG --name vm-db \
  --command-id RunShellScript \
  --scripts "sudo systemctl is-active postgresql && sudo -u postgres psql -c 'SELECT now();'"
```

### 5. Validation Command (Confirms Recovery)

```bash
# 1. Verify all VMs running
az vm list --resource-group "rg-ailab-{participant_name}" \
  --show-details \
  --query "[].{VM:name, State:powerState}" -o table
# All should show "VM running"

# 2. Confirm shutdown times corrected
for VM in vm-app vm-db vm-win; do
  echo -n "$VM shutdown time: "
  az vm auto-shutdown show \
    --resource-group "rg-ailab-{participant_name}" \
    --name $VM \
    --query "properties.dailyRecurrence.time" -o tsv
done
# All should show: 2000

# 3. Verify PostgreSQL recovered cleanly from hard stop
az vm run-command invoke --resource-group "rg-ailab-{participant_name}" --name vm-db \
  --command-id RunShellScript \
  --scripts "sudo -u postgres psql -c \"SELECT pg_is_in_recovery();\" && \
             sudo grep 'database system was shut down\|database system is ready' \
             /var/log/postgresql/postgresql-14-main.log | tail -3"
# Should show "f" (not in recovery) and "database system is ready to accept connections"

# 4. Verify payment service reachable
az vm run-command invoke --resource-group "rg-ailab-{participant_name}" --name vm-app \
  --command-id RunShellScript \
  --scripts "curl -sI http://10.0.1.10:8080 2>&1 | head -2 || echo 'Service not listening on 8080'"
```

### 6. RTO Target
- **Detection:** Immediate (passive discovery from Terraform audit)
- **VM Start Time:** 2-3 minutes (Azure VM cold start)
- **PostgreSQL WAL Recovery:** 0-30 seconds (depends on WAL volume)
- **Config Fix:** 30 seconds (3 `az vm auto-shutdown update` commands)
- **Total RTO: ~4 minutes** ✓ (Within 5-min target — but this fires DAILY until fixed)

---

## Test Scenario H: POSTGRESQL COMPLETE SERVICE FAILURE

**Scenario Name:** Database Engine Crash  
**Failure Being Simulated:** PostgreSQL process exits (OOM kill, segfault, or explicit stop); database completely offline vs. Scenario B (connection exhaustion only)

### 1. Scenario Description
Unlike Scenario B where the database is overloaded but running, this scenario tests complete PostgreSQL service death. The `postgresql@14-main` systemd service stops. Port 5432 goes dark. All application connections receive "Connection refused" immediately — there is no timeout, just instant failure. The payment service must survive this state (return 503, not crash), and must automatically reconnect when the DB restarts. PostgreSQL's WAL journal ensures data integrity through a clean restart.

### 2. Failure Simulation

**Go/No-Go Check Before Test H:**
```bash
# On vm-db via Bastion:
# 1. Confirm service is healthy BEFORE the test
sudo systemctl is-active postgresql  # Must output "active"

# 2. Baseline connection count (will drop to 0 during test)
sudo -u postgres psql -c "SELECT count(*) FROM pg_stat_activity;"

# 3. Check WAL position (record for post-restart comparison)
sudo -u postgres psql -c "SELECT pg_current_wal_lsn() AS wal_before_stop;"

# 4. Confirm no active transactions that would be lost
sudo -u postgres psql -c \
  "SELECT pid, usename, xact_start, state, query FROM pg_stat_activity \
   WHERE xact_start IS NOT NULL AND state != 'idle';"
# Wait for this to be empty before proceeding
```

**Trigger Command (on vm-db via Bastion):**
```bash
# SAFE: systemctl stop sends SIGTERM → PostgreSQL flushes WAL → clean shutdown
sudo systemctl stop postgresql@14-main

# Verify stopped
sudo systemctl is-active postgresql@14-main  # Should output "inactive"
sudo ss -tlnp | grep 5432                   # Should return nothing (port gone)

# Confirm from vm-app (run in a second Bastion session to vm-app):
# timeout 3 psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT 1;" 2>&1
# Should return: "could not connect to server: Connection refused"
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-db PostgreSQL** | Service stopped; port 5432 dark | `sudo ss -tlnp \| grep 5432` empty |
| **vm-app payment service** | All DB calls fail immediately with "Connection refused" | Application error log: `FATAL: connection refused 10.0.2.10:5432` |
| **Payment API** | 100% failure for DB-dependent endpoints | HTTP 503 on all `/transactions`, `/payments` routes |
| **vm-win reporting** | All report queries fail | IIS event log: connection failure on PostgreSQL queries |
| **Data integrity** | **No data loss** — WAL journal written; clean shutdown path | On restart: `database system was shut down at [timestamp]` in pg log |
| **vm-app itself** | VM stays running; no cascade | CPU/Memory normal on vm-app; only app-layer failure |

### 4. Recovery Command

```bash
# On vm-db via Bastion:
sudo systemctl start postgresql@14-main

# Wait for PostgreSQL to become ready (WAL replay if needed)
# NOTE: After a clean stop this takes ~5 seconds; after a hard kill may take 30-60s
sleep 8

# Verify service is accepting connections
sudo systemctl is-active postgresql@14-main      # Should be "active"
sudo -u postgres psql -c "SELECT now();"         # Should return timestamp
sudo ss -tlnp | grep 5432                        # Should show 10.0.2.10:5432 LISTEN
```

### 5. Validation Command (Confirms Recovery)

```bash
# On vm-db:
# 1. Service active
sudo systemctl is-active postgresql@14-main  # active

# 2. Port listening
sudo ss -tlnp | grep 5432  # 10.0.2.10:5432 present

# 3. No data corruption (WAL replay logged a clean recovery)
sudo grep -E "database system was shut down|ready to accept connections" \
  /var/log/postgresql/postgresql-14-main.log | tail -3
# Should show "database system is ready to accept connections"

# 4. App reconnected (from vm-app Bastion session)
timeout 5 psql -h 10.0.2.10 -U labuser -d labdb -c \
  "SELECT 1 AS reconnected, now() AS at;"
# Should return: reconnected | 1

# 5. Connection count recovering (app reconnect pool)
sudo -u postgres psql -c \
  "SELECT count(*) AS connections FROM pg_stat_activity WHERE datname='labdb';"
# Should be 1-5 (app reconnected; pool warming up)
```

### 6. RTO Target
- **Trigger:** 3 seconds (`systemctl stop` completes)
- **Detection:** <5 seconds (first app connection attempt returns "Connection refused")
- **Recovery Time:** 10 seconds (`systemctl start` + WAL replay)
- **App Reconnection:** 5-15 seconds (app connection pool retries)
- **Total RTO: ~1 minute** ✓ (Best-case; depends on app retry policy)

---

## Test Scenario I: POSTGRESQL TEMP DISK EXHAUSTION (Sort/Spill to Disk)

**Scenario Name:** Database Temp Space Starvation  
**Failure Being Simulated:** Large sort or hash operation spills to /tmp; disk fills; PostgreSQL aborts queries

### 1. Scenario Description
When a query exceeds `work_mem` (default 4 MB in PostgreSQL 14), it spills sort/hash data to temp files in `/tmp`. If `/tmp` is on the root partition (it is on this vm-db with a 30 GB OS disk), and the disk fills, PostgreSQL throws `ERROR: could not write to file "/tmp/pgsqlTmp_sort_NNN.N": No space left on device`. The payment service receives a database error mid-transaction. Unlike Scenario C (vm-app disk fill), this affects the **database tier** directly — partial writes may have occurred, requiring rollback. This scenario is distinct and more dangerous than Scenario C.

### 2. Failure Simulation

**Go/No-Go Check Before Test I:**
```bash
# On vm-db via Bastion:
# 1. Check available disk space
df -h /  # REQUIRED: > 20 GB free before test
# If < 20 GB free — DO NOT RUN

# 2. Confirm /tmp is on root partition (not separate mount)
mount | grep /tmp  # If nothing shown, /tmp is on /. If mounted separately, adjust FILL_SIZE

# 3. Check PostgreSQL temp directory setting
sudo -u postgres psql -c "SHOW temp_tablespaces;"  # If empty, uses /tmp by default
sudo -u postgres psql -c "SHOW work_mem;"         # Baseline memory per sort operation

# 4. Confirm no large queries currently running
sudo -u postgres psql -c \
  "SELECT pid, query FROM pg_stat_activity WHERE state='active' AND query NOT LIKE 'SELECT%now%';"
```

**Trigger Command (on vm-db via Bastion):**
```bash
# Step 1: Fill /tmp, leaving only 1 GB free for system (safe floor)
FREE_GB=$(df --block-size=1G / | tail -1 | awk '{print $4}')
FILL_GB=$(( FREE_GB - 1 ))
echo "Filling ${FILL_GB} GB of /tmp..."
dd if=/dev/zero of=/tmp/pgsql_temp_fill_test.bin bs=1G count=$FILL_GB
echo "Fill complete. Remaining free space:"
df -h /

# Step 2: Trigger a sort-heavy query that needs temp files (will fail)
sudo -u postgres psql -d labdb -c \
  "SELECT generate_series(1,500000) AS n ORDER BY md5(random()::text);" 2>&1 | tail -5
# Expected error: "ERROR: could not write to file ... No space left on device"
# OR: Query completes using work_mem if small enough — disk fill proves the risk
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **vm-db /tmp** | Full; no space for sort spills | `df -h /` shows root at 97%+ |
| **PostgreSQL sort queries** | Abort with `ERROR 53100` | `psql` returns `ERROR: could not write to file` |
| **Ongoing transactions** | Rolled back on error; partial writes discarded | PostgreSQL log: `ROLLBACK` following the I/O error |
| **vm-app payment queries** | Receive SQL exceptions; transactions fail cleanly (no partial commit) | Application log: `PSQLException: ERROR: could not write to file` |
| **Simple queries (no sort)** | **Unaffected** | `SELECT 1;` still works |
| **vm-db WAL / data directory** | **Not impacted** — WAL and data on same partition but writes stop cleanly | Data directory bytes-written metric normal |

### 4. Recovery Command

```bash
# On vm-db via Bastion:
# 1. Remove the fill file (instant recovery)
rm -f /tmp/pgsql_temp_fill_test.bin
sync

# 2. Verify space freed
df -h /  # Should show large free space returning immediately

# 3. Clean up any orphaned PostgreSQL temp files (safe — these are discarded sort spills)
sudo find /tmp -name 'pgsqlTmp*' -delete 2>/dev/null || true
sudo find /tmp -name 'PG.*.*.*.pgsorttemp' -delete 2>/dev/null || true

# 4. Confirm sort queries work again
sudo -u postgres psql -d labdb -c \
  "SELECT count(*) FROM generate_series(1,10000) n ORDER BY n DESC LIMIT 1;"
# Should return: 10000
```

### 5. Validation Command (Confirms Recovery)

```bash
# On vm-db:
# 1. Disk free > 20 GB
df -h /  # Root partition must have > 20 GB free

# 2. Fill file gone
ls -la /tmp/pgsql_temp_fill_test.bin 2>&1
# Should output: "ls: cannot access ... No such file or directory"

# 3. Queries with sort work
sudo -u postgres psql -d labdb -c \
  "SELECT generate_series(1,50000) AS n ORDER BY n DESC LIMIT 1;"
# Should return: 50000

# 4. No pending rollbacks or locked transactions
sudo -u postgres psql -c \
  "SELECT pid, state, query FROM pg_stat_activity \
   WHERE state IN ('idle in transaction','active') AND pid <> pg_backend_pid();"
# Should be empty (all transactions resolved)

# 5. App can execute a sorted query via vm-app
timeout 5 psql -h 10.0.2.10 -U labuser -d labdb -c \
  "SELECT count(*) FROM pg_stat_activity ORDER BY pid;"
# Should return a row count without error
```

### 6. RTO Target
- **Trigger:** 15-60 seconds (dd fill, depending on free space)
- **Detection:** Immediate (first sort query returns ERROR 53100)
- **Recovery Time:** 5 seconds (`rm fill_file; sync`)
- **Validation:** 20 seconds (sort query + disk check)
- **Total RTO: ~2 minutes** ✓ (Well under 5-min target)

### 7. Go/No-Go Check Before Test I
```
⚠️ PRE-TEST CHECKLIST:
- [ ] vm-db root partition has > 20 GB free?
  (Verify: df -h /)
- [ ] PostgreSQL service is active and healthy?
  (Verify: sudo systemctl is-active postgresql)
- [ ] No other tests running on vm-db simultaneously?
- [ ] Recovery command (rm -f /tmp/pgsql_temp_fill_test.bin) memorised or on screen?
- [ ] Timer (5 min) running?
```

---

## Test Scenario J: STORAGE ACCOUNT SOFT-DELETE RECOVERY

**Scenario Name:** Accidental Boot Diagnostic Blob Deletion  
**Failure Being Simulated:** Operator accidentally deletes a boot diagnostic blob; 7-day soft-delete is the only recovery path

### 1. Scenario Description
The storage account `stailab{participant_name}` (Standard LRS) is the sole dependency for VM boot diagnostics. Its soft-delete retention is 7 days. This scenario validates the restore path — a critical operational procedure that most teams never practise until they need it. While boot diagnostic blobs are not critical to VM operation, this test validates that: (a) soft-delete actually works in this account, (b) operators know the undelete procedure, and (c) the storage account is accessible from the operator context. It also surfaces the risk that if the storage account itself were deleted (not just a blob), recovery requires a support ticket — not an `az` command.

### 2. Failure Simulation

**Go/No-Go Check Before Test J:**
```powershell
# From Azure Cloud Shell:
$SA = "stailab{participant_name}"
$RG = "rg-ailab-{participant_name}"

# 1. Confirm storage account exists
az storage account show --name $SA --resource-group $RG --query "name" -o tsv
# Should return: stailab{participant_name}

# 2. Confirm soft-delete is enabled (from Terraform: days=7)
az storage account blob-service-properties show \
  --account-name $SA \
  --query "deleteRetentionPolicy" -o table
# Should show Enabled=true, Days=7

# 3. List boot diagnostic containers
az storage container list \
  --account-name $SA \
  --auth-mode login \
  --query "[].name" -o tsv
# Should list containers named like "bootdiagnostics-vm-app-{guid}"
```

**Trigger Command (from Azure Cloud Shell):**
```powershell
$SA = "stailab{participant_name}"

# Get the first boot diagnostics container
$CONTAINER = $(az storage container list `
  --account-name $SA `
  --auth-mode login `
  --query "[0].name" -o tsv)
echo "Container: $CONTAINER"

# Find a blob to soft-delete
$BLOB = $(az storage blob list `
  --account-name $SA `
  --container-name $CONTAINER `
  --auth-mode login `
  --query "[0].name" -o tsv)
echo "Blob to soft-delete: $BLOB"

# Perform the soft-delete
az storage blob delete `
  --account-name $SA `
  --container-name $CONTAINER `
  --name $BLOB `
  --auth-mode login
echo "✓ Blob soft-deleted: $BLOB (recoverable for 7 days)"
```

### 3. Expected Impact on Each Component

| Component | Impact | Observable Signal |
|-----------|--------|-------------------|
| **Boot diagnostic blob** | Soft-deleted; not visible in normal listing | `az storage blob list` no longer shows the blob |
| **VM boot diagnostics** | Next boot diagnostic write may create new blob | Temporary gap in boot log history |
| **VMs (vm-app/db/win)** | **No operational impact** — boot diagnostics are write-only telemetry | VMs continue running normally |
| **Storage account** | Account remains accessible; LRS redundancy unaffected | Account health metrics normal |
| **Recovery SLA** | 7-day recovery window before permanent deletion | Soft-deleted blobs visible with `--include-deleted` flag |

### 4. Recovery Command

```powershell
$SA = "stailab{participant_name}"
$CONTAINER = "<container-name-from-trigger>"  # Same container used in trigger
$BLOB = "<blob-name-from-trigger>"             # Same blob name used in trigger

# Undelete the blob (restores from soft-delete state)
az storage blob undelete `
  --account-name $SA `
  --container-name $CONTAINER `
  --name $BLOB `
  --auth-mode login

echo "✓ Blob restored from soft-delete"
```

### 5. Validation Command (Confirms Recovery)

```powershell
$SA = "stailab{participant_name}"
$CONTAINER = "<container-name-from-trigger>"
$BLOB = "<blob-name-from-trigger>"

# 1. Verify blob is active (deletedTime should be null)
az storage blob show `
  --account-name $SA `
  --container-name $CONTAINER `
  --name $BLOB `
  --auth-mode login `
  --query "{name:name, deleted:deleted, contentLength:properties.contentLength}" -o table
# "deleted" should be false or null

# 2. Verify blob is back in normal listing (not needing --include-deleted)
az storage blob list `
  --account-name $SA `
  --container-name $CONTAINER `
  --auth-mode login `
  --query "[?name=='$BLOB'].name" -o tsv
# Should return the blob name

# 3. Confirm soft-delete is still enabled (ensure it wasn't changed)
az storage account blob-service-properties show `
  --account-name $SA `
  --query "deleteRetentionPolicy" -o table
# Enabled=true, Days=7
```

### 6. RTO Target
- **Trigger:** 5 seconds (az storage blob delete)
- **Detection:** Immediate (blob disappears from listing)
- **Recovery Time:** 5 seconds (az storage blob undelete — near-instant API call)
- **Validation:** 30 seconds (verify blob active + listing confirms)
- **Total RTO: <1 minute** ✓ (Fastest recovery of all scenarios)

### 7. Go/No-Go Check Before Test J
```
⚠️ PRE-TEST CHECKLIST:
- [ ] Azure Cloud Shell accessible and authenticated?
- [ ] Storage account name (stailab{participant_name}) confirmed?
- [ ] Soft-delete enabled? (Verify: az storage account blob-service-properties show)
- [ ] Boot diagnostic container name noted before starting?
- [ ] Blob name noted before starting (needed for recovery)?
- [ ] Timer (5 min) running?
```

---

## Master Test Execution Timeline

**Suggested Sequence — run in dependency order; total ~90 minutes:**

> See DEPENDENCY MAP section for rationale on ordering.

```
T+00:00   Pre-Test Safety Checklist (all scenarios)          [10 min]
          ↓
T+10:00   Scenario G: Auto-Shutdown Audit (config check)     [5 min]  ← FIX FIRST — daily risk
          ↓
T+15:00   Scenario H: PostgreSQL Complete Failure            [5 min]  ← Establish DB-down baseline
          ↓
T+20:00   Recovery H + Validation H                          [3 min]
          ↓
T+23:00   Scenario B: DB Connection Pool Exhaustion          [5 min]  ← After H; B vs H are distinct
          ↓
T+28:00   Recovery B + Validation B                          [3 min]
          ↓
T+31:00   Scenario F: JVM Memory Pressure                    [5 min]
          ↓
T+36:00   Recovery F + Validation F                          [3 min]
          ↓
T+39:00   Scenario D: NSG Network Misconfiguration           [5 min]
          ↓
T+44:00   Recovery D + Validation D                          [3 min]
          ↓
T+47:00   Scenario A: CPU Exhaustion                         [5 min]
          ↓
T+52:00   Recovery A + Validation A                          [3 min]
          ↓
T+55:00   Scenario I: DB Temp Disk Exhaustion (vm-db)        [8 min]  ← Longer fill time
          ↓
T+63:00   Recovery I + Validation I                          [3 min]
          ↓
T+66:00   Scenario C: App Disk Fill (vm-app)                 [8 min]  ← After I; same pattern, different tier
          ↓
T+74:00   Recovery C + Validation C                          [3 min]
          ↓
T+77:00   Scenario E: IIS Service Failure                    [5 min]
          ↓
T+82:00   Recovery E + Validation E                          [3 min]
          ↓
T+85:00   Scenario J: Storage Soft-Delete Recovery           [5 min]  ← Independent; run last
          ↓
T+90:00   Post-Test Summary & Incidents                      [5 min]
          ↓
T+95:00   COMPLETE (Total ~95 minutes)
```

---

## Post-Test Validation & Reporting

**After all scenarios complete, verify environment is healthy:**

```bash
# Check all VMs are running
az vm list --resource-group rg-ailab-{participant_name} \
  --query "[].{Name:name, PowerState:powerState, Status:instanceView.statuses[1].displayStatus}"

# Verify storage account is accessible
az storage account show --name stailab{participant_name} \
  --resource-group rg-ailab-{participant_name}

# Connectivity test
# 1. SSH to vm-app
ssh labadmin@10.0.1.10 "hostname && uptime"
# 2. SSH to vm-db
ssh labadmin@10.0.2.10 "hostname && sudo -u postgres psql -d labdb -c 'SELECT now();'"
# 3. RDP to vm-win
# (Visual check: desktop visible, services responding)
```

**Incident Report Template (for each scenario):**
```
Scenario: [Name]
Start Time: [T+XX:XX]
Duration: [X min XX sec]
Severity During Test: [Low/Medium/High]
Detection Time: [X sec after trigger]
Recovery Time: [X sec]
RTO Target: [X min] | Actual RTO: [X min] ✓/✗
Data Integrity: ✓ No Loss
Alerts Fired: [List alert names]
Issues Encountered: [None / List issues]
Resolution: [Recovery command used / notes]
Follow-up Actions: [None / List if needed]
```

---

## Key Assumptions & Limitations

1. **No auto-healing enabled:** Tests assume manual intervention required. If auto-recovery is enabled (e.g., VM auto-restart on crash), modify recovery commands accordingly.

2. **Bastion connectivity maintained:** All tests assume Azure Bastion remains accessible. If Bastion fails during a test, escalate immediately (requires separate incident response).

3. **PostgreSQL max_connections=20:** DB scenario assumes this setting from cloud-init. If changed, adjust connection count in Test B.

4. **Application reachability:** Tests assume app is listening on port 8080 (adjust if different). Verify with `netstat -tlnp | grep LISTEN` on vm-app.

5. **No live traffic:** Test plan assumes dev/test environment with no production traffic. Run during maintenance window. If production load present, adjust test times to off-peak hours.

6. **Snapshot/Backup recovery:** If a test goes wrong, rollback to snapshots created in pre-test checklist.

---

## Escalation & Rollback

**If a test cannot be reversed within 5 minutes:**

1. **Immediate:** Stop test; do NOT continue other scenarios
2. **Contact:** Escalation hotline / on-call engineer
3. **Rollback option A:** Restore VM from snapshot (5-10 min)
4. **Rollback option B:** Redeploy infrastructure from Terraform (10-15 min)
5. **Rollback option C:** Restore database from backup (2-5 min)

**Automated rollback script (for disaster):**
```bash
#!/bin/bash
# Emergency full reset (if manual recovery fails)
set -e

RG="rg-ailab-{participant_name}"

# Kill all stress processes on vm-app
az vm run-command invoke --resource-group $RG --name vm-app \
  --command-id RunShellScript --scripts "killall -9 stress-ng; killall -9 dd"

# Restore database from backup (if needed)
az vm run-command invoke --resource-group $RG --name vm-db \
  --command-id RunShellScript --scripts "sudo -u postgres pg_restore -d labdb /tmp/labdb_backup_pretest.dump"

# Restart all services
az vm restart --resource-group $RG --ids \
  $(az vm list --resource-group $RG --query "[].id" -o tsv)

echo "✓ Emergency rollback complete. Services may take 2-3 min to fully initialize."
```

---

## Success Criteria

✅ **Test Plan Successful if:**
- [ ] All 10 scenarios completed
- [ ] All scenarios detected and recovered in <5 minutes
- [ ] Zero data loss across all tests
- [ ] All services responsive after recovery
- [ ] Monitoring/alerting functioned correctly
- [ ] Auto-shutdown times corrected to 20:00 UTC (Scenario G permanent fix applied)
- [ ] Incident reports complete and filed

---

## Priority Order: Scenarios Ranked by Risk to Payment Service

| Rank | Scenario | Risk Level | Rationale |
|------|----------|------------|-----------|
| **1** | **G — Auto-Shutdown at 13:00 UTC** | 🔴 CRITICAL | **Configuration bug.** All three VMs stop at 1 PM UTC every day. Payment service is unavailable for the entire time until VMs are manually restarted. This is not a hypothetical risk — it fires daily. Fix before testing anything else. |
| **2** | **H — PostgreSQL Complete Failure** | 🔴 CRITICAL | 100% payment service outage. No DB = no transactions. No read replica, no failover path. RTO depends entirely on manual `systemctl start`. |
| **3** | **B — DB Connection Pool Exhaustion** | 🔴 HIGH | max_connections=20 is critically low. Under modest concurrent load (20 simultaneous users), the pool exhausts and every new payment request is refused. Requires active remediation (terminate idle connections). |
| **4** | **F — JVM Heap Exhaustion** | 🟠 HIGH | Payment service Java process is the revenue-critical path. -Xmx4g on a B2ms leaves only 4 GB for OS + IPC. A memory leak or bulk batch job exhausts the heap; GC thrash precedes OOM-kill. No watchdog service configured in this environment. |
| **5** | **D — NSG Network Misconfiguration** | 🟠 HIGH | A single misapplied Terraform change or portal click blocks all app-to-DB traffic. Payment service fails for 100% of transactions until the NSG is corrected. Easily done accidentally during routine infra updates. |
| **6** | **I — PostgreSQL Temp Disk Exhaustion** | 🟡 MEDIUM | Affects only sort-heavy or analytics queries, not simple INSERTs/SELECTs. Payment transactions (typically point reads/writes) survive. Reporting queries and payment reconciliation jobs fail. Risk grows as data volume increases. |
| **7** | **A — CPU Exhaustion** | 🟡 MEDIUM | Payment service degrades but typically does not fully stop. Transactions slow from <100ms to 10-60s. Timeouts may cause client retries (risk of duplicate payments). Auto-recovery: stress-ng stops automatically after 5 min. |
| **8** | **C — VM-App Disk Fill** | 🟡 MEDIUM | Payment service writes (transaction logs, temp files) fail with "No space left on device". Service may enter degraded mode. Uncontrolled log growth is the most common real-world trigger. Reversible in seconds. |
| **9** | **E — IIS Service Failure** | 🟢 LOW | Reporting service only. Payment transactions continue unaffected. Low blast radius. IIS has built-in auto-recovery via app pool recycling. |
| **10** | **J — Storage Soft-Delete Recovery** | 🟢 LOW | Boot diagnostic blobs only. VMs continue operating normally. Tests an operational procedure, not a service outage. Recovery is near-instant. |

---

## Dependency Map: Run Order Requirements

```
MUST run BEFORE         |  Scenario  |  Reason
─────────────────────────┼────────────┼────────────────────────────────────────────────────
(none — run FIRST)       │     G      │ Configuration fix required before any VMs might shut
                         │            │ down mid-test. Also establishes VM restart procedure.
─────────────────────────┼────────────┼────────────────────────────────────────────────────
G (VMs confirmed running)│     H      │ Establishes the "DB completely offline" baseline
                         │            │ before Scenario B (partial connection exhaustion).
                         │            │ Testers can then distinguish "refused" from "timeout".
─────────────────────────┼────────────┼────────────────────────────────────────────────────
H (baseline known)       │     B      │ Having seen total DB failure (H), testers understand
                         │            │ the difference when only 20 connections are saturated.
─────────────────────────┼────────────┼────────────────────────────────────────────────────
H (app reconnect known)  │     D      │ Scenario D (NSG block) produces same symptom as H
                         │            │ (connection refused). Run H first so testers can
                         │            │ distinguish "DB down" from "DB unreachable".
─────────────────────────┼────────────┼────────────────────────────────────────────────────
B (pool baseline known)  │     F      │ JVM memory pressure (F) can starve connection pool.
                         │            │ Know normal pool behaviour (B) before adding memory
                         │            │ stress on top.
─────────────────────────┼────────────┼────────────────────────────────────────────────────
I (vm-db disk known)     │     C      │ Run I (vm-db disk fill) before C (vm-app disk fill).
                         │            │ Both use dd; doing database tier first then app tier
                         │            │ ensures testers understand which node is affected.
─────────────────────────┼────────────┼────────────────────────────────────────────────────
Any scenario complete    │     J      │ Storage soft-delete (J) is fully independent.
                         │            │ Recommended last: low risk, good session close.
─────────────────────────┼────────────┼────────────────────────────────────────────────────
(independent)            │   A, E     │ CPU exhaustion and IIS failure have no dependencies.
                         │            │ Can be run in any order, at any point after G.
```

**Visual dependency graph:**

```
G ──► H ──► B
      │
      └──► D
           
F ◄── B (baseline)

I ──► C  (same technique, different tier)

A   (independent)
E   (independent)
J   (independent — run last)
```

---

## Known Gaps: Resilience Risks That Cannot Be Safely Tested in This Lab

The following risks are **real, measurable threats** to this environment that cannot be validated through safe, reversible tests. Each represents a design gap that should be addressed before promotion to production.

---

### GAP 1: Azure Bastion Is a Single Point of Access Failure
**Risk:** Basic SKU Azure Bastion has no zone redundancy. If the Bastion service experiences an outage (planned maintenance, regional incident, or misconfigured NSG on AzureBastionSubnet), there is **zero alternative access path** to any VM. All three VMs have no public IPs. SSH/RDP directly to a VM's private IP requires either Express Route, VPN Gateway, or a jump host — none of which exist in this environment.  
**Why untestable:** Disabling Bastion to simulate the failure would immediately lock out all testers, making recovery impossible from within the environment.  
**Mitigation:** Add Azure VPN Gateway + P2S VPN as a backup access path; or enable JIT VM Access (Microsoft Defender for Cloud) as a fallback.

---

### GAP 2: No VM Zone or Availability Set Redundancy
**Risk:** All three VMs are deployed to a single Azure region with no Availability Zone pinning (`zones` property not set in Terraform). An Azure platform fault domain or update domain event (hardware failure, host maintenance) can take down all three VMs simultaneously. There is no standby VM, no auto-restart policy, and no health probe to detect and replace an unhealthy VM.  
**Why untestable:** Cannot safely simulate an Azure platform fault without risking permanent VM loss. Azure does not expose a test API for zone-level failures.  
**Mitigation:** Pin VMs to separate Availability Zones (vm-app zone 1, vm-db zone 2, vm-win zone 3); or use VMSS for vm-app with a minimum count of 2.

---

### GAP 3: PostgreSQL Has No Replica or Automatic Failover
**Risk:** vm-db runs a single PostgreSQL 14 instance with no streaming replica, no read replica, and no automatic failover (e.g., Patroni, Pacemaker, Azure Database for PostgreSQL Flexible Server HA). A VM-level hardware failure means the database is completely offline until Azure heals the VM or a new VM is provisioned and PostgreSQL is reinstalled from backup. RPO = last manual pg_dump. RTO = VM rebuild time + restore time (potentially hours).  
**Why untestable:** Cannot replicate Azure hardware failure safely. Testing failover requires a standby — which does not exist.  
**Mitigation:** Migrate to Azure Database for PostgreSQL Flexible Server with built-in HA and read replicas; or add a streaming replica VM and configure Patroni.

---

### GAP 4: Auto-Shutdown Configured at 13:00 UTC (Not 20:00 UTC)
**Risk:** The Terraform code (`daily_recurrence_time = "1300"`) schedules all VM shutdowns at **13:00 UTC = 09:00 US Eastern = 10:00 US Central** — squarely during business hours for North American customers. Every day, all payment, database, and reporting services stop without warning. No notification is configured (`notification_settings { enabled = false }`). This is the highest-priority finding in this review.  
**Why not a test:** This is a configuration defect, not a resilience scenario. It fires automatically and predictably every day.  
**Remediation (already provided in Scenario G):**
```bash
for VM in vm-app vm-db vm-win; do
  az vm auto-shutdown update --resource-group "rg-ailab-{participant_name}" --name $VM --time 2000
done
```

---

### GAP 5: Standard LRS Storage — No Geographic Redundancy
**Risk:** The storage account uses `account_replication_type = "LRS"` — data exists in a single Azure datacenter. A datacenter-level failure (fire, power, hardware) makes boot diagnostic data permanently inaccessible. More critically: if the storage account endpoint becomes unreachable, VM boot may be delayed (boot diagnostics writes are non-blocking but add latency). LRS provides no cross-region recovery.  
**Why untestable:** Cannot simulate datacenter failure. Switching to GRS/ZRS mid-test would require storage account recreation.  
**Mitigation:** Use ZRS (Zone-Redundant Storage) for the boot diagnostics account; consider GRS for any production data blobs.

---

### GAP 6: Plaintext Credentials in cloud-init and Terraform State
**Risk:** The PostgreSQL password (`Lab@2024!`) is hardcoded in `cloud-init-db.yaml` and transmitted as base64-encoded custom_data to the VM. It is also stored in plaintext in `terraform.tfstate`. Anyone with read access to the state file or VM metadata endpoint (`169.254.169.254/metadata/instance`) can retrieve the credentials. No secret rotation mechanism exists.  
**Why untestable:** Credential rotation testing requires a secret management system (Azure Key Vault + Managed Identity) that is not present. Testing rotation by manually changing the password would immediately break the payment service with no automated recovery path.  
**Mitigation:** Use Azure Key Vault references in cloud-init; grant VMs Managed Identity; rotate credentials via Key Vault secret versions.

---

### GAP 7: max_connections=20 Is Critically Below Production Threshold
**Risk:** With `max_connections = 20`, a single burst of 20 concurrent database clients (including background processes, monitoring agents, and the payment service connection pool combined) exhausts the limit. PostgreSQL reserves 3 connections for superusers, leaving only 17 for application use. This is not a scenario to test — it is a configuration defect that will manifest under any non-trivial production load.  
**Why not a test:** The connection limit is so low that normal concurrent operation (monitoring + app + reporting) already strains it. Testing "connection exhaustion" (Scenario B) is trivial because the limit is far below production standards.  
**Mitigation:** Increase `max_connections` to at least 100 for production; deploy PgBouncer connection pooler in front of PostgreSQL to multiplex hundreds of application connections over a smaller number of server-side connections.

---

### GAP 8: No Application-Level Health Endpoint or Circuit Breaker
**Risk:** There is no configured HTTP health endpoint for the payment service and no evidence of a circuit breaker pattern. When the database is unavailable (Scenarios B, H, D), the payment service is expected to return 503 — but without a health check, there is no way for a load balancer, Kubernetes readiness probe, or monitoring system to detect and stop routing traffic to the degraded instance. All requests queue or timeout rather than failing fast.  
**Why untestable:** The health endpoint does not exist. Simulating a circuit breaker that does not exist is not meaningful.  
**Mitigation:** Add `/health` and `/ready` endpoints to the payment service; configure Azure Application Gateway or Azure Load Balancer health probes; implement circuit breaker pattern (Resilience4j for Java).

---

### GAP 9: No Automated Backup for PostgreSQL
**Risk:** The pre-test manual `pg_dump` is the only backup. There is no scheduled backup job, no Azure Backup policy on the VM, and no offsite copy. If vm-db's OS disk fails (Standard LRS, single-datacenter), all payment data is permanently lost. The 7-day soft-delete on the storage account applies only to blobs, not to the VM's managed disk.  
**Why untestable:** Cannot simulate managed disk failure without risking permanent data loss and requiring VM rebuild.  
**Mitigation:** Configure Azure Backup for vm-db (daily snapshots of the OS disk); schedule automated `pg_dump` to the storage account via cron; or migrate to Azure Database for PostgreSQL which includes automated daily backups with point-in-time recovery.

---

### GAP 10: Lateral Movement Within the App Subnet (vm-app ↔ vm-win)
**Risk:** Both vm-app (10.0.1.10) and vm-win (10.0.1.20) are on the same subnet (`snet-app`, 10.0.1.0/24). The NSG for this subnet does not restrict intra-subnet traffic. If either VM is compromised, it has unrestricted network access to the other VM on all ports. A compromised IIS reporting service (vm-win) can directly reach the payment service (vm-app) on any port, including attempting credential theft or lateral escalation.  
**Why untestable safely:** Simulating lateral movement requires deliberately attempting to exploit vm-win to reach vm-app — this crosses into security testing and cannot be reversed if a real vulnerability is found.  
**Mitigation:** Add intra-subnet NSG rules restricting vm-win to only ports it legitimately needs from vm-app (e.g., port 8080 for reports API); or place vm-win in a separate subnet with its own NSG.

---

**Document Version:** 2.0  
**Last Updated:** 2026-06-16  
**Scenarios Added in v2.0:** F (JVM Heap Exhaustion), G (Auto-Shutdown Misconfiguration), H (PostgreSQL Complete Failure), I (PostgreSQL Temp Disk Exhaustion), J (Storage Soft-Delete Recovery)  
**Critical Finding:** Auto-shutdown configured at 13:00 UTC (not 20:00 UTC) — see Scenario G and Known Gap 4  
**Next Review:** After first full test execution  
**Test Lead Contact:** [Your Team Lead]  
**Escalation Number:** [On-Call Hotline]
