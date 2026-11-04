/* Remove Date of Left of V61187 (PRADEEP UPADHYAY, HU98) -- PROD (02-Nov-2026)
     DateOfLeft 19-09-2026 -> NULL (employee kept punching till 26-10-2026)
   Only DateOfLeft changes. IsActive / IsDeleted unchanged.
   Old value stays in tblEmployee_History (temporal table). No delete / truncate. */
USE [HRMS]
GO

BEGIN TRAN;

UPDATE e
   SET e.DateOfLeft = NULL,
       e.UpdatedOn  = GETDATE()
OUTPUT inserted.Ecode, deleted.DateOfLeft AS Old_DOL, inserted.DateOfLeft AS New_DOL,
       inserted.IsActive, inserted.IsDeleted
  FROM tblEmployee e
 WHERE e.Ecode = 'V61187' AND CAST(e.DateOfLeft AS date) = '2026-09-19';

IF @@ROWCOUNT <> 1
BEGIN
    ROLLBACK;
    PRINT 'Expected 1 row -- rolled back, nothing changed.';
END
ELSE
BEGIN
    COMMIT;
    PRINT 'V61187 DateOfLeft cleared.';
END
GO

SELECT Ecode, IsActive, IsDeleted, DOJ, DateOfLeft, UpdatedOn
FROM tblEmployee WHERE Ecode = 'V61187';
