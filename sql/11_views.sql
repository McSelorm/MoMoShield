/*****************************************************************************************************************
NAME:    11_views.sql
PURPOSE: Views that turn raw tables into easy, readable answers.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 5 seconds

NOTES:
    core.vw_TxnDetail          Every transaction with names instead of ID numbers.
    fraud.vw_AlertDetail       Every alert with the rule name, customer and agent.
    fraud.vw_AlertTruth        Grades each alert: was it REAL fraud (true positive) or a false alarm?
                                 - a transaction alert is correct if that transaction is in fraud.KnownFraud
                                 - a wallet alert is correct if that wallet took part in known fraud
                                 - an agent alert is correct if that agent handled known fraud
    fraud.vw_RulePerformance   PRECISION per rule = correct alerts / all alerts.
                               "When this rule shouts, how often is it right?"
    fraud.vw_PatternRecall     RECALL per fraud pattern = fraud transactions caught / all fraud transactions.
                               "Of all the real fraud, how much did we catch?"
                               A fraud transaction counts as caught if it has its own alert, OR its wallet or
                               agent has a wallet/agent-level alert, OR the sender was alerted within 24 hours.
    fraud.vw_RiskWatchlist     Wallets ranked by risk score, with the owner's details and current status.
******************************************************************************************************************/

USE MoMoShield;
GO

CREATE OR ALTER VIEW core.vw_TxnDetail
AS
SELECT t.TxnID,
       t.TxnRef,
       t.TxnDateTime,
       tt.TxnTypeName,
       t.Channel,
       t.Amount,
       t.Fee,
       t.Status,
       t.FromWalletID,
       NULLIF(CONCAT(fc.FirstName, ' ', fc.LastName), ' ') AS SenderName,
       t.ToWalletID,
       NULLIF(CONCAT(tc.FirstName, ' ', tc.LastName), ' ') AS ReceiverName,
       ag.AgentCode,
       ag.AgentName,
       d.Fingerprint AS DeviceFingerprint,
       d.DeviceModel
FROM core.Txn AS t
JOIN ref.TxnType AS tt       ON tt.TxnTypeCode = t.TxnTypeCode
LEFT JOIN core.Wallet AS fw  ON fw.WalletID    = t.FromWalletID
LEFT JOIN core.Customer AS fc ON fc.CustomerID = fw.CustomerID
LEFT JOIN core.Wallet AS tw  ON tw.WalletID    = t.ToWalletID
LEFT JOIN core.Customer AS tc ON tc.CustomerID = tw.CustomerID
LEFT JOIN core.Agent AS ag   ON ag.AgentID     = t.AgentID
LEFT JOIN core.Device AS d   ON d.DeviceID     = t.DeviceID;
GO

CREATE OR ALTER VIEW fraud.vw_AlertDetail
AS
SELECT a.AlertID,
       a.RuleCode,
       r.RuleName,
       r.RuleLevel,
       a.Score,
       a.EventTime,
       a.WalletID,
       NULLIF(CONCAT(c.FirstName, ' ', c.LastName), ' ') AS CustomerName,
       a.AgentID,
       ag.AgentCode,
       ag.AgentName,
       a.TxnID,
       a.Details,
       a.Status
FROM fraud.Alert AS a
JOIN fraud.DetectionRule AS r ON r.RuleCode   = a.RuleCode
LEFT JOIN core.Wallet AS w    ON w.WalletID   = a.WalletID
LEFT JOIN core.Customer AS c  ON c.CustomerID = w.CustomerID
LEFT JOIN core.Agent AS ag    ON ag.AgentID   = a.AgentID;
GO

CREATE OR ALTER VIEW fraud.vw_AlertTruth
AS
SELECT a.AlertID,
       a.RuleCode,
       a.WalletID,
       a.AgentID,
       a.TxnID,
       a.EventTime,
       CASE
           WHEN a.TxnID IS NOT NULL THEN
                CASE WHEN EXISTS (SELECT 1 FROM fraud.KnownFraud AS k WHERE k.TxnID = a.TxnID) THEN 1 ELSE 0 END
           WHEN a.WalletID IS NOT NULL THEN
                CASE WHEN EXISTS (SELECT 1
                                  FROM fraud.KnownFraud AS k
                                  JOIN core.Txn AS t ON t.TxnID = k.TxnID
                                  WHERE a.WalletID IN (t.FromWalletID, t.ToWalletID)) THEN 1 ELSE 0 END
           ELSE
                CASE WHEN EXISTS (SELECT 1
                                  FROM fraud.KnownFraud AS k
                                  JOIN core.Txn AS t ON t.TxnID = k.TxnID
                                  WHERE t.AgentID = a.AgentID) THEN 1 ELSE 0 END
       END AS IsTruePositive
FROM fraud.Alert AS a;
GO

CREATE OR ALTER VIEW fraud.vw_RulePerformance
AS
SELECT r.RuleCode,
       r.RuleName,
       r.Weight,
       COUNT(at.AlertID)                         AS Alerts,
       ISNULL(SUM(at.IsTruePositive), 0)         AS TruePositives,
       COUNT(at.AlertID) - ISNULL(SUM(at.IsTruePositive), 0) AS FalseAlarms,
       CAST(100.0 * SUM(at.IsTruePositive) / NULLIF(COUNT(at.AlertID), 0) AS DECIMAL(5,1)) AS PrecisionPct
FROM fraud.DetectionRule AS r
LEFT JOIN fraud.vw_AlertTruth AS at ON at.RuleCode = r.RuleCode
GROUP BY r.RuleCode, r.RuleName, r.Weight;
GO

CREATE OR ALTER VIEW fraud.vw_PatternRecall
AS
WITH Caught AS
(
    SELECT k.TxnID,
           k.Pattern,
           t.Amount,
           CASE WHEN EXISTS
           (
               SELECT 1
               FROM fraud.Alert AS a
               WHERE a.TxnID = t.TxnID                                                       -- its own alert
                  OR (a.TxnID IS NULL AND a.WalletID IS NOT NULL
                      AND a.WalletID IN (t.FromWalletID, t.ToWalletID))                      -- wallet-level alert
                  OR (a.TxnID IS NULL AND a.AgentID IS NOT NULL AND a.AgentID = t.AgentID)   -- agent-level alert
                  OR (a.WalletID = t.FromWalletID
                      AND a.EventTime BETWEEN DATEADD(HOUR, -24, t.TxnDateTime)
                                          AND DATEADD(HOUR,  24, t.TxnDateTime))             -- sender alerted same day
           ) THEN 1 ELSE 0 END AS IsCaught
    FROM fraud.KnownFraud AS k
    JOIN core.Txn AS t ON t.TxnID = k.TxnID
)
SELECT Pattern,
       COUNT(*)                                            AS FraudTransactions,
       SUM(IsCaught)                                       AS Caught,
       COUNT(*) - SUM(IsCaught)                            AS Missed,
       CAST(100.0 * SUM(IsCaught) / COUNT(*) AS DECIMAL(5,1)) AS RecallPct,
       SUM(Amount)                                         AS FraudValueGHS,
       SUM(CASE WHEN IsCaught = 1 THEN Amount ELSE 0 END)  AS CaughtValueGHS
FROM Caught
GROUP BY Pattern;
GO

CREATE OR ALTER VIEW fraud.vw_RiskWatchlist
AS
SELECT DENSE_RANK() OVER (ORDER BY r.RiskScore DESC) AS RiskRank,
       r.WalletID,
       CONCAT(c.FirstName, ' ', c.LastName) AS CustomerName,
       c.PhoneNumber,
       rg.RegionName,
       c.KYCLevel,
       r.RiskScore,
       r.RiskBand,
       r.AlertCount,
       r.RulesHit,
       w.Status AS WalletStatus,
       w.Balance
FROM fraud.WalletRisk AS r
JOIN core.Wallet AS w   ON w.WalletID   = r.WalletID
JOIN core.Customer AS c ON c.CustomerID = w.CustomerID
JOIN ref.Region AS rg   ON rg.RegionID  = c.RegionID;
GO

PRINT 'Views created.';
GO
