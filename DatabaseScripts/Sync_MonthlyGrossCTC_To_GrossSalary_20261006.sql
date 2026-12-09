/*
    Sync_MonthlyGrossCTC_To_GrossSalary_20261006.sql

    PROBLEM
        tblEmployee holds two gross figures: [GROSS SALARY] and monthlyGrossCTC.
        Bulk Excel uploads (EmployeeServiceNew.UpdateEmployeeWithExcel) save a
        column only when its cell has a number, so an upload with new salary
        components but a blank "Monthly Gross CTC" column (col 30) leaves
        monthlyGrossCTC at the OLD value. Example: V41797 on 01-Oct-2026 05:51
        (256 employees in one upload) -> SA 18,097 -> 16,797, Gross Salary 77,666,
        monthlyGrossCTC left at 78,966.

        The Employee Master screen recalculates the box on load, so it LOOKS
        right, but the salary snapshot's "Monthly Gross CTC (Bud.)" reads the
        stored column and shows the stale figure.

    WHAT THIS DOES
        For ACTIVE employees only, where [GROSS SALARY] is set AND equals
        Basic + HRA + CCA + SA + DA (so it is trustworthy), sets
            monthlyGrossCTC = [GROSS SALARY]
        Measured on prod 06-Oct-2026: 5,543 employees.

    WHAT IT DELIBERATELY DOES NOT TOUCH
        * Inactive employees. sp_FNF_CalculateBonus falls back to the stored
          monthlyGrossCTC, so changing leavers could move FNF bonuses.
        * Active employees with [GROSS SALARY] blank/0 (1,937) or not equal to
          their components (34) -- no reliable value to copy; listed in STEP 4.
        * No procedure, view or function is changed. No DELETE, no TRUNCATE.

    WHAT IT DOES NOT AFFECT
        Salary pay, PF, ESIC, PT, TDS: the payroll calculation builds gross from
        the components and ESIC uses tbl_Month_salary, not this column.

    SAFETY NETS
        1. Backup table dbo.bk_tblEmployee_MonthlyGrossCTC_20261006 (new table)
           holds every changed row's old value. The script stops if it exists.
        2. tblEmployee is SYSTEM_VERSIONED: every old row also lands in
           tblEmployee_History automatically and shows in Employee Change Log.
        3. One transaction. If the updated count differs from the backup count,
           everything rolls back.
        4. Each row is updated only if its monthlyGrossCTC is still the value
           that was backed up (nobody changed it in between).

    ROLLBACK (only if ever needed)
        UPDATE e SET e.monthlyGrossCTC = b.Old_monthlyGrossCTC
        FROM dbo.tblEmployee e
        JOIN dbo.bk_tblEmployee_MonthlyGrossCTC_20261006 b ON b.EmployeeId = e.EmployeeId;
*/

SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @ChangedBy varchar(100) = '117665';   -- V41797 (IT Superadmin), who requested this

-------------------------------------------------------------------------------
-- STEP 0: refuse to run twice
-------------------------------------------------------------------------------
IF OBJECT_ID('dbo.bk_tblEmployee_MonthlyGrossCTC_20261006') IS NOT NULL
BEGIN
    RAISERROR('Backup table already exists - this script has already run. Nothing done.', 16, 1);
    RETURN;
END

BEGIN TRANSACTION;

-------------------------------------------------------------------------------
-- STEP 1: backup the rows that will change (new table only)
-------------------------------------------------------------------------------
SELECT  e.EmployeeId,
        e.Ecode,
        Old_monthlyGrossCTC = e.monthlyGrossCTC,
        GrossSalary         = e.[GROSS SALARY],
        Components          = ISNULL(e.BasicSalary,0)+ISNULL(e.HRA,0)+ISNULL(e.CCA,0)+ISNULL(e.SpecialAllowance,0)+ISNULL(e.DA,0),
        Old_UpdatedBy       = e.UpdatedBy,
        Old_UpdatedOn       = e.UpdatedOn,
        BackedUpOn          = GETDATE()
INTO    dbo.bk_tblEmployee_MonthlyGrossCTC_20261006
FROM    dbo.tblEmployee e
WHERE   e.IsActive = 1
  AND   ISNULL(e.[GROSS SALARY], 0) > 0
  AND   ABS(e.[GROSS SALARY] - (ISNULL(e.BasicSalary,0)+ISNULL(e.HRA,0)+ISNULL(e.CCA,0)+ISNULL(e.SpecialAllowance,0)+ISNULL(e.DA,0))) <= 1
  AND   ABS(e.[GROSS SALARY] - ISNULL(e.monthlyGrossCTC, 0)) > 0.005;

DECLARE @Backed int = @@ROWCOUNT;

-------------------------------------------------------------------------------
-- STEP 2: the update - monthlyGrossCTC = GROSS SALARY, only for backed-up rows
-------------------------------------------------------------------------------
UPDATE  e
SET     e.monthlyGrossCTC = b.GrossSalary,
        e.UpdatedBy       = @ChangedBy,
        e.UpdatedOn       = GETDATE()
FROM    dbo.tblEmployee e
JOIN    dbo.bk_tblEmployee_MonthlyGrossCTC_20261006 b ON b.EmployeeId = e.EmployeeId
WHERE   ISNULL(e.monthlyGrossCTC, -1) = ISNULL(b.Old_monthlyGrossCTC, -1);   -- unchanged since backup

DECLARE @Updated int = @@ROWCOUNT;

IF @Updated <> @Backed
BEGIN
    ROLLBACK TRANSACTION;
    RAISERROR('Backed up %d rows but updated %d - rolled back, nothing changed.', 16, 1, @Backed, @Updated);
    RETURN;
END

COMMIT TRANSACTION;

PRINT 'Backed up ' + CAST(@Backed AS varchar(20)) + ' rows; updated ' + CAST(@Updated AS varchar(20)) + ' rows.';

-------------------------------------------------------------------------------
-- STEP 3: verify
-------------------------------------------------------------------------------
SELECT  ChangedRows             = COUNT(*),
        NowEqualToGrossSalary   = SUM(CASE WHEN ABS(e.monthlyGrossCTC - e.[GROSS SALARY]) <= 0.005 THEN 1 ELSE 0 END),
        WentUp                  = SUM(CASE WHEN b.GrossSalary > ISNULL(b.Old_monthlyGrossCTC,0) THEN 1 ELSE 0 END),
        WentDown                = SUM(CASE WHEN b.GrossSalary < ISNULL(b.Old_monthlyGrossCTC,0) THEN 1 ELSE 0 END)
FROM    dbo.bk_tblEmployee_MonthlyGrossCTC_20261006 b
JOIN    dbo.tblEmployee e ON e.EmployeeId = b.EmployeeId;

SELECT e.Ecode, Old = b.Old_monthlyGrossCTC, New = e.monthlyGrossCTC, e.[GROSS SALARY]
FROM dbo.tblEmployee e
JOIN dbo.bk_tblEmployee_MonthlyGrossCTC_20261006 b ON b.EmployeeId = e.EmployeeId
WHERE e.Ecode = 'V41797';

-------------------------------------------------------------------------------
-- STEP 4: active employees NOT changed, for a person to review
-------------------------------------------------------------------------------
SELECT  Reason = CASE WHEN ISNULL(e.[GROSS SALARY],0) = 0 THEN 'Gross Salary blank/0'
                      ELSE 'Gross Salary <> Basic+HRA+CCA+SA+DA' END,
        Employees = COUNT(*)
FROM    dbo.tblEmployee e
WHERE   e.IsActive = 1
  AND   ABS(ISNULL(e.[GROSS SALARY],0) - ISNULL(e.monthlyGrossCTC,0)) > 0.005
  AND   NOT EXISTS (SELECT 1 FROM dbo.bk_tblEmployee_MonthlyGrossCTC_20261006 b WHERE b.EmployeeId = e.EmployeeId)
GROUP BY CASE WHEN ISNULL(e.[GROSS SALARY],0) = 0 THEN 'Gross Salary blank/0'
              ELSE 'Gross Salary <> Basic+HRA+CCA+SA+DA' END;
