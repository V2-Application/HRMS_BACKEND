/*
    Create_tblSalarySlipData_20261007.sql

    New salary-slip store for the "Salary Slips V2" page (/salary-slips-v2).
    The existing Salary Slips page, sp_GetEmployeeSalarySlipDetailsnew and
    EmpAttendanceViewSnapshot are NOT touched -- the new page reads only from here.

    OBJECTS
        dbo.tblSalarySlipData         one row per employee per month, filled by the
                                      month-wise Excel uploader. SYSTEM_VERSIONED, so a
                                      re-upload that changes a figure keeps the old row
                                      in dbo.tblSalarySlipData_History.
        dbo.tblSalarySlipUploadLog    one row per upload (who, when, file, counts).

    MONTH KEY
        SlipMonth is 'Mon-yy' (e.g. 'Sep-26') -- the same string the existing page sends.
        MonthStart is the 1st of that month, for sorting.

    SAFETY
        CREATE only, each guarded by IF OBJECT_ID(...) IS NULL. Safe to re-run.
        No existing object is altered. No DELETE / TRUNCATE.

    Applied: DEV (192.168.151.27\KARMA) only.
*/

SET NOCOUNT ON;
SET XACT_ABORT ON;

IF OBJECT_ID('dbo.tblSalarySlipData') IS NULL
BEGIN
    CREATE TABLE dbo.tblSalarySlipData
    (
        SalarySlipDataId       bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblSalarySlipData PRIMARY KEY,
        SlipMonth              varchar(10)    NOT NULL,   -- 'Sep-26'
        MonthStart             date           NOT NULL,   -- 2026-09-01
        Ecode                  varchar(20)    NOT NULL,

        -- employee details as printed on the slip
        EmployeeName           nvarchar(200)  NULL,
        Designation            nvarchar(200)  NULL,
        Department             nvarchar(200)  NULL,
        LocationName           nvarchar(200)  NULL,
        DateofJoining          date           NULL,
        BankName               nvarchar(200)  NULL,
        BankAccountNo          varchar(50)    NULL,
        IfscCode               varchar(20)    NULL,
        PAN_NO                 varchar(20)    NULL,
        UniversalAccountNumber varchar(30)    NULL,
        EsicNo                 varchar(30)    NULL,
        PF_Number              varchar(50)    NULL,
        Payble_Days            decimal(18,2)  NULL,

        -- earnings: CTC reference (Bud) and actual
        BasicSalaryBud         decimal(18,2)  NULL,
        BasicSalary            decimal(18,2)  NULL,
        CCABud                 decimal(18,2)  NULL,
        CCA                    decimal(18,2)  NULL,
        DABud                  decimal(18,2)  NULL,
        DA                     decimal(18,2)  NULL,
        HRABud                 decimal(18,2)  NULL,
        HRA                    decimal(18,2)  NULL,
        SpecialAllowanceBud    decimal(18,2)  NULL,
        SpecialAllowance       decimal(18,2)  NULL,
        Incentive              decimal(18,2)  NULL,
        ExtraAllowance         decimal(18,2)  NULL,
        GrossEarningsCTCRef    decimal(18,2)  NULL,
        GrossEarningsAmount    decimal(18,2)  NULL,

        -- deductions
        EPF                    decimal(18,2)  NULL,
        ESIC                   decimal(18,2)  NULL,
        TDS                    decimal(18,2)  NULL,
        PTax                   decimal(18,2)  NULL,
        Loan                   decimal(18,2)  NULL,
        CashShort              decimal(18,2)  NULL,
        DieselDeduction        decimal(18,2)  NULL,
        Penality               decimal(18,2)  NULL,
        Lwf                    decimal(18,2)  NULL,
        GrossDeduction         decimal(18,2)  NULL,
        GrossNetPay            decimal(18,2)  NULL,

        -- reimbursements
        Fuel_and_Maintenance   decimal(18,2)  NULL,
        Books_and_Periodicals  decimal(18,2)  NULL,
        Professional_Attire    decimal(18,2)  NULL,
        Driver_Wages           decimal(18,2)  NULL,
        Mobile_Bill            decimal(18,2)  NULL,
        Meal_Voucher           decimal(18,2)  NULL,
        FinalGrossEarnings_Netpay decimal(18,2) NULL,     -- Net Pay

        -- PF / ESIC contributions
        EC_PF                  decimal(18,2)  NULL,
        E_VPF                  decimal(18,2)  NULL,
        EC_EPS                 decimal(18,2)  NULL,
        ERC_PF                 decimal(18,2)  NULL,

        -- leave record
        CompoOffUsed           decimal(18,2)  NULL,
        CompoOffBalance        decimal(18,2)  NULL,
        EarnedLeaveUsed        decimal(18,2)  NULL,
        EarnedLeaveBalance     decimal(18,2)  NULL,
        CasualLeaveUsed        decimal(18,2)  NULL,
        CasualLeaveBalance     decimal(18,2)  NULL,

        -- audit
        UploadBatchId          uniqueidentifier NOT NULL,
        UploadedBy             varchar(100)   NULL,
        UploadedOn             datetime       NOT NULL CONSTRAINT DF_tblSalarySlipData_UploadedOn DEFAULT (GETDATE()),

        ValidFrom              datetime2(2) GENERATED ALWAYS AS ROW START HIDDEN NOT NULL
                                 CONSTRAINT DF_tblSalarySlipData_ValidFrom DEFAULT (SYSUTCDATETIME()),
        ValidTo                datetime2(2) GENERATED ALWAYS AS ROW END HIDDEN NOT NULL
                                 CONSTRAINT DF_tblSalarySlipData_ValidTo DEFAULT (CONVERT(datetime2(2), '9999-12-31 23:59:59.99')),
        PERIOD FOR SYSTEM_TIME (ValidFrom, ValidTo),

        CONSTRAINT UQ_tblSalarySlipData_Month_Ecode UNIQUE (SlipMonth, Ecode)
    )
    WITH (SYSTEM_VERSIONING = ON (HISTORY_TABLE = dbo.tblSalarySlipData_History));

    CREATE INDEX IX_tblSalarySlipData_Ecode ON dbo.tblSalarySlipData (Ecode, MonthStart);

    PRINT 'Created dbo.tblSalarySlipData (+ history).';
END
ELSE PRINT 'dbo.tblSalarySlipData already exists -- skipped.';

IF OBJECT_ID('dbo.tblSalarySlipUploadLog') IS NULL
BEGIN
    CREATE TABLE dbo.tblSalarySlipUploadLog
    (
        UploadBatchId     uniqueidentifier NOT NULL CONSTRAINT PK_tblSalarySlipUploadLog PRIMARY KEY,
        SlipMonth         varchar(10)    NOT NULL,
        FileName          nvarchar(260)  NULL,
        RowsInFile        int            NOT NULL,
        Inserted          int            NOT NULL,
        Updated           int            NOT NULL,
        Unchanged         int            NOT NULL,
        UploadedByEmpId   bigint         NULL,
        UploadedBy        varchar(100)   NULL,    -- ecode
        IpAddress         varchar(64)    NULL,
        UploadedOn        datetime       NOT NULL CONSTRAINT DF_tblSalarySlipUploadLog_UploadedOn DEFAULT (GETDATE())
    );

    CREATE INDEX IX_tblSalarySlipUploadLog_Month ON dbo.tblSalarySlipUploadLog (SlipMonth, UploadedOn DESC);

    PRINT 'Created dbo.tblSalarySlipUploadLog.';
END
ELSE PRINT 'dbo.tblSalarySlipUploadLog already exists -- skipped.';
GO

/* ---------------------------------------------------------------------------
   Menu: Payroll > "Salary Slips V2"  ->  /salary-slips-v2
   Granted to IT Superadmin ONLY for now (decided 09-Oct-2026). Give it to more
   roles later from the RBAC Panel -- that is recorded in the RBAC history.
   (On dev the first version of this script also granted Employee; that grant
   was unticked on 09-Oct-2026.) Ids resolved by name; INSERTs only, IF NOT EXISTS.
--------------------------------------------------------------------------- */
DECLARE @SubName nvarchar(100) = N'Salary Slips V2';     -- must equal the _nav.js item name
DECLARE @Route   nvarchar(200) = N'/salary-slips-v2';    -- must equal the routes.js path
DECLARE @Tag     nvarchar(100) = N'Create_tblSalarySlipData_20261007';

DECLARE @ModuleId int = (SELECT TOP 1 Id FROM dbo.ModuleMaster
                         WHERE ModuleName = N'Payroll' AND ISNULL(IsDeleted, 0) = 0 ORDER BY Id);
DECLARE @OldSubId int = (SELECT TOP 1 Id FROM dbo.SubModuleMaster
                         WHERE ModuleId = @ModuleId AND SubModuleName = N'Salary Slips'
                           AND ISNULL(IsDeleted, 0) = 0 ORDER BY Id);

IF @ModuleId IS NULL BEGIN RAISERROR('Payroll module not found.', 16, 1); RETURN; END

BEGIN TRANSACTION;

DECLARE @SubId int = (SELECT TOP 1 Id FROM dbo.SubModuleMaster
                      WHERE ModuleId = @ModuleId AND SubModuleName = @SubName AND ISNULL(IsDeleted, 0) = 0);
IF @SubId IS NULL
BEGIN
    INSERT INTO dbo.SubModuleMaster (ModuleId, SubModuleName, IsActive, IsDeleted, CreatedBy, CreatedOn)
    VALUES (@ModuleId, @SubName, 1, 0, @Tag, GETDATE());
    SET @SubId = SCOPE_IDENTITY();
    PRINT 'Added SubModuleMaster ' + CAST(@SubId AS varchar(20)) + '.';
END

IF NOT EXISTS (SELECT 1 FROM dbo.tblPageRouteMap WHERE RoutePath = @Route)
BEGIN
    INSERT INTO dbo.tblPageRouteMap (RoutePath, SubModuleId, IsActive, Notes, CreatedOn)
    VALUES (@Route, @SubId, 1, @SubName, SYSDATETIME());
    PRINT 'Added tblPageRouteMap ' + @Route + '.';
END

-- IT Superadmin only, under that role's own Payroll module node
DECLARE @RoleId int = (SELECT TOP 1 RoleId FROM dbo.tblRole WHERE RoleName = N'IT Superadmin');
DECLARE @ParentNodeId int = (SELECT TOP 1 Id FROM dbo.RBACNode
                             WHERE RoleId = @RoleId AND NodeType = 'Module' AND RefId = @ModuleId);
IF @ParentNodeId IS NULL
    PRINT 'IT Superadmin has no Payroll module node -- tick the page from the RBAC Panel instead.';
ELSE IF NOT EXISTS (SELECT 1 FROM dbo.RBACNode WHERE RoleId = @RoleId AND NodeType = 'SubModule' AND RefId = @SubId)
BEGIN
    INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
    VALUES (@RoleId, 'SubModule', @SubId, @ParentNodeId, 1, @Tag, GETDATE());
    PRINT 'Granted to IT Superadmin.';
END

COMMIT TRANSACTION;

SELECT sm.Id AS SubModuleId, sm.SubModuleName, pr.RoutePath, pr.IsActive AS RouteActive,
       r.RoleName, n.Id AS NodeId, n.ParentNodeId, n.IsChecked
FROM dbo.SubModuleMaster sm
LEFT JOIN dbo.tblPageRouteMap pr ON pr.SubModuleId = sm.Id
LEFT JOIN dbo.RBACNode n         ON n.RefId = sm.Id AND n.NodeType = 'SubModule'
LEFT JOIN dbo.tblRole r          ON r.RoleId = n.RoleId
WHERE sm.SubModuleName = @SubName AND sm.ModuleId = @ModuleId;
