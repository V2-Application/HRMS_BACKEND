/* =====================================================================================
   PAN-INDIA salary run - ONLY ecodes starting with 'V'                    (01-Dec-2026)
   Proc: dbo.prc_runecode_iterate_New_Dev_NotLocationWise_VOnly (prod since 01-Dec-2026)
   Same selection as the normal pan-India run (prc_runecode_iterate_New_Dev_NotLocationWise)
   + Ecode LIKE 'V%'. @STCode = store EXCLUDED (normally 'VWW01').
   Run one step at a time. Do not run two salary runs at the same time.
   ===================================================================================== */
USE [HRMS];
GO

/* ---------- STEP 1: PREVIEW (read-only) ---------- */
DECLARE @MonthKey NVARCHAR(7) = N'Nov-26', @STCode NVARCHAR(7) = N'VWW01';

SELECT COUNT(*)                                              AS V_Ecodes_Picked,
       SUM(CASE WHEN b.TOTAL_PRESENT > 0 THEN 1 ELSE 0 END)  AS With_Attendance_Will_Process,
       SUM(CASE WHEN a.IsActive = 0 THEN 1 ELSE 0 END)       AS Inactive_With_Attendance
FROM tblEmployee a
JOIN EMpAttendanceMaster b ON b.E_CODE = a.Ecode AND b.[MONTH] = @MonthKey
LEFT JOIN tblLocation c    ON c.LocationId = a.LocationId
WHERE a.Ecode LIKE 'V%'
  AND c.STCode <> @STCode
  AND ((b.TOTAL_PRESENT > 0 AND a.IsActive = 0) OR a.IsActive = 1);
GO

/* ---------- STEP 2: RUN SALARY (pan India, V ecodes only) ---------- */
DECLARE @return_value INT, @SkippedEcodesMsg NVARCHAR(MAX);

EXEC @return_value = dbo.prc_runecode_iterate_New_Dev_NotLocationWise_VOnly
        @MonthKey         = N'Nov-26',
        @STCode           = N'VWW01',       -- store excluded, same as the normal run
        @EmployeeIds      = NULL,           -- or N'V51190,V56951' for specific V ecodes
        @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;

SELECT @SkippedEcodesMsg AS SkippedEcodesMsg, @return_value AS ReturnValue;
GO

/* ---------- STEP 3: CHECK (read-only) - newest batch must have 0 non-V ---------- */
SELECT TOP 3 BatchNo, COUNT(*) AS Employees,
       SUM(CASE WHEN Ecode NOT LIKE 'V%' THEN 1 ELSE 0 END) AS NonV_ShouldBe0
FROM EmpAttendanceViewSnapshot
WHERE [Month] = N'Nov-26'
GROUP BY BatchNo ORDER BY BatchNo DESC;
GO
