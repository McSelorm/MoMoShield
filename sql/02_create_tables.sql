/*****************************************************************************************************************
NAME:    02_create_tables.sql
PURPOSE: Create every table, key, constraint and index for MoMoShield (except the data warehouse, see script 10).

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 5 seconds

NOTES:
    The database protects itself. Bad data is blocked by CHECK constraints, for example:
        - a phone number must look like a real Ghana number (10 digits starting 02-05)
        - a customer must be at least 18 years old on the day they register
        - a P2P transfer must have a sender AND a receiver, and they cannot be the same wallet
        - a cash-out must happen at an agent, so it must have an AgentID
    Naming rules used everywhere:
        PK_<Table>, FK_<Table>_<Parent>, UQ_<Table>_<Column>, CK_<Table>_<Rule>, IX_<Table>_<Columns>
******************************************************************************************************************/

USE MoMoShield;
GO

/* ============================================================
   REF schema: small lookup lists
   ============================================================ */

CREATE TABLE ref.Region
(
    RegionID    TINYINT      NOT NULL CONSTRAINT PK_Region PRIMARY KEY,
    RegionName  VARCHAR(30)  NOT NULL CONSTRAINT UQ_Region_Name UNIQUE,
    Capital     VARCHAR(30)  NOT NULL
);

CREATE TABLE ref.Network
(
    NetworkID    TINYINT     NOT NULL CONSTRAINT PK_Network PRIMARY KEY,
    NetworkName  VARCHAR(30) NOT NULL CONSTRAINT UQ_Network_Name UNIQUE,
    PhonePrefix  CHAR(3)     NOT NULL CONSTRAINT CK_Network_Prefix CHECK (PhonePrefix LIKE '0[2-5][0-9]')
);

CREATE TABLE ref.TxnType
(
    TxnTypeCode  CHAR(3)      NOT NULL CONSTRAINT PK_TxnType PRIMARY KEY,
    TxnTypeName  VARCHAR(30)  NOT NULL,
    Direction    VARCHAR(10)  NOT NULL CONSTRAINT CK_TxnType_Direction CHECK (Direction IN ('IN', 'OUT', 'TRANSFER')),
    FeeRatePct   DECIMAL(5,2) NOT NULL CONSTRAINT CK_TxnType_Fee CHECK (FeeRatePct BETWEEN 0 AND 5)
);
GO

/* ============================================================
   CORE schema: the real business data
   ============================================================ */

CREATE TABLE core.Customer
(
    CustomerID    INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Customer PRIMARY KEY,
    FirstName     VARCHAR(30) NOT NULL,
    LastName      VARCHAR(30) NOT NULL,
    PhoneNumber   CHAR(10)    NOT NULL CONSTRAINT UQ_Customer_Phone UNIQUE,
    DateOfBirth   DATE        NOT NULL,
    Gender        CHAR(1)     NOT NULL CONSTRAINT CK_Customer_Gender CHECK (Gender IN ('M', 'F')),
    RegionID      TINYINT     NOT NULL CONSTRAINT FK_Customer_Region  REFERENCES ref.Region (RegionID),
    NetworkID     TINYINT     NOT NULL CONSTRAINT FK_Customer_Network REFERENCES ref.Network (NetworkID),
    KYCLevel      TINYINT     NOT NULL CONSTRAINT CK_Customer_KYC CHECK (KYCLevel BETWEEN 1 AND 3),
    RegisteredOn  DATE        NOT NULL,
    CONSTRAINT CK_Customer_Phone CHECK (PhoneNumber LIKE '0[2-5][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]'),
    CONSTRAINT CK_Customer_Adult CHECK (DATEADD(YEAR, 18, DateOfBirth) <= RegisteredOn)
);

CREATE TABLE core.Agent
(
    AgentID    INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Agent PRIMARY KEY,
    AgentCode  CHAR(7)     NOT NULL CONSTRAINT UQ_Agent_Code UNIQUE,
    AgentName  VARCHAR(60) NOT NULL,
    RegionID   TINYINT     NOT NULL CONSTRAINT FK_Agent_Region REFERENCES ref.Region (RegionID),
    Town       VARCHAR(30) NOT NULL,
    OpenedOn   DATE        NOT NULL,
    CONSTRAINT CK_Agent_Code CHECK (AgentCode LIKE 'AGT[0-9][0-9][0-9][0-9]')
);

CREATE TABLE core.Wallet
(
    WalletID        INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Wallet PRIMARY KEY,
    CustomerID      INT           NOT NULL CONSTRAINT FK_Wallet_Customer REFERENCES core.Customer (CustomerID)
                                           CONSTRAINT UQ_Wallet_Customer UNIQUE,
    OpeningBalance  DECIMAL(14,2) NOT NULL CONSTRAINT DF_Wallet_Opening DEFAULT (0)
                                           CONSTRAINT CK_Wallet_Opening CHECK (OpeningBalance >= 0),
    Balance         DECIMAL(14,2) NOT NULL CONSTRAINT DF_Wallet_Balance DEFAULT (0)
                                           CONSTRAINT CK_Wallet_Balance CHECK (Balance >= 0),
    DailyLimit      DECIMAL(12,2) NOT NULL CONSTRAINT CK_Wallet_Limit CHECK (DailyLimit > 0),
    Status          VARCHAR(10)   NOT NULL CONSTRAINT DF_Wallet_Status DEFAULT ('ACTIVE')
                                           CONSTRAINT CK_Wallet_Status CHECK (Status IN ('ACTIVE', 'FROZEN', 'CLOSED')),
    OpenedOn        DATE          NOT NULL
);

CREATE TABLE core.Device
(
    DeviceID     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Device PRIMARY KEY,
    Fingerprint  CHAR(16)     NOT NULL CONSTRAINT UQ_Device_Fingerprint UNIQUE,
    DeviceModel  VARCHAR(30)  NOT NULL,
    FirstSeen    DATETIME2(0) NOT NULL
);

/* A wallet "trusts" the phones its owner registered. A big transfer from a phone that is NOT on this list is suspicious. */
CREATE TABLE core.WalletDevice
(
    WalletID  INT  NOT NULL CONSTRAINT FK_WalletDevice_Wallet REFERENCES core.Wallet (WalletID),
    DeviceID  INT  NOT NULL CONSTRAINT FK_WalletDevice_Device REFERENCES core.Device (DeviceID),
    BoundOn   DATE NOT NULL,
    CONSTRAINT PK_WalletDevice PRIMARY KEY (WalletID, DeviceID)
);

CREATE TABLE core.Txn
(
    TxnID         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Txn PRIMARY KEY,
    TxnRef        AS ('TX' + RIGHT('0000000000' + CAST(TxnID AS VARCHAR(10)), 10)) PERSISTED,
    TxnTypeCode   CHAR(3)       NOT NULL CONSTRAINT FK_Txn_TxnType REFERENCES ref.TxnType (TxnTypeCode),
    FromWalletID  INT           NULL     CONSTRAINT FK_Txn_FromWallet REFERENCES core.Wallet (WalletID),
    ToWalletID    INT           NULL     CONSTRAINT FK_Txn_ToWallet   REFERENCES core.Wallet (WalletID),
    AgentID       INT           NULL     CONSTRAINT FK_Txn_Agent      REFERENCES core.Agent (AgentID),
    DeviceID      INT           NULL     CONSTRAINT FK_Txn_Device     REFERENCES core.Device (DeviceID),
    Channel       VARCHAR(5)    NOT NULL CONSTRAINT CK_Txn_Channel CHECK (Channel IN ('USSD', 'APP', 'AGENT')),
    Amount        DECIMAL(12,2) NOT NULL CONSTRAINT CK_Txn_Amount CHECK (Amount > 0),
    Fee           DECIMAL(10,2) NOT NULL CONSTRAINT DF_Txn_Fee DEFAULT (0)
                                         CONSTRAINT CK_Txn_Fee CHECK (Fee >= 0),
    TxnDateTime   DATETIME2(0)  NOT NULL,
    Status        VARCHAR(8)    NOT NULL CONSTRAINT DF_Txn_Status DEFAULT ('SUCCESS')
                                         CONSTRAINT CK_Txn_Status CHECK (Status IN ('SUCCESS', 'FAILED', 'REVERSED')),

    /* Each kind of transaction must have the right "shape" */
    CONSTRAINT CK_Txn_Shape CHECK
    (
           (TxnTypeCode = 'DEP' AND FromWalletID IS NULL     AND ToWalletID IS NOT NULL AND AgentID IS NOT NULL)
        OR (TxnTypeCode = 'WDL' AND FromWalletID IS NOT NULL AND ToWalletID IS NULL     AND AgentID IS NOT NULL)
        OR (TxnTypeCode = 'P2P' AND FromWalletID IS NOT NULL AND ToWalletID IS NOT NULL AND AgentID IS NULL
                                AND FromWalletID <> ToWalletID)
        OR (TxnTypeCode IN ('BIL', 'AIR', 'MER')
                                AND FromWalletID IS NOT NULL AND ToWalletID IS NULL     AND AgentID IS NULL)
    ),
    /* Agent transactions happen at the agent; phone transactions do not involve an agent */
    CONSTRAINT CK_Txn_AgentChannel CHECK
    (
           (AgentID IS NULL     AND Channel <> 'AGENT')
        OR (AgentID IS NOT NULL AND Channel =  'AGENT')
    )
);
GO

CREATE INDEX IX_Txn_From_Time ON core.Txn (FromWalletID, TxnDateTime)
    INCLUDE (TxnTypeCode, ToWalletID, Amount, Fee, DeviceID, Status);
CREATE INDEX IX_Txn_To_Time   ON core.Txn (ToWalletID, TxnDateTime)
    INCLUDE (TxnTypeCode, FromWalletID, Amount, Status);
CREATE INDEX IX_Txn_Agent     ON core.Txn (AgentID, TxnTypeCode)
    INCLUDE (Amount, Status, TxnDateTime);
CREATE INDEX IX_Txn_Device    ON core.Txn (DeviceID)
    INCLUDE (FromWalletID, TxnDateTime, Amount);
CREATE INDEX IX_Txn_Time      ON core.Txn (TxnDateTime)
    INCLUDE (TxnTypeCode, Amount, Status);
GO

/* ============================================================
   FRAUD schema
   ============================================================ */

CREATE TABLE fraud.DetectionRule
(
    RuleCode     CHAR(3)      NOT NULL CONSTRAINT PK_DetectionRule PRIMARY KEY,
    RuleName     VARCHAR(40)  NOT NULL CONSTRAINT UQ_DetectionRule_Name UNIQUE,
    RuleLevel    VARCHAR(6)   NOT NULL CONSTRAINT CK_DetectionRule_Level CHECK (RuleLevel IN ('TXN', 'WALLET', 'AGENT')),
    Weight       TINYINT      NOT NULL CONSTRAINT CK_DetectionRule_Weight CHECK (Weight BETWEEN 0 AND 100),
    Description  VARCHAR(300) NOT NULL,
    IsActive     BIT          NOT NULL CONSTRAINT DF_DetectionRule_Active DEFAULT (1)
);

CREATE TABLE fraud.Alert
(
    AlertID     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Alert PRIMARY KEY,
    RuleCode    CHAR(3)      NOT NULL CONSTRAINT FK_Alert_Rule   REFERENCES fraud.DetectionRule (RuleCode),
    WalletID    INT          NULL     CONSTRAINT FK_Alert_Wallet REFERENCES core.Wallet (WalletID),
    AgentID     INT          NULL     CONSTRAINT FK_Alert_Agent  REFERENCES core.Agent (AgentID),
    TxnID       BIGINT       NULL     CONSTRAINT FK_Alert_Txn    REFERENCES core.Txn (TxnID),
    EventTime   DATETIME2(0) NOT NULL,
    Score       TINYINT      NOT NULL,
    Details     VARCHAR(300) NOT NULL,
    DetectedAt  DATETIME2(0) NOT NULL CONSTRAINT DF_Alert_DetectedAt DEFAULT (SYSDATETIME()),
    Status      VARCHAR(10)  NOT NULL CONSTRAINT DF_Alert_Status DEFAULT ('OPEN')
                                      CONSTRAINT CK_Alert_Status CHECK (Status IN ('OPEN', 'CONFIRMED', 'DISMISSED')),
    CONSTRAINT CK_Alert_Target CHECK (WalletID IS NOT NULL OR AgentID IS NOT NULL),
    CONSTRAINT UQ_Alert_Once   UNIQUE (RuleCode, WalletID, AgentID, TxnID)   -- the same alert can never be raised twice
);

CREATE INDEX IX_Alert_Wallet ON fraud.Alert (WalletID, EventTime) INCLUDE (RuleCode, Score, Status);
CREATE INDEX IX_Alert_Txn    ON fraud.Alert (TxnID);
CREATE INDEX IX_Alert_Agent  ON fraud.Alert (AgentID);

/* The "answer key": transactions that investigators confirmed were fraud.
   We use it to measure how good our rules are (precision and recall). */
CREATE TABLE fraud.KnownFraud
(
    TxnID    BIGINT       NOT NULL CONSTRAINT PK_KnownFraud PRIMARY KEY
                                   CONSTRAINT FK_KnownFraud_Txn REFERENCES core.Txn (TxnID),
    Pattern  VARCHAR(30)  NOT NULL,
    Note     VARCHAR(200) NOT NULL
);

CREATE TABLE fraud.WalletRisk
(
    WalletID    INT          NOT NULL CONSTRAINT PK_WalletRisk PRIMARY KEY
                                      CONSTRAINT FK_WalletRisk_Wallet REFERENCES core.Wallet (WalletID),
    RiskScore   TINYINT      NOT NULL CONSTRAINT CK_WalletRisk_Score CHECK (RiskScore BETWEEN 0 AND 100),
    RiskBand    AS (CASE WHEN RiskScore >= 75 THEN 'CRITICAL'
                         WHEN RiskScore >= 50 THEN 'HIGH'
                         WHEN RiskScore >= 25 THEN 'MEDIUM'
                         ELSE 'LOW' END) PERSISTED,
    AlertCount  INT          NOT NULL,
    RulesHit    VARCHAR(200) NOT NULL,
    ScoredAt    DATETIME2(0) NOT NULL CONSTRAINT DF_WalletRisk_ScoredAt DEFAULT (SYSDATETIME())
);
GO

/* ============================================================
   AUDIT schema: logs that tell us who changed what and when
   ============================================================ */

CREATE TABLE audit.WalletStatusLog
(
    LogID      INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_WalletStatusLog PRIMARY KEY,
    WalletID   INT          NOT NULL,
    OldStatus  VARCHAR(10)  NOT NULL,
    NewStatus  VARCHAR(10)  NOT NULL,
    Reason     VARCHAR(200) NULL,
    ChangedBy  SYSNAME      NOT NULL CONSTRAINT DF_WalletStatusLog_By DEFAULT (SUSER_SNAME()),
    ChangedAt  DATETIME2(0) NOT NULL CONSTRAINT DF_WalletStatusLog_At DEFAULT (SYSDATETIME())
);

CREATE TABLE audit.TxnReversalLog
(
    ReversalID  INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TxnReversalLog PRIMARY KEY,
    TxnID       BIGINT       NOT NULL,
    Reason      VARCHAR(200) NOT NULL,
    ReversedBy  SYSNAME      NOT NULL CONSTRAINT DF_TxnReversalLog_By DEFAULT (SUSER_SNAME()),
    ReversedAt  DATETIME2(0) NOT NULL CONSTRAINT DF_TxnReversalLog_At DEFAULT (SYSDATETIME())
);

CREATE TABLE audit.ErrorLog
(
    ErrorLogID    INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_ErrorLog PRIMARY KEY,
    ProcName      VARCHAR(128)   NULL,
    ErrorNumber   INT            NOT NULL,
    ErrorMessage  NVARCHAR(4000) NOT NULL,
    Details       VARCHAR(400)   NULL,
    LoggedBy      SYSNAME        NOT NULL CONSTRAINT DF_ErrorLog_By DEFAULT (SUSER_SNAME()),
    LoggedAt      DATETIME2(0)   NOT NULL CONSTRAINT DF_ErrorLog_At DEFAULT (SYSDATETIME())
);
GO

PRINT 'All tables, constraints and indexes created.';
GO
