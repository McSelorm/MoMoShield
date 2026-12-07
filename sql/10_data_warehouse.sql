/*****************************************************************************************************************
NAME:    10_data_warehouse.sql
PURPOSE: Build a star schema (dimensional model) for reporting, and the procedure that loads it.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 5 seconds to create, about 10 seconds to load

NOTES:
    Business process:  a customer moves money (cash-in, cash-out, send, pay bills, buy airtime, pay a shop)
    Grain:             ONE row in the fact table = ONE transaction
    Fact table:        dw.FactTransaction  (measures: Amount, Fee, plus flags IsSuccess, IsFlagged, IsKnownFraud)
    Dimensions:        dw.DimDate, dw.DimTime, dw.DimCustomer (used twice: sender and receiver),
                       dw.DimAgent, dw.DimTxnType

    Key 0 in DimCustomer and DimAgent means "not applicable" (for example a cash-in has no sender),
    so the fact table never needs NULL foreign keys.

                     DimDate     DimTime
                          \       /
         DimCustomer --- FactTransaction --- DimAgent
         (sender and          |
          receiver)       DimTxnType
******************************************************************************************************************/

USE MoMoShield;
GO

DROP TABLE IF EXISTS dw.FactTransaction;
DROP TABLE IF EXISTS dw.DimDate;
DROP TABLE IF EXISTS dw.DimTime;
DROP TABLE IF EXISTS dw.DimCustomer;
DROP TABLE IF EXISTS dw.DimAgent;
DROP TABLE IF EXISTS dw.DimTxnType;
GO

CREATE TABLE dw.DimDate
(
    DateKey          INT         NOT NULL CONSTRAINT PK_DimDate PRIMARY KEY,   -- e.g. 20261103
    FullDate         DATE        NOT NULL CONSTRAINT UQ_DimDate_FullDate UNIQUE,
    DayNumberOfWeek  TINYINT     NOT NULL,                                     -- 1 = Monday .. 7 = Sunday
    DayName          VARCHAR(10) NOT NULL,
    IsWeekend        BIT         NOT NULL,
    WeekOfYear       TINYINT     NOT NULL,
    MonthNumber      TINYINT     NOT NULL,
    MonthName        VARCHAR(10) NOT NULL,
    YearMonth        CHAR(7)     NOT NULL,                                     -- e.g. 2026-11
    CalendarQuarter  TINYINT     NOT NULL,
    CalendarYear     SMALLINT    NOT NULL
);

CREATE TABLE dw.DimTime
(
    HourKey    TINYINT     NOT NULL CONSTRAINT PK_DimTime PRIMARY KEY,
    HourLabel  CHAR(5)     NOT NULL,
    DayPart    VARCHAR(10) NOT NULL
);

CREATE TABLE dw.DimCustomer
(
    CustomerKey   INT         NOT NULL CONSTRAINT PK_DimCustomer PRIMARY KEY,
    WalletID      INT         NULL,
    CustomerName  VARCHAR(61) NOT NULL,
    Gender        CHAR(1)     NOT NULL,
    AgeBand       VARCHAR(5)  NOT NULL,
    RegionName    VARCHAR(30) NOT NULL,
    NetworkName   VARCHAR(30) NOT NULL,
    KYCLevel      TINYINT     NOT NULL
);

CREATE TABLE dw.DimAgent
(
    AgentKey    INT         NOT NULL CONSTRAINT PK_DimAgent PRIMARY KEY,
    AgentID     INT         NULL,
    AgentCode   CHAR(7)     NOT NULL,
    AgentName   VARCHAR(60) NOT NULL,
    RegionName  VARCHAR(30) NOT NULL,
    Town        VARCHAR(30) NOT NULL
);

CREATE TABLE dw.DimTxnType
(
    TxnTypeKey   TINYINT     NOT NULL CONSTRAINT PK_DimTxnType PRIMARY KEY,
    TxnTypeCode  CHAR(3)     NOT NULL CONSTRAINT UQ_DimTxnType_Code UNIQUE,
    TxnTypeName  VARCHAR(30) NOT NULL,
    Direction    VARCHAR(10) NOT NULL
);

CREATE TABLE dw.FactTransaction
(
    TxnID         BIGINT        NOT NULL CONSTRAINT PK_FactTransaction PRIMARY KEY,
    DateKey       INT           NOT NULL CONSTRAINT FK_Fact_Date     REFERENCES dw.DimDate (DateKey),
    HourKey       TINYINT       NOT NULL CONSTRAINT FK_Fact_Time     REFERENCES dw.DimTime (HourKey),
    TxnTypeKey    TINYINT       NOT NULL CONSTRAINT FK_Fact_TxnType  REFERENCES dw.DimTxnType (TxnTypeKey),
    SenderKey     INT           NOT NULL CONSTRAINT FK_Fact_Sender   REFERENCES dw.DimCustomer (CustomerKey),
    ReceiverKey   INT           NOT NULL CONSTRAINT FK_Fact_Receiver REFERENCES dw.DimCustomer (CustomerKey),
    AgentKey      INT           NOT NULL CONSTRAINT FK_Fact_Agent    REFERENCES dw.DimAgent (AgentKey),
    Channel       VARCHAR(5)    NOT NULL,
    Amount        DECIMAL(12,2) NOT NULL,
    Fee           DECIMAL(10,2) NOT NULL,
    IsSuccess     BIT           NOT NULL,
    IsFlagged     BIT           NOT NULL,
    IsKnownFraud  BIT           NOT NULL
);

CREATE INDEX IX_Fact_Date     ON dw.FactTransaction (DateKey) INCLUDE (Amount, IsSuccess, TxnTypeKey);
CREATE INDEX IX_Fact_Sender   ON dw.FactTransaction (SenderKey) INCLUDE (Amount, IsSuccess, DateKey);
CREATE INDEX IX_Fact_Receiver ON dw.FactTransaction (ReceiverKey) INCLUDE (Amount, IsSuccess, DateKey);
GO

CREATE OR ALTER PROCEDURE dw.usp_LoadWarehouse
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @FirstDate DATE = (SELECT CAST(MIN(TxnDateTime) AS DATE) FROM core.Txn);
    DECLARE @LastDate  DATE = (SELECT CAST(MAX(TxnDateTime) AS DATE) FROM core.Txn);
    DECLARE @AsOf      DATE = DATEADD(DAY, 1, @LastDate);

    BEGIN TRANSACTION;

        /* Empty the warehouse (fact first because it points at the dimensions) */
        DELETE FROM dw.FactTransaction;
        DELETE FROM dw.DimDate;
        DELETE FROM dw.DimTime;
        DELETE FROM dw.DimCustomer;
        DELETE FROM dw.DimAgent;
        DELETE FROM dw.DimTxnType;

        /* DimDate: one row for every day between the first and last transaction */
        INSERT INTO dw.DimDate
        SELECT CONVERT(INT, CONVERT(CHAR(8), d.FullDate, 112)),
               d.FullDate,
               (DATEDIFF(DAY, '19000101', d.FullDate) % 7) + 1,     -- 1 Jan 1900 was a Monday, so this ignores server settings
               DATENAME(WEEKDAY, d.FullDate),
               CASE WHEN (DATEDIFF(DAY, '19000101', d.FullDate) % 7) + 1 >= 6 THEN 1 ELSE 0 END,
               DATEPART(ISO_WEEK, d.FullDate),
               MONTH(d.FullDate),
               DATENAME(MONTH, d.FullDate),
               CONVERT(CHAR(7), d.FullDate, 120),
               DATEPART(QUARTER, d.FullDate),
               YEAR(d.FullDate)
        FROM (SELECT DATEADD(DAY, n.N - 1, @FirstDate) AS FullDate
              FROM util.Numbers AS n
              WHERE n.N <= DATEDIFF(DAY, @FirstDate, @LastDate) + 1) AS d;

        /* DimTime: 24 hours grouped into parts of the day */
        INSERT INTO dw.DimTime (HourKey, HourLabel, DayPart)
        SELECT n.N - 1,
               RIGHT(CONCAT('0', n.N - 1), 2) + ':00',
               CASE WHEN n.N - 1 < 6  THEN 'Night'
                    WHEN n.N - 1 < 12 THEN 'Morning'
                    WHEN n.N - 1 < 17 THEN 'Afternoon'
                    ELSE 'Evening' END
        FROM util.Numbers AS n
        WHERE n.N <= 24;

        /* DimCustomer: key 0 = not applicable */
        INSERT INTO dw.DimCustomer (CustomerKey, WalletID, CustomerName, Gender, AgeBand, RegionName, NetworkName, KYCLevel)
        VALUES (0, NULL, 'N/A', 'U', 'N/A', 'N/A', 'N/A', 0);

        INSERT INTO dw.DimCustomer (CustomerKey, WalletID, CustomerName, Gender, AgeBand, RegionName, NetworkName, KYCLevel)
        SELECT ROW_NUMBER() OVER (ORDER BY w.WalletID),
               w.WalletID,
               CONCAT(c.FirstName, ' ', c.LastName),
               c.Gender,
               CASE WHEN a.Age < 25 THEN '18-24'
                    WHEN a.Age < 35 THEN '25-34'
                    WHEN a.Age < 45 THEN '35-44'
                    WHEN a.Age < 55 THEN '45-54'
                    ELSE '55+' END,
               r.RegionName,
               net.NetworkName,
               c.KYCLevel
        FROM core.Wallet AS w
        JOIN core.Customer AS c  ON c.CustomerID  = w.CustomerID
        JOIN ref.Region AS r     ON r.RegionID    = c.RegionID
        JOIN ref.Network AS net  ON net.NetworkID = c.NetworkID
        CROSS APPLY (SELECT DATEDIFF(YEAR, c.DateOfBirth, @AsOf)
                            - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, c.DateOfBirth, @AsOf), c.DateOfBirth) > @AsOf
                                   THEN 1 ELSE 0 END AS Age) AS a;

        /* DimAgent: key 0 = no agent */
        INSERT INTO dw.DimAgent (AgentKey, AgentID, AgentCode, AgentName, RegionName, Town)
        VALUES (0, NULL, 'AGT0000', 'No agent', 'N/A', 'N/A');

        INSERT INTO dw.DimAgent (AgentKey, AgentID, AgentCode, AgentName, RegionName, Town)
        SELECT ROW_NUMBER() OVER (ORDER BY ag.AgentID), ag.AgentID, ag.AgentCode, ag.AgentName, r.RegionName, ag.Town
        FROM core.Agent AS ag
        JOIN ref.Region AS r ON r.RegionID = ag.RegionID;

        /* DimTxnType */
        INSERT INTO dw.DimTxnType (TxnTypeKey, TxnTypeCode, TxnTypeName, Direction)
        SELECT ROW_NUMBER() OVER (ORDER BY TxnTypeCode), TxnTypeCode, TxnTypeName, Direction
        FROM ref.TxnType;

        /* FactTransaction */
        INSERT INTO dw.FactTransaction
            (TxnID, DateKey, HourKey, TxnTypeKey, SenderKey, ReceiverKey, AgentKey, Channel, Amount, Fee, IsSuccess, IsFlagged, IsKnownFraud)
        SELECT t.TxnID,
               CONVERT(INT, CONVERT(CHAR(8), t.TxnDateTime, 112)),
               DATEPART(HOUR, t.TxnDateTime),
               tt.TxnTypeKey,
               ISNULL(s.CustomerKey, 0),
               ISNULL(r.CustomerKey, 0),
               ISNULL(a.AgentKey, 0),
               t.Channel,
               t.Amount,
               t.Fee,
               CASE WHEN t.Status = 'SUCCESS' THEN 1 ELSE 0 END,
               CASE WHEN EXISTS (SELECT 1 FROM fraud.Alert AS al WHERE al.TxnID = t.TxnID) THEN 1 ELSE 0 END,
               CASE WHEN EXISTS (SELECT 1 FROM fraud.KnownFraud AS k WHERE k.TxnID = t.TxnID) THEN 1 ELSE 0 END
        FROM core.Txn AS t
        JOIN dw.DimTxnType AS tt     ON tt.TxnTypeCode = t.TxnTypeCode
        LEFT JOIN dw.DimCustomer AS s ON s.WalletID = t.FromWalletID
        LEFT JOIN dw.DimCustomer AS r ON r.WalletID = t.ToWalletID
        LEFT JOIN dw.DimAgent AS a    ON a.AgentID  = t.AgentID;

    COMMIT TRANSACTION;

    SELECT 'DimDate' AS TableName, COUNT(*) AS RowsLoaded FROM dw.DimDate
    UNION ALL SELECT 'DimTime',         COUNT(*) FROM dw.DimTime
    UNION ALL SELECT 'DimCustomer',     COUNT(*) FROM dw.DimCustomer
    UNION ALL SELECT 'DimAgent',        COUNT(*) FROM dw.DimAgent
    UNION ALL SELECT 'DimTxnType',      COUNT(*) FROM dw.DimTxnType
    UNION ALL SELECT 'FactTransaction', COUNT(*) FROM dw.FactTransaction;
END;
GO

PRINT 'Data warehouse tables and load procedure created.';
GO
