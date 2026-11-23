/* Remove Date of Left of V48661 (ABHISHEK KUMAR) -- PROD (05-Nov-2026)
     DateOfLeft 28-04-2026 -> NULL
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
 WHERE e.Ecode = 'V48661' AND CAST(e.DateOfLeft AS date) = '2026-04-28';

IF @@ROWCOUNT <> 1
BEGIN
    ROLLBACK;
    PRINT 'Expected 1 row -- rolled back, nothing changed.';
END
ELSE
BEGIN
    COMMIT;
    PRINT 'V48661 DateOfLeft cleared.';
END
GO

SELECT Ecode, IsActive, IsDeleted, DOJ, DateOfLeft, UpdatedOn
FROM tblEmployee WHERE Ecode = 'V48661';
