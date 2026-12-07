/*****************************************************************************************************************
NAME:    07_business_logic.sql
PURPOSE: Stored procedures that move money safely, and triggers that protect the history.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 5 seconds

NOTES:
    core.usp_PostTransfer     Sends money from one wallet to another. It is "all or nothing": the sender loses the
                              money, the receiver gets it and the transaction is recorded - or NOTHING happens.
                              It checks: amount > 0, not sending to yourself, both wallets exist and are ACTIVE,
                              enough balance to cover amount + fee, and the daily limit.
                              UPDLOCK/HOLDLOCK stops two transfers from spending the same money at the same time.
    core.usp_ReverseTxn       Undoes a P2P transfer (for example a wrong number) if the receiver still has the money.
    core.usp_SetWalletStatus  Freezes / unfreezes / closes a wallet and records WHY (using SESSION_CONTEXT).

    Triggers:
    core.trg_Wallet_StatusAudit   Every status change goes into audit.WalletStatusLog automatically.
    core.trg_Txn_BlockDelete      Transactions can never be deleted. Mistakes are fixed with a reversal.
    core.trg_Txn_BlockEdit        Amount, sender, receiver, time and fee can never be edited after posting.
******************************************************************************************************************/

USE MoMoShield;
GO

/* ============================================================
   Triggers
   ============================================================ */

CREATE OR ALTER TRIGGER core.trg_Wallet_StatusAudit
ON core.Wallet
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT UPDATE(Status)
        RETURN;

    INSERT INTO audit.WalletStatusLog (WalletID, OldStatus, NewStatus, Reason)
    SELECT i.WalletID,
           d.Status,
           i.Status,
           CAST(SESSION_CONTEXT(N'StatusReason') AS VARCHAR(200))
    FROM inserted AS i
    JOIN deleted  AS d ON d.WalletID = i.WalletID
    WHERE i.Status <> d.Status;
END;
GO

CREATE OR ALTER TRIGGER core.trg_Txn_BlockDelete
ON core.Txn
INSTEAD OF DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 51000, 'Transactions can never be deleted. Use core.usp_ReverseTxn to undo a transfer.', 1;
END;
GO

CREATE OR ALTER TRIGGER core.trg_Txn_BlockEdit
ON core.Txn
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF UPDATE(Amount) OR UPDATE(Fee) OR UPDATE(FromWalletID) OR UPDATE(ToWalletID)
       OR UPDATE(TxnDateTime) OR UPDATE(TxnTypeCode) OR UPDATE(AgentID)
        THROW 51001, 'Posted transactions cannot be edited. Only the Status can change (for reversals).', 1;
END;
GO

/* ============================================================
   core.usp_SetWalletStatus
   ============================================================ */
CREATE OR ALTER PROCEDURE core.usp_SetWalletStatus
    @WalletID   INT,
    @NewStatus  VARCHAR(10),
    @Reason     VARCHAR(200)
AS
BEGIN
    SET NOCOUNT ON;

    IF @NewStatus NOT IN ('ACTIVE', 'FROZEN', 'CLOSED')
        THROW 50010, 'Status must be ACTIVE, FROZEN or CLOSED.', 1;

    IF NOT EXISTS (SELECT 1 FROM core.Wallet WHERE WalletID = @WalletID)
        THROW 50011, 'Wallet not found.', 1;

    /* Pass the reason to the trigger without adding a column to the Wallet table */
    EXEC sys.sp_set_session_context @key = N'StatusReason', @value = @Reason;

    UPDATE core.Wallet
    SET    Status = @NewStatus
    WHERE  WalletID = @WalletID
      AND  Status <> @NewStatus;

    EXEC sys.sp_set_session_context @key = N'StatusReason', @value = NULL;
END;
GO

/* ============================================================
   core.usp_PostTransfer
   ============================================================ */
CREATE OR ALTER PROCEDURE core.usp_PostTransfer
    @FromWalletID  INT,
    @ToWalletID    INT,
    @Amount        DECIMAL(12,2),
    @DeviceID      INT           = NULL,
    @Channel       VARCHAR(5)    = 'APP',
    @TxnDateTime   DATETIME2(0)  = NULL,
    @NewTxnID      BIGINT        = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Now          DATETIME2(0) = ISNULL(@TxnDateTime, SYSDATETIME());
    DECLARE @DayStart     DATETIME2(0) = CAST(CAST(@Now AS DATE) AS DATETIME2(0));
    DECLARE @FromStatus   VARCHAR(10),
            @FromBalance  DECIMAL(14,2),
            @DailyLimit   DECIMAL(12,2),
            @ToStatus     VARCHAR(10),
            @Fee          DECIMAL(10,2),
            @SentToday    DECIMAL(14,2);

    BEGIN TRY
        IF @Amount IS NULL OR @Amount <= 0
            THROW 50001, 'Amount must be greater than zero.', 1;
        IF @FromWalletID = @ToWalletID
            THROW 50002, 'You cannot send money to your own wallet.', 1;
        IF @Channel NOT IN ('USSD', 'APP')
            THROW 50009, 'Transfers can only be made by USSD or APP.', 1;

        BEGIN TRANSACTION;

            /* Lock both wallets so nobody else can spend this money until we finish */
            SELECT @FromStatus = Status, @FromBalance = Balance, @DailyLimit = DailyLimit
            FROM core.Wallet WITH (UPDLOCK, HOLDLOCK)
            WHERE WalletID = @FromWalletID;

            SELECT @ToStatus = Status
            FROM core.Wallet WITH (UPDLOCK, HOLDLOCK)
            WHERE WalletID = @ToWalletID;

            IF @FromStatus IS NULL
                THROW 50003, 'Sender wallet does not exist.', 1;
            IF @ToStatus IS NULL
                THROW 50004, 'Receiver wallet does not exist.', 1;
            IF @FromStatus <> 'ACTIVE'
                THROW 50005, 'Sender wallet is not active (it may be frozen).', 1;
            IF @ToStatus <> 'ACTIVE'
                THROW 50006, 'Receiver wallet is not active.', 1;

            SELECT @Fee = CAST(ROUND(@Amount * FeeRatePct / 100.0, 2) AS DECIMAL(10,2))
            FROM ref.TxnType
            WHERE TxnTypeCode = 'P2P';

            IF @FromBalance < @Amount + @Fee
                THROW 50007, 'Not enough money in the sender wallet to cover the amount and the fee.', 1;

            SELECT @SentToday = ISNULL(SUM(Amount), 0)
            FROM core.Txn
            WHERE FromWalletID = @FromWalletID
              AND Status = 'SUCCESS'
              AND TxnDateTime >= @DayStart
              AND TxnDateTime <  DATEADD(DAY, 1, @DayStart);

            IF @SentToday + @Amount > @DailyLimit
                THROW 50008, 'This transfer would go over the wallet''s daily limit.', 1;

            UPDATE core.Wallet SET Balance = Balance - (@Amount + @Fee) WHERE WalletID = @FromWalletID;
            UPDATE core.Wallet SET Balance = Balance + @Amount          WHERE WalletID = @ToWalletID;

            INSERT INTO core.Txn (TxnTypeCode, FromWalletID, ToWalletID, AgentID, DeviceID, Channel, Amount, Fee, TxnDateTime, Status)
            VALUES ('P2P', @FromWalletID, @ToWalletID, NULL, @DeviceID, @Channel, @Amount, @Fee, @Now, 'SUCCESS');

            SET @NewTxnID = SCOPE_IDENTITY();

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        INSERT INTO audit.ErrorLog (ProcName, ErrorNumber, ErrorMessage, Details)
        VALUES (CONCAT(OBJECT_SCHEMA_NAME(@@PROCID), '.', OBJECT_NAME(@@PROCID)),
                ERROR_NUMBER(),
                ERROR_MESSAGE(),
                CONCAT('From=', @FromWalletID, ' To=', @ToWalletID, ' Amount=', @Amount));

        THROW;
    END CATCH;
END;
GO

/* ============================================================
   core.usp_ReverseTxn
   ============================================================ */
CREATE OR ALTER PROCEDURE core.usp_ReverseTxn
    @TxnID   BIGINT,
    @Reason  VARCHAR(200)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Type CHAR(3), @From INT, @To INT, @Amount DECIMAL(12,2), @Fee DECIMAL(10,2),
            @Status VARCHAR(8), @ToBalance DECIMAL(14,2);

    BEGIN TRY
        BEGIN TRANSACTION;

            SELECT @Type = TxnTypeCode, @From = FromWalletID, @To = ToWalletID,
                   @Amount = Amount, @Fee = Fee, @Status = Status
            FROM core.Txn WITH (UPDLOCK, HOLDLOCK)
            WHERE TxnID = @TxnID;

            IF @Type IS NULL
                THROW 50020, 'Transaction not found.', 1;
            IF @Type <> 'P2P'
                THROW 50021, 'Only P2P transfers can be reversed.', 1;
            IF @Status <> 'SUCCESS'
                THROW 50022, 'Only successful transfers can be reversed.', 1;

            SELECT @ToBalance = Balance FROM core.Wallet WITH (UPDLOCK, HOLDLOCK) WHERE WalletID = @To;

            IF @ToBalance < @Amount
                THROW 50023, 'The receiver has already moved the money. Use fraud.usp_TraceMoney to follow it.', 1;

            UPDATE core.Wallet SET Balance = Balance - @Amount        WHERE WalletID = @To;
            UPDATE core.Wallet SET Balance = Balance + @Amount + @Fee WHERE WalletID = @From;   -- fee is refunded too
            UPDATE core.Txn    SET Status  = 'REVERSED'               WHERE TxnID    = @TxnID;

            INSERT INTO audit.TxnReversalLog (TxnID, Reason) VALUES (@TxnID, @Reason);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        INSERT INTO audit.ErrorLog (ProcName, ErrorNumber, ErrorMessage, Details)
        VALUES (CONCAT(OBJECT_SCHEMA_NAME(@@PROCID), '.', OBJECT_NAME(@@PROCID)),
                ERROR_NUMBER(), ERROR_MESSAGE(), CONCAT('TxnID=', @TxnID));

        THROW;
    END CATCH;
END;
GO

PRINT 'Business procedures and triggers created.';
GO
