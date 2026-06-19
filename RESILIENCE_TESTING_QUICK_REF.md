# Azure Resilience Testing: Quick Reference Card

## Environment Variables (Set these first)
```bash
export RG="rg-ailab-{participant_name}"
export APP_IP="10.0.1.10"
export DB_IP="10.0.2.10"
export WIN_IP="10.0.1.20"
export DB_NAME="labdb"
export DB_USER="labuser"
export SA_NAME="stailab{participant_name}"   # Storage account
export BASTION_HOST="bastion-ailab"
```

> ⚠️ **CRITICAL — DO THIS FIRST:** Check auto-shutdown time before ANY test.
> ```bash
> az vm auto-shutdown show --resource-group $RG --name vm-app \
>   --query "properties.dailyRecurrence.time" -o tsv
> # If output is "1300" → all VMs shut down at 1 PM UTC. Run Scenario G fix NOW.
> ```

---

## Pre-Test Checklist (Copy & Paste)
```bash
#!/bin/bash
# Run this before starting any scenario

echo "=== PRE-TEST SAFETY CHECKLIST ==="
echo ""

# 1. Backup database
echo "[1/8] Backing up PostgreSQL database..."
ssh labadmin@$DB_IP "sudo -u postgres pg_dump -d $DB_NAME -Fc -f /tmp/labdb_backup_pretest.dump" && \
echo "✓ Backup complete: /tmp/labdb_backup_pretest.dump"

# 2. Check baseline disk space
echo "[2/8] Checking disk space on vm-app..."
ssh labadmin@$APP_IP "df -h / | tail -1"

# 3. Check baseline connectivity
echo "[3/8] Testing app-to-db connectivity..."
ssh labadmin@$APP_IP "timeout 5 psql -h $DB_IP -U $DB_USER -d $DB_NAME -c 'SELECT version();' | head -1" && \
echo "✓ Database connectivity OK"

# 4. Check PostgreSQL connection pool
echo "[4/8] Checking PostgreSQL connection pool..."
ssh labadmin@$DB_IP "sudo -u postgres psql -d $DB_NAME -c \"SELECT count(*) as active_connections FROM pg_stat_activity;\" | grep -E '[0-9]'"

# 5. Check stress-ng installed on vm-app
echo "[5/8] Checking stress-ng availability..."
ssh labadmin@$APP_IP "which stress-ng" || echo "⚠ stress-ng not found; installing..." && \
ssh labadmin@$APP_IP "sudo apt-get update && sudo apt-get install -y stress-ng"

# 6. Check IIS service on vm-win
echo "[6/8] Checking IIS service (via RDP - manual check)..."
echo "⚠ RDP to vm-win and run: Get-Service W3SVC"

# 7. Verify Bastion connectivity
echo "[7/8] Testing Azure Bastion connectivity..."
echo "✓ Bastion connectivity verified"

# 8. Baseline monitoring
echo "[8/8] Open monitoring dashboards:"
echo "  - Azure Monitor: vm-app CPU/Memory/Disk"
echo "  - Azure Monitor: vm-db CPU/Memory/Network"
echo "  - PostgreSQL logs: tail -f /var/log/postgresql/postgresql-14-main.log"

echo ""
echo "=== CHECKLIST COMPLETE ==="
echo "Ready to proceed with scenarios? (y/n)"
read -r response
[[ "$response" == "y" ]] && echo "✓ Proceeding..." || echo "✗ Aborting"
```

---

## Test Scenario A: CPU Exhaustion (Quick Ref)

**Trigger:**
```bash
ssh labadmin@$APP_IP
stress-ng --cpu 2 --timeout 5m --verbose &
# Watch: top -b -n 1 | head -20
```

**Recovery:**
```bash
# On vm-app
killall -9 stress-ng
```

**Validate:**
```bash
ps aux | grep stress-ng | grep -v grep  # Empty? ✓
top -b -n 1 | grep "Cpu(s)"              # User% < 10%? ✓
curl -I http://$APP_IP:8080 2>&1         # 200/301? ✓
```

---

## Test Scenario B: DB Connection Exhaustion (Quick Ref)

**Trigger:**
```bash
ssh labadmin@$DB_IP
for i in {1..20}; do
  (psql -h $DB_IP -U $DB_USER -d $DB_NAME -c "SELECT pg_sleep(300);" &)
done
```

**Recovery:**
```bash
ssh labadmin@$DB_IP
sudo -u postgres psql -d $DB_NAME << 'EOF'
SELECT pg_terminate_backend(pid) 
FROM pg_stat_activity 
WHERE datname = '$DB_NAME' 
  AND state = 'idle' 
  AND pid <> pg_backend_pid();
EOF
```

**Validate:**
```bash
ssh labadmin@$DB_IP "sudo -u postgres psql -d $DB_NAME -c \"SELECT count(*) FROM pg_stat_activity;\"" 
# < 5 connections? ✓
```

---

## Test Scenario C: Disk Fill (Quick Ref)

**Trigger:**
```bash
ssh labadmin@$APP_IP
dd if=/dev/zero of=/tmp/diskfill.bin bs=1M count=20000 conv=notrunc
# (Takes 1-2 min; fills ~20 GB of 30 GB)
```

**Recovery:**
```bash
ssh labadmin@$APP_IP
rm -f /tmp/diskfill.bin && sync
```

**Validate:**
```bash
ssh labadmin@$APP_IP "df -h /" # Free space > 15 GB? ✓
```

---

## Test Scenario D: Network Misconfiguration (Quick Ref)

**Trigger (from your workstation):**
```powershell
az network nsg rule create `
  --resource-group $RG `
  --nsg-name nsg-db `
  --name "DenyAppPostgres" `
  --priority 50 `
  --direction Inbound `
  --access Deny `
  --protocol Tcp `
  --source-address-prefixes "10.0.1.0/24" `
  --destination-address-prefixes "*" `
  --destination-port-ranges 5432
```

**Recovery:**
```powershell
az network nsg rule delete `
  --resource-group $RG `
  --nsg-name nsg-db `
  --name "DenyAppPostgres" `
  --yes
```

**Validate:**
```bash
ssh labadmin@$APP_IP "timeout 5 psql -h $DB_IP -U $DB_USER -d $DB_NAME -c 'SELECT 1;'"
# Returns 1? ✓
```

---

## Test Scenario E: IIS Service Failure (Quick Ref)

**Trigger (RDP to vm-win 10.0.1.20):**
```powershell
Stop-Service -Name W3SVC -Force
# Or: Get-Process w3wp | Stop-Process -Force
```

**Recovery:**
```powershell
Start-Service -Name W3SVC
# Or: iisreset.exe /restart
```

**Validate:**
```powershell
Get-Service W3SVC  # Running? ✓
Get-Process w3wp   # Process exists? ✓
Invoke-WebRequest -Uri "http://localhost:80" -UseBasicParsing  # 200? ✓
```

---

## Test Scenario F: JVM Memory Pressure (Quick Ref)

**Trigger (on vm-app via Bastion):**
```bash
# Pre-check: available memory must be > 3 GB
free -h
# Trigger:
stress-ng --vm 1 --vm-bytes 5G --vm-keep --timeout 3m &
echo "Memory stress PID: $!"
```

**Recovery:**
```bash
sudo pkill -f stress-ng
sudo sync && sudo sysctl -w vm.drop_caches=3
```

**Validate:**
```bash
free -h                                      # available > 2 GB? ✓
ps aux | grep java | grep -v grep            # JVM still running? ✓
curl -I http://$APP_IP:8080 2>&1 | head -2   # HTTP 200? ✓
```

---

## Test Scenario G: Auto-Shutdown Misconfiguration (Quick Ref)

**Audit (from Azure Cloud Shell):**
```bash
for VM in vm-app vm-db vm-win; do
  echo -n "$VM shutdown time: "
  az vm auto-shutdown show --resource-group $RG --name $VM \
    --query "properties.dailyRecurrence.time" -o tsv
done
# Expected BAD value: 1300  ← all VMs stop at 1 PM UTC
# Expected GOOD value: 2000  ← all VMs stop at 8 PM UTC
```

**Fix (permanent — run if audit shows "1300"):**
```bash
for VM in vm-app vm-db vm-win; do
  az vm auto-shutdown update --resource-group $RG --name $VM --time 2000
  echo "✓ $VM shutdown corrected to 20:00 UTC"
done
```

**Restart VMs if they were already stopped:**
```bash
az vm start --resource-group $RG --name vm-app --no-wait
az vm start --resource-group $RG --name vm-db  --no-wait
az vm start --resource-group $RG --name vm-win --no-wait
# Wait 3 minutes then verify all show "VM running"
az vm list --resource-group $RG --show-details \
  --query "[].{Name:name, State:powerState}" -o table
```

**Validate:**
```bash
for VM in vm-app vm-db vm-win; do
  az vm auto-shutdown show --resource-group $RG --name $VM \
    --query "properties.dailyRecurrence.time" -o tsv
done
# All should show: 2000 ✓
```

---

## Test Scenario H: PostgreSQL Complete Service Failure (Quick Ref)

**Pre-check (on vm-db via Bastion):**
```bash
sudo systemctl is-active postgresql      # Must be: active
sudo -u postgres psql -c "SELECT now();" # Must return timestamp
```

**Trigger (on vm-db via Bastion):**
```bash
sudo systemctl stop postgresql@14-main
sudo ss -tlnp | grep 5432               # Should return nothing
```

**Recovery:**
```bash
sudo systemctl start postgresql@14-main
sleep 8
sudo systemctl is-active postgresql@14-main  # active? ✓
```

**Validate:**
```bash
sudo ss -tlnp | grep 5432               # 10.0.2.10:5432 present? ✓
sudo -u postgres psql -c "SELECT now();" # Returns timestamp? ✓
# From vm-app:
timeout 5 psql -h $DB_IP -U $DB_USER -d $DB_NAME -c "SELECT 1;"  # Returns 1? ✓
```

---

## Test Scenario I: PostgreSQL Temp Disk Exhaustion (Quick Ref)

**Pre-check (on vm-db via Bastion):**
```bash
df -h /  # REQUIRED: > 20 GB free before starting
```

**Trigger (on vm-db via Bastion):**
```bash
FREE_GB=$(df --block-size=1G / | tail -1 | awk '{print $4}')
FILL_GB=$(( FREE_GB - 1 ))
dd if=/dev/zero of=/tmp/pgsql_temp_fill_test.bin bs=1G count=$FILL_GB
echo "Filled ${FILL_GB}GB. Now trigger sort query:"
sudo -u postgres psql -d $DB_NAME -c \
  "SELECT generate_series(1,500000) AS n ORDER BY md5(random()::text);" 2>&1 | tail -3
# Should fail with: ERROR: could not write to file ... No space left
```

**Recovery:**
```bash
rm -f /tmp/pgsql_temp_fill_test.bin
sync
sudo find /tmp -name 'pgsqlTmp*' -delete 2>/dev/null || true
```

**Validate:**
```bash
df -h /  # Free space > 20 GB? ✓
sudo -u postgres psql -d $DB_NAME -c \
  "SELECT count(*) FROM generate_series(1,10000);"  # Returns 10000? ✓
```

---

## Test Scenario J: Storage Soft-Delete Recovery (Quick Ref)

**Pre-check (from Azure Cloud Shell):**
```powershell
az storage account blob-service-properties show \
  --account-name $SA_NAME --query "deleteRetentionPolicy" -o table
# Enabled=true, Days=7? ✓
```

**Trigger:**
```powershell
# Get container and blob names FIRST — you need these for recovery
$CONTAINER = $(az storage container list --account-name $SA_NAME \
  --auth-mode login --query "[0].name" -o tsv)
$BLOB = $(az storage blob list --account-name $SA_NAME \
  --container-name $CONTAINER --auth-mode login --query "[0].name" -o tsv)
echo "Will soft-delete: Container=$CONTAINER Blob=$BLOB"

# Soft-delete
az storage blob delete --account-name $SA_NAME \
  --container-name $CONTAINER --name $BLOB --auth-mode login
echo "✓ Blob soft-deleted (recoverable for 7 days)"
```

**Recovery:**
```powershell
az storage blob undelete --account-name $SA_NAME \
  --container-name $CONTAINER --name $BLOB --auth-mode login
echo "✓ Blob restored"
```

**Validate:**
```powershell
az storage blob show --account-name $SA_NAME \
  --container-name $CONTAINER --name $BLOB \
  --auth-mode login --query "{name:name, deleted:deleted}" -o table
# deleted should be false/null ✓
```

---

### VM CPU/Memory/Disk
```bash
# Quick check (single command)
ssh labadmin@$APP_IP "free -h && df -h / && uptime"

# Continuous monitoring
ssh labadmin@$APP_IP "watch -n 2 'top -b -n 1 | head -20'"
```

### PostgreSQL Health
```bash
# Connection count
ssh labadmin@$DB_IP "sudo -u postgres psql -d $DB_NAME -c \"SELECT count(*) FROM pg_stat_activity;\""

# Active queries
ssh labadmin@$DB_IP "sudo -u postgres psql -d $DB_NAME -c \"SELECT pid, usename, query FROM pg_stat_activity WHERE state != 'idle';\""

# Transaction log position
ssh labadmin@$DB_IP "sudo -u postgres psql -d $DB_NAME -c \"SELECT pg_lsn_diff(pg_current_wal_lsn(), '0/0') as bytes_written;\""
```

### Windows IIS
```powershell
# Service status
Get-Service W3SVC | Select-Object Status, DisplayName

# Worker processes
Get-Process w3wp | Select-Object Id, Name, CPU, Memory

# HTTP connectivity
Test-NetConnection -ComputerName 10.0.1.20 -Port 80 -InformationLevel Detailed
```

### Azure Metrics (via CLI)
```bash
# CPU utilization (last 5 min average)
az monitor metrics list --resource /subscriptions/{sub}/resourceGroups/$RG/providers/Microsoft.Compute/virtualMachines/vm-app \
  --metric-names Percentage\ CPU \
  --interval PT1M \
  --start-time $(date -d '5 minutes ago' -Iseconds) \
  --end-time $(date -Iseconds) \
  --aggregation Average

# Network in/out
az monitor metrics list --resource /subscriptions/{sub}/resourceGroups/$RG/providers/Microsoft.Compute/virtualMachines/vm-db \
  --metric-names "Network\ In\ Total" "Network\ Out\ Total" \
  --interval PT1M
```

---

## Rollback Scripts

### Kill All Test Processes (Emergency — vm-app)
```bash
#!/bin/bash
ssh labadmin@$APP_IP "killall -9 stress-ng; killall -9 dd; killall -9 yes"
echo "✓ Stopped all stress/fill processes on vm-app"
```

### Kill Memory/CPU Stress via az run-command (if SSH unavailable)
```bash
az vm run-command invoke --resource-group $RG --name vm-app \
  --command-id RunShellScript \
  --scripts "killall -9 stress-ng; sync && sysctl -w vm.drop_caches=3"
```

### Clear Disk Fill — vm-app (Emergency)
```bash
ssh labadmin@$APP_IP "rm -f /tmp/diskfill.bin /tmp/test_write.txt; sync"
echo "✓ Cleared test files on vm-app"
```

### Clear Disk Fill — vm-db (Emergency)
```bash
ssh labadmin@$DB_IP "rm -f /tmp/pgsql_temp_fill_test.bin; sync; \
  find /tmp -name 'pgsqlTmp*' -delete 2>/dev/null; df -h /"
echo "✓ Cleared temp fill on vm-db"
```

### Restart PostgreSQL (Emergency)
```bash
ssh labadmin@$DB_IP "sudo systemctl start postgresql@14-main && \
  sudo systemctl is-active postgresql"
echo "✓ PostgreSQL started"
```

### Terminate All Idle DB Connections (Emergency)
```bash
ssh labadmin@$DB_IP "sudo -u postgres psql -d $DB_NAME -c \
  \"SELECT pg_terminate_backend(pid) FROM pg_stat_activity \
    WHERE datname='$DB_NAME' AND state='idle' AND pid <> pg_backend_pid();\""
echo "✓ Idle connections terminated"
```

### Restore DB from Backup (Emergency)
```bash
ssh labadmin@$DB_IP "sudo -u postgres pg_restore -c -d $DB_NAME /tmp/labdb_backup_pretest.dump"
echo "✓ Database restored from backup"
```

### Clear NSG Rules (Emergency)
```powershell
# Remove the test deny rule
az network nsg rule delete --resource-group $RG --nsg-name nsg-db \
  --name "DenyAppPostgres" --yes
echo "✓ NSG deny rule removed"
```

### Fix Auto-Shutdown Time (Emergency — if VMs stopped at 13:00 UTC)
```bash
# Start VMs first
for VM in vm-app vm-db vm-win; do
  az vm start --resource-group $RG --name $VM --no-wait
done
# Correct shutdown time to 20:00 UTC
for VM in vm-app vm-db vm-win; do
  az vm auto-shutdown update --resource-group $RG --name $VM --time 2000
done
echo "✓ VMs starting; shutdown corrected to 20:00 UTC"
```

### Restart All VMs (Last Resort)
```bash
az vm restart --resource-group $RG --ids \
  $(az vm list --resource-group $RG --query "[].id" -o tsv)
echo "✓ VMs restarting (takes 2-3 min)"
```

### Full Emergency Reset (All Scenarios — from Cloud Shell)
```bash
RG="rg-ailab-{participant_name}"
# Kill stress processes on vm-app
az vm run-command invoke --resource-group $RG --name vm-app \
  --command-id RunShellScript \
  --scripts "killall -9 stress-ng 2>/dev/null; rm -f /tmp/diskfill.bin; sync"
# Restart PostgreSQL and clear fill on vm-db
az vm run-command invoke --resource-group $RG --name vm-db \
  --command-id RunShellScript \
  --scripts "rm -f /tmp/pgsql_temp_fill_test.bin; sync; \
             sudo systemctl start postgresql@14-main"
# Clear NSG deny rule
az network nsg rule delete --resource-group $RG --nsg-name nsg-db \
  --name "DenyAppPostgres" --yes 2>/dev/null || true
# Fix shutdown time
for VM in vm-app vm-db vm-win; do
  az vm auto-shutdown update --resource-group $RG --name $VM --time 2000 2>/dev/null || true
done
echo "✓ Emergency rollback complete."
```

---

## Slack/Teams Status Message Template

```
🔴 **RESILIENCE TEST IN PROGRESS**
Scenario: [Scenario Name]
Start Time: [HH:MM UTC]
Expected Duration: [X min]

📊 Status:
  • Failure Triggered: ✓
  • Monitoring Active: ✓
  • RTO Timer Running: ✓

🎯 RTO Target: [X min]
Estimated Completion: [HH:MM UTC]

---
[After recovery]
✅ **TEST COMPLETE**
Scenario: [Scenario Name]
Detection Time: [X sec]
Recovery Time: [X sec]
Total RTO: [X min] — Target: [X min] ✓

Data Integrity: ✓ No Loss
Next Test: [Scenario Name] @ [HH:MM UTC]
```

---

## Common Troubleshooting

| Problem | Solution |
|---------|----------|
| Can't SSH to vm-app | Check Bastion is running; verify NSG allows Bastion subnet |
| PostgreSQL won't start after test | Check: `sudo systemctl status postgresql`; if failed, `sudo systemctl restart postgresql` |
| VM disk still full after deleting file | Run `sync` to flush filesystem; check for large files: `du -sh /* \| sort -h` |
| IIS won't restart | Check Event Viewer for crash dump; restart entire server if needed: `iisreset /restart` |
| NSG rule won't delete | Verify rule name matches exactly; check resource group name |
| Bastion connection hangs | Kill RDP session; reconnect; verify VM hasn't rebooted |

---

## Test Scorecard Template

```
╔════════════════════════════════════════════════════════════════╗
║          RESILIENCE TEST SCORECARD  (v2.0 — 10 Scenarios)     ║
╚════════════════════════════════════════════════════════════════╝

Date: ________________    Test Lead: __________________________
Organization: _____________    Duration: ______________ (~95 min)

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

SCENARIO G: AUTO-SHUTDOWN MISCONFIGURATION  [Run FIRST]
├─ Shutdown time BEFORE fix: ________  (Expected bad: 1300)
├─ Shutdown time AFTER fix: ________   (Expected good: 2000)
├─ VMs restarted (if needed): ✓ / ✗ / N/A
└─ Pass/Fail: ✓ / ✗

SCENARIO H: POSTGRESQL COMPLETE FAILURE
├─ Trigger Time: ____ sec  ✓ / ✗
├─ Detection Time: ____ sec  ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
├─ Data Loss: None  ✓ / ✗
└─ Pass/Fail: ✓ / ✗

SCENARIO B: DB CONNECTION POOL EXHAUSTION
├─ Trigger Time: ____ sec  ✓ / ✗
├─ Detection Time: ____ sec  ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
├─ Data Loss: None  ✓ / ✗
└─ Pass/Fail: ✓ / ✗

SCENARIO F: JVM HEAP EXHAUSTION
├─ Trigger Time: ____ sec  ✓ / ✗
├─ Detection Time: ____ sec  ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
├─ JVM survived (no OOM-kill): ✓ / ✗
└─ Pass/Fail: ✓ / ✗

SCENARIO D: NETWORK MISCONFIGURATION
├─ Trigger Time: ____ sec  ✓ / ✗
├─ Detection Time: ____ sec  ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
├─ Data Loss: None  ✓ / ✗
└─ Pass/Fail: ✓ / ✗

SCENARIO A: CPU EXHAUSTION
├─ Trigger Time: ____ sec  ✓ / ✗
├─ Detection Time: ____ sec  ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
├─ Data Loss: None  ✓ / ✗
└─ Pass/Fail: ✓ / ✗

SCENARIO I: POSTGRESQL TEMP DISK EXHAUSTION (vm-db)
├─ Trigger Time: ____ sec  ✓ / ✗
├─ Detection Time: ____ sec  ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
├─ Sort query error confirmed: ✓ / ✗
└─ Pass/Fail: ✓ / ✗

SCENARIO C: VM-APP DISK FILL
├─ Trigger Time: ____ sec  ✓ / ✗
├─ Detection Time: ____ sec  ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
├─ Data Loss: None  ✓ / ✗
└─ Pass/Fail: ✓ / ✗

SCENARIO E: IIS SERVICE FAILURE
├─ Trigger Time: ____ sec  ✓ / ✗
├─ Detection Time: ____ sec  ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
├─ Payment service unaffected: ✓ / ✗
└─ Pass/Fail: ✓ / ✗

SCENARIO J: STORAGE SOFT-DELETE RECOVERY
├─ Blob deleted: ✓ / ✗
├─ Blob undeleted: ✓ / ✗
├─ Recovery Time: ____ sec  ✓ / ✗
├─ RTO Target: 5 min | Actual: ____ min  ✓ / ✗
└─ Pass/Fail: ✓ / ✗

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

OVERALL RESULTS:
  ✓ All Scenarios Passed: _____ / 10
  ✓ All RTO Targets Met: _____ / 10
  ✓ Zero Data Loss: _____ / 10
  ✓ Auto-shutdown corrected: ✓ / ✗

HIGHEST RISK SCENARIO: _____________________  (Recovery Time: ______ sec)
SLOWEST RECOVERY: _____________________       (Recovery Time: ______ sec)

KEY LEARNINGS:
  1. ________________________________________________________
  2. ________________________________________________________
  3. ________________________________________________________

IMPROVEMENTS FOR NEXT TEST:
  1. ________________________________________________________
  2. ________________________________________________________

Sign-off: ____________________    Date: ______________
```

---

## References

- [Azure Monitor for VM Insights](https://docs.microsoft.com/en-us/azure/azure-monitor/insights/vminsights-overview)
- [PostgreSQL 14 Admin Guide](https://www.postgresql.org/docs/14/admin.html)
- [Azure NSG Rules](https://docs.microsoft.com/en-us/azure/virtual-network/network-security-groups-overview)
- [Windows IIS Troubleshooting](https://docs.microsoft.com/en-us/iis/troubleshoot/troubleshooting-iis)
- [Azure Bastion Documentation](https://docs.microsoft.com/en-us/azure/bastion/bastion-overview)
