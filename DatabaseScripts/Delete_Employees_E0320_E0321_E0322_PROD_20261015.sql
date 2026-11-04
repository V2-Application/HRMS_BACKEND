/*
    Delete_Employees_E0320_E0321_E0322_PROD_20261015.sql   -- PROD (192.168.151.28\hrms)

    Explicit one-off request (15-Oct-2026): delete employees E0320, E0321, E0322
    ("APAN DEBNATH", company 6, created by the bulk "Create New" upload on 14/15-Oct).

        EmployeeId 170923  E0320  no store, created 14-Oct 09:06 by 3476 (V27948)
        EmployeeId 170952  E0321  VWW01,    created 15-Oct 04:42 by 3476 (V27948)
        EmployeeId 170957  E0322  VWW01,    created 15-Oct 04:57 by 117665 (V41797)

    What references them (full scan of id / ecode / login columns on 15-Oct):
        tblEmployeeRole                                         3 rows  (FK -> must go first)
        tbl_fn_GetMonthlyPunchesRange_productionnewnick_test   33 rows  (pre-computed attendance cache)
        tblEmployeeMultiPunches (UserID)                       10 rows  -- RAW DEVICE PUNCHES, 12-15 Oct.
            NOT deleted: these codes are enrolled on the biometric device and the punches are
            real attendance. If the employees are re-created with the same E-codes, the punches
            link up again.

    BEFORE DELETING, every row is copied to new backup tables (bak_..._20261015), so it can be
    restored. tblEmployee is system-versioned: the deleted rows also stay in tblEmployee_History.

    The script checks the expected row counts and rolls everything back if they differ.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Ids TABLE (EmployeeId bigint PRIMARY KEY, Ecode varchar(20));
INSERT INTO @Ids VALUES (170923, 'E0320'), (170952, 'E0321'), (170957, 'E0322');

-- the three rows must still be exactly these employees
IF (SELECT COUNT(*) FROM dbo.tblEmployee e JOIN @Ids i ON i.EmployeeId = e.EmployeeId AND i.Ecode = e.Ecode
    WHERE e.[FULL NAME] = 'APAN DEBNATH' AND e.CompanyId = 6) <> 3
BEGIN RAISERROR('The 3 employees do not match the expected rows -- nothing done.', 16, 1); RETURN; END

BEGIN TRANSACTION;

-- 1) backups (new tables only)
IF OBJECT_ID('dbo.bak_tblEmployee_E0320_E0322_20261015') IS NULL
    SELECT e.* INTO dbo.bak_tblEmployee_E0320_E0322_20261015 FROM dbo.tblEmployee e WHERE e.EmployeeId IN (SELECT EmployeeId FROM @Ids);
IF OBJECT_ID('dbo.bak_tblEmployeeRole_E0320_E0322_20261015') IS NULL
    SELECT r.* INTO dbo.bak_tblEmployeeRole_E0320_E0322_20261015 FROM dbo.tblEmployeeRole r WHERE r.EmployeeId IN (SELECT EmployeeId FROM @Ids);
IF OBJECT_ID('dbo.bak_MonthlyPunchesCache_E0320_E0322_20261015') IS NULL
    SELECT p.* INTO dbo.bak_MonthlyPunchesCache_E0320_E0322_20261015 FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test p WHERE p.EmployeeId IN (SELECT EmployeeId FROM @Ids);

DECLARE @bakEmp int  = (SELECT COUNT(*) FROM dbo.bak_tblEmployee_E0320_E0322_20261015);
DECLARE @bakRole int = (SELECT COUNT(*) FROM dbo.bak_tblEmployeeRole_E0320_E0322_20261015);
DECLARE @bakPun int  = (SELECT COUNT(*) FROM dbo.bak_MonthlyPunchesCache_E0320_E0322_20261015);
PRINT CONCAT('backed up: employees ', @bakEmp, ', roles ', @bakRole, ', attendance cache ', @bakPun);
IF @bakEmp <> 3 BEGIN RAISERROR('Backup of tblEmployee is not 3 rows -- rolled back.', 16, 1); ROLLBACK; RETURN; END

-- 2) delete children first, then the employees
DELETE FROM dbo.tblEmployeeRole WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids);
DECLARE @dRole int = @@ROWCOUNT;
DELETE FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids);
DECLARE @dPun int = @@ROWCOUNT;
DELETE FROM dbo.tblEmployee WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids);
DECLARE @dEmp int = @@ROWCOUNT;
PRINT CONCAT('deleted: employees ', @dEmp, ', roles ', @dRole, ', attendance cache ', @dPun);

IF @dEmp <> 3 OR @dRole <> @bakRole OR @dPun <> @bakPun
BEGIN RAISERROR('Deleted row counts differ from the backup -- rolled back.', 16, 1); ROLLBACK; RETURN; END

COMMIT TRANSACTION;
PRINT 'Done. Raw device punches in tblEmployeeMultiPunches were kept.';

-- verify
SELECT 'tblEmployee left' AS chk, COUNT(*) AS n FROM dbo.tblEmployee WHERE Ecode IN ('E0320','E0321','E0322')
UNION ALL SELECT 'tblEmployeeRole left', COUNT(*) FROM dbo.tblEmployeeRole WHERE EmployeeId IN (170923, 170952, 170957)
UNION ALL SELECT 'raw punches kept', COUNT(*) FROM dbo.tblEmployeeMultiPunches WHERE UserID IN ('E0320','E0321','E0322');

/* ---- RESTORE (only if needed) ----
SET IDENTITY_INSERT dbo.tblEmployee ON;   -- column list must exclude the ValidFrom/ValidTo period columns
-- INSERT INTO dbo.tblEmployee (<all columns except ValidFrom, ValidTo>) SELECT <same> FROM dbo.bak_tblEmployee_E0320_E0322_20261015;
SET IDENTITY_INSERT dbo.tblEmployee OFF;
INSERT INTO dbo.tblEmployeeRole (EmployeeId, RoleId, AssignedOn, AssignedBy, LastUpdatedBy, LastUpdatedOn)
SELECT EmployeeId, RoleId, AssignedOn, AssignedBy, LastUpdatedBy, LastUpdatedOn FROM dbo.bak_tblEmployeeRole_E0320_E0322_20261015;
*/
