/*****************************************************************************************************************
NAME:    00_run_all.sql
PURPOSE: Build and run the whole MoMo Shield project with one click.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: about 2 - 3 minutes

HOW TO USE:
    1. In SSMS open this file, then click  Query > SQLCMD Mode  (it must be turned ON).
    2. Change the path on the :setvar line below to the folder where the .sql files are.
    3. Press F5.
    If you prefer, you can also open and run 01 to 14 one by one, in order.
******************************************************************************************************************/

:setvar SqlFolder "C:\Projects\MoMoShield\sql"
:on error exit

:r $(SqlFolder)\01_create_database.sql
:r $(SqlFolder)\02_create_tables.sql
:r $(SqlFolder)\03_create_helpers.sql
:r $(SqlFolder)\04_seed_reference_data.sql
:r $(SqlFolder)\05_generate_customers_wallets.sql
:r $(SqlFolder)\06_generate_transactions.sql
:r $(SqlFolder)\07_business_logic.sql
:r $(SqlFolder)\08_fraud_detection.sql
:r $(SqlFolder)\09_money_trail.sql
:r $(SqlFolder)\10_data_warehouse.sql
:r $(SqlFolder)\11_views.sql
:r $(SqlFolder)\12_run_engine.sql
:r $(SqlFolder)\14_tests.sql

PRINT 'MoMo Shield is built. Open 13_analysis_questions.sql and run the questions one at a time.';
GO
