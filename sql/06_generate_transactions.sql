/*****************************************************************************************************************
NAME:    06_generate_transactions.sql
PURPOSE: Create 3 months of mobile money activity (Sept - Nov 2026) and hide real-looking fraud inside it.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: about 30 - 60 seconds

NOTES:
    PART A - 24,000 normal transactions. Most happen in the daytime, cash-in/cash-out amounts are in steps of 10,
             transfers are mostly small (lots of GHS 20 - 300, a few big ones). About 2% fail.

    PART B - Fraud is hidden inside the normal data. These are the stories the detection rules must find:
        1. ACCOUNT_TAKEOVER   A criminal gets into 3 victims' wallets and empties them at 1-3am from his own phone.
        2. MULE_CHAIN         The stolen money jumps through "mule" wallets in minutes, then is cashed out.
        3. MULE_RING_SETUP    All 6 mule wallets were set up on ONE phone (the "ring phone").
        4. DORMANT_TAKEOVER   A wallet that was quiet for almost 2 months suddenly sends GHS 3,000 at midnight.
        5. VELOCITY_BURST     One wallet fires off 14 transfers in 39 minutes.
        6. STRUCTURING        One wallet sends 5 transfers just under GHS 2,000 in one day (avoiding the review line).
        7. AGENT_COLLUSION    One agent books 30 suspicious big round cash-outs, and is where every mule cashes out.

    Every planted transaction is written to fraud.KnownFraud (the answer key) so we can grade the rules later.

    PART C - Sets every wallet's balance so the money adds up and no wallet is below zero.
******************************************************************************************************************/

USE MoMoShield;
GO

SET NOCOUNT ON;

DECLARE @TxnCount INT          = 24000;
DECLARE @Start    DATETIME2(0) = '2026-09-01T00:00:00';

/* ---------- Helper lists ---------- */
DROP TABLE IF EXISTS #W;
DROP TABLE IF EXISTS #A;
DROP TABLE IF EXISTS #Pick;

SELECT ROW_NUMBER() OVER (ORDER BY w.WalletID) AS Rn, w.WalletID, wd.DeviceID
INTO #W
FROM core.Wallet AS w
JOIN core.WalletDevice AS wd ON wd.WalletID = w.WalletID;

SELECT ROW_NUMBER() OVER (ORDER BY a.AgentID) AS Rn, a.AgentID
INTO #A
FROM core.Agent AS a;

/* Wallets numbered inside each KYC level, so we can pick fraud actors with the right limits */
SELECT w.WalletID,
       c.KYCLevel,
       wd.DeviceID,
       ROW_NUMBER() OVER (PARTITION BY c.KYCLevel ORDER BY w.WalletID) AS KRn,
       COUNT(*)     OVER (PARTITION BY c.KYCLevel)                      AS KCount
INTO #Pick
FROM core.Wallet AS w
JOIN core.Customer AS c      ON c.CustomerID = w.CustomerID
JOIN core.WalletDevice AS wd ON wd.WalletID  = w.WalletID;

DECLARE @WalletCount INT = (SELECT COUNT(*) FROM #W);
DECLARE @AgentCount  INT = (SELECT COUNT(*) FROM #A);

/* ---------- Choose the people in the fraud stories ---------- */
DECLARE @V1 INT, @V2 INT, @V3 INT, @Dormant INT,
        @M1 INT, @M2 INT, @M3 INT, @M4 INT, @M5 INT, @M6 INT,
        @Velocity INT, @VelocityDevice INT, @Structurer INT, @StructurerDevice INT,
        @BadAgent INT;

SELECT @V1      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = 2;
SELECT @V2      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = 5;
SELECT @V3      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = 9;
SELECT @Dormant = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = 20;
SELECT @M1      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = KCount;
SELECT @M2      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = KCount - 1;
SELECT @M3      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = KCount - 2;
SELECT @M4      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = KCount - 3;
SELECT @M5      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = KCount - 4;
SELECT @M6      = WalletID FROM #Pick WHERE KYCLevel = 3 AND KRn = KCount - 5;
SELECT @Velocity   = WalletID, @VelocityDevice   = DeviceID FROM #Pick WHERE KYCLevel = 1 AND KRn = 30;
SELECT @Structurer = WalletID, @StructurerDevice = DeviceID FROM #Pick WHERE KYCLevel = 2 AND KRn = 7;
SELECT @BadAgent   = AgentID FROM #A WHERE Rn = 17;

IF @V1 IS NULL OR @V2 IS NULL OR @V3 IS NULL OR @Dormant IS NULL OR @M6 IS NULL
   OR @Velocity IS NULL OR @Structurer IS NULL OR @BadAgent IS NULL
    THROW 50100, 'Could not pick all the fraud actors. Run scripts 01 to 05 first.', 1;

/* =====================================================================================
   PART A - normal transactions
   ===================================================================================== */
WITH Seeds AS
(
    SELECT n.N,
           util.fn_Rand(CONCAT('t-w-',     n.N), @WalletCount) + 1   AS WRn,
           util.fn_Rand(CONCAT('t-to-',    n.N), @WalletCount - 1) + 1 AS ToOffset,
           util.fn_Rand(CONCAT('t-type-',  n.N), 100)    AS TypeRoll,
           util.fn_Rand(CONCAT('t-day-',   n.N), 91)     AS DayOff,
           util.fn_Rand(CONCAT('t-night-', n.N), 100)    AS NightRoll,
           util.fn_Rand(CONCAT('t-hour-',  n.N), 16)     AS DayHour,
           util.fn_Rand(CONCAT('t-nhour-', n.N), 6)      AS NightHour,
           util.fn_Rand(CONCAT('t-sec-',   n.N), 3600)   AS SecOff,
           util.fn_Rand(CONCAT('t-amt-',   n.N), 100000) AS AmtRoll,
           util.fn_Rand(CONCAT('t-agent-', n.N), @AgentCount) + 1 AS ARn,
           util.fn_Rand(CONCAT('t-chan-',  n.N), 100)    AS ChanRoll,
           util.fn_Rand(CONCAT('t-fail-',  n.N), 100)    AS FailRoll
    FROM util.Numbers AS n
    WHERE n.N <= @TxnCount
),
Shaped AS
(
    SELECT s.*,
           CASE WHEN s.TypeRoll < 22 THEN 'DEP'
                WHEN s.TypeRoll < 40 THEN 'WDL'
                WHEN s.TypeRoll < 72 THEN 'P2P'
                WHEN s.TypeRoll < 82 THEN 'BIL'
                WHEN s.TypeRoll < 93 THEN 'AIR'
                ELSE 'MER' END AS TxnTypeCode,
           DATEADD(SECOND, s.SecOff,
               DATEADD(HOUR, CASE WHEN s.NightRoll < 3 THEN s.NightHour ELSE 6 + s.DayHour END,
                   DATEADD(DAY, s.DayOff, @Start))) AS TxnDateTime,
           ((s.WRn - 1 + s.ToOffset) % @WalletCount) + 1 AS ToRn          -- never the same wallet as the sender
    FROM Seeds AS s
)
INSERT INTO core.Txn (TxnTypeCode, FromWalletID, ToWalletID, AgentID, DeviceID, Channel, Amount, Fee, TxnDateTime, Status)
SELECT sh.TxnTypeCode,
       CASE WHEN sh.TxnTypeCode = 'DEP' THEN NULL ELSE fw.WalletID END,
       CASE WHEN sh.TxnTypeCode = 'DEP' THEN fw.WalletID
            WHEN sh.TxnTypeCode = 'P2P' THEN tw.WalletID
            ELSE NULL END,
       CASE WHEN sh.TxnTypeCode IN ('DEP', 'WDL') THEN a.AgentID END,
       CASE WHEN sh.TxnTypeCode IN ('DEP', 'WDL') THEN NULL ELSE fw.DeviceID END,
       CASE WHEN sh.TxnTypeCode IN ('DEP', 'WDL') THEN 'AGENT'
            WHEN sh.ChanRoll < 55 THEN 'USSD'
            ELSE 'APP' END,
       amt.Amount,
       ROUND(amt.Amount * tt.FeeRatePct / 100.0, 2),
       sh.TxnDateTime,
       CASE WHEN sh.FailRoll < 2 THEN 'FAILED' ELSE 'SUCCESS' END
FROM Shaped AS sh
JOIN #W AS fw ON fw.Rn = sh.WRn
JOIN #W AS tw ON tw.Rn = sh.ToRn
JOIN #A AS a  ON a.Rn  = sh.ARn
JOIN ref.TxnType AS tt ON tt.TxnTypeCode = sh.TxnTypeCode
CROSS APPLY
(
    SELECT CAST(CASE sh.TxnTypeCode
                    WHEN 'DEP' THEN 20 + 10 * (sh.AmtRoll % 120)                        -- GHS 20 .. 1,210
                    WHEN 'WDL' THEN 20 + 10 * (sh.AmtRoll % 120)
                    WHEN 'P2P' THEN 5 + 795.0 * SQUARE(sh.AmtRoll / 100000.0)           -- mostly small
                    WHEN 'BIL' THEN 20 + 380.0 * (sh.AmtRoll / 100000.0)
                    WHEN 'AIR' THEN 1 + (sh.AmtRoll % 50)
                    ELSE            5 + 595.0 * SQUARE(sh.AmtRoll / 100000.0)
                END AS DECIMAL(12,2)) AS Amount
) AS amt
/* Keep the "dormant" wallet completely quiet from 20 Sept, so it can wake up later */
WHERE NOT (sh.TxnDateTime >= '2026-09-20'
           AND (fw.WalletID = @Dormant OR (sh.TxnTypeCode = 'P2P' AND tw.WalletID = @Dormant)))
ORDER BY sh.TxnDateTime;

PRINT CONCAT('Part A done: ', @@ROWCOUNT, ' normal transactions.');

/* =====================================================================================
   PART B - plant the fraud
   ===================================================================================== */

/* Two criminal phones: the attacker's phone and the phone the mule ring uses */
INSERT INTO core.Device (Fingerprint, DeviceModel, FirstSeen)
VALUES (LEFT(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', 'attacker-phone'), 2), 16), 'Unknown Android', '2026-10-03T02:10:00'),
       (LEFT(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', 'ring-phone'),     2), 16), 'Tecno Pop 7',     '2026-09-25T09:55:00');

DECLARE @AttackerDevice INT = (SELECT DeviceID FROM core.Device
                               WHERE Fingerprint = LEFT(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', 'attacker-phone'), 2), 16));
DECLARE @RingDevice     INT = (SELECT DeviceID FROM core.Device
                               WHERE Fingerprint = LEFT(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', 'ring-phone'), 2), 16));

DECLARE @Plant TABLE
(
    PlantID       INT IDENTITY(1,1) PRIMARY KEY,
    Pattern       VARCHAR(30)   NOT NULL,
    Note          VARCHAR(200)  NOT NULL,
    TxnTypeCode   CHAR(3)       NOT NULL,
    FromWalletID  INT           NULL,
    ToWalletID    INT           NULL,
    AgentID       INT           NULL,
    DeviceID      INT           NULL,
    Channel       VARCHAR(5)    NOT NULL,
    Amount        DECIMAL(12,2) NOT NULL,
    TxnDateTime   DATETIME2(0)  NOT NULL
);

/* 3. Mule ring setup: every mule account buys GHS 5 airtime from the SAME phone */
INSERT INTO @Plant (Pattern, Note, TxnTypeCode, FromWalletID, ToWalletID, AgentID, DeviceID, Channel, Amount, TxnDateTime)
SELECT 'MULE_RING_SETUP', 'Mule account tested on the ring phone', 'AIR', m.WalletID, NULL, NULL, @RingDevice, 'APP', 5.00,
       DATEADD(MINUTE, 17 * m.Step, CAST('2026-09-25T10:00:00' AS DATETIME2(0)))
FROM (VALUES (@M1, 0), (@M2, 1), (@M3, 2), (@M4, 3), (@M5, 4), (@M6, 5)) AS m (WalletID, Step);

/* 1 + 2. Three account takeovers, each followed by a mule chain that ends in cash at the bad agent */
INSERT INTO @Plant (Pattern, Note, TxnTypeCode, FromWalletID, ToWalletID, AgentID, DeviceID, Channel, Amount, TxnDateTime)
VALUES
 -- Chain 1 : 3 October
 ('ACCOUNT_TAKEOVER', 'Victim 1 emptied at night from the attacker phone', 'P2P', @V1, @M1, NULL, @AttackerDevice, 'APP',   4500, '2026-10-03T02:14:00'),
 ('MULE_CHAIN',       'Chain 1 hop 1',                                     'P2P', @M1, @M2, NULL, @RingDevice,     'APP',   4400, '2026-10-03T02:21:00'),
 ('MULE_CHAIN',       'Chain 1 hop 2',                                     'P2P', @M2, @M3, NULL, @RingDevice,     'APP',   4300, '2026-10-03T02:29:00'),
 ('MULE_CHAIN',       'Chain 1 cash-out',                                  'WDL', @M3, NULL, @BadAgent, NULL,      'AGENT', 4000, '2026-10-03T02:41:00'),
 -- Chain 2 : 21 October
 ('ACCOUNT_TAKEOVER', 'Victim 2 emptied at night from the attacker phone', 'P2P', @V2, @M4, NULL, @AttackerDevice, 'APP',   3800, '2026-10-21T03:05:00'),
 ('MULE_CHAIN',       'Chain 2 hop 1',                                     'P2P', @M4, @M5, NULL, @RingDevice,     'APP',   3700, '2026-10-21T03:12:00'),
 ('MULE_CHAIN',       'Chain 2 hop 2',                                     'P2P', @M5, @M6, NULL, @RingDevice,     'APP',   3650, '2026-10-21T03:20:00'),
 ('MULE_CHAIN',       'Chain 2 cash-out',                                  'WDL', @M6, NULL, @BadAgent, NULL,      'AGENT', 3500, '2026-10-21T03:33:00'),
 -- Chain 3 : 14 November
 ('ACCOUNT_TAKEOVER', 'Victim 3 emptied at night from the attacker phone', 'P2P', @V3, @M2, NULL, @AttackerDevice, 'APP',   5200, '2026-11-14T01:48:00'),
 ('MULE_CHAIN',       'Chain 3 hop 1',                                     'P2P', @M2, @M6, NULL, @RingDevice,     'APP',   5100, '2026-11-14T01:55:00'),
 ('MULE_CHAIN',       'Chain 3 hop 2',                                     'P2P', @M6, @M1, NULL, @RingDevice,     'APP',   5000, '2026-11-14T02:04:00'),
 ('MULE_CHAIN',       'Chain 3 cash-out',                                  'WDL', @M1, NULL, @BadAgent, NULL,      'AGENT', 5000, '2026-11-14T02:18:00'),
 -- 4. Dormant wallet wakes up and is emptied into a mule, who cashes out 8 minutes later
 ('DORMANT_TAKEOVER', 'Quiet since mid-September, then GHS 3,000 leaves from the attacker phone',
                                                                           'P2P', @Dormant, @M5, NULL, @AttackerDevice, 'APP', 3000, '2026-11-12T23:50:00'),
 ('MULE_CHAIN',       'Cash-out after the dormant takeover',               'WDL', @M5, NULL, @BadAgent, NULL,      'AGENT', 2900, '2026-11-12T23:58:00');

/* 5. Velocity burst: 14 transfers, one every 3 minutes */
INSERT INTO @Plant (Pattern, Note, TxnTypeCode, FromWalletID, ToWalletID, AgentID, DeviceID, Channel, Amount, TxnDateTime)
SELECT 'VELOCITY_BURST', CONCAT('Burst transfer ', n.N + 1, ' of 14'), 'P2P', @Velocity, p.WalletID, NULL, @VelocityDevice, 'APP',
       CAST(50 + (n.N * 37) % 100 AS DECIMAL(12,2)),
       DATEADD(MINUTE, 3 * n.N, CAST('2026-10-18T13:00:00' AS DATETIME2(0)))
FROM (SELECT N - 1 AS N FROM util.Numbers WHERE N <= 14) AS n
JOIN #Pick AS p ON p.KYCLevel = 1 AND p.KRn = 40 + n.N;

/* 6. Structuring: 5 transfers just under GHS 2,000 in one day (total GHS 9,790 - also just under the KYC-2 limit) */
INSERT INTO @Plant (Pattern, Note, TxnTypeCode, FromWalletID, ToWalletID, AgentID, DeviceID, Channel, Amount, TxnDateTime)
SELECT 'STRUCTURING', 'Kept just under the GHS 2,000 review line', 'P2P', @Structurer, p.WalletID, NULL, @StructurerDevice, 'USSD',
       v.Amount, v.At
FROM (VALUES (50, 1950.00, CAST('2026-11-05T09:10:00' AS DATETIME2(0))),
             (60, 1980.00, CAST('2026-11-05T10:25:00' AS DATETIME2(0))),
             (70, 1900.00, CAST('2026-11-05T12:40:00' AS DATETIME2(0))),
             (80, 1990.00, CAST('2026-11-05T14:05:00' AS DATETIME2(0))),
             (90, 1970.00, CAST('2026-11-05T15:50:00' AS DATETIME2(0)))) AS v (KRn, Amount, At)
JOIN #Pick AS p ON p.KYCLevel = 2 AND p.KRn = v.KRn;

/* 7. Agent collusion: 30 big round cash-outs booked by the bad agent */
INSERT INTO @Plant (Pattern, Note, TxnTypeCode, FromWalletID, ToWalletID, AgentID, DeviceID, Channel, Amount, TxnDateTime)
SELECT 'AGENT_COLLUSION', 'Big round cash-out booked by the suspicious agent', 'WDL', p.WalletID, NULL, @BadAgent, NULL, 'AGENT',
       CAST(CHOOSE((n.N % 3) + 1, 1000, 1500, 2000) AS DECIMAL(12,2)),
       DATEADD(MINUTE, (n.N * 37) % 600, DATEADD(DAY, n.N * 2, CAST('2026-10-01T09:00:00' AS DATETIME2(0))))
FROM (SELECT N - 1 AS N FROM util.Numbers WHERE N <= 30) AS n
JOIN #Pick AS p ON p.KYCLevel = 2 AND p.KRn = 100 + 3 * n.N;

IF (SELECT COUNT(*) FROM @Plant) <> 6 + 14 + 14 + 5 + 30
    THROW 50101, 'Some planted fraud rows are missing - check the KYC level counts from script 05.', 1;

/* Insert the planted rows and remember which TxnID each one got.
   MERGE is used (instead of INSERT) because its OUTPUT clause can see the source columns (PlantID). */
DECLARE @Map TABLE (TxnID BIGINT PRIMARY KEY, PlantID INT NOT NULL);

MERGE INTO core.Txn AS tgt
USING
(
    SELECT p.*, CAST(ROUND(p.Amount * tt.FeeRatePct / 100.0, 2) AS DECIMAL(10,2)) AS Fee
    FROM @Plant AS p
    JOIN ref.TxnType AS tt ON tt.TxnTypeCode = p.TxnTypeCode
) AS src
ON 1 = 0
WHEN NOT MATCHED BY TARGET THEN
    INSERT (TxnTypeCode, FromWalletID, ToWalletID, AgentID, DeviceID, Channel, Amount, Fee, TxnDateTime, Status)
    VALUES (src.TxnTypeCode, src.FromWalletID, src.ToWalletID, src.AgentID, src.DeviceID, src.Channel,
            src.Amount, src.Fee, src.TxnDateTime, 'SUCCESS')
OUTPUT inserted.TxnID, src.PlantID INTO @Map (TxnID, PlantID);

INSERT INTO fraud.KnownFraud (TxnID, Pattern, Note)
SELECT m.TxnID, p.Pattern, p.Note
FROM @Map AS m
JOIN @Plant AS p ON p.PlantID = m.PlantID;

DECLARE @PlantedCount INT = (SELECT COUNT(*) FROM fraud.KnownFraud);
PRINT CONCAT('Part B done: ', @PlantedCount, ' fraud transactions hidden in the data.');

/* =====================================================================================
   PART C - balances
   Opening balance is worked out backwards so that:
       OpeningBalance + money in - (money out + fees) = Balance, and Balance is never below GHS 50.
   ===================================================================================== */
WITH Flow AS
(
    SELECT w.WalletID,
           ISNULL(SUM(CASE WHEN t.ToWalletID   = w.WalletID THEN t.Amount END), 0)
         - ISNULL(SUM(CASE WHEN t.FromWalletID = w.WalletID THEN t.Amount + t.Fee END), 0) AS NetFlow
    FROM core.Wallet AS w
    LEFT JOIN core.Txn AS t
           ON t.Status = 'SUCCESS'
          AND (t.FromWalletID = w.WalletID OR t.ToWalletID = w.WalletID)
    GROUP BY w.WalletID
)
UPDATE w
SET    OpeningBalance = o.Opening,
       Balance        = o.Opening + f.NetFlow
FROM core.Wallet AS w
JOIN Flow AS f ON f.WalletID = w.WalletID
CROSS APPLY
(
    SELECT CAST(CASE WHEN f.NetFlow < 0 THEN -f.NetFlow ELSE 0 END
                + 50 + util.fn_Rand(CONCAT('open-', w.WalletID), 2000) AS DECIMAL(14,2)) AS Opening
) AS o;

PRINT 'Part C done: balances set.';

/* ---------- Summary ---------- */
SELECT tt.TxnTypeName,
       COUNT(*)                         AS Transactions,
       SUM(t.Amount)                    AS TotalGHS,
       CAST(AVG(t.Amount) AS DECIMAL(12,2)) AS AverageGHS
FROM core.Txn AS t
JOIN ref.TxnType AS tt ON tt.TxnTypeCode = t.TxnTypeCode
GROUP BY tt.TxnTypeName
ORDER BY Transactions DESC;

SELECT Pattern, COUNT(*) AS HiddenTransactions
FROM fraud.KnownFraud
GROUP BY Pattern
ORDER BY Pattern;
GO
