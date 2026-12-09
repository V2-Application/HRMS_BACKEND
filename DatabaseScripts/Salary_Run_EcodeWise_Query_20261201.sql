/* =====================================================================================
   ECODE-WISE salary run - only the ecodes you list                         (01-Dec-2026)
   Proc: dbo.prc_runecode_iterate_New_Dev_EcodeWise (prod since 01-Dec-2026)
   - runs ONLY the listed ecodes (any ecode, V or not, any store)
   - refreshes attendance only for those ecodes
   - returns one row per ecode: PROCESSED | NOT FOUND | NO ATTENDANCE | ALREADY PROCESSED | ERROR
   Do not run two salary runs at the same time.
   ===================================================================================== */
USE [HRMS];
GO

/* ---------- STEP 1: PREVIEW (read-only) ---------- */
DECLARE @MonthKey NVARCHAR(7) = N'Nov-26',
        @EmployeeIds NVARCHAR(MAX) = N'V51190,V56951';

SELECT x.Ecode,
       CASE WHEN e.Ecode IS NULL THEN 'NOT FOUND' ELSE 'ok' END     AS InMaster,
       e.IsActive, l.STCode,
       b.TOTAL_PRESENT                                              AS Present_BeforeRefresh,
       s.SalaryStatus                                               AS LatestSnapshotStatus  -- NULL/0/-1/5 = will run
FROM (SELECT DISTINCT LTRIM(RTRIM(value)) AS Ecode FROM STRING_SPLIT(@EmployeeIds, ',') WHERE LTRIM(RTRIM(value)) <> '') x
LEFT JOIN tblEmployee e          ON e.Ecode = x.Ecode
LEFT JOIN tblLocation l          ON l.LocationId = e.LocationId
LEFT JOIN EMpAttendanceMaster b  ON b.E_CODE = x.Ecode AND b.[MONTH] = @MonthKey
OUTER APPLY (SELECT TOP 1 SalaryStatus FROM EmpAttendanceViewSnapshot
             WHERE Ecode = x.Ecode AND [Month] = @MonthKey ORDER BY ID DESC) s;
GO

/* ---------- STEP 2: RUN ---------- */
DECLARE @return_value INT, @SkippedEcodesMsg NVARCHAR(MAX);

EXEC @return_value = dbo.prc_runecode_iterate_New_Dev_EcodeWise
        @MonthKey         = N'Nov-26',
        @EmployeeIds      = N'V51190,V56951',      -- comma-separated ecodes (required)
        @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;

SELECT @SkippedEcodesMsg AS SkippedEcodesMsg, @return_value AS ReturnValue;   -- 0 = all processed
GO
