# Resilience Test Plan: Document Index & Getting Started Guide

## 📋 Start Here

**If you have 5 minutes:** Read [RESILIENCE_TEST_SUMMARY.md](RESILIENCE_TEST_SUMMARY.md)  
**If you have 30 minutes:** Read Summary + [RESILIENCE_TEST_PLAN.md](RESILIENCE_TEST_PLAN.md) (Test Scenarios A-E sections)  
**If you have 2 hours:** Read all documents in order below

---

## 📚 Complete Document Set

### 1. **RESILIENCE_TEST_SUMMARY.md** (Executive Overview)
**Read first. Duration: 5 minutes**
- 60-second overview of what you're testing
- Quick table of all 5 scenarios
- Pre-test requirements
- Success criteria
- Timeline: 1 hour total execution
- What's NOT included
- Contact & escalation info

**Start here if:** You're new to this test plan or need to brief stakeholders

---

### 2. **RESILIENCE_TEST_PLAN.md** (Detailed Test Plan)
**Read second. Duration: 45 minutes**

Contains the complete test procedures for each scenario with:

#### Pre-Test Safety Checklist
- [ ] Backup verification
- [ ] Snapshot creation
- [ ] Bastion testing
- [ ] Monitoring dashboards
- [ ] Participant role assignment
- [ ] Communication channels
- [ ] RTO timers

#### 5 Test Scenarios (A through E)

Each scenario includes:
1. **Scenario Name** — Human-readable title
2. **Description** — What failure you're simulating
3. **Trigger Command** — Exact copy/paste command to start test
4. **Verification Command** — How to confirm test is active
5. **Expected Impact** — Effect on each VM/service
6. **Recovery Command** — Exact copy/paste to fix
7. **Validation Command** — Proof recovery is complete
8. **RTO Target** — How fast you should recover
9. **Go/No-Go Checklist** — Pre-test verification

**Use this document when:** Actually executing the tests

---

### 3. **RESILIENCE_TESTING_QUICK_REF.md** (Copy/Paste Commands)
**Read/use during testing. Duration: Quick reference while executing**

Condensed version with:
- Environment variables (set once at top)
- Automated pre-test checklist (bash script)
- One-liner trigger/recovery/validation for each scenario
- Monitoring commands cheat sheet
- Emergency rollback scripts
- Slack/Teams status message templates
- Common troubleshooting table
- Test scorecard template

**Use this document when:** You're in the middle of a test and need quick commands

---

### 4. **RESILIENCE_TESTING_TECHNICAL_DEEP_DIVE.md** (Architecture & Analysis)
**Read for deeper understanding. Duration: 60 minutes (optional but valuable)**

Contains:
- Network architecture diagram (ASCII art)
- NSG rules detailed breakdown
- Storage subsystem analysis
- Database configuration (PostgreSQL)
- Compute sizing & burstable VM behavior
- Connectivity flow analysis
- Failure mode analysis (FMEA table)
- Resilience maturity assessment
- Production recommendations
- Backup/restore procedures
- Monitoring & observability setup
- OS details per VM

**Use this document when:** 
- You want to understand WHY something works the way it does
- Troubleshooting unexpected behavior
- Preparing to move this infrastructure to production
- Training new team members

---

## 🚀 Quick Start: 15-Minute Setup

### Step 1: Read the Summary (5 min)
```bash
cat RESILIENCE_TEST_SUMMARY.md | head -100
```

### Step 2: Run Pre-Test Checklist (5 min)
From [RESILIENCE_TESTING_QUICK_REF.md](RESILIENCE_TESTING_QUICK_REF.md):
```bash
# Set environment variables
export RG="rg-ailab-{your_participant_name}"
export APP_IP="10.0.1.10"
export DB_IP="10.0.2.10"
export WIN_IP="10.0.1.20"

# Backup database
ssh labadmin@$DB_IP "sudo -u postgres pg_dump -d labdb -Fc -f /tmp/labdb_backup_pretest.dump"

# Verify connectivity
ssh labadmin@$APP_IP "hostname"
ssh labadmin@$DB_IP "hostname"

# Check prerequisites
ssh labadmin@$APP_IP "which stress-ng || sudo apt-get install -y stress-ng"
ssh labadmin@$DB_IP "sudo -u postgres psql -d labdb -c \"SHOW max_connections;\""
```

### Step 3: Assign Roles (5 min)
- **Test Driver:** Person executing commands (read RESILIENCE_TEST_PLAN.md)
- **Monitor:** Person watching metrics (open Azure Monitor dashboards)
- **Recovery Lead:** Person with rollback authority
- **Observer:** Documents results (has scorecard from QUICK_REF.md)

---

## 📊 Scenario Quick Reference

| Scenario | VM | Failure Type | Trigger | Recovery | Time |
|----------|-----|--------------|---------|----------|------|
| **A** | vm-app | CPU 100% stress | `stress-ng --cpu 2` | `killall stress-ng` | ~2 min |
| **B** | vm-db | Connection pool full | 20× `pg_sleep(300)` | `pg_terminate_backend()` | ~2 min |
| **C** | vm-app | Disk fills (20 GB) | `dd ... 20000 MB` | `rm diskfill.bin` | ~3 min |
| **D** | NSG | Network blocked | `az nsg rule create (Deny)` | `az nsg rule delete` | ~2 min |
| **E** | vm-win | IIS service stops | `Stop-Service W3SVC` | `Start-Service W3SVC` | ~2 min |

---

## ⏱️ Execution Timeline

```
T+00:00   Pre-test checklist & safety verification      (10 min)
T+10:00   Scenario A: CPU Exhaustion                    (5 min test, 3 min recovery)
T+18:00   Scenario B: DB Connection Exhaustion          (5 min test, 3 min recovery)
T+26:00   Scenario C: Disk Fill                         (8 min test, 3 min recovery)
T+37:00   Scenario D: Network Misconfiguration          (5 min test, 3 min recovery)
T+45:00   Scenario E: IIS Service Failure               (5 min test, 3 min recovery)
T+53:00   Post-test validation & incident reporting     (5 min)
T+58:00   ✅ COMPLETE
```

---

## 🛡️ Safety Guardrails

**All tests include automatic stopping:**
- stress-ng: 5-minute timeout (auto-stops)
- PostgreSQL: 300-second sleep (auto-stops)
- Disk fill: Manual deletion only (safe)
- NSG rule: Manual deletion only (safe)
- IIS: Manual restart only (safe)

**If test doesn't stop automatically:** Escalate immediately

---

## ❓ FAQ

### Q: Can I run all tests back-to-back?
**A:** Technically yes, but DON'T. Always complete validation between tests so you know which test caused what. Gaps between tests: 5 minutes.

### Q: What if a test goes wrong?
**A:** See "Escalation & Rollback" section in RESILIENCE_TEST_PLAN.md. Have backup ready. If recovery takes >5 min, escalate.

### Q: Can I run this on production?
**A:** Absolutely NOT. This test intentionally breaks things. Use only in dev/test environments with no live traffic.

### Q: Which document has the commands I copy/paste?
**A:** RESILIENCE_TESTING_QUICK_REF.md has condensed one-liners. RESILIENCE_TEST_PLAN.md has detailed procedures.

### Q: How do I understand WHY things work this way?
**A:** Read RESILIENCE_TESTING_TECHNICAL_DEEP_DIVE.md for architecture, NSG rules, database config, etc.

### Q: What's the minimum team size to run this?
**A:** 3 people (Test Driver, Monitor, Recovery Lead). Observer optional but recommended.

### Q: If I want to improve this plan, what should I update?
**A:** After test execution, review "Post-Test Summary" section in RESILIENCE_TEST_PLAN.md. Capture lessons learned. Update procedures as needed.

---

## 📄 Document Mapping: What's in Each File

```
RESILIENCE_TEST_SUMMARY.md
├─ 60-second overview
├─ What you're testing
├─ Pre-test requirements
├─ Success criteria
├─ Timeline
├─ Key assumptions
└─ Contact/escalation

RESILIENCE_TEST_PLAN.md (THE MAIN DOCUMENT)
├─ Pre-test Safety Checklist (GO/NO-GO)
├─ Scenario A: CPU Exhaustion
│  ├─ Description
│  ├─ Trigger Command
│  ├─ Expected Impact
│  ├─ Recovery Command
│  ├─ Validation Command
│  ├─ RTO Target
│  └─ Go/No-Go Check
├─ Scenario B: DB Connection Pool
│  └─ (Same structure as A)
├─ Scenario C: Disk Fill
│  └─ (Same structure as A)
├─ Scenario D: Network Misconfiguration
│  └─ (Same structure as A)
├─ Scenario E: IIS Service Failure
│  └─ (Same structure as A)
├─ Master Test Execution Timeline
├─ Post-Test Validation & Reporting
├─ Key Assumptions & Limitations
├─ Escalation & Rollback
└─ Success Criteria

RESILIENCE_TESTING_QUICK_REF.md
├─ Environment Variables (set once)
├─ Pre-Test Checklist (bash script)
├─ Scenario A-E Quick Ref (trigger, recovery, validate)
├─ Monitoring Commands Cheat Sheet
├─ Rollback Scripts (emergency)
├─ Slack/Teams Status Messages
├─ Troubleshooting Table
├─ References
└─ Test Scorecard Template

RESILIENCE_TESTING_TECHNICAL_DEEP_DIVE.md
├─ Architecture Overview (diagram)
├─ Network Security Configuration (NSG breakdown)
├─ Storage Subsystem Analysis
├─ Database Configuration (PostgreSQL details)
├─ Compute Sizing (burstable VMs)
├─ Connectivity Flow Analysis
├─ Failure Mode Analysis (FMEA)
├─ Resilience Maturity Assessment
├─ Recommendations for Production
├─ Monitoring & Observability
├─ VM OS Details
└─ Conclusion
```

---

## 🎯 Success Looks Like

After completing all 5 scenarios, you should have:

✅ Detected all failures within expected time (<30 sec)  
✅ Recovered all services within 5 minutes  
✅ Zero data loss across all tests  
✅ Alerts firing correctly  
✅ Team proficient in incident response  
✅ Documentation of actual recovery times  
✅ Identified gaps in monitoring/automation  
✅ Confidence to handle real outages  

---

## 🔗 How to Use These Documents

### First Time Setup
1. Read RESILIENCE_TEST_SUMMARY.md (5 min)
2. Print or bookmark RESILIENCE_TEST_PLAN.md (Main reference during execution)
3. Have RESILIENCE_TESTING_QUICK_REF.md open as copy/paste source

### During Test Execution
- Keep RESILIENCE_TEST_PLAN.md open (step-by-step procedures)
- Use RESILIENCE_TESTING_QUICK_REF.md for commands
- Reference RESILIENCE_TESTING_TECHNICAL_DEEP_DIVE.md if something unexpected happens

### After Test Execution
- Fill out incident reports from QUICK_REF.md scorecard
- Review lessons learned
- Update procedures based on actual experience
- Schedule next test in 6-12 months

---

## 📞 Support & Escalation

**Questions about procedures?**
- See RESILIENCE_TEST_PLAN.md (sections A-E have detailed explanations)

**Need quick commands?**
- See RESILIENCE_TESTING_QUICK_REF.md

**Want to understand architecture?**
- See RESILIENCE_TESTING_TECHNICAL_DEEP_DIVE.md

**Test going wrong?**
- See "Escalation & Rollback" in RESILIENCE_TEST_PLAN.md
- Stop immediately
- Call on-call engineer
- Have backup ready

---

## 📊 Ready to Begin?

```
✓ Read RESILIENCE_TEST_SUMMARY.md (5 min)
✓ Review RESILIENCE_TEST_PLAN.md Pre-Test Checklist
✓ Run pre-test commands from RESILIENCE_TESTING_QUICK_REF.md
✓ Assign roles (Test Driver, Monitor, Recovery Lead)
✓ Open Azure Monitor dashboards
✓ Set timer to 1 hour
✓ Execute Test Scenarios A through E
✓ Document results in scorecard
✓ Celebrate completion! 🎉
```

**Expected total time:** 1 hour

**Estimated preparation time before test:** 15 minutes

**Estimated time to review and understand all docs:** 2 hours (optional)

---

**Version:** 1.0  
**Last Updated:** 2026-06-16  
**Next Review:** After first test execution  

---

## 🗂️ File List (All Documents in This Package)

1. `RESILIENCE_TEST_SUMMARY.md` — Start here (5 min read)
2. `RESILIENCE_TEST_PLAN.md` — Main test procedures (detailed)
3. `RESILIENCE_TESTING_QUICK_REF.md` — Commands & cheat sheets
4. `RESILIENCE_TESTING_TECHNICAL_DEEP_DIVE.md` — Architecture deep dive
5. `README.md` — This document

**Total documentation:** ~25,000 words, fully executable procedures

---

**Questions? See the appropriate document above. Everything you need is included.**
