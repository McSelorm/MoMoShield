/*****************************************************************************************************************
NAME:    13_analysis_questions.sql
PURPOSE: Answer 15 business and security questions using the data warehouse and the fraud tables.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 30 seconds for all questions

NOTES:
    Answer-focused approach: each block starts with the QUESTION in plain words, says WHO would ask it,
    then gives the query that answers it. Run one block at a time (highlight it and press F5).

    SQL skills shown:
        window functions (SUM/AVG/COUNT OVER, LAG, RANK, DENSE_RANK, NTILE, ROW_NUMBER),
        PERCENTILE_CONT, PIVOT, CTEs, the "gaps and islands" pattern, z-scores, recursive CTE (via the trace)
******************************************************************************************************************/

USE MoMoShield;
GO

/*----------------------------------------------------------------------------------------------------------------
Q1. What share of all the money moved does each kind of transaction make up?
    Asked by: the product manager
----------------------------------------------------------------------------------------------------------------*/
SELECT tt.TxnTypeName,
       COUNT(*)                                                        AS Transactions,
       SUM(f.Amount)                                                   AS ValueGHS,
       CAST(AVG(f.Amount) AS DECIMAL(12,2))                            AS AverageGHS,
       CAST(100.0 * SUM(f.Amount) / SUM(SUM(f.Amount)) OVER () AS DECIMAL(5,1)) AS ShareOfValuePct,
       SUM(f.Fee)                                                      AS FeesEarnedGHS
FROM dw.FactTransaction AS f
JOIN dw.DimTxnType AS tt ON tt.TxnTypeKey = f.TxnTypeKey
WHERE f.IsSuccess = 1
GROUP BY tt.TxnTypeName
ORDER BY ValueGHS DESC;
GO

/*----------------------------------------------------------------------------------------------------------------
Q2. How did each region grow from month to month?
    Asked by: the regional sales managers
    (LAG looks at the previous month in the same region.)
----------------------------------------------------------------------------------------------------------------*/
WITH Monthly AS
(
    SELECT c.RegionName,
           d.YearMonth,
           SUM(f.Amount) AS ValueGHS
    FROM dw.FactTransaction AS f
    JOIN dw.DimDate AS d      ON d.DateKey = f.DateKey
    JOIN dw.DimCustomer AS c  ON c.CustomerKey = CASE WHEN f.SenderKey <> 0 THEN f.SenderKey ELSE f.ReceiverKey END
    WHERE f.IsSuccess = 1
    GROUP BY c.RegionName, d.YearMonth
)
SELECT RegionName,
       YearMonth,
       ValueGHS,
       LAG(ValueGHS) OVER (PARTITION BY RegionName ORDER BY YearMonth) AS PreviousMonthGHS,
       CAST(100.0 * (ValueGHS - LAG(ValueGHS) OVER (PARTITION BY RegionName ORDER BY YearMonth))
            / NULLIF(LAG(ValueGHS) OVER (PARTITION BY RegionName ORDER BY YearMonth), 0) AS DECIMAL(6,1)) AS GrowthPct
FROM Monthly
ORDER BY RegionName, YearMonth;
GO

/*----------------------------------------------------------------------------------------------------------------
Q3. Who are the top 3 senders in every region?
    Asked by: the marketing team (for a loyalty reward)
----------------------------------------------------------------------------------------------------------------*/
WITH SenderTotals AS
(
    SELECT c.RegionName, c.CustomerName, SUM(f.Amount) AS SentGHS, COUNT(*) AS Transfers
    FROM dw.FactTransaction AS f
    JOIN dw.DimCustomer AS c ON c.CustomerKey = f.SenderKey
    JOIN dw.DimTxnType AS tt ON tt.TxnTypeKey = f.TxnTypeKey
    WHERE f.IsSuccess = 1 AND tt.TxnTypeCode = 'P2P' AND f.IsKnownFraud = 0
    GROUP BY c.RegionName, c.CustomerName
),
Ranked AS
(
    SELECT *, DENSE_RANK() OVER (PARTITION BY RegionName ORDER BY SentGHS DESC) AS RankInRegion
    FROM SenderTotals
)
SELECT RegionName, RankInRegion, CustomerName, SentGHS, Transfers
FROM Ranked
WHERE RankInRegion <= 3
ORDER BY RegionName, RankInRegion;
GO

/*----------------------------------------------------------------------------------------------------------------
Q4. Do agents have enough cash every day? (cash-in minus cash-out, with a running total)
    Asked by: the liquidity / treasury team
----------------------------------------------------------------------------------------------------------------*/
WITH Daily AS
(
    SELECT d.FullDate,
           SUM(CASE WHEN tt.TxnTypeCode = 'DEP' THEN f.Amount ELSE 0 END) AS CashInGHS,
           SUM(CASE WHEN tt.TxnTypeCode = 'WDL' THEN f.Amount ELSE 0 END) AS CashOutGHS
    FROM dw.FactTransaction AS f
    JOIN dw.DimDate AS d     ON d.DateKey = f.DateKey
    JOIN dw.DimTxnType AS tt ON tt.TxnTypeKey = f.TxnTypeKey
    WHERE f.IsSuccess = 1
    GROUP BY d.FullDate
)
SELECT FullDate,
       CashInGHS,
       CashOutGHS,
       CashInGHS - CashOutGHS AS NetGHS,
       SUM(CashInGHS - CashOutGHS) OVER (ORDER BY FullDate ROWS UNBOUNDED PRECEDING) AS RunningNetGHS,
       CAST(AVG(CashOutGHS) OVER (ORDER BY FullDate ROWS BETWEEN 6 PRECEDING AND CURRENT ROW) AS DECIMAL(12,2)) AS CashOut7DayAvgGHS
FROM Daily
ORDER BY FullDate;
GO

/*----------------------------------------------------------------------------------------------------------------
Q5. When do people use USSD, the app and agents? (count of transactions by part of the day)
    Asked by: the IT operations team (when to schedule maintenance)
----------------------------------------------------------------------------------------------------------------*/
SELECT DayPart, [USSD], [APP], [AGENT], [USSD] + [APP] + [AGENT] AS Total
FROM
(
    SELECT tm.DayPart, f.Channel, f.TxnID
    FROM dw.FactTransaction AS f
    JOIN dw.DimTime AS tm ON tm.HourKey = f.HourKey
) AS src
PIVOT (COUNT(TxnID) FOR Channel IN ([USSD], [APP], [AGENT])) AS p
ORDER BY CASE DayPart WHEN 'Night' THEN 1 WHEN 'Morning' THEN 2 WHEN 'Afternoon' THEN 3 ELSE 4 END;
GO

/*----------------------------------------------------------------------------------------------------------------
Q6. Split customers into 4 equal groups by how much money they move. How different are the groups?
    Asked by: the strategy team
----------------------------------------------------------------------------------------------------------------*/
WITH CustomerValue AS
(
    SELECT c.CustomerKey, c.KYCLevel, SUM(f.Amount) AS ValueGHS, COUNT(*) AS Transactions
    FROM dw.FactTransaction AS f
    JOIN dw.DimCustomer AS c ON c.CustomerKey = CASE WHEN f.SenderKey <> 0 THEN f.SenderKey ELSE f.ReceiverKey END
    WHERE f.IsSuccess = 1 AND c.CustomerKey <> 0
    GROUP BY c.CustomerKey, c.KYCLevel
),
Tiers AS
(
    SELECT *, NTILE(4) OVER (ORDER BY ValueGHS DESC) AS Tier
    FROM CustomerValue
)
SELECT CHOOSE(Tier, 'Gold (top 25%)', 'Silver', 'Bronze', 'Basic (bottom 25%)') AS Segment,
       COUNT(*)                               AS Customers,
       SUM(ValueGHS)                          AS ValueGHS,
       CAST(100.0 * SUM(ValueGHS) / SUM(SUM(ValueGHS)) OVER () AS DECIMAL(5,1)) AS ShareOfValuePct,
       CAST(AVG(Transactions * 1.0) AS DECIMAL(8,1)) AS AvgTransactions,
       CAST(AVG(KYCLevel * 1.0) AS DECIMAL(3,2))     AS AvgKYCLevel
FROM Tiers
GROUP BY Tier
ORDER BY Tier;
GO

/*----------------------------------------------------------------------------------------------------------------
Q7. What is a "normal" transfer on each network? (median and 90th percentile, not just the average)
    Asked by: the risk team, to set fair limits
----------------------------------------------------------------------------------------------------------------*/
SELECT DISTINCT
       c.NetworkName,
       COUNT(*) OVER (PARTITION BY c.NetworkName) AS Transfers,
       CAST(AVG(f.Amount) OVER (PARTITION BY c.NetworkName) AS DECIMAL(12,2)) AS AverageGHS,
       CAST(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY f.Amount) OVER (PARTITION BY c.NetworkName) AS DECIMAL(12,2)) AS MedianGHS,
       CAST(PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY f.Amount) OVER (PARTITION BY c.NetworkName) AS DECIMAL(12,2)) AS P90GHS
FROM dw.FactTransaction AS f
JOIN dw.DimCustomer AS c ON c.CustomerKey = f.SenderKey
JOIN dw.DimTxnType AS tt ON tt.TxnTypeKey = f.TxnTypeKey
WHERE tt.TxnTypeCode = 'P2P' AND f.IsSuccess = 1
ORDER BY c.NetworkName;
GO

/*----------------------------------------------------------------------------------------------------------------
Q8. Do people behave differently at weekends?
    Asked by: customer support (staffing)
----------------------------------------------------------------------------------------------------------------*/
SELECT CASE d.IsWeekend WHEN 1 THEN 'Weekend' ELSE 'Weekday' END AS DayType,
       COUNT(DISTINCT d.FullDate)                                  AS Days,
       COUNT(*) / COUNT(DISTINCT d.FullDate)                       AS TransactionsPerDay,
       CAST(SUM(f.Amount) / COUNT(DISTINCT d.FullDate) AS DECIMAL(14,2)) AS ValuePerDayGHS,
       CAST(AVG(f.Amount) AS DECIMAL(12,2))                        AS AverageTxnGHS
FROM dw.FactTransaction AS f
JOIN dw.DimDate AS d ON d.DateKey = f.DateKey
WHERE f.IsSuccess = 1
GROUP BY d.IsWeekend;
GO

/*----------------------------------------------------------------------------------------------------------------
Q9. Agent leaderboard: who handles the most cash, and does anyone look strange?
    Asked by: the agent network manager
    Commission is assumed to be 0.5% of cash handled. The z-score shows how unusual an agent is.
----------------------------------------------------------------------------------------------------------------*/
WITH AgentWork AS
(
    SELECT a.AgentCode, a.AgentName, a.RegionName,
           COUNT(*) AS CashTransactions,
           SUM(f.Amount) AS CashHandledGHS,
           SUM(CASE WHEN tt.TxnTypeCode = 'WDL' AND f.Amount >= 1000 AND f.Amount % 500 = 0 THEN 1 ELSE 0 END) AS BigRoundCashouts,
           SUM(CASE WHEN tm.DayPart = 'Night' THEN 1 ELSE 0 END) AS NightTransactions
    FROM dw.FactTransaction AS f
    JOIN dw.DimAgent AS a    ON a.AgentKey = f.AgentKey
    JOIN dw.DimTxnType AS tt ON tt.TxnTypeKey = f.TxnTypeKey
    JOIN dw.DimTime AS tm    ON tm.HourKey = f.HourKey
    WHERE f.AgentKey <> 0 AND f.IsSuccess = 1
    GROUP BY a.AgentCode, a.AgentName, a.RegionName
)
SELECT RANK() OVER (ORDER BY CashHandledGHS DESC) AS CashRank,
       AgentCode, AgentName, RegionName, CashTransactions, CashHandledGHS,
       CAST(CashHandledGHS * 0.005 AS DECIMAL(12,2)) AS CommissionGHS,
       BigRoundCashouts,
       NightTransactions,
       CAST((BigRoundCashouts - AVG(BigRoundCashouts * 1.0) OVER ())
            / NULLIF(STDEV(BigRoundCashouts * 1.0) OVER (), 0) AS DECIMAL(6,2)) AS RoundCashoutZScore
FROM AgentWork
ORDER BY RoundCashoutZScore DESC;
GO

/*----------------------------------------------------------------------------------------------------------------
Q10. How accurate is each fraud rule? (precision)
     Asked by: the head of fraud - "which rules waste my investigators' time?"
----------------------------------------------------------------------------------------------------------------*/
SELECT RuleCode, RuleName, Weight, Alerts, TruePositives, FalseAlarms, PrecisionPct
FROM fraud.vw_RulePerformance
ORDER BY PrecisionPct DESC, Alerts DESC;
GO

/*----------------------------------------------------------------------------------------------------------------
Q11. How much of each kind of fraud did we catch? (recall)
     Asked by: the head of fraud and the auditors
----------------------------------------------------------------------------------------------------------------*/
SELECT Pattern, FraudTransactions, Caught, Missed, RecallPct, FraudValueGHS, CaughtValueGHS
FROM fraud.vw_PatternRecall
ORDER BY FraudValueGHS DESC;
GO

/*----------------------------------------------------------------------------------------------------------------
Q12. How much did victims lose, and how much money is now locked in frozen wallets?
     Asked by: the CEO (one simple number for the board)
----------------------------------------------------------------------------------------------------------------*/
SELECT (SELECT SUM(t.Amount)
        FROM fraud.KnownFraud AS k
        JOIN core.Txn AS t ON t.TxnID = k.TxnID
        WHERE k.Pattern IN ('ACCOUNT_TAKEOVER', 'DORMANT_TAKEOVER'))            AS StolenFromVictimsGHS,
       (SELECT SUM(t.Amount)
        FROM fraud.KnownFraud AS k
        JOIN core.Txn AS t ON t.TxnID = k.TxnID
        WHERE k.Pattern = 'MULE_CHAIN' AND t.TxnTypeCode = 'WDL')              AS CashedOutByMulesGHS,
       (SELECT COUNT(*) FROM core.Wallet WHERE Status = 'FROZEN')              AS FrozenWallets,
       (SELECT SUM(Balance) FROM core.Wallet WHERE Status = 'FROZEN')          AS MoneyLockedInFrozenWalletsGHS;
GO

/*----------------------------------------------------------------------------------------------------------------
Q13. Follow the money: where did the biggest theft go?
     Asked by: the investigator, and later the police
     (Uses the recursive CTE in fraud.fn_TraceMoney.)
----------------------------------------------------------------------------------------------------------------*/
DECLARE @BiggestTheft BIGINT =
(
    SELECT TOP (1) k.TxnID
    FROM fraud.KnownFraud AS k
    JOIN core.Txn AS t ON t.TxnID = k.TxnID
    WHERE k.Pattern IN ('ACCOUNT_TAKEOVER', 'DORMANT_TAKEOVER')
    ORDER BY t.Amount DESC
);

EXEC fraud.usp_TraceMoney @StartTxnID = @BiggestTheft, @MaxHops = 6, @WindowMinutes = 60;
GO

/*----------------------------------------------------------------------------------------------------------------
Q14. Which customers used mobile money the most days IN A ROW? ("gaps and islands")
     Asked by: the marketing team (most loyal users)
     Trick: date minus its row number stays the same for days that follow each other.
----------------------------------------------------------------------------------------------------------------*/
WITH ActiveDays AS
(
    SELECT DISTINCT f.SenderKey AS CustomerKey, d.FullDate
    FROM dw.FactTransaction AS f
    JOIN dw.DimDate AS d ON d.DateKey = f.DateKey
    WHERE f.SenderKey <> 0 AND f.IsSuccess = 1
),
Islands AS
(
    SELECT CustomerKey,
           FullDate,
           DATEADD(DAY, -CAST(ROW_NUMBER() OVER (PARTITION BY CustomerKey ORDER BY FullDate) AS INT), FullDate) AS IslandID
    FROM ActiveDays
),
Streaks AS
(
    SELECT CustomerKey, MIN(FullDate) AS StreakStart, MAX(FullDate) AS StreakEnd, COUNT(*) AS DaysInARow
    FROM Islands
    GROUP BY CustomerKey, IslandID
)
SELECT TOP (10)
       c.CustomerName, c.RegionName, s.StreakStart, s.StreakEnd, s.DaysInARow
FROM Streaks AS s
JOIN dw.DimCustomer AS c ON c.CustomerKey = s.CustomerKey
ORDER BY s.DaysInARow DESC, s.StreakStart;
GO

/*----------------------------------------------------------------------------------------------------------------
Q15. What does the fraud team's watchlist look like right now?
     Asked by: the fraud investigators (their to-do list for the morning)
----------------------------------------------------------------------------------------------------------------*/
SELECT TOP (20)
       RiskRank, WalletID, CustomerName, RegionName, KYCLevel, RiskScore, RiskBand, AlertCount, RulesHit, WalletStatus, Balance
FROM fraud.vw_RiskWatchlist
ORDER BY RiskRank, WalletID;
GO
