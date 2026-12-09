/*
    Delete_LocationDesignationPolicy_Nov26_20261124.sql   (NOT YET APPLIED)

    Request: delete the 11-2026 weekly-off data shown on /attendance-add-weekly-off
    (PROD: 192.168.151.28\hrms, database HRMS) -- month picker 2026-11, "Total Records: 102".

    Which table / rows
    ------------------
        dbo.tblLocationDesignationPolicy  WHERE [Month-Year] = 'Nov-26'   -> 102 rows (= on-screen count)
            94 rows  IsActive = 1, IsDeleted = 0   <- current Nov-26 policy set, created 2026-11-20 09:33 (Ids 2023..2116)
             8 rows  IsActive = 0, IsDeleted = 0   <- superseded version, created 2026-11-13 08:48 (Ids 2015..2022)
        All created by user 117665. No triggers on the table.

    Related, NOT touched by default:
        dbo.tblLocationDesignationPolicyHistory  8 Nov-26 rows (audit trail) -- optional block at the bottom
        dbo.tblLocationDesignationPolicyMonth    0 Nov-26 rows
        BudgetWeekoffMaster (different shape, no month column) -- not this screen, not touched

    !! IMPACT !!
    ------------
    After this runs the Add Weekly Off screen shows 0 records for 2026-11 and the November
    weekly-off policy is gone; attendance / payroll logic reading this policy for Nov-26 falls back
    to its no-policy path until the month is re-entered (or copied with the screen's "Copy filtered
    data to selected month"). Do not run during a November salary run.

    Same method as Delete_LocationDesignationPolicy_Aug26_20260823.sql: full-row backup table
    first, delete only the backed-up Ids, inside one transaction with a row-count guard.
    Rollback block at the bottom (LocationDesignationPolicyId is IDENTITY -> IDENTITY_INSERT).
*/

SET XACT_ABORT ON;
BEGIN TRAN;

/* ---------- 1. full-row backup of exactly what will be deleted ---------- */
IF OBJECT_ID('dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124') IS NOT NULL
    THROW 50001, 'Backup table tblLocationDesignationPolicy_DelBak_Nov26_20261124 already exists - review it before re-running.', 1;

SELECT *
INTO dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124
FROM dbo.tblLocationDesignationPolicy
WHERE [Month-Year] = 'Nov-26';

DECLARE @n INT = (SELECT COUNT(*) FROM dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124);
PRINT CONCAT('rows backed up / to delete: ', @n, '  (expected 102)');

IF @n NOT BETWEEN 1 AND 200
BEGIN
    ROLLBACK TRAN;
    THROW 50002, 'Unexpected row count - nothing deleted. Re-check the scope before applying.', 1;
END

/* ---------- 2. the delete ---------- */
DELETE p
FROM dbo.tblLocationDesignationPolicy p
JOIN dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124 b
     ON b.LocationDesignationPolicyId = p.LocationDesignationPolicyId;

PRINT CONCAT('rows deleted: ', @@ROWCOUNT);

COMMIT TRAN;

/* ---------- 3. verification ---------- */
SELECT COUNT(*) AS RemainingNov26Rows
FROM dbo.tblLocationDesignationPolicy WHERE [Month-Year] = 'Nov-26';        -- expect 0

SELECT COUNT(*) AS BackupRows FROM dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124;   -- expect 102

SELECT [Month-Year] AS MonthYear, COUNT(*) AS Rows                          -- Nov-26 should be absent
FROM dbo.tblLocationDesignationPolicy GROUP BY [Month-Year] ORDER BY MonthYear DESC;

/* ---------------- SOFT-DELETE ALTERNATIVE (instead of step 2) ------------
   Reversible and matches the app's own IsDeleted flag; the screen stops
   showing the rows but nothing leaves the table.

UPDATE p SET p.IsDeleted = 1, p.IsActive = 0, p.UpdatedOn = GETDATE(), p.UpdatedBy = 'weekoff-cleanup-20261124'
FROM dbo.tblLocationDesignationPolicy p
WHERE p.[Month-Year] = 'Nov-26';
--------------------------------------------------------------------------- */

/* ---------------- OPTIONAL: also clear the Nov-26 audit history ----------
SELECT * INTO dbo.tblLocationDesignationPolicyHistory_DelBak_Nov26_20261124
FROM dbo.tblLocationDesignationPolicyHistory WHERE [Month-Year] = 'Nov-26';   -- 8 rows
DELETE FROM dbo.tblLocationDesignationPolicyHistory WHERE [Month-Year] = 'Nov-26';
--------------------------------------------------------------------------- */

/* ---------------- ROLLBACK (run only if needed) --------------------------
SET IDENTITY_INSERT dbo.tblLocationDesignationPolicy ON;
INSERT INTO dbo.tblLocationDesignationPolicy
    (LocationCategoryId, LocationCategoryName, DesignationId, DesignationName,
     TotalAttendanceFrom, TotalAttendance, WeeklyOff, LocationDesignationPolicyId,
     ForWhichWeeks, [Month-Year], IsActive, IsDeleted, CreatedBy, CreatedOn,
     UpdatedBy, UpdatedOn, TotalAttendanceTo, isActiveBy, isActiveOn)
SELECT
     LocationCategoryId, LocationCategoryName, DesignationId, DesignationName,
     TotalAttendanceFrom, TotalAttendance, WeeklyOff, LocationDesignationPolicyId,
     ForWhichWeeks, [Month-Year], IsActive, IsDeleted, CreatedBy, CreatedOn,
     UpdatedBy, UpdatedOn, TotalAttendanceTo, isActiveBy, isActiveOn
FROM dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124;
SET IDENTITY_INSERT dbo.tblLocationDesignationPolicy OFF;
--------------------------------------------------------------------------- */
