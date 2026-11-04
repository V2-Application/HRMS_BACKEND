/* Reactivate E0042 (MR. SUSHIL MONDAL) and E0083 (MR. NIPEN MONDAL) -- PROD (02-Nov-2026)
     DateOfLeft -> NULL (was 12-07-2026 / 27-08-2026)
     IsActive 0 -> 1, IsDeleted 1 -> 0, DeletedOn / DeletedBy -> NULL
   ActiveInActiveRemarks, location (VWW01) and everything else unchanged.
   Old values stay in tblEmployee_History (temporal table). No delete / truncate. */
USE [HRMS]
GO

BEGIN TRAN;

UPDATE e
   SET e.DateOfLeft = NULL,
       e.IsActive   = 1,
       e.IsDeleted  = 0,
       e.DeletedOn  = NULL,
       e.DeletedBy  = NULL,
       e.UpdatedOn  = GETDATE()
OUTPUT inserted.Ecode,
       deleted.DateOfLeft AS Old_DOL, deleted.IsActive AS Old_Active, deleted.IsDeleted AS Old_Deleted,
       inserted.DateOfLeft AS New_DOL, inserted.IsActive AS New_Active, inserted.IsDeleted AS New_Deleted
  FROM tblEmployee e
 WHERE e.Ecode IN ('E0042', 'E0083');

IF @@ROWCOUNT <> 2
BEGIN
    ROLLBACK;
    PRINT 'Expected 2 rows -- rolled back, nothing changed.';
END
ELSE
BEGIN
    COMMIT;
    PRINT 'E0042 and E0083 reactivated, DateOfLeft cleared.';
END
GO

SELECT Ecode, IsActive, IsDeleted, DateOfLeft, DeletedOn, UpdatedOn
FROM tblEmployee WHERE Ecode IN ('E0042', 'E0083');
