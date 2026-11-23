/*
    Clear_FnfDateOfLeaving_V46047_20261119.sql

    V46047 (SANGEETA GUDEMMANAVAR, EmployeeId 122089) was reactivated on 19-Nov-2026; the
    Employee Master DateOfLeft is already blank. Her Full & Final record still shows
    Date of Leaving 16-Sep-2026 -- user asked to remove it.

    Blanks ONLY FNF_Additions.DateOfLeaving on FNFId 30835. The FnF row and its amounts stay.
    No DELETE / TRUNCATE, no procedure touched.

    ROLLBACK
        UPDATE dbo.FNF_Additions SET DateOfLeaving = '2026-09-16' WHERE FNFId = 30835 AND EmployeeId = 122089;
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRANSACTION;
UPDATE dbo.FNF_Additions
SET DateOfLeaving = NULL
WHERE FNFId = 30835 AND EmployeeId = 122089 AND DateOfLeaving = '2026-09-16';

IF @@ROWCOUNT <> 1
BEGIN
    ROLLBACK;
    RAISERROR('Expected exactly 1 row -- nothing changed.', 16, 1);
    RETURN;
END
COMMIT;
PRINT 'Date of Leaving cleared on FnF 30835 (V46047).';

SELECT FNFId, EmployeeId, FNFDate, DateOfLeaving FROM dbo.FNF_Additions WHERE EmployeeId = 122089;
