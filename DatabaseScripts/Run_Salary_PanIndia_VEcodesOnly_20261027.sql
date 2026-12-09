/* =====================================================================================
   Salary run -- PAN INDIA, only E-codes starting with 'V'            (27-Oct-2026)

   NEW script. The existing pan-India run and prc_runecode_iterate_New_Dev_NotLocationWise
   are NOT changed. No table / procedure is created, altered, deleted or truncated here.

   How: picks the same employees the normal pan-India run picks
        (active, or inactive with attendance > 0 this month; store <> @STCode;
         has an EMpAttendanceMaster row for the month)
        PLUS  Ecode LIKE 'V%',
   and passes them to the existing procedure through its @EmployeeIds parameter.
   The procedure still applies its own checks per employee (already-processed /
   attendance > 0), exactly as in the normal run.

   NOTE: @STCode is the store EXCLUDED from the run (proc uses c.STCode <> @STCode),
         same as the normal run ('VWW01').
   ===================================================================================== */
USE [HRMS]
GO

/* ---------- STEP 1: PREVIEW (read-only, writes nothing) ---------- */
DECLARE @MonthKey NVARCHAR(7) = N'Oct-26',
        @STCode   NVARCHAR(7) = N'VWW01';

SELECT  COUNT(DISTINCT a.Ecode)                                          AS V_Ecodes_To_Run,
        COUNT(DISTINCT CASE WHEN b.TOTAL_PRESENT > 0 THEN a.Ecode END)   AS With_Attendance,
        COUNT(DISTINCT CASE WHEN a.IsActive = 0 THEN a.Ecode END)        AS Inactive_With_Attendance
FROM    tblEmployee a
JOIN    EMpAttendanceMaster b ON b.E_CODE = a.Ecode AND b.[MONTH] = @MonthKey
LEFT JOIN tblLocation c       ON c.LocationId = a.LocationId
WHERE   ((b.TOTAL_PRESENT > 0 AND a.IsActive = 0) OR a.IsActive = 1)
  AND   c.STCode <> @STCode
  AND   a.Ecode LIKE 'V%';
GO

/* ---------- STEP 2: RUN SALARY (V E-codes only) ---------- */
DECLARE @MonthKey NVARCHAR(7) = N'Oct-26',
        @STCode   NVARCHAR(7) = N'VWW01',
        @EmployeeIds NVARCHAR(MAX),
        @return_value INT,
        @SkippedEcodesMsg NVARCHAR(MAX);

SELECT @EmployeeIds = STRING_AGG(CAST(x.Ecode AS NVARCHAR(MAX)), ',')
FROM (
    SELECT DISTINCT a.Ecode
    FROM    tblEmployee a
    JOIN    EMpAttendanceMaster b ON b.E_CODE = a.Ecode AND b.[MONTH] = @MonthKey
    LEFT JOIN tblLocation c       ON c.LocationId = a.LocationId
    WHERE   ((b.TOTAL_PRESENT > 0 AND a.IsActive = 0) OR a.IsActive = 1)
      AND   c.STCode <> @STCode
      AND   a.Ecode LIKE 'V%'
) x;

IF @EmployeeIds IS NULL
BEGIN
    PRINT 'No V E-codes found for ' + @MonthKey + ' -- nothing run.';
    RETURN;
END

PRINT 'V E-codes passed to salary run: ' + CAST(LEN(@EmployeeIds) - LEN(REPLACE(@EmployeeIds, ',', '')) + 1 AS VARCHAR(10));

EXEC @return_value = [dbo].[prc_runecode_iterate_New_Dev_NotLocationWise]
     @MonthKey         = @MonthKey,
     @STCode           = @STCode,
     @EmployeeIds      = @EmployeeIds,
     @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;

SELECT @SkippedEcodesMsg AS N'@SkippedEcodesMsg';
SELECT 'Return Value' = @return_value;
GO
