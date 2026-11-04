/* Set DOJ = date of first attendance punch (biometric machine) for 4 E-codes -- PROD (30-Oct-2026)
     V63693  08-10-2026 -> 03-10-2026  (HC01)
     V63987  12-10-2026 -> 06-10-2026  (HU98)
     V64142  15-10-2026 -> 01-10-2026  (HY04)
     V64518  23-10-2026 -> 09-10-2026  (HY04)
   Only tblEmployee.DOJ changes. Old values stay in tblEmployee_History. No delete / truncate. */
USE [HRMS]
GO

DECLARE @L TABLE (Ecode varchar(20) PRIMARY KEY, OldDOJ date, NewDOJ date);
INSERT @L VALUES
 ('V63693','2026-10-08','2026-10-03'),
 ('V63987','2026-10-12','2026-10-06'),
 ('V64142','2026-10-15','2026-10-01'),
 ('V64518','2026-10-23','2026-10-09');

BEGIN TRAN;

UPDATE e
   SET e.DOJ       = l.NewDOJ,
       e.UpdatedOn = GETDATE()
OUTPUT inserted.Ecode, deleted.DOJ AS Old_DOJ, inserted.DOJ AS New_DOJ
  FROM tblEmployee e
  JOIN @L l ON l.Ecode = e.Ecode
 WHERE CAST(e.DOJ AS date) = l.OldDOJ;      -- only if DOJ is still the old value

IF @@ROWCOUNT <> 4
BEGIN
    ROLLBACK;
    PRINT 'Expected 4 rows -- rolled back, nothing changed.';
END
ELSE
BEGIN
    COMMIT;
    PRINT '4 rows updated -- DOJ set to first punch date.';
END
GO

SELECT Ecode, DOJ, UpdatedOn FROM tblEmployee
WHERE Ecode IN ('V63693','V63987','V64142','V64518') ORDER BY Ecode;
