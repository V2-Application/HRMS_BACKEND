/*
    Add_SalarySlipData_ExtraEarnings_20261009.sql

    Four more EARNINGS for Salary Slips V2 (uploader + slip "Earnings" section):
        Arrear               "Arrears"
        Overtime             "Overtime"
        FoodingAllowance     "Fooding Allowance"
        MobileBillAllowance  "Mobile Bill (Earning)"  -- the earnings head; the existing
                                                         Mobile_Bill column stays the
                                                         REIMBURSEMENT "Mobile Bill"
    All decimal(18,2) NULL. They count towards Gross Earnings when the sheet leaves
    Gross Earnings blank.

    dbo.tblSalarySlipData is SYSTEM_VERSIONED: SQL Server adds each new column to
    dbo.tblSalarySlipData_History automatically.

    SAFETY: ADD COLUMN only, each guarded by COL_LENGTH. No data changed. Re-runnable.
    Must run BEFORE the backend that reads these columns is deployed.
*/
SET NOCOUNT ON;

IF COL_LENGTH('dbo.tblSalarySlipData', 'Arrear') IS NULL
BEGIN ALTER TABLE dbo.tblSalarySlipData ADD Arrear decimal(18,2) NULL; PRINT 'Added Arrear.'; END
ELSE PRINT 'Arrear already present -- skipped.';

IF COL_LENGTH('dbo.tblSalarySlipData', 'Overtime') IS NULL
BEGIN ALTER TABLE dbo.tblSalarySlipData ADD Overtime decimal(18,2) NULL; PRINT 'Added Overtime.'; END
ELSE PRINT 'Overtime already present -- skipped.';

IF COL_LENGTH('dbo.tblSalarySlipData', 'FoodingAllowance') IS NULL
BEGIN ALTER TABLE dbo.tblSalarySlipData ADD FoodingAllowance decimal(18,2) NULL; PRINT 'Added FoodingAllowance.'; END
ELSE PRINT 'FoodingAllowance already present -- skipped.';

IF COL_LENGTH('dbo.tblSalarySlipData', 'MobileBillAllowance') IS NULL
BEGIN ALTER TABLE dbo.tblSalarySlipData ADD MobileBillAllowance decimal(18,2) NULL; PRINT 'Added MobileBillAllowance.'; END
ELSE PRINT 'MobileBillAllowance already present -- skipped.';
GO

SELECT t = OBJECT_NAME(c.object_id), c.name
FROM sys.columns c
WHERE c.object_id IN (OBJECT_ID('dbo.tblSalarySlipData'), OBJECT_ID('dbo.tblSalarySlipData_History'))
  AND c.name IN ('Arrear', 'Overtime', 'FoodingAllowance', 'MobileBillAllowance')
ORDER BY 1, 2;
