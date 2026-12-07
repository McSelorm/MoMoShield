/*****************************************************************************************************************
NAME:    09_money_trail.sql
PURPOSE: Follow stolen money from wallet to wallet until it is cashed out ("follow the money").

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 1 second per trace

NOTES:
    fraud.fn_TraceMoney uses a RECURSIVE CTE. Think of it like this:
        Step 0  (anchor):    start with one transfer, e.g. Victim -> Wallet A
        Step 1+ (recursive): look at Wallet A. Did it send most of that money onward soon after?
                             If yes, add that transfer, then look at the next wallet. Repeat.
    A next step only counts when:
        - it leaves the wallet that just received the money
        - it happens AFTER the previous step and within @WindowMinutes
        - it is at least half of the previous amount (so a GHS 5 airtime top-up is not "the stolen money")
    The "Visited" list (like ,12,57,301,) stops the trail going round in circles.

    fraud.usp_TraceMoney shows the trail plus a summary: how much was stolen, how much was cashed out,
    how many minutes it took and which wallets were involved.
******************************************************************************************************************/

USE MoMoShield;
GO

CREATE OR ALTER FUNCTION fraud.fn_TraceMoney
(
    @StartTxnID     BIGINT,
    @MaxHops        INT,
    @WindowMinutes  INT
)
RETURNS TABLE
AS
RETURN
WITH Trail AS
(
    /* Anchor: the first transfer */
    SELECT 0                AS Hop,
           t.TxnID,
           t.TxnTypeCode,
           t.FromWalletID,
           t.ToWalletID,
           t.AgentID,
           t.Amount,
           t.TxnDateTime,
           t.TxnDateTime    AS StartTime,
           CAST(CONCAT('W', t.FromWalletID, ' -> W', t.ToWalletID) AS VARCHAR(1000)) AS MoneyPath,
           CAST(CONCAT(',', t.FromWalletID, ',', t.ToWalletID, ',') AS VARCHAR(1000)) AS Visited
    FROM core.Txn AS t
    WHERE t.TxnID = @StartTxnID
      AND t.ToWalletID IS NOT NULL

    UNION ALL

    /* Recursive part: what did the receiver do with the money next? */
    SELECT p.Hop + 1,
           n.TxnID,
           n.TxnTypeCode,
           n.FromWalletID,
           n.ToWalletID,
           n.AgentID,
           n.Amount,
           n.TxnDateTime,
           p.StartTime,
           CAST(CONCAT(p.MoneyPath, ' -> ',
                       CASE n.TxnTypeCode
                            WHEN 'P2P' THEN CONCAT('W', n.ToWalletID)
                            WHEN 'WDL' THEN CONCAT('CASH (agent ', n.AgentID, ')')
                            ELSE n.TxnTypeCode
                       END) AS VARCHAR(1000)),
           CAST(CONCAT(p.Visited, n.ToWalletID, ',') AS VARCHAR(1000))
    FROM Trail AS p
    JOIN core.Txn AS n
      ON  n.FromWalletID = p.ToWalletID
      AND n.Status       = 'SUCCESS'
      AND n.TxnDateTime  >  p.TxnDateTime
      AND n.TxnDateTime  <= DATEADD(MINUTE, @WindowMinutes, p.TxnDateTime)
      AND n.Amount       >= 0.5 * p.Amount
    WHERE p.Hop < @MaxHops
      AND p.ToWalletID IS NOT NULL
      AND (n.ToWalletID IS NULL OR p.Visited NOT LIKE CONCAT('%,', n.ToWalletID, ',%'))
)
SELECT Hop,
       TxnID,
       TxnTypeCode,
       FromWalletID,
       ToWalletID,
       AgentID,
       Amount,
       TxnDateTime,
       DATEDIFF(MINUTE, StartTime, TxnDateTime) AS MinutesSinceStart,
       MoneyPath
FROM Trail;
GO

CREATE OR ALTER PROCEDURE fraud.usp_TraceMoney
    @StartTxnID     BIGINT,
    @MaxHops        INT = 6,
    @WindowMinutes  INT = 60
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM core.Txn WHERE TxnID = @StartTxnID AND ToWalletID IS NOT NULL)
        THROW 50030, 'Start the trace from a P2P transfer (it needs a receiver wallet).', 1;

    DROP TABLE IF EXISTS #Trail;

    SELECT tr.*
    INTO #Trail
    FROM fraud.fn_TraceMoney(@StartTxnID, @MaxHops, @WindowMinutes) AS tr;

    /* 1. Every step of the trail */
    SELECT tr.Hop,
           tr.TxnID,
           tt.TxnTypeName,
           tr.FromWalletID,
           tr.ToWalletID,
           ag.AgentCode,
           tr.Amount,
           tr.TxnDateTime,
           tr.MinutesSinceStart,
           tr.MoneyPath
    FROM #Trail AS tr
    JOIN ref.TxnType AS tt ON tt.TxnTypeCode = tr.TxnTypeCode
    LEFT JOIN core.Agent AS ag ON ag.AgentID = tr.AgentID
    ORDER BY tr.Hop, tr.TxnDateTime;

    /* 2. One-line summary */
    SELECT (SELECT Amount FROM #Trail WHERE Hop = 0)                                   AS AmountStolenGHS,
           ISNULL((SELECT SUM(Amount) FROM #Trail WHERE TxnTypeCode = 'WDL'), 0)        AS CashedOutGHS,
           (SELECT MAX(MinutesSinceStart) FROM #Trail WHERE TxnTypeCode = 'WDL')        AS MinutesUntilCashOut,
           (SELECT COUNT(DISTINCT w.WalletID)
            FROM (SELECT FromWalletID FROM #Trail
                  UNION
                  SELECT ToWalletID FROM #Trail WHERE ToWalletID IS NOT NULL) AS w (WalletID)) AS WalletsInvolved,
           (SELECT TOP (1) MoneyPath FROM #Trail ORDER BY Hop DESC, TxnDateTime DESC)   AS FullPath;
END;
GO

PRINT 'Money trail function and procedure created.';
GO
