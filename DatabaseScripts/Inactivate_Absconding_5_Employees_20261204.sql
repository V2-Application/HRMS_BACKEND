/* =====================================================================
   Inactivate 5 employees as ABSCONDING (user request, 04-Dec-2026)
   Server : 192.168.151.28\hrms   DB: HRMS
   Ecodes : V32843, V32842, V66408, V53427, V66413
   (all 5 were among the 607 reactivated on 03-Dec by Reactivate_607_Employees_20261203.sql)

   Mirrors the app's single "Inactivate -> Absconding" action:
     tblEmployee : IsActive=0, IsDeleted=1, DeletedOn=UTC now, DOL_Reason=NULL (absconding
                   carries no Reason-of-Separation), DateOfLeft = the original DOL from
                   tblEmployee_Reactivate_Bak_20261203 (25/26/26/26/27-Nov-2026)
     tblEmployeeActiveInActiveHistories : ActionPerformed='False', ResignationTypeId=10
                   (Absconding), AbscondingReasonId=5 (No Response), LeavingDate=DOL
   Backup: dbo.tblEmployee_Abscond5_Bak_20261204
   Guard : aborts unless exactly 5 matched rows, all currently active, all with a backup DOL.
   STATUS: APPLIED on prod 04-Dec-2026 05:45 UTC; verified 5 inactive + 5 history rows.
   ===================================================================== */
SET XACT_ABORT ON;
SET NOCOUNT ON;
IF DB_NAME() <> 'HRMS' BEGIN RAISERROR('Wrong database',16,1); RETURN; END

DECLARE @c TABLE (Ecode varchar(20) PRIMARY KEY);
INSERT @c VALUES ('V32843'),('V32842'),('V66408'),('V53427'),('V66413');

DECLARE @n int, @act int, @dol int;
SELECT @n = COUNT(*), @act = SUM(CASE WHEN e.IsActive = 1 THEN 1 ELSE 0 END),
       @dol = SUM(CASE WHEN b.DateOfLeft IS NOT NULL THEN 1 ELSE 0 END)
FROM @c c JOIN dbo.tblEmployee e ON LTRIM(RTRIM(e.Ecode)) = c.Ecode
LEFT JOIN dbo.tblEmployee_Reactivate_Bak_20261203 b ON b.EmployeeId = e.EmployeeId;
IF @n <> 5 OR @act <> 5 OR @dol <> 5
BEGIN RAISERROR('Guard failed: matched %d, active %d, with DOL %d (expected 5)',16,1,@n,@act,@dol); RETURN; END

IF OBJECT_ID('dbo.tblEmployee_Abscond5_Bak_20261204') IS NOT NULL
BEGIN RAISERROR('Backup table already exists - script was run before?',16,1); RETURN; END

SELECT e.* INTO dbo.tblEmployee_Abscond5_Bak_20261204
FROM @c c JOIN dbo.tblEmployee e ON LTRIM(RTRIM(e.Ecode)) = c.Ecode;

DECLARE @now datetime = GETUTCDATE(), @by nvarchar(50) = N'117665', @rem nvarchar(500) = N'ABSCONDING';

BEGIN TRAN;

UPDATE e SET IsActive = 0, IsDeleted = 1, DeletedOn = @now, DateOfLeft = b.DateOfLeft, DOL_Reason = NULL,
       UpdatedBy = @by, LastUpdatedBy = @by, UpdatedOn = @now, ActiveInActiveRemarks = @rem
FROM dbo.tblEmployee e
JOIN @c c ON LTRIM(RTRIM(e.Ecode)) = c.Ecode
JOIN dbo.tblEmployee_Reactivate_Bak_20261203 b ON b.EmployeeId = e.EmployeeId;
IF @@ROWCOUNT <> 5 BEGIN ROLLBACK; RAISERROR('Update count mismatch',16,1); RETURN; END

INSERT dbo.tblEmployeeActiveInActiveHistories
       (EmpId, ActionPerformed, LeavingDate, Remarks, CreatedBy, UpdatedBy, UpdatedOn, CreatedOn,
        ResignationTypeId, AbscondingReasonId, BlackListReasonId)
SELECT CAST(e.EmployeeId AS nvarchar(100)), N'False', e.DateOfLeft, @rem, @by, @by, @now, @now, 10, 5, NULL
FROM dbo.tblEmployee e JOIN @c c ON LTRIM(RTRIM(e.Ecode)) = c.Ecode;

COMMIT;

SELECT e.Ecode, e.IsActive, e.IsDeleted, e.DateOfLeft, e.ActiveInActiveRemarks
FROM dbo.tblEmployee e JOIN @c c ON LTRIM(RTRIM(e.Ecode)) = c.Ecode;
