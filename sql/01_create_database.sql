/*****************************************************************************************************************
NAME:    01_create_database.sql
PURPOSE: Create the MoMoShield database and its schemas.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 5 seconds

NOTES:
    Schemas keep the database tidy, like folders on a computer:
        ref    = small lookup lists (regions, networks, transaction types)
        core   = the real business data (customers, wallets, agents, transactions)
        fraud  = rules, alerts, risk scores and the "known fraud" answer key
        audit  = history logs nobody is allowed to change
        dw     = the data warehouse (star schema) used for reports
        util   = helper tools (number table, repeatable random numbers)

    WARNING: This script DROPS the MoMoShield database if it already exists.
******************************************************************************************************************/

USE master;
GO

IF DB_ID(N'MoMoShield') IS NOT NULL
BEGIN
    ALTER DATABASE MoMoShield SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE MoMoShield;
END;
GO

CREATE DATABASE MoMoShield;
GO

USE MoMoShield;
GO

CREATE SCHEMA ref   AUTHORIZATION dbo;
GO
CREATE SCHEMA core  AUTHORIZATION dbo;
GO
CREATE SCHEMA fraud AUTHORIZATION dbo;
GO
CREATE SCHEMA audit AUTHORIZATION dbo;
GO
CREATE SCHEMA dw    AUTHORIZATION dbo;
GO
CREATE SCHEMA util  AUTHORIZATION dbo;
GO

PRINT 'MoMoShield database and schemas created.';
GO
