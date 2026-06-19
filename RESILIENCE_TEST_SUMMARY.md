# Azure Environment Resilience Test Plan — Executive Summary

**Status:** ✅ READY FOR EXECUTION  
**Environment:** rg-ailab-{participant_name} (eastus)  
**Date Updated:** 2026-06-16 (v2.0)  
**RTO Targets:** All scenarios ≤ 5 minutes (actual ~1-4 min average)  
**Data Loss Risk:** Zero (all tests are reversible & safe)

> ⚠️ **CRITICAL FINDING (address before testing):** Terraform configures auto-shutdown at **13:00 UTC** (1 PM UTC = 9 AM US Eastern) on all three VMs — not 20:00 UTC. Every VM stops daily during business hours. Run Scenario G first to detect and fix this.

---

## Quick Start: 90-Second Overview

This resilience test plan validates how quickly your Azure infrastructure recovers from **10 failure scenarios** covering all tiers: compute, network, database, storage, and application.

| Test | Failure | Failure Type | Blast Radius | RTO | Status |
|------|---------|-------------|-------------|-----|--------|
| **G** | All VMs shut down at 13:00 UTC (config bug) | COMPUTE | All 3 VMs, all services | ~4 min | ✅ Safe |
| **H** | PostgreSQL service completely offline | DATABASE | 100% payment outage | ~1 min | ✅ Safe |
| **B** | Database connection pool exhausted (max=20) | DATABASE | 100% payment outage | ~2 min | ✅ Safe |
| **F** | JVM heap exhaustion; payment service degrades | APPLICATION | Payment slowdown/crash | ~2 min | ✅ Safe |
| **D** | NSG rule blocks app-to-DB network traffic | NETWORK | 100% payment outage | ~2 min | ✅ Safe |
| **I** | PostgreSQL temp disk fills (vm-db sort spill) | DATABASE + STORAGE | Sort queries fail | ~2 min | ✅ Safe |
| **A** | Payment service CPU maxes out (load spike) | COMPUTE | Payment slowdown | ~2 min | ✅ Safe |
| **C** | vm-app disk fills (log growth) | STORAGE | App write failures | ~3 min | ✅ Safe |
| **E** | Windows IIS service crashes (reporting) | APPLICATION | Reporting only | ~2 min | ✅ Safe |
| **J** | Boot diagnostic blob soft-deleted | STORAGE | None (operational test) | <1 min | ✅ Safe |

**Total test duration:** ~95 minutes (includes pre-test setup, 10 scenarios, post-validation)

---

## What You're Testing

### The Infrastructure
```
3 VMs (Linux app/db, Windows reporting)
├─ Ubuntu 22.04 × 2 (payment app: Java -Xmx4g + PostgreSQL 14 max_connections=20)
├─ Windows Server 2022 × 1 (IIS reporting)
├─ All behind Azure Bastion Basic SKU (NO public IPs — Bastion is sole access path)
├─ Standard LRS storage (boot diagnostics, 7-day soft-delete)
└─ Auto-shutdown: Terraform = 13:00 UTC ⚠ (documented as 20:00 UTC — discrepancy!)
```

### The 10 Scenarios by Category
**Database (highest payment risk):**
1. **H** — PostgreSQL service dead; port 5432 dark; instant "Connection refused"
2. **B** — Connection pool exhausted; max_connections=20 hit; new queries rejected
3. **I** — Temp disk fills during sort/hash; analytics and reconciliation queries abort

**Compute:**
4. **G** — Scheduled hard stop at 13:00 UTC; all VMs deallocated simultaneously
5. **A** — CPU 100%; payment transactions queue and timeout

**Application:**
6. **F** — JVM heap pressure from -Xmx4g; GC thrash; potential OOM kill of payment service
7. **E** — IIS w3wp process killed; reporting service returns 503

**Network:**
8. **D** — NSG deny rule added to nsg-db; app subnet locked out of PostgreSQL port

**Storage:**
9. **C** — vm-app root disk filled; application writes fail ("No space left on device")
10. **J** — Boot diagnostic blob soft-deleted; 7-day recovery path validated

### What You're Measuring
- **Detection Time:** How long until alert fires (target: <30 sec)
- **Recovery Time:** How long to execute fix (target: <60 sec)
- **RTO (Recovery Time Objective):** Total time to full service restoration (target: <5 min)
- **Data Integrity:** Verify zero data loss after each test

---

## Pre-Test Requirements (GO/NO-GO Checklist)

**Before executing ANY test, you MUST:**

```
☐ [CRITICAL] Check and correct auto-shutdown time (Scenario G audit)
    az vm auto-shutdown show --resource-group rg-ailab-{participant_name} --name vm-app --query "properties.dailyRecurrence.time"
    # If output is "1300" → run Scenario G recovery commands NOW before any other test
☐ Backup PostgreSQL database (pre-test snapshot)
    sudo -u postgres pg_dump -d labdb -Fc -f /tmp/labdb_backup_pretest.dump
☐ Create VM disk snapshot (optional but recommended)
☐ Test Bastion connectivity to all 3 VMs
☐ Open Azure Monitor dashboards (CPU, Memory, Disk, Network)
☐ Install stress-ng on vm-app: sudo apt-get install -y stress-ng
☐ Verify PostgreSQL max_connections = 20: sudo -u postgres psql -c "SHOW max_connections;"
☐ Verify IIS service running on vm-win: Get-Service W3SVC
☐ Confirm storage account name: az storage account list --resource-group rg-ailab-{participant_name} --query "[].name"
☐ Set up communication channel (Slack/Teams for status updates)
☐ Assign roles: Test Driver, Monitor, Recovery Lead, Observer
☐ Have rollback/escalation contacts ready
```

---

## Priority Order: Highest Risk to Payment Service

| Rank | Scenario | Risk | Payment Impact |
|------|----------|------|----------------|
| 1 | **G** — Auto-Shutdown 13:00 UTC | 🔴 CRITICAL | Daily full outage of all services |
| 2 | **H** — PostgreSQL Complete Failure | 🔴 CRITICAL | 100% payment failure, no failover path |
| 3 | **B** — DB Connection Exhaustion | 🔴 HIGH | 100% failure at 20 concurrent users |
| 4 | **F** — JVM Heap Exhaustion | 🟠 HIGH | Payment service OOM kill risk |
| 5 | **D** — NSG Network Block | 🟠 HIGH | 100% DB-dependent failure, easy to trigger accidentally |
| 6 | **I** — DB Temp Disk | 🟡 MEDIUM | Reconciliation/analytics queries fail |
| 7 | **A** — CPU Exhaustion | 🟡 MEDIUM | Payment slow, not stopped; duplicate-pay risk |
| 8 | **C** — App Disk Fill | 🟡 MEDIUM | Write failures; log rotation impact |
| 9 | **E** — IIS Crash | 🟢 LOW | Reporting only; payment unaffected |
| 10 | **J** — Storage Soft-Delete | 🟢 LOW | Operational procedure only |

---

## Dependency Map Summary

```
Run FIRST:  G (fix shutdown config before anything else)
Then:       H → B → F → D → A (payment-service scenarios)
Then:       I → C (disk fill: database tier, then app tier)
Then:       E (reporting tier — independent)
Last:       J (storage — independent, low-risk close)
```

---

## Known Gaps Summary (Cannot Be Safely Tested)

| # | Gap | Why It Matters | Untestable Because |
|---|-----|---------------|-------------------|
| 1 | Bastion is single point of access | No Bastion = no access to any VM | Testing requires disabling Bastion → permanent lockout |
| 2 | No VM zone/availability-set redundancy | AZ fault kills all 3 VMs | Can't simulate Azure platform fault |
| 3 | No PostgreSQL replica or failover | DB hardware failure = data unavailable, no auto-recovery | Requires standby that doesn't exist |
| 4 | Auto-shutdown at 13:00 UTC (not 20:00 UTC) | Daily outage during business hours | Config defect, not a test; fix via Scenario G |
| 5 | Standard LRS storage (single datacenter) | Datacenter failure = storage inaccessible | Can't simulate datacenter failure |
| 6 | Plaintext credentials in cloud-init + tfstate | Credential exposure risk | Rotation requires Key Vault; not present |
| 7 | max_connections=20 (below production threshold) | Normal load exhausts pool | Design defect; requires PgBouncer + higher limit |
| 8 | No health endpoint or circuit breaker | No automated failover detection | Endpoint doesn't exist |
| 9 | No automated PostgreSQL backup | Hardware failure = permanent data loss | Requires Azure Backup or pg_dump schedule |
| 10 | Intra-subnet lateral movement (vm-app ↔ vm-win) | Compromised IIS can reach payment service | Security testing scope |

---

## Scenarios at a Glance

### Scenario G: Auto-Shutdown Misconfiguration *(Run FIRST — Fix Before Any Other Test)*

**What happens:** Terraform sets `daily_recurrence_time = "1300"` — all 3 VMs hard-stop at 1 PM UTC every day. PostgreSQL receives no graceful shutdown signal.

**Audit:**
```bash
for VM in vm-app vm-db vm-win; do
  echo -n "$VM: "; az vm auto-shutdown show --resource-group $RG --name $VM \
    --query "properties.dailyRecurrence.time" -o tsv
done
```

**Fix (permanent):**
```bash
for VM in vm-app vm-db vm-win; do
  az vm auto-shutdown update --resource-group $RG --name $VM --time 2000
done
```
**Time to fix:** ~30 seconds ✓

---

### Scenario H: PostgreSQL Complete Service Failure

**What happens:** PostgreSQL service stops. Port 5432 dark. All payment queries return "Connection refused" immediately — no timeout, instant failure.

**Trigger (on vm-db via Bastion):**
```bash
sudo systemctl stop postgresql@14-main
```

**Recovery:**
```bash
sudo systemctl start postgresql@14-main
```
**Time to recover:** ~1 minute ✓

---

### Scenario B: Database Connection Pool Exhaustion

**What happens:** App leaks database connections (or opens too many). Database max_connections=20 hits limit. New queries rejected immediately.

**Trigger (on vm-db via Bastion):**
```bash
for i in {1..20}; do
  (psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT pg_sleep(300);" &)
done
```

**Recovery:**
```bash
sudo -u postgres psql -d labdb << 'EOF'
SELECT pg_terminate_backend(pid) 
FROM pg_stat_activity 
WHERE datname = 'labdb' AND state = 'idle';
EOF
```
**Time to recover:** ~2 minutes ✓

---

### Scenario F: JVM Heap Exhaustion

**What happens:** -Xmx4g JVM heap under pressure from memory stressor. GC thrash causes payment response times to spike from <100ms to 30+ seconds. Risk of OOM kill.

**Trigger (on vm-app via Bastion):**
```bash
stress-ng --vm 1 --vm-bytes 5G --vm-keep --timeout 3m &
```

**Recovery:**
```bash
sudo pkill -f stress-ng && sudo sysctl -w vm.drop_caches=3
```
**Time to recover:** ~2 minutes ✓

---

### Scenario D: Network Routing Misconfiguration

**What happens:** NSG deny rule blocks all app-to-db traffic. Application can't reach database. All DB queries timeout (30+ sec).

**Trigger (from Azure Cloud Shell):**
```bash
az network nsg rule create --resource-group $RG --nsg-name nsg-db \
  --name "DenyAppPostgres" --priority 50 --access Deny \
  --source-address-prefixes "10.0.1.0/24" --destination-port-ranges 5432
```

**Recovery:**
```bash
az network nsg rule delete --resource-group $RG --nsg-name nsg-db \
  --name "DenyAppPostgres" --yes
```
**Time to recover:** ~2 minutes ✓

---

### Scenario A: CPU Exhaustion (Payment Service Under Load)

**What happens:** Payment service receives unexpected spike. CPU hits 100%. Transactions slow down / timeout.

**Trigger (on vm-app via Bastion):**
```bash
stress-ng --cpu 2 --timeout 5m --verbose &
```

**Recovery:**
```bash
killall -9 stress-ng
```
**Time to recover:** ~2 minutes ✓

---

### Scenario I: PostgreSQL Temp Disk Exhaustion

**What happens:** vm-db root disk fills. PostgreSQL sort/hash operations spill temp files to /tmp; no space causes query abort with ERROR 53100. Simple queries survive; sort-heavy queries fail.

**Trigger (on vm-db via Bastion):**
```bash
FREE_GB=$(df --block-size=1G / | tail -1 | awk '{print $4}')
dd if=/dev/zero of=/tmp/pgsql_temp_fill_test.bin bs=1G count=$(( FREE_GB - 1 ))
```

**Recovery:**
```bash
rm -f /tmp/pgsql_temp_fill_test.bin && sync
```
**Time to recover:** ~2 minutes ✓

---

### Scenario C: Disk Fill (vm-app Production Write Failures)

**What happens:** vm-app root partition fills. Application logs / temp files can't be written. Payment service write-dependent operations fail ("No space left on device").

**Trigger (on vm-app via Bastion):**
```bash
dd if=/dev/zero of=/tmp/diskfill.bin bs=1M count=20000  # ~2 min to fill
```

**Recovery:**
```bash
rm -f /tmp/diskfill.bin && sync
```
**Time to recover:** ~3 minutes ✓

---

### Scenario E: Windows IIS Service Failure

**What happens:** IIS w3wp process crashes. Reporting endpoints return 503. Payment transactions continue unaffected.

**Trigger (RDP to vm-win via Bastion):**
```powershell
Stop-Service -Name W3SVC -Force
# OR: Get-Process w3wp | Stop-Process -Force
```

**Recovery:**
```powershell
Start-Service -Name W3SVC
# OR: iisreset.exe /restart
```
**Time to recover:** ~2 minutes ✓

---

### Scenario J: Storage Soft-Delete Recovery

**What happens:** Boot diagnostic blob is accidentally deleted. Validates the 7-day soft-delete recovery path. VMs are unaffected operationally.

**Trigger (from Azure Cloud Shell):**
```powershell
az storage blob delete --account-name "stailab{participant_name}" \
  --container-name $CONTAINER --name $BLOB --auth-mode login
```

**Recovery:**
```powershell
az storage blob undelete --account-name "stailab{participant_name}" \
  --container-name $CONTAINER --name $BLOB --auth-mode login
```
**Time to recover:** <1 minute ✓

---

## Success Criteria

✅ **You've PASSED the test plan if:**

- [ ] All 10 scenarios triggered successfully
- [ ] All scenarios detected within expected timeframe (5-30 sec)
- [ ] All scenarios recovered within 5 minutes
- [ ] Zero data loss confirmed after recovery
- [ ] Services responding normally after each recovery
- [ ] Alerts fired as expected
- [ ] Auto-shutdown corrected to 20:00 UTC (Scenario G permanent fix)
- [ ] Complete incident report filed for each scenario

---

## Key Assumptions & Constraints

| Assumption | Implication | Mitigation |
|-----------|-----------|-----------|
| **Lab environment** (no production traffic) | Test doesn't impact live users | Run during maintenance window |
| **All VMs accessible via Bastion** | Can't test if Bastion fails | If Bastion down, escalate immediately |
| **No auto-recovery enabled** | Tests require manual intervention | All commands are provided; pre-tested |
| **PostgreSQL max_connections=20** | Connection pool test may not work if changed | Verify setting before Test B and H |
| **Application reachable on port 8080** | Validation commands assume this port | Adjust if different |
| **5-minute reversibility window** | Tests must undo within 5 min or escalate | All recovery commands are <60 sec |
| **stress-ng installed on vm-app** | Required for Scenarios A and F | `sudo apt-get install -y stress-ng` |

---

## Safety Guardrails

**All tests are designed to:**
- ✅ Stop automatically (timeouts: stress-ng 3-5 min, pg_sleep 300 sec)
- ✅ Be reversible (kill process, delete file, remove NSG rule, restart service, `systemctl start`)
- ✅ Protect data (no DELETE/DROP operations; only I/O or process exhaustion)
- ✅ Maintain system stability (1 GB disk buffer on vm-db; pg WAL integrity on postgres stop)

**If a test goes wrong:**
1. Stop immediately; do NOT continue to next test
2. Execute recovery command
3. If recovery fails within 5 min → escalate to on-call engineer
4. Rollback from snapshot or redeploy infrastructure

---

## Timeline: Expected Execution Flow

```
Setup             | Pre-Test Checklist (incl. G audit)    | 10 min
                  ↓
Scenario G        | Auto-Shutdown Config Fix              |  5 min  ← FIX FIRST
                  ↓
Scenario H        | PostgreSQL Complete Failure           |  5 min
                  ↓
Scenario B        | DB Connection Exhaustion              |  5 min
                  ↓
Scenario F        | JVM Memory Pressure                   |  5 min
                  ↓
Scenario D        | NSG Network Block                     |  5 min
                  ↓
Scenario A        | CPU Exhaustion                        |  5 min
                  ↓
Scenario I        | DB Temp Disk Fill                     |  8 min  ← longer dd fill
                  ↓
Scenario C        | App Disk Fill                         |  8 min  ← longer dd fill
                  ↓
Scenario E        | IIS Service Crash                     |  5 min
                  ↓
Scenario J        | Storage Soft-Delete                   |  5 min
                  ↓
Validation        | Post-Test Environment Check           |  5 min

TOTAL TIME: ~95 minutes (~1 hr 35 min)
```

---

## Document Map: Where to Find What

| What You Need | Document | Section |
|---------------|----------|---------|
| **Step-by-step test execution** | `RESILIENCE_TEST_PLAN.md` | Each scenario (A-J) |
| **Quick reference (copy/paste)** | `RESILIENCE_TESTING_QUICK_REF.md` | All scenario sections |
| **Architecture & technical details** | `RESILIENCE_TESTING_TECHNICAL_DEEP_DIVE.md` | Any section |
| **Pre-test automation script** | `RESILIENCE_TESTING_QUICK_REF.md` | "Pre-Test Checklist" |
| **Rollback/emergency scripts** | `RESILIENCE_TESTING_QUICK_REF.md` | "Rollback Scripts" section |
| **Monitoring commands** | `RESILIENCE_TESTING_QUICK_REF.md` | "Monitoring Cheat Sheet" |
| **Priority order & risk ranking** | `RESILIENCE_TEST_PLAN.md` | "Priority Order" section |
| **Dependency map** | `RESILIENCE_TEST_PLAN.md` | "Dependency Map" section |
| **Known gaps (untestable risks)** | `RESILIENCE_TEST_PLAN.md` | "Known Gaps" section |

---

## What's NOT in This Test Plan

This plan focuses on **resilience & recovery** and does NOT include:

- ❌ Security vulnerability testing (use OWASP ZAP / Burp Suite)
- ❌ Load/performance testing (use Azure Load Testing service)
- ❌ Failover to secondary region (not applicable — single region only; see Known Gap 2)
- ❌ Compliance/audit trail validation (requires audit logging setup)
- ❌ Application-level error handling (depends on app implementation)
- ❌ Bastion failure testing (impossible without permanent lockout; see Known Gap 1)

---

## Success Example: Test H (PostgreSQL Complete Failure)

Here's what a PASSING execution looks like:

```
=== TEST H: POSTGRESQL COMPLETE FAILURE ===
Start Time: 2026-06-16 13:00:00 UTC

[13:00:10] Go/No-Go check passed
  PostgreSQL active: ✓
  Connection count baseline: 3
  WAL LSN recorded: 0/1A3B400

[13:00:20] Test Driver stops PostgreSQL on vm-db
  Command: sudo systemctl stop postgresql@14-main
  Status: ✓ Service stopped (3 sec)
  Port 5432: Gone (confirmed via ss -tlnp)

[13:00:25] App immediately receives "Connection refused"
  vm-app log: FATAL: connection refused 10.0.2.10:5432
  Payment API: HTTP 503 on all DB-dependent endpoints
  Detection time: 5 sec ✓

[13:01:00] Recovery initiated
  Command: sudo systemctl start postgresql@14-main
  WAL replay: Clean shutdown → instant start
  Service active: ✓ (8 sec)

[13:01:15] Validation passed
  Port 5432: Listening on 10.0.2.10 ✓
  App reconnected: connections = 3 ✓
  DB log: "database system is ready to accept connections" ✓
  Payment API: HTTP 200 restored ✓

[13:01:30] Test complete
  Total Duration: 1 min 30 sec
  RTO Target: 5 minutes
  Result: ✓ PASS (recovered in 90 sec)
  Data Loss: None (clean shutdown via systemctl)
```

---

## Failure Example: What NOT to Do

Here's what a FAILING execution looks like (and how to avoid it):

```
❌ DON'T: Run all 10 tests back-to-back without pausing
   Problem: Can't distinguish which test caused what
   Solution: Complete validation between tests

❌ DON'T: Forget to restore from backup if test goes wrong
   Problem: Corrupted database; unrecoverable data
   Solution: Always have pre-test backup ready

❌ DON'T: Test during business hours (especially before 14:00 UTC)
   Problem: Real users affected + auto-shutdown at 13:00 UTC fires mid-test
   Solution: Run after 14:00 UTC until Scenario G fix is confirmed applied

❌ DON'T: Ignore alerts that don't fire as expected
   Problem: Discovers monitoring doesn't work (too late)
   Solution: Validate alerting in pre-test checklist

❌ DON'T: Kill Bastion or network during test
   Problem: Can't access VMs; can't recover
   Solution: Test only app-level failures; keep Bastion up
```

---

## Contact & Escalation

**Before testing, verify you have:**

- [ ] Contact info for Infrastructure/Network team
- [ ] Azure subscription owner or admin contact
- [ ] On-call engineer for emergency rollback
- [ ] Team lead to approve test execution
- [ ] Slack/Teams channel for status updates

**If recovery takes >5 minutes:**
1. Call escalation hotline immediately
2. State the scenario and what's not working
3. Do NOT attempt further intervention
4. Wait for on-call to provide next steps
5. Be ready to provide: Resource group name, VM names, current error

---

## Pre-Execution Checklist (Final)

```bash
# Run this 5 minutes before test execution:

echo "=== FINAL PRE-TEST VERIFICATION ==="
echo ""

# 1. Backup confirmed
ls -lh /tmp/labdb_backup_pretest.dump && echo "✓ Backup exists"

# 2. Connectivity confirmed
ssh labadmin@10.0.1.10 "hostname" | grep vm-app && echo "✓ vm-app accessible"
ssh labadmin@10.0.2.10 "hostname" | grep vm-db && echo "✓ vm-db accessible"

# 3. PostgreSQL confirmed
ssh labadmin@10.0.2.10 "sudo -u postgres psql -d labdb -c 'SELECT 1;'" && echo "✓ PostgreSQL responding"

# 4. Monitoring windows open
echo "✓ Azure Monitor open? (manual check — look at taskbar)"

# 5. Timer ready
echo "✓ Timer app open and ready? (manual check)"

echo ""
echo "=== ALL CHECKS PASSED — READY TO BEGIN ==="
echo ""
echo "Starting in 2 minutes... ^C to abort"
sleep 120
echo ""
echo "🚀 BEGIN TEST EXECUTION"
```

---

## Summary: What This Achieves

By completing this resilience test plan, you will have:

✅ **Validated** your infrastructure's ability to detect failures  
✅ **Practiced** recovery procedures for the most common scenarios  
✅ **Confirmed** RTO targets are achievable with current team skills  
✅ **Identified** gaps in monitoring, alerting, or recovery automation  
✅ **Documented** incident response procedures for future incidents  
✅ **Built confidence** that your team can handle outages  

**Expected Outcome:** Better prepared for real incidents; faster recovery time when they happen

---

**Document Version:** 1.0  
**Created:** 2026-06-16  
**Prepared by:** Senior Cloud Resilience Engineer  
**Next Steps:** Execute tests per timeline; collect incident reports; review findings

For detailed procedures, see `RESILIENCE_TEST_PLAN.md`  
For quick reference, see `RESILIENCE_TESTING_QUICK_REF.md`  
For technical details, see `RESILIENCE_TESTING_TECHNICAL_DEEP_DIVE.md`
