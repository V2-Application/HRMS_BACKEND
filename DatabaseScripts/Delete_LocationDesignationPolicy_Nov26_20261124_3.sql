/*
    Delete_LocationDesignationPolicy_Nov26_20261124_3.sql

    Third delete of the 11-2026 weekly-off data on /attendance-add-weekly-off (PROD HRMS).
    The first run (Delete_LocationDesignationPolicy_Nov26_20261124.sql) removed 102 rows at the
    user's request; the second (_2) removed the 94-row re-upload of 08:18; the month was uploaded again at
    2026-11-24 08:22 and the user asked to delete that upload too:

        dbo.tblLocationDesignationPolicy  WHERE [Month-Year] = 'Nov-26'   -> 90 rows
            IsActive = 1, IsDeleted = 0, created 2026-11-24 08:22 by 117665, Ids 2211..2300

    The _1 and _2 backup tables already exist, so this run backs up to
    dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124_3. History table not touched.
    Rollback block at the bottom (restores from the _3 backup).
*/

SET XACT_ABORT ON;
BEGIN TRAN;

/* ---------- 1. full-row backup of exactly what will be deleted ---------- */
IF OBJECT_ID('dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124_3') IS NOT NULL
    THROW 50001, 'Backup table tblLocationDesignationPolicy_DelBak_Nov26_20261124_3 already exists - review it before re-running.', 1;

SELECT *
INTO dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124_3
FROM dbo.tblLocationDesignationPolicy
WHERE [Month-Year] = 'Nov-26';

DECLARE @n INT = (SELECT COUNT(*) FROM dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124_3);
PRINT CONCAT('rows backed up / to delete: ', @n, '  (expected 90)');

IF @n NOT BETWEEN 1 AND 200
BEGIN
    ROLLBACK TRAN;
    THROW 50002, 'Unexpected row count - nothing deleted. Re-check the scope before applying.', 1;
END

/* ---------- 2. the delete ---------- */
DELETE p
FROM dbo.tblLocationDesignationPolicy p
JOIN dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124_3 b
     ON b.LocationDesignationPolicyId = p.LocationDesignationPolicyId;

PRINT CONCAT('rows deleted: ', @@ROWCOUNT);

COMMIT TRAN;

/* ---------- 3. verification ---------- */
SELECT COUNT(*) AS RemainingNov26Rows
FROM dbo.tblLocationDesignationPolicy WHERE [Month-Year] = 'Nov-26';        -- expect 0

SELECT COUNT(*) AS BackupRows FROM dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124_3;   -- expect 90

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
FROM dbo.tblLocationDesignationPolicy_DelBak_Nov26_20261124_3;
SET IDENTITY_INSERT dbo.tblLocationDesignationPolicy OFF;
--------------------------------------------------------------------------- */
