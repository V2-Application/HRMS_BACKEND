/*
    Clear_DateOfLeft_RTNR63_PROD_20261019.sql   -- PROD (192.168.151.28\hrms)

    User request (19-Oct-2026): remove the date of leaving for RTNR63 (NIKHIL VIG, EmployeeId 52418,
    company 4, RH01). He is active and punching (last punch 19-Oct-2026) but had DateOfLeft 01-02-2026.

    Only tblEmployee.DateOfLeft is set to NULL. Not changed: DOL_Reason (2 = Career Growth),
    the FNF_Header record (1) and tblEmployeeSepration records (3).
    The old value stays in tblEmployee_History (system-versioned) and is printed below.
    Guarded: runs only if the row still has DOL 2026-02-01. One row or nothing.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

SELECT 'before' AS state, EmployeeId, Ecode, [FULL NAME], IsActive, DateOfLeft, DOL_Reason
FROM dbo.tblEmployee WHERE EmployeeId = 52418;

BEGIN TRANSACTION;
UPDATE dbo.tblEmployee
SET DateOfLeft = NULL, UpdatedOn = GETDATE(), UpdatedBy = '117665', UpdatedIp = 'clear-DOL-RTNR63-20261019'
WHERE EmployeeId = 52418 AND Ecode = 'RTNR63' AND DateOfLeft = '2026-02-01';
DECLARE @n int = @@ROWCOUNT;
IF @n <> 1 BEGIN ROLLBACK; RAISERROR('Expected exactly 1 row (RTNR63 with DOL 2026-02-01) -- nothing changed.', 16, 1); RETURN; END
COMMIT;
PRINT 'DateOfLeft cleared for RTNR63.';

SELECT 'after' AS state, EmployeeId, Ecode, [FULL NAME], IsActive, DateOfLeft, DOL_Reason
FROM dbo.tblEmployee WHERE EmployeeId = 52418;
