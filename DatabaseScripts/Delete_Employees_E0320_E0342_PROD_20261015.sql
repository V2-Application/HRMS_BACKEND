/*
    Delete_Employees_E0320_E0342_PROD_20261015.sql   -- PROD (192.168.151.28\hrms)

    Explicit request (15-Oct-2026): delete employees E0320 .. E0342 (23 codes).
    All 23 were created on 15-Oct-2026 by 3476 (V27948) through repeated bulk "Create New"
    uploads for company 6 / VWW01 (05:17, 05:45, 06:13). E0320-E0339 were already inactive.
    (An earlier E0320/E0321/E0322 set was deleted by Delete_Employees_E0320_E0321_E0322_PROD_20261015.sql;
     these are the rows the later uploads created under the same codes.)

    Referencing rows found (full scan of id / ecode / login columns):
        tblEmployeeRole                                         23  -> backed up + deleted (FK)
        tblEmployeeInActiveFiles (EmpId)                        20  -> backed up + deleted
        tbl_fn_GetMonthlyPunchesRange_productionnewnick_test    92  -> backed up + deleted (attendance cache)
        tblEmployeeMultiPunches (UserID)                        75  -> KEPT (raw device punches)
        LoginHistories (Username)                                1  -> KEPT (audit log)

    Backups: new tables bak_*_E0320_E0342_20261015. tblEmployee is system-versioned, so the
    deleted rows also stay in tblEmployee_History. Counts are checked; any mismatch rolls back.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Ids TABLE (EmployeeId bigint PRIMARY KEY);
INSERT INTO @Ids (EmployeeId)
SELECT EmployeeId FROM dbo.tblEmployee
WHERE Ecode IN ('E0320','E0321','E0322','E0323','E0324','E0325','E0326','E0327','E0328','E0329','E0330',
                'E0331','E0332','E0333','E0334','E0335','E0336','E0337','E0338','E0339','E0340','E0341','E0342')
  AND CompanyId = 6 AND CreatedBy = '3476' AND CAST(CreatedOn AS date) = '2026-10-15';

IF (SELECT COUNT(*) FROM @Ids) <> 23
   OR EXISTS (SELECT 1 FROM dbo.tblEmployee WHERE Ecode BETWEEN 'E0320' AND 'E0342' AND LEN(Ecode) = 5 AND EmployeeId NOT IN (SELECT EmployeeId FROM @Ids))
BEGIN RAISERROR('E0320..E0342 are not exactly the 23 rows uploaded on 15-Oct by V27948 -- nothing done.', 16, 1); RETURN; END

BEGIN TRANSACTION;

-- 1) backups (new tables only)
SELECT e.* INTO dbo.bak_tblEmployee_E0320_E0342_20261015 FROM dbo.tblEmployee e WHERE e.EmployeeId IN (SELECT EmployeeId FROM @Ids);
SELECT r.* INTO dbo.bak_tblEmployeeRole_E0320_E0342_20261015 FROM dbo.tblEmployeeRole r WHERE r.EmployeeId IN (SELECT EmployeeId FROM @Ids);
SELECT f.* INTO dbo.bak_tblEmployeeInActiveFiles_E0320_E0342_20261015 FROM dbo.tblEmployeeInActiveFiles f WHERE f.EmpId IN (SELECT EmployeeId FROM @Ids);
SELECT p.* INTO dbo.bak_MonthlyPunchesCache_E0320_E0342_20261015 FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test p WHERE p.EmployeeId IN (SELECT EmployeeId FROM @Ids);

DECLARE @bEmp int = (SELECT COUNT(*) FROM dbo.bak_tblEmployee_E0320_E0342_20261015);
DECLARE @bRole int = (SELECT COUNT(*) FROM dbo.bak_tblEmployeeRole_E0320_E0342_20261015);
DECLARE @bFile int = (SELECT COUNT(*) FROM dbo.bak_tblEmployeeInActiveFiles_E0320_E0342_20261015);
DECLARE @bPun int = (SELECT COUNT(*) FROM dbo.bak_MonthlyPunchesCache_E0320_E0342_20261015);
PRINT CONCAT('backed up: employees ', @bEmp, ', roles ', @bRole, ', inactive files ', @bFile, ', attendance cache ', @bPun);
IF @bEmp <> 23 BEGIN RAISERROR('Backup of tblEmployee is not 23 rows -- rolled back.', 16, 1); ROLLBACK; RETURN; END

-- 2) children first, then the employees
DELETE FROM dbo.tblEmployeeRole WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids);                                   DECLARE @dRole int = @@ROWCOUNT;
DELETE FROM dbo.tblEmployeeInActiveFiles WHERE EmpId IN (SELECT EmployeeId FROM @Ids);                               DECLARE @dFile int = @@ROWCOUNT;
DELETE FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids); DECLARE @dPun int = @@ROWCOUNT;
DELETE FROM dbo.tblEmployee WHERE EmployeeId IN (SELECT EmployeeId FROM @Ids);                                       DECLARE @dEmp int = @@ROWCOUNT;
PRINT CONCAT('deleted: employees ', @dEmp, ', roles ', @dRole, ', inactive files ', @dFile, ', attendance cache ', @dPun);

IF @dEmp <> 23 OR @dRole <> @bRole OR @dFile <> @bFile OR @dPun <> @bPun
BEGIN RAISERROR('Deleted row counts differ from the backup -- rolled back.', 16, 1); ROLLBACK; RETURN; END

COMMIT TRANSACTION;
PRINT 'Done. Raw device punches and login history were kept.';

SELECT 'tblEmployee E0320-E0342 left' AS chk, COUNT(*) AS n FROM dbo.tblEmployee WHERE Ecode BETWEEN 'E0320' AND 'E0342' AND LEN(Ecode) = 5
UNION ALL SELECT 'raw punches kept', COUNT(*) FROM dbo.tblEmployeeMultiPunches WHERE UserID BETWEEN 'E0320' AND 'E0342' AND LEN(UserID) = 5;
