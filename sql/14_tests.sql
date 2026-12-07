/*****************************************************************************************************************
NAME:    14_tests.sql
PURPOSE: Automatic tests. Each test prints PASS or FAIL so anyone can prove the project works.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 30 seconds

NOTES:
    Tests that try to break things run inside a transaction that is ROLLED BACK, so the data is not changed.
    Expected result: every row says PASS.
******************************************************************************************************************/

USE MoMoShield;
GO

SET NOCOUNT ON;

DROP TABLE IF EXISTS #TestResults;
CREATE TABLE #TestResults
(
    TestNo    INT          NOT NULL,
    TestName  VARCHAR(100) NOT NULL,
    Result    VARCHAR(4)   NOT NULL,
    Info      VARCHAR(300) NULL
);

DECLARE @AnyWallet INT    = (SELECT MIN(WalletID) FROM core.Wallet);
DECLARE @AnyTxn    BIGINT = (SELECT MIN(TxnID) FROM core.Txn);
DECLARE @Count     INT;
DECLARE @Info      VARCHAR(300);

/* ---------- T1. Money adds up ---------- */
WITH Moves AS
(
    SELECT ToWalletID AS WalletID, Amount AS Change           -- money in
    FROM core.Txn WHERE Status = 'SUCCESS' AND ToWalletID IS NOT NULL
    UNION ALL
    SELECT FromWalletID, -(Amount + Fee)                       -- money out (with fee)
    FROM core.Txn WHERE Status = 'SUCCESS' AND FromWalletID IS NOT NULL
),
Flow AS
(
    SELECT WalletID, SUM(Change) AS NetFlow
    FROM Moves
    GROUP BY WalletID
)
SELECT @Count = COUNT(*)
FROM core.Wallet AS w
LEFT JOIN Flow AS f ON f.WalletID = w.WalletID
WHERE w.OpeningBalance + ISNULL(f.NetFlow, 0) <> w.Balance;

INSERT INTO #TestResults VALUES (1, 'Opening balance + money in - money out = balance, for every wallet',
       CASE WHEN @Count = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(@Count, ' wallets do not add up'));

/* ---------- T2. No negative balances ---------- */
SELECT @Count = COUNT(*) FROM core.Wallet WHERE Balance < 0;
INSERT INTO #TestResults VALUES (2, 'No wallet has a negative balance',
       CASE WHEN @Count = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(@Count, ' wallets below zero'));

/* ---------- T3. Cannot send money to yourself ---------- */
BEGIN TRY
    BEGIN TRANSACTION;
    INSERT INTO core.Txn (TxnTypeCode, FromWalletID, ToWalletID, Channel, Amount, TxnDateTime)
    VALUES ('P2P', @AnyWallet, @AnyWallet, 'APP', 10, SYSDATETIME());
    ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (3, 'Database blocks a transfer to the same wallet', 'FAIL', 'The bad row was accepted');
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (3, 'Database blocks a transfer to the same wallet', 'PASS', LEFT(ERROR_MESSAGE(), 300));
END CATCH;

/* ---------- T4. Cannot register a child ---------- */
BEGIN TRY
    BEGIN TRANSACTION;
    INSERT INTO core.Customer (FirstName, LastName, PhoneNumber, DateOfBirth, Gender, RegionID, NetworkID, KYCLevel, RegisteredOn)
    VALUES ('Test', 'Child', '0249999999', '2015-01-01', 'M', 1, 1, 1, '2026-12-01');
    ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (4, 'Database blocks customers under 18', 'FAIL', 'The bad row was accepted');
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (4, 'Database blocks customers under 18', 'PASS', LEFT(ERROR_MESSAGE(), 300));
END CATCH;

/* ---------- T5. Cannot delete a transaction ---------- */
BEGIN TRY
    BEGIN TRANSACTION;
    DELETE FROM core.Txn WHERE TxnID = @AnyTxn;
    ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (5, 'Transactions cannot be deleted', 'FAIL', 'The delete worked');
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (5, 'Transactions cannot be deleted', 'PASS', LEFT(ERROR_MESSAGE(), 300));
END CATCH;

/* ---------- T6. Cannot edit the amount of a transaction ---------- */
BEGIN TRY
    BEGIN TRANSACTION;
    UPDATE core.Txn SET Amount = Amount + 1 WHERE TxnID = @AnyTxn;
    ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (6, 'Transaction amounts cannot be edited', 'FAIL', 'The edit worked');
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (6, 'Transaction amounts cannot be edited', 'PASS', LEFT(ERROR_MESSAGE(), 300));
END CATCH;

/* ---------- T7. A good transfer moves the right amount (then we undo it) ---------- */
DECLARE @From INT, @To INT, @FromBefore DECIMAL(14,2), @ToBefore DECIMAL(14,2),
        @FromAfter DECIMAL(14,2), @ToAfter DECIMAL(14,2), @NewTxn BIGINT, @Fee DECIMAL(10,2);

SELECT TOP (1) @From = WalletID FROM core.Wallet WHERE Status = 'ACTIVE' AND Balance >= 200 ORDER BY WalletID;
SELECT TOP (1) @To   = WalletID FROM core.Wallet WHERE Status = 'ACTIVE' AND WalletID <> @From ORDER BY WalletID DESC;

BEGIN TRY
    BEGIN TRANSACTION;
        SELECT @FromBefore = Balance FROM core.Wallet WHERE WalletID = @From;
        SELECT @ToBefore   = Balance FROM core.Wallet WHERE WalletID = @To;

        EXEC core.usp_PostTransfer @FromWalletID = @From, @ToWalletID = @To, @Amount = 100, @NewTxnID = @NewTxn OUTPUT;

        SELECT @FromAfter = Balance FROM core.Wallet WHERE WalletID = @From;
        SELECT @ToAfter   = Balance FROM core.Wallet WHERE WalletID = @To;
        SELECT @Fee       = Fee     FROM core.Txn    WHERE TxnID    = @NewTxn;
    ROLLBACK TRANSACTION;

    INSERT INTO #TestResults VALUES (7, 'A GHS 100 transfer moves exactly GHS 100 (+ fee) and is recorded',
           CASE WHEN @FromBefore - @FromAfter = 100 + @Fee AND @ToAfter - @ToBefore = 100 AND @NewTxn IS NOT NULL
                THEN 'PASS' ELSE 'FAIL' END,
           CONCAT('Sender -', @FromBefore - @FromAfter, ', receiver +', @ToAfter - @ToBefore, ', fee ', @Fee));
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (7, 'A GHS 100 transfer moves exactly GHS 100 (+ fee) and is recorded', 'FAIL', LEFT(ERROR_MESSAGE(), 300));
END CATCH;

/* ---------- T8. Not enough money is refused ---------- */
DECLARE @TooMuch DECIMAL(12,2) = (SELECT Balance + 1000 FROM core.Wallet WHERE WalletID = @From);
BEGIN TRY
    EXEC core.usp_PostTransfer @FromWalletID = @From, @ToWalletID = @To, @Amount = @TooMuch;
    INSERT INTO #TestResults VALUES (8, 'Transfer bigger than the balance is refused', 'FAIL', 'The transfer went through');
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    INSERT INTO #TestResults VALUES (8, 'Transfer bigger than the balance is refused',
           CASE WHEN ERROR_NUMBER() = 50007 THEN 'PASS' ELSE 'FAIL' END, LEFT(ERROR_MESSAGE(), 300));
END CATCH;

/* ---------- T9. A frozen wallet cannot send money ---------- */
DECLARE @Frozen INT = (SELECT TOP (1) WalletID FROM core.Wallet WHERE Status = 'FROZEN' ORDER BY WalletID);
IF @Frozen IS NULL
    INSERT INTO #TestResults VALUES (9, 'A frozen wallet cannot send money', 'FAIL', 'No frozen wallet found - run 12_run_engine.sql first');
ELSE
BEGIN
    BEGIN TRY
        EXEC core.usp_PostTransfer @FromWalletID = @Frozen, @ToWalletID = @To, @Amount = 1;
        INSERT INTO #TestResults VALUES (9, 'A frozen wallet cannot send money', 'FAIL', 'The transfer went through');
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        INSERT INTO #TestResults VALUES (9, 'A frozen wallet cannot send money',
               CASE WHEN ERROR_NUMBER() = 50005 THEN 'PASS' ELSE 'FAIL' END, LEFT(ERROR_MESSAGE(), 300));
    END CATCH;
END;

/* ---------- T10. Every frozen wallet has a reason in the audit log ---------- */
SELECT @Count = COUNT(*)
FROM core.Wallet AS w
WHERE w.Status = 'FROZEN'
  AND NOT EXISTS (SELECT 1 FROM audit.WalletStatusLog AS l
                  WHERE l.WalletID = w.WalletID AND l.NewStatus = 'FROZEN' AND l.Reason IS NOT NULL);
INSERT INTO #TestResults VALUES (10, 'Every frozen wallet has a logged reason',
       CASE WHEN @Count = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(@Count, ' frozen wallets without a reason'));

/* ---------- T11. Every fraud pattern is caught at least once ---------- */
SELECT @Count = COUNT(*) FROM fraud.vw_PatternRecall WHERE Caught = 0;
SELECT @Info  = STRING_AGG(CONCAT(Pattern, ' ', RecallPct, '%'), '; ') FROM fraud.vw_PatternRecall;
INSERT INTO #TestResults VALUES (11, 'Every hidden fraud pattern is detected',
       CASE WHEN @Count = 0 AND EXISTS (SELECT 1 FROM fraud.Alert) THEN 'PASS' ELSE 'FAIL' END, @Info);

/* ---------- T12. The money trail reaches the cash-out ---------- */
DECLARE @Theft BIGINT = (SELECT TOP (1) k.TxnID FROM fraud.KnownFraud AS k JOIN core.Txn AS t ON t.TxnID = k.TxnID
                         WHERE k.Pattern = 'ACCOUNT_TAKEOVER' ORDER BY t.TxnDateTime);
SELECT @Count = COUNT(*) FROM fraud.fn_TraceMoney(@Theft, 6, 60) WHERE TxnTypeCode = 'WDL';
INSERT INTO #TestResults VALUES (12, 'Following the first stolen transfer ends at a cash-out',
       CASE WHEN @Count >= 1 THEN 'PASS' ELSE 'FAIL' END, CONCAT(@Count, ' cash-out(s) found on the trail'));

/* ---------- T13. Running detection again adds no duplicate alerts ---------- */
DECLARE @AlertsBefore INT = (SELECT COUNT(*) FROM fraud.Alert);
DECLARE @Ignore TABLE (RuleCode CHAR(3), RuleName VARCHAR(40), TotalAlerts INT);
INSERT INTO @Ignore EXEC fraud.usp_RunDetection;      -- capture its result set so the test output stays clean
DECLARE @AlertsAfter INT = (SELECT COUNT(*) FROM fraud.Alert);
INSERT INTO #TestResults VALUES (13, 'Detection can run twice without duplicate alerts',
       CASE WHEN @AlertsBefore = @AlertsAfter THEN 'PASS' ELSE 'FAIL' END,
       CONCAT(@AlertsBefore, ' alerts before, ', @AlertsAfter, ' after'));

/* ---------- T14. Warehouse matches the source ---------- */
IF  (SELECT COUNT(*) FROM core.Txn) = (SELECT COUNT(*) FROM dw.FactTransaction)
AND (SELECT SUM(Amount) FROM core.Txn) = (SELECT SUM(Amount) FROM dw.FactTransaction)
    INSERT INTO #TestResults VALUES (14, 'Warehouse row count and total amount match the source', 'PASS', NULL);
ELSE
    INSERT INTO #TestResults VALUES (14, 'Warehouse row count and total amount match the source', 'FAIL', 'Run dw.usp_LoadWarehouse');

/* ---------- Results ---------- */
SELECT TestNo, TestName, Result, Info
FROM #TestResults
ORDER BY TestNo;

SELECT CONCAT(SUM(CASE WHEN Result = 'PASS' THEN 1 ELSE 0 END), ' of ', COUNT(*), ' tests passed') AS Summary
FROM #TestResults;
GO
