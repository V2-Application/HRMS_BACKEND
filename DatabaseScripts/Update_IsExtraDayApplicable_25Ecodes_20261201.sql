/*
    Update_IsExtraDayApplicable_25Ecodes_20261201.sql

    Make extra-day payment applicable (tblEmployee.IsExtraDayApplicable = 1) for 25 ecodes,
    as requested 01-Dec-2026. UPDATE only, one column + UpdatedOn/UpdatedBy; nothing deleted.
    Pre-check on prod 01-Dec: all 25 exist, all active, all currently IsExtraDayApplicable = 0.
    tblEmployee is system-versioned: the old values stay in tblEmployee_History.
    Aborts (rolls back) unless exactly 25 rows are updated.

    Takes effect for salary from the next salary run of each employee (already-run months
    need a re-run to pick it up).

    ROLLBACK: same UPDATE with IsExtraDayApplicable = 0 for these ecodes.

    APPLIED: PROD 01-Dec-2026 09:36 -- 25 rows updated, verified 25/25 = 1 from a new session.
*/
SET XACT_ABORT ON;
SET NOCOUNT ON;

DECLARE @Ecodes NVARCHAR(MAX) = N'V65023,V65995,V65999,V66304,V66296,V64729,V65089,V65305,V65312,V65388,V65561,V65978,V66254,V64880,V65636,V65950,V65951,V65952,V65954,V65955,V65956,V65957,V65962,V65976,V65992';

BEGIN TRAN;

UPDATE e
SET IsExtraDayApplicable = 1,
    UpdatedOn = GETDATE(),
    UpdatedBy = '117665'
FROM dbo.tblEmployee e
WHERE e.Ecode IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@Ecodes, ','))
  AND ISNULL(e.IsExtraDayApplicable, 0) = 0;

DECLARE @n INT = @@ROWCOUNT;
IF @n <> 25
BEGIN
    ROLLBACK;
    RAISERROR('Expected 25 rows, got %d - nothing changed.', 16, 1, @n);
    RETURN;
END
COMMIT;

SELECT e.Ecode, e.IsExtraDayApplicable, e.UpdatedOn
FROM dbo.tblEmployee e
WHERE e.Ecode IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@Ecodes, ','))
ORDER BY e.Ecode;
