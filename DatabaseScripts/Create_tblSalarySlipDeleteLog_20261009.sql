/*
    Create_tblSalarySlipDeleteLog_20261009.sql

    Audit log for deletes made from the Salary Slips V2 Upload page
    (delete selected employees of a month, or a whole month).

    The deleted rows themselves are not lost: dbo.tblSalarySlipData is SYSTEM_VERSIONED,
    so every deleted row stays in dbo.tblSalarySlipData_History with ValidTo = delete time.
    Restore a month deleted by mistake (run as one batch):

        DECLARE @Month varchar(10) = 'Sep-26', @DeletedAtUtc datetime2(2) = '<ValidTo from history>';
        INSERT INTO dbo.tblSalarySlipData (SlipMonth, MonthStart, Ecode, ... all data columns ..., UploadBatchId, UploadedBy, UploadedOn)
        SELECT SlipMonth, MonthStart, Ecode, ..., UploadBatchId, UploadedBy, UploadedOn
        FROM dbo.tblSalarySlipData_History
        WHERE SlipMonth = @Month AND ValidTo = @DeletedAtUtc;

    CREATE only, guarded. Applied: DEV only.
*/
SET NOCOUNT ON;

IF OBJECT_ID('dbo.tblSalarySlipDeleteLog') IS NULL
BEGIN
    CREATE TABLE dbo.tblSalarySlipDeleteLog
    (
        DeleteId          bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblSalarySlipDeleteLog PRIMARY KEY,
        SlipMonth         varchar(10)    NOT NULL,
        Scope             varchar(10)    NOT NULL,   -- 'MONTH' or 'ROWS'
        Ecodes            nvarchar(max)  NULL,       -- comma list for 'ROWS'
        RowsDeleted       int            NOT NULL,
        DeletedByEmpId    bigint         NULL,
        DeletedBy         varchar(100)   NULL,       -- ecode
        IpAddress         varchar(64)    NULL,
        DeletedOn         datetime       NOT NULL CONSTRAINT DF_tblSalarySlipDeleteLog_DeletedOn DEFAULT (GETDATE()),
        DeletedOnUtc      datetime2(2)   NOT NULL CONSTRAINT DF_tblSalarySlipDeleteLog_DeletedOnUtc DEFAULT (SYSUTCDATETIME())
    );
    CREATE INDEX IX_tblSalarySlipDeleteLog_Month ON dbo.tblSalarySlipDeleteLog (SlipMonth, DeletedOn DESC);
    PRINT 'Created dbo.tblSalarySlipDeleteLog.';
END
ELSE PRINT 'dbo.tblSalarySlipDeleteLog already exists -- skipped.';
