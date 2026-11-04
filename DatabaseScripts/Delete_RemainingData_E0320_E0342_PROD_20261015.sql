/*
    Delete_RemainingData_E0320_E0342_PROD_20261015.sql   -- PROD (192.168.151.28\hrms)

    Explicit request (15-Oct-2026): delete ALL remaining data for E0320 .. E0342. The employee
    rows were already deleted (Delete_Employees_E0320_E0342_PROD_20261015.sql). What was kept
    then and is removed now:
        tblEmployeeMultiPunches (UserID)                        raw device punches
        tbl_fn_GetMonthlyPunchesRange_productionnewnick_test    attendance cache (rebuilt from
                                                                the punches, so punches go first)
        LoginHistories (Username)                               login log
    Guard: none of these codes may exist in tblEmployee any more.
    Backups first (new bak_* tables); counts checked; any mismatch rolls back. No FKs point at these tables.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Codes TABLE (Ecode varchar(20) PRIMARY KEY);
INSERT INTO @Codes VALUES ('E0320'),('E0321'),('E0322'),('E0323'),('E0324'),('E0325'),('E0326'),('E0327'),('E0328'),('E0329'),('E0330'),
                          ('E0331'),('E0332'),('E0333'),('E0334'),('E0335'),('E0336'),('E0337'),('E0338'),('E0339'),('E0340'),('E0341'),('E0342');

IF EXISTS (SELECT 1 FROM dbo.tblEmployee WHERE Ecode IN (SELECT Ecode FROM @Codes))
BEGIN RAISERROR('An employee with one of these codes exists again -- nothing done.', 16, 1); RETURN; END

BEGIN TRANSACTION;

SELECT p.* INTO dbo.bak_tblEmployeeMultiPunches_E0320_E0342_20261015 FROM dbo.tblEmployeeMultiPunches p WHERE p.UserID IN (SELECT Ecode FROM @Codes);
SELECT h.* INTO dbo.bak_LoginHistories_E0320_E0342_20261015 FROM dbo.LoginHistories h WHERE h.Username IN (SELECT Ecode FROM @Codes);
SELECT c.* INTO dbo.bak_MonthlyPunchesCache2_E0320_E0342_20261015 FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test c WHERE c.ECode IN (SELECT Ecode FROM @Codes);

DECLARE @bP int = (SELECT COUNT(*) FROM dbo.bak_tblEmployeeMultiPunches_E0320_E0342_20261015);
DECLARE @bL int = (SELECT COUNT(*) FROM dbo.bak_LoginHistories_E0320_E0342_20261015);
DECLARE @bC int = (SELECT COUNT(*) FROM dbo.bak_MonthlyPunchesCache2_E0320_E0342_20261015);
PRINT CONCAT('backed up: device punches ', @bP, ', login history ', @bL, ', attendance cache ', @bC);

DELETE FROM dbo.tblEmployeeMultiPunches WHERE UserID IN (SELECT Ecode FROM @Codes);                                  DECLARE @dP int = @@ROWCOUNT;
DELETE FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test WHERE ECode IN (SELECT Ecode FROM @Codes);       DECLARE @dC int = @@ROWCOUNT;
DELETE FROM dbo.LoginHistories WHERE Username IN (SELECT Ecode FROM @Codes);                                          DECLARE @dL int = @@ROWCOUNT;
PRINT CONCAT('deleted: device punches ', @dP, ', attendance cache ', @dC, ', login history ', @dL);

IF @dP <> @bP OR @dC <> @bC OR @dL <> @bL
BEGIN RAISERROR('Deleted row counts differ from the backup -- rolled back.', 16, 1); ROLLBACK; RETURN; END

COMMIT TRANSACTION;

SELECT 'device punches left' AS chk, COUNT(*) AS n FROM dbo.tblEmployeeMultiPunches WHERE UserID IN (SELECT Ecode FROM @Codes)
UNION ALL SELECT 'attendance cache left', COUNT(*) FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test WHERE ECode IN (SELECT Ecode FROM @Codes)
UNION ALL SELECT 'login history left', COUNT(*) FROM dbo.LoginHistories WHERE Username IN (SELECT Ecode FROM @Codes);
