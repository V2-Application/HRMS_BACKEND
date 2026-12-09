/*
    Clear_ReportHead_OfInactiveManagers_20261120.sql   (NOT YET APPLIED -- run only on go-ahead)

    From the 20-Nov-2026 backend build on, inactivating an employee blanks ReportHeadEcode on
    the ACTIVE employees who report to them (EF save hook, HRMSContext.Normalization.cs).
    This one-time script does the same for managers that were inactivated BEFORE that build:
    on prod at 20-Nov-2026 ~12:00, 676 active employees reported to an inactive manager.

    - Only ACTIVE, not-deleted employees whose ReportHeadEcode points at an INACTIVE employee.
    - Old values are copied first into a NEW table dbo.tblEmployee_ReportHeadClear_20261120
      so the change can be undone. No DELETE / TRUNCATE, no procedure touched.

    ROLLBACK
        UPDATE e SET e.ReportHeadEcode = b.OldReportHeadEcode
        FROM dbo.tblEmployee e
        JOIN dbo.tblEmployee_ReportHeadClear_20261120 b ON b.EmployeeId = e.EmployeeId
        WHERE e.ReportHeadEcode IS NULL;
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Apply BIT = 0;   -- 0 = preview only, 1 = apply

IF OBJECT_ID('dbo.tblEmployee_ReportHeadClear_20261120') IS NOT NULL AND @Apply = 1
BEGIN
    RAISERROR('Backup table already exists -- script was already applied. Nothing changed.', 16, 1);
    RETURN;
END

SELECT e.EmployeeId, e.Ecode, e.ReportHeadEcode AS OldReportHeadEcode, m.DateOfLeft AS ManagerDateOfLeft
INTO #todo
FROM dbo.tblEmployee e
JOIN dbo.tblEmployee m ON m.Ecode = LTRIM(RTRIM(e.ReportHeadEcode))
WHERE e.IsActive = 1 AND ISNULL(e.IsDeleted, 0) = 0
  AND ISNULL(m.IsActive, 0) = 0
  AND NOT EXISTS (SELECT 1 FROM dbo.tblEmployee a WHERE a.Ecode = m.Ecode AND a.IsActive = 1);

SELECT COUNT(*) AS EmployeesToClear, COUNT(DISTINCT OldReportHeadEcode) AS InactiveManagers FROM #todo;
SELECT TOP 20 * FROM #todo ORDER BY ManagerDateOfLeft DESC;

IF @Apply = 0
BEGIN
    PRINT 'Preview only. Set @Apply = 1 to apply.';
    RETURN;
END

BEGIN TRANSACTION;
SELECT EmployeeId, Ecode, OldReportHeadEcode, ManagerDateOfLeft, GETDATE() AS ClearedOn
INTO dbo.tblEmployee_ReportHeadClear_20261120
FROM #todo;

UPDATE e
SET e.ReportHeadEcode = NULL,
    e.UpdatedOn = GETDATE()
FROM dbo.tblEmployee e
JOIN #todo t ON t.EmployeeId = e.EmployeeId;

PRINT CONCAT('Cleared reporting manager on ', @@ROWCOUNT, ' employees.');
COMMIT;
