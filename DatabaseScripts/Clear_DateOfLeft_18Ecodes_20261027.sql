/* =====================================================================================
   Remove Last Working Day (DateOfLeft) for 18 E-codes -- PROD            (27-Oct-2026)

   Only sets tblEmployee.DateOfLeft = NULL for the listed E-codes.
   Nothing else is changed (IsActive / IsDeleted / DOL_Reason stay as they are).
   No delete / truncate. Old values remain in tblEmployee_History (temporal table)
   and are also printed by the OUTPUT clause below.
   ===================================================================================== */
USE [HRMS]
GO

DECLARE @L TABLE (Ecode NVARCHAR(20) PRIMARY KEY);
INSERT @L VALUES
 ('V63328'),('V60879'),('V59191'),('V57291'),('V51347'),('V50298'),
 ('V48861'),('V48018'),('V47459'),('V44690'),('V40486'),('V61756'),
 ('V61187'),('V54351'),('V43540'),('V21320'),('V30573'),('V29601');

BEGIN TRAN;

UPDATE e
   SET e.DateOfLeft = NULL,
       e.UpdatedOn  = GETDATE()
OUTPUT inserted.Ecode, deleted.DateOfLeft AS Old_DateOfLeft, inserted.DateOfLeft AS New_DateOfLeft
  FROM tblEmployee e
  JOIN @L l ON l.Ecode = e.Ecode
 WHERE e.DateOfLeft IS NOT NULL;

IF @@ROWCOUNT <> 18
BEGIN
    ROLLBACK;
    PRINT 'Expected 18 rows -- rolled back, nothing changed.';
END
ELSE
BEGIN
    COMMIT;
    PRINT '18 rows updated -- DateOfLeft cleared.';
END
GO

/* ---------- VERIFY (read-only) ---------- */
SELECT Ecode, IsActive, IsDeleted, DateOfLeft, UpdatedOn
FROM   tblEmployee
WHERE  Ecode IN ('V63328','V60879','V59191','V57291','V51347','V50298','V48861','V48018','V47459',
                 'V44690','V40486','V61756','V61187','V54351','V43540','V21320','V30573','V29601')
ORDER BY Ecode;
