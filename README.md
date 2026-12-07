# 🛡️ MoMo Shield

### A mobile money fraud detection system built in SQL Server

**Author:** Selorm Yao Junior Ahiabor ([@McSelorm](https://github.com/McSelorm)) · System Administrator & Ethical Hacker
**Tools:** Microsoft SQL Server, T-SQL, SSMS

---

## The problem

In Ghana, millions of people send money by phone every day. Criminals know this. They break into accounts at night, push the stolen money through "mule" wallets in minutes, and cash it out at an agent before anyone wakes up.

**MoMo Shield is a database that catches them.** It stores mobile money activity and runs 8 detection rules over it. It gives every wallet a risk score, freezes the dangerous ones automatically and follows stolen money hop by hop to the agent where it was cashed out.

> All people, phone numbers and networks in this project are **fake**. The three networks (SikaPay, AkwaabaCash, KwikMoney) are made up. No real company or person is described.

---

## What is inside

| Part | What it does |
|---|---|
| **Safe database design** | 6 schemas, 15+ tables, primary and foreign keys, and CHECK constraints that refuse bad data (e.g. under-18 customers, sending money to yourself, a cash-out without an agent). |
| **Realistic data generator** | 600 customers, 40 agents and 24,000 transactions over 3 months. No loops, just set-based SQL. A "repeatable random" function means everyone who runs it gets **the same data**. |
| **Hidden fraud** | 7 kinds of fraud are hidden inside the normal data, with an answer key (`fraud.KnownFraud`). |
| **Money-moving procedures** | `usp_PostTransfer` moves money "all or nothing" with transactions, row locks, balance checks, daily limits and error logging. `usp_ReverseTxn` undoes mistakes safely. |
| **Tamper protection** | Triggers stop anyone from deleting or editing a posted transaction, and log every wallet freeze with a reason. |
| **Fraud engine (8 rules)** | Velocity, night-time spikes, untrusted phones, shared phones, structuring, money-mule pass-through, agent z-score outliers, dormant accounts waking up. |
| **Risk scoring + auto-freeze** | Every wallet gets a 0–100 score and a band (LOW → CRITICAL). CRITICAL wallets are frozen automatically. |
| **Follow the money** | A recursive CTE traces stolen money from the victim through each mule to the cash-out. |
| **Data warehouse** | A star schema (1 fact table, 5 dimensions) for fast reporting. |
| **15 analysis questions** | Business and security questions answered with window functions, PIVOT, percentiles and "gaps and islands". |
| **Rules are graded** | Precision (how often a rule is right) and recall (how much fraud we caught), measured against the answer key. |
| **14 automatic tests** | Run one script and every test says PASS or FAIL. |

---

## How the fraud works (the story in the data)

```mermaid
flowchart LR
    V["😟 Victim wallet<br/>(account taken over at 2am)"] -->|GHS 4,500<br/>attacker phone| M1["Mule 1"]
    M1 -->|GHS 4,400<br/>7 min later| M2["Mule 2"]
    M2 -->|GHS 4,300<br/>8 min later| M3["Mule 3"]
    M3 -->|GHS 4,000 cash<br/>12 min later| A["🏪 Suspicious agent"]
    R["📱 One 'ring phone'<br/>controls all 6 mules"] -.-> M1
    R -.-> M2
    R -.-> M3
```

| Hidden pattern | What happens | Rules that catch it |
|---|---|---|
| ACCOUNT_TAKEOVER | 3 victims emptied between 1am and 3am from a strange phone | R02, R03, R04, R06 |
| MULE_CHAIN | Stolen money jumps through mule wallets and is cashed out within 30 minutes | R02, R03, R06 |
| MULE_RING_SETUP | All 6 mule wallets were set up on one phone | R04 |
| DORMANT_TAKEOVER | A wallet quiet for ~2 months suddenly sends GHS 3,000 near midnight | R03, R04, R06, R08 |
| VELOCITY_BURST | 14 transfers in 39 minutes | R01 |
| STRUCTURING | 5 transfers just under GHS 2,000 in one day (avoiding review) | R05 |
| AGENT_COLLUSION | One agent books 30 big round cash-outs; every mule cashes out there | R07 |

---

## The 8 detection rules

| Code | Rule | SQL technique |
|---|---|---|
| R01 | 10+ transfers in 60 minutes | `CROSS APPLY` sliding time window |
| R02 | Night transfer ≥ GHS 1,000 and ≥ 5× the wallet's 30-day average | `OUTER APPLY` personal baseline |
| R03 | ≥ GHS 1,000 sent from a phone not linked to the wallet | `NOT EXISTS` against trusted devices |
| R04 | One phone used by 4+ wallets | `COUNT(*) OVER (PARTITION BY)` |
| R05 | 3+ transfers of GHS 1,800–1,999.99 in 24 hours | `CROSS APPLY` window |
| R06 | Receives ≥ GHS 500 and sends 90%+ out within 30 minutes | `CROSS APPLY` money-out sum |
| R07 | Agent's share of big round cash-outs has z-score ≥ 3 | `AVG() OVER ()`, `STDEV() OVER ()` |
| R08 | 45+ days quiet, then sends ≥ GHS 1,000 | `LAG()` |

Detection is **idempotent**: you can run it again and again, and it never creates the same alert twice. It uses a NULL-safe `EXISTS (... INTERSECT ...)` check.

---

## Database design

```mermaid
erDiagram
    REGION   ||--o{ CUSTOMER      : "lives in"
    NETWORK  ||--o{ CUSTOMER      : "uses"
    CUSTOMER ||--|| WALLET        : "owns"
    WALLET   ||--o{ WALLET_DEVICE : "trusts"
    DEVICE   ||--o{ WALLET_DEVICE : "trusted by"
    WALLET   ||--o{ TXN           : "sends / receives"
    AGENT    ||--o{ TXN           : "handles cash"
    DEVICE   ||--o{ TXN           : "used for"
    TXN_TYPE ||--o{ TXN           : "describes"
    DETECTION_RULE ||--o{ ALERT   : "raises"
    TXN      ||--o{ ALERT         : "flagged by"
    WALLET   ||--o{ ALERT         : "flagged by"
    WALLET   ||--o| WALLET_RISK   : "scored as"
    TXN      ||--o| KNOWN_FRAUD   : "confirmed as"
```

**Schemas:** `ref` (lookups) · `core` (business data) · `fraud` (rules, alerts, scores) · `audit` (logs) · `dw` (warehouse) · `util` (helpers)

**Star schema:** `dw.FactTransaction` (one row per transaction) joined to `DimDate`, `DimTime`, `DimCustomer` (used twice, as sender and receiver), `DimAgent` and `DimTxnType`.

---

## How to run it

**You need:** SQL Server 2019 or newer (Developer or Express edition is free) and SSMS.

**Option 1: one click.** Open `sql/00_run_all.sql` in SSMS, turn on **Query → SQLCMD Mode**, change the folder path on the `:setvar` line, and press **F5**.

**Option 2: step by step.** Open and run the files `01` to `14` in order.

| File | What it does |
|---|---|
| `01_create_database.sql` | Creates the database and schemas |
| `02_create_tables.sql` | Tables, keys, constraints, indexes |
| `03_create_helpers.sql` | Number table + repeatable random function |
| `04_seed_reference_data.sql` | Regions, networks, transaction types, rules |
| `05_generate_customers_wallets.sql` | 600 customers, wallets, phones, 40 agents |
| `06_generate_transactions.sql` | 24,000 transactions + hidden fraud + balances |
| `07_business_logic.sql` | Transfer / reversal / freeze procedures and triggers |
| `08_fraud_detection.sql` | The 8 rules, risk scoring, auto-freeze |
| `09_money_trail.sql` | Recursive "follow the money" trace |
| `10_data_warehouse.sql` | Star schema + load procedure |
| `11_views.sql` | Readable views, precision and recall views |
| `12_run_engine.sql` | Runs detection → scoring → freezing → warehouse load |
| `13_analysis_questions.sql` | 15 questions and answers |
| `14_tests.sql` | 14 automatic PASS/FAIL tests |

**Try it yourself:**

```sql
-- Send GHS 50 from wallet 10 to wallet 20
DECLARE @NewTxn BIGINT;
EXEC core.usp_PostTransfer @FromWalletID = 10, @ToWalletID = 20, @Amount = 50, @NewTxnID = @NewTxn OUTPUT;
SELECT * FROM core.vw_TxnDetail WHERE TxnID = @NewTxn;

-- Follow the money from any stolen transfer
EXEC fraud.usp_TraceMoney @StartTxnID = <TxnID from fraud.KnownFraud>;
```

---

## Results

### ✅ 14 of 14 tests passed

![MoMo Shield test results: 14 of 14 tests passed](docs/test-results.png)

Every test passes: the money always adds up, bad data is blocked, transactions cannot be deleted or edited, frozen wallets cannot send money, every hidden fraud pattern is detected, and the money trail reaches the cash-out.

To explore the results yourself after running `12_run_engine.sql`:

- **Rule precision:** `SELECT * FROM fraud.vw_RulePerformance;`
- **Fraud recall:** `SELECT * FROM fraud.vw_PatternRecall;`
- **Watchlist:** `SELECT TOP 15 * FROM fraud.vw_RiskWatchlist;`

**An honest note:** the fraud here is planted, so high recall shows the rules work *as designed*. Real fraud is messier. Criminals change their behaviour, so real rules need tuning, and the false alarms in `vw_RulePerformance` show the trade-off every fraud team has to manage.

---

## What I learned

- How to design a database that **protects itself** with constraints and triggers instead of trusting the app
- How to move money safely with **transactions, locks and error handling**
- How to think like an attacker (account takeover, mules, structuring) and turn each idea into a **SQL rule**
- How to measure a detection system with **precision and recall**
- How to build a **star schema** and answer business questions with **window functions**

## Ideas for next time

- Schedule `12_run_engine.sql` nightly with SQL Server Agent
- Add a Power BI dashboard on top of the `dw` schema
- Let investigators mark alerts CONFIRMED / DISMISSED and re-weight the rules automatically

---

*MIT License · Built by Selorm Ahiabor, 2026*
