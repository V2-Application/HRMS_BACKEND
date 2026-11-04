/*
    Delete_Employees_E0343_E0358_PROD_20261015.sql   -- PROD (192.168.151.28\hrms)

    Explicit request (15-Oct-2026): delete employees E0343 .. E0358 (16 codes) and all their data.
    All 16 were created on 15-Oct-2026 06:13 by 3476 (V27948) through the bulk "Create New"
    upload for company 6 / VWW01 (same upload as E0340-E0342, deleted earlier today).

    Referencing rows (full scan of id / ecode / login columns):
        tblEmployeeRole                                         16
        tbl_fn_GetMonthlyPunchesRange_productionnewnick_test    64  (attendance cache)
        no device punches, no login history.
    Backups first (new bak_* tables); counts checked; any mismatch rolls back.
    tblEmployee is system-versioned, so the deleted rows also stay in tblEmployee_History.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Codes TABLE (Ecode varchar(20) PRIMARY KEY);
INSERT INTO @Codes VALUES ('E0343'),('E0344'),('E0345'),('E0346'),('E0347'),('E0348'),('E0349'),('E0350'),
                          ('E0351'),('E0352'),('E0353'),('E0354'),('E0355'),('E0356'),('E0357'),('E0358');

DECLARE @Ids TABLE (EmployeeId bigint PRIMARY KEY);
INSERT INTO @Ids (EmployeeId)
SELECT EmployeeId FROM dbo.tblEmployee
WHERE Ecode IN (SELECT Ecode FROM @Codes) AND CompanyId = 6 AND CreatedBy = '3476' AND CAST(CreatedOn AS date) = '2026-10-15';

IF (SELECT COUNT(*) FROM @Ids) <> 16
   OR (SELECT COUNT(*) FROM dbo.tblEmployee WHERE Ecode IN (SELECT Ecode FROM @Codes)) <> 16
BEGIN RAISERROR('E0343..E0358 are not exactly the 16 rows uploaded on 15-Oct by V27948 -- nothing done.', 16, 1); RETURN; END

BEGIN TRANSACTION;

SELECT e.* INTO dbo.bak_tblEmployee_E0343_E0358_20261015 FROM dbo.tblEmployee e WHERE e.EmployeeId IN (SELECT EmployeeId FROM @Ids);
SELECT r.* INTO dbo.bak_tblEmployeeRole_E0343_E0358_20261015 FROM dbo.tblEmployeeRole r WHERE r.EmployeeId IN (SELECT EmployeeId FROM @Ids);
SELECT p.* INTO dbo.bak_MonthlyPunchesCache_E0343_E0358_20261015 FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test p
WHERE p.EmployeeId IN (SELECT EmployeeId FROM @Ids) OR p.ECode IN (SELECT Ecode FROM @Codes);

DECLARE @bEmp int  = (SELECT COUNT(*) FROM dbo.bak_tblEmployee_E0343_E0358_20261015);
DECLARE @bRole int = (SELECT COUNT(*) FROM dbo.bak_tblEmployeeRole_E0343_E0358_20261015);
DECLARE @bPun int  = (SELECT COUNT(*) FROM dbo.bak_MonthlyPunchesCache_E0343_E0358_20261015);
PRINT CONCAT('backed up: employees ', @bEmp, ', roles ', @bRole, ', attendance cache ', @bPun);
IF @bEmp <> 16 BEGIN RAISERROR('Backup of tblEmployee is not 16 rows -- rolled back.', 16, 1); ROLLBACK; RETURN; END

DELETE FROM dbo.tblEmployeeRole WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids);                       DECLARE @dRole int = @@ROWCOUNT;
DELETE FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test
WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids) OR ECode IN (SELECT Ecode FROM @Codes);              DECLARE @dPun int = @@ROWCOUNT;
DELETE FROM dbo.tblEmployee WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids);                           DECLARE @dEmp int = @@ROWCOUNT;
PRINT CONCAT('deleted: employees ', @dEmp, ', roles ', @dRole, ', attendance cache ', @dPun);

IF @dEmp <> 16 OR @dRole <> @bRole OR @dPun <> @bPun
BEGIN RAISERROR('Deleted row counts differ from the backup -- rolled back.', 16, 1); ROLLBACK; RETURN; END

COMMIT TRANSACTION;

SELECT 'employees left' AS chk, COUNT(*) AS n FROM dbo.tblEmployee WHERE Ecode IN (SELECT Ecode FROM @Codes)
UNION ALL SELECT 'attendance cache left', COUNT(*) FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test WHERE ECode IN (SELECT Ecode FROM @Codes);
