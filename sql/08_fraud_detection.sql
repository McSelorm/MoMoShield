/*****************************************************************************************************************
NAME:    08_fraud_detection.sql
PURPOSE: The fraud detection engine - 8 rules, a risk score for every wallet, and automatic freezing.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: about 10 - 30 seconds for the first run

NOTES:
    fraud.usp_RunDetection
        Runs all 8 rules over the transactions. Every "hit" is first collected in #Hits, then saved to
        fraud.Alert. It is safe to run many times: an alert that already exists is never added again
        (checked with a NULL-safe INTERSECT trick, because WalletID / AgentID / TxnID can be NULL).

        SQL ideas used:
            R01, R05      CROSS APPLY to count transactions in a sliding time window
            R02           OUTER APPLY to compare with the wallet's own 30-day average
            R03           NOT EXISTS against the trusted-device list
            R04           COUNT(*) OVER (PARTITION BY ...) window function
            R06           CROSS APPLY to add up money leaving a wallet within 30 minutes
            R07           Statistics: z-score = (value - average) / standard deviation, using AVG/STDEV OVER ()
            R08           LAG() window function to find the gap since the previous transaction

    fraud.usp_ScoreWallets
        Adds up the weights of the rules each wallet broke (each rule counts once, +5 for every repeat),
        caps the score at 100 and stores it in fraud.WalletRisk. With @AutoFreeze = 1, CRITICAL wallets
        are frozen through core.usp_SetWalletStatus, so the audit log records the reason.
******************************************************************************************************************/

USE MoMoShield;
GO

CREATE OR ALTER PROCEDURE fraud.usp_RunDetection
    @VelocityLimit      INT           = 10,     -- R01: transfers in 60 minutes
    @NightMinAmount     DECIMAL(12,2) = 1000,   -- R02
    @NightMultiplier    DECIMAL(5,2)  = 5,      -- R02
    @DeviceMinAmount    DECIMAL(12,2) = 1000,   -- R03
    @SharedDeviceLimit  INT           = 4,      -- R04: wallets on one phone
    @PassThroughMin     DECIMAL(12,2) = 500,    -- R06
    @AgentZScoreLimit   FLOAT         = 3,      -- R07
    @DormantDays        INT           = 45      -- R08
AS
BEGIN
    SET NOCOUNT ON;

    DROP TABLE IF EXISTS #Hits;
    CREATE TABLE #Hits
    (
        RuleCode   CHAR(3)      NOT NULL,
        WalletID   INT          NULL,
        AgentID    INT          NULL,
        TxnID      BIGINT       NULL,
        EventTime  DATETIME2(0) NOT NULL,
        Details    VARCHAR(300) NOT NULL
    );

    /* ---------- R01 Velocity burst ---------- */
    INSERT INTO #Hits (RuleCode, WalletID, AgentID, TxnID, EventTime, Details)
    SELECT 'R01', t.FromWalletID, NULL, t.TxnID, t.TxnDateTime,
           CONCAT(v.Cnt, ' transfers sent in the 60 minutes up to this one')
    FROM core.Txn AS t
    CROSS APPLY
    (
        SELECT COUNT(*) AS Cnt
        FROM core.Txn AS x
        WHERE x.FromWalletID = t.FromWalletID
          AND x.TxnTypeCode  = 'P2P'
          AND x.TxnDateTime  >  DATEADD(MINUTE, -60, t.TxnDateTime)
          AND x.TxnDateTime  <= t.TxnDateTime
    ) AS v
    WHERE t.TxnTypeCode = 'P2P'
      AND v.Cnt >= @VelocityLimit;

    /* ---------- R02 Night-time spike ---------- */
    INSERT INTO #Hits (RuleCode, WalletID, AgentID, TxnID, EventTime, Details)
    SELECT 'R02', t.FromWalletID, NULL, t.TxnID, t.TxnDateTime,
           CONCAT('GHS ', t.Amount, ' left the wallet at ', CONVERT(CHAR(5), t.TxnDateTime, 108),
                  '; its 30-day average was GHS ', ISNULL(CAST(CAST(h.AvgOut AS DECIMAL(12,2)) AS VARCHAR(20)), 'n/a'))
    FROM core.Txn AS t
    OUTER APPLY
    (
        SELECT AVG(x.Amount) AS AvgOut
        FROM core.Txn AS x
        WHERE x.FromWalletID = t.FromWalletID
          AND x.Status       = 'SUCCESS'
          AND x.TxnDateTime  <  t.TxnDateTime
          AND x.TxnDateTime  >= DATEADD(DAY, -30, t.TxnDateTime)
    ) AS h
    WHERE t.FromWalletID IS NOT NULL
      AND DATEPART(HOUR, t.TxnDateTime) BETWEEN 0 AND 4
      AND t.Amount >= @NightMinAmount
      AND (h.AvgOut IS NULL OR t.Amount >= @NightMultiplier * h.AvgOut);

    /* ---------- R03 Untrusted device ---------- */
    INSERT INTO #Hits (RuleCode, WalletID, AgentID, TxnID, EventTime, Details)
    SELECT 'R03', t.FromWalletID, NULL, t.TxnID, t.TxnDateTime,
           CONCAT('GHS ', t.Amount, ' sent from phone ', d.Fingerprint, ' (', d.DeviceModel, ') which is not linked to this wallet')
    FROM core.Txn AS t
    JOIN core.Device AS d ON d.DeviceID = t.DeviceID
    WHERE t.FromWalletID IS NOT NULL
      AND t.Amount >= @DeviceMinAmount
      AND NOT EXISTS (SELECT 1
                      FROM core.WalletDevice AS wd
                      WHERE wd.WalletID = t.FromWalletID
                        AND wd.DeviceID = t.DeviceID);

    /* ---------- R04 Shared device ---------- */
    WITH DeviceUse AS
    (
        SELECT t.DeviceID, t.FromWalletID AS WalletID, MIN(t.TxnDateTime) AS FirstUse
        FROM core.Txn AS t
        WHERE t.DeviceID IS NOT NULL
          AND t.FromWalletID IS NOT NULL
        GROUP BY t.DeviceID, t.FromWalletID
    ),
    Shared AS
    (
        SELECT du.DeviceID, du.WalletID, du.FirstUse,
               COUNT(*) OVER (PARTITION BY du.DeviceID) AS WalletsOnDevice
        FROM DeviceUse AS du
    )
    INSERT INTO #Hits (RuleCode, WalletID, AgentID, TxnID, EventTime, Details)
    SELECT 'R04', s.WalletID, NULL, NULL, s.FirstUse,
           CONCAT('Phone ', d.Fingerprint, ' (', d.DeviceModel, ') is used by ', s.WalletsOnDevice, ' different wallets')
    FROM Shared AS s
    JOIN core.Device AS d ON d.DeviceID = s.DeviceID
    WHERE s.WalletsOnDevice >= @SharedDeviceLimit;

    /* ---------- R05 Structuring ---------- */
    INSERT INTO #Hits (RuleCode, WalletID, AgentID, TxnID, EventTime, Details)
    SELECT 'R05', t.FromWalletID, NULL, t.TxnID, t.TxnDateTime,
           CONCAT(v.Cnt, ' transfers between GHS 1,800 and GHS 1,999.99 in 24 hours, total GHS ', v.Total)
    FROM core.Txn AS t
    CROSS APPLY
    (
        SELECT COUNT(*) AS Cnt, SUM(x.Amount) AS Total
        FROM core.Txn AS x
        WHERE x.FromWalletID = t.FromWalletID
          AND x.TxnTypeCode  = 'P2P'
          AND x.Amount >= 1800 AND x.Amount < 2000
          AND x.TxnDateTime >  DATEADD(HOUR, -24, t.TxnDateTime)
          AND x.TxnDateTime <= t.TxnDateTime
    ) AS v
    WHERE t.TxnTypeCode = 'P2P'
      AND t.Amount >= 1800 AND t.Amount < 2000
      AND v.Cnt >= 3;

    /* ---------- R06 Rapid pass-through (money mule) ---------- */
    INSERT INTO #Hits (RuleCode, WalletID, AgentID, TxnID, EventTime, Details)
    SELECT 'R06', i.ToWalletID, NULL, i.TxnID, i.TxnDateTime,
           CONCAT('Received GHS ', i.Amount, ' and moved GHS ', o.OutTotal, ' out again within 30 minutes')
    FROM core.Txn AS i
    CROSS APPLY
    (
        SELECT ISNULL(SUM(x.Amount), 0) AS OutTotal
        FROM core.Txn AS x
        WHERE x.FromWalletID = i.ToWalletID
          AND x.Status       = 'SUCCESS'
          AND x.TxnDateTime  >  i.TxnDateTime
          AND x.TxnDateTime  <= DATEADD(MINUTE, 30, i.TxnDateTime)
    ) AS o
    WHERE i.TxnTypeCode = 'P2P'
      AND i.Status      = 'SUCCESS'
      AND i.Amount     >= @PassThroughMin
      AND o.OutTotal   >= 0.9 * i.Amount;

    /* ---------- R07 Agent round cash-outs (z-score) ---------- */
    WITH AgentStats AS
    (
        SELECT t.AgentID,
               COUNT(*) AS Cashouts,
               SUM(CASE WHEN t.Amount >= 1000 AND t.Amount % 500 = 0 THEN 1 ELSE 0 END) AS RoundBig,
               MAX(t.TxnDateTime) AS LastCashout
        FROM core.Txn AS t
        WHERE t.TxnTypeCode = 'WDL'
          AND t.Status = 'SUCCESS'
        GROUP BY t.AgentID
    ),
    Scored AS
    (
        SELECT a.*,
               CAST(a.RoundBig AS FLOAT) / a.Cashouts AS RoundShare,
               (CAST(a.RoundBig AS FLOAT) / a.Cashouts - AVG(CAST(a.RoundBig AS FLOAT) / a.Cashouts) OVER ())
                 / NULLIF(STDEV(CAST(a.RoundBig AS FLOAT) / a.Cashouts) OVER (), 0) AS ZScore
        FROM AgentStats AS a
    )
    INSERT INTO #Hits (RuleCode, WalletID, AgentID, TxnID, EventTime, Details)
    SELECT 'R07', NULL, s.AgentID, NULL, s.LastCashout,
           CONCAT(s.RoundBig, ' of ', s.Cashouts, ' cash-outs were big round amounts (',
                  CAST(s.RoundShare * 100 AS DECIMAL(5,1)), '%). z-score = ', CAST(s.ZScore AS DECIMAL(6,2)))
    FROM Scored AS s
    WHERE s.ZScore >= @AgentZScoreLimit;

    /* ---------- R08 Dormant wallet wakes up ---------- */
    WITH Activity AS
    (
        SELECT x.WalletID, x.TxnID, x.TxnDateTime, x.IsOutgoing, x.Amount,
               LAG(x.TxnDateTime) OVER (PARTITION BY x.WalletID ORDER BY x.TxnDateTime, x.TxnID) AS PrevTime
        FROM
        (
            SELECT FromWalletID AS WalletID, TxnID, TxnDateTime, 1 AS IsOutgoing, Amount
            FROM core.Txn WHERE FromWalletID IS NOT NULL AND Status = 'SUCCESS'
            UNION ALL
            SELECT ToWalletID, TxnID, TxnDateTime, 0, Amount
            FROM core.Txn WHERE ToWalletID IS NOT NULL AND Status = 'SUCCESS'
        ) AS x
    )
    INSERT INTO #Hits (RuleCode, WalletID, AgentID, TxnID, EventTime, Details)
    SELECT 'R08', a.WalletID, NULL, a.TxnID, a.TxnDateTime,
           CONCAT('Wallet was quiet for ', DATEDIFF(DAY, a.PrevTime, a.TxnDateTime), ' days, then sent GHS ', a.Amount)
    FROM Activity AS a
    WHERE a.IsOutgoing = 1
      AND a.Amount >= 1000
      AND DATEDIFF(DAY, a.PrevTime, a.TxnDateTime) >= @DormantDays;

    /* ---------- Save new alerts (never twice) ---------- */
    WITH Unique_Hits AS
    (
        SELECT h.*,
               ROW_NUMBER() OVER (PARTITION BY h.RuleCode, h.WalletID, h.AgentID, h.TxnID ORDER BY h.EventTime) AS rn
        FROM #Hits AS h
    )
    INSERT INTO fraud.Alert (RuleCode, WalletID, AgentID, TxnID, EventTime, Score, Details)
    SELECT u.RuleCode, u.WalletID, u.AgentID, u.TxnID, u.EventTime, r.Weight, u.Details
    FROM Unique_Hits AS u
    JOIN fraud.DetectionRule AS r ON r.RuleCode = u.RuleCode AND r.IsActive = 1
    WHERE u.rn = 1
      AND NOT EXISTS
      (
          SELECT 1
          FROM fraud.Alert AS a
          WHERE a.RuleCode = u.RuleCode
            AND EXISTS (SELECT a.WalletID, a.AgentID, a.TxnID      -- INTERSECT treats NULL = NULL as a match
                        INTERSECT
                        SELECT u.WalletID, u.AgentID, u.TxnID)
      );

    DECLARE @NewAlerts INT = @@ROWCOUNT;
    PRINT CONCAT('Detection finished. New alerts: ', @NewAlerts);

    SELECT r.RuleCode, r.RuleName, COUNT(a.AlertID) AS TotalAlerts
    FROM fraud.DetectionRule AS r
    LEFT JOIN fraud.Alert AS a ON a.RuleCode = r.RuleCode
    GROUP BY r.RuleCode, r.RuleName
    ORDER BY r.RuleCode;
END;
GO

CREATE OR ALTER PROCEDURE fraud.usp_ScoreWallets
    @LookbackDays  INT = 90,
    @AutoFreeze    BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @AsOf DATETIME2(0) = (SELECT MAX(TxnDateTime) FROM core.Txn);

    WITH WalletAlerts AS
    (
        SELECT a.WalletID, a.RuleCode, COUNT(*) AS Hits, MAX(r.Weight) AS Weight
        FROM fraud.Alert AS a
        JOIN fraud.DetectionRule AS r ON r.RuleCode = a.RuleCode
        WHERE a.WalletID IS NOT NULL
          AND a.Status <> 'DISMISSED'
          AND a.EventTime >= DATEADD(DAY, -@LookbackDays, @AsOf)
        GROUP BY a.WalletID, a.RuleCode
    ),
    Scores AS
    (
        SELECT WalletID,
               SUM(Weight) + 5 * (SUM(Hits) - COUNT(*)) AS RawScore,   -- each rule once, +5 per repeat
               SUM(Hits) AS AlertCount,
               STRING_AGG(RuleCode, ', ') WITHIN GROUP (ORDER BY RuleCode) AS RulesHit
        FROM WalletAlerts
        GROUP BY WalletID
    )
    MERGE fraud.WalletRisk AS tgt
    USING
    (
        SELECT WalletID,
               CAST(CASE WHEN RawScore > 100 THEN 100 ELSE RawScore END AS TINYINT) AS RiskScore,
               AlertCount,
               RulesHit
        FROM Scores
    ) AS src
    ON tgt.WalletID = src.WalletID
    WHEN MATCHED THEN
        UPDATE SET RiskScore = src.RiskScore, AlertCount = src.AlertCount, RulesHit = src.RulesHit, ScoredAt = SYSDATETIME()
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (WalletID, RiskScore, AlertCount, RulesHit) VALUES (src.WalletID, src.RiskScore, src.AlertCount, src.RulesHit)
    WHEN NOT MATCHED BY SOURCE THEN
        DELETE;

    IF @AutoFreeze = 1
    BEGIN
        DECLARE @WalletID INT, @Reason VARCHAR(200);

        DECLARE freeze_cursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT r.WalletID, CONCAT('Auto-freeze: risk score ', r.RiskScore, ' (rules ', r.RulesHit, ')')
            FROM fraud.WalletRisk AS r
            JOIN core.Wallet AS w ON w.WalletID = r.WalletID
            WHERE r.RiskBand = 'CRITICAL'
              AND w.Status = 'ACTIVE';

        OPEN freeze_cursor;
        FETCH NEXT FROM freeze_cursor INTO @WalletID, @Reason;

        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC core.usp_SetWalletStatus @WalletID = @WalletID, @NewStatus = 'FROZEN', @Reason = @Reason;
            FETCH NEXT FROM freeze_cursor INTO @WalletID, @Reason;
        END;

        CLOSE freeze_cursor;
        DEALLOCATE freeze_cursor;
    END;

    SELECT RiskBand, COUNT(*) AS Wallets
    FROM fraud.WalletRisk
    GROUP BY RiskBand
    ORDER BY MIN(RiskScore) DESC;
END;
GO

PRINT 'Fraud detection procedures created.';
GO
