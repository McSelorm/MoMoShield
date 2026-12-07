/*****************************************************************************************************************
NAME:    12_run_engine.sql
PURPOSE: Run the whole fraud engine: detect -> score -> freeze -> load the warehouse.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: about 30 - 60 seconds

NOTES:
    This is what a bank would schedule to run every night (for example with a SQL Server Agent job).
******************************************************************************************************************/

USE MoMoShield;
GO

PRINT '1. Running the 8 detection rules...';
EXEC fraud.usp_RunDetection;
GO

PRINT '2. Scoring every wallet and freezing the CRITICAL ones...';
EXEC fraud.usp_ScoreWallets @LookbackDays = 90, @AutoFreeze = 1;
GO

PRINT '3. Loading the data warehouse...';
EXEC dw.usp_LoadWarehouse;
GO

PRINT '4. Results:';

SELECT * FROM fraud.vw_RulePerformance ORDER BY RuleCode;

SELECT * FROM fraud.vw_PatternRecall ORDER BY Pattern;

SELECT TOP (15) * FROM fraud.vw_RiskWatchlist ORDER BY RiskRank, WalletID;

SELECT WalletID, OldStatus, NewStatus, Reason, ChangedBy, ChangedAt
FROM audit.WalletStatusLog
ORDER BY LogID;
GO
