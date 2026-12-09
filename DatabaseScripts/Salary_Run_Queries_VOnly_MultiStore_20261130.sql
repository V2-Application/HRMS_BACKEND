/* =====================================================================================
   Salary run queries (prod, HRMS) - 30-Nov-2026
   Uses the procedures that ALREADY exist on prod. Nothing is created/altered here.

     A. V ecodes only (pan India)      -> dbo.prc_runecode_iterate_New_Dev_VOnly      (prod since 25-Nov-2026)
     B. Multiple stores                -> dbo.prc_runecode_iterate_New_Dev_MultiStore (prod since 29-Aug-2026)
     C. Multiple stores, V ecodes only -> B with the V ecodes of those stores in @EmployeeIds
                                          (the store-wise proc keeps its STCode filter when a list is passed)

   All of them skip employees whose latest Nov snapshot SalaryStatus is not 0/-1/5
   (already processed), exactly like the normal run.
   Run ONE block at a time. Change @MonthKey / store codes first.
   ===================================================================================== */
USE [HRMS];
GO

/* ---------------------------------------------------------------------------------
   A. SALARY RUN - ECODES STARTING WITH 'V' ONLY (all stores)
   --------------------------------------------------------------------------------- */
-- A1. preview (read-only)
SELECT COUNT(*) AS V_Ecodes_With_Attendance
FROM tblEmployee a
JOIN EMpAttendanceMaster b ON b.E_CODE = a.Ecode AND b.[MONTH] = N'Nov-26'
WHERE a.Ecode LIKE 'V%' AND b.TOTAL_PRESENT > 0;
GO

-- A2. run
DECLARE @return_value INT, @SkippedEcodesMsg NVARCHAR(MAX);
EXEC @return_value = dbo.prc_runecode_iterate_New_Dev_VOnly
        @MonthKey         = N'Nov-26',
        @EmployeeIds      = NULL,              -- or N'V51190,V56951' for specific V ecodes
        @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;
SELECT @SkippedEcodesMsg AS SkippedEcodesMsg, @return_value AS ReturnValue;
GO

/* ---------------------------------------------------------------------------------
   B. SALARY RUN - MULTIPLE STORES (all ecodes in those stores)
   --------------------------------------------------------------------------------- */
DECLARE @return_value INT, @SkippedEcodesMsg NVARCHAR(MAX);
EXEC @return_value = dbo.prc_runecode_iterate_New_Dev_MultiStore
        @MonthKey         = N'Nov-26',
        @STCodes          = N'RH02,HM45,HM59,HM52',   -- comma-separated store codes
        @EmployeeIds      = NULL,                     -- optional
        @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;
SELECT @SkippedEcodesMsg AS SkippedEcodesMsg, @return_value AS ReturnValue;
-- also returns a grid: one row per store (OK / NOTHING / UNKNOWN STORE / TOO LONG / ERROR)
GO

/* ---------------------------------------------------------------------------------
   C. SALARY RUN - MULTIPLE STORES, V ECODES ONLY
   --------------------------------------------------------------------------------- */
DECLARE @MonthKey NVARCHAR(7)   = N'Nov-26',
        @STCodes  NVARCHAR(MAX) = N'RH02,HM45,HM59,HM52',
        @EmployeeIds NVARCHAR(MAX),
        @return_value INT, @SkippedEcodesMsg NVARCHAR(MAX);

SELECT @EmployeeIds = STRING_AGG(CAST(a.Ecode AS NVARCHAR(MAX)), ',')
FROM tblEmployee a
JOIN tblLocation c         ON c.LocationId = a.LocationId
JOIN EMpAttendanceMaster b ON b.E_CODE = a.Ecode AND b.[MONTH] = @MonthKey
WHERE a.Ecode LIKE 'V%'
  AND c.STCode IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@STCodes, ','));

IF @EmployeeIds IS NULL
BEGIN
    PRINT 'No V ecodes with attendance in these stores for ' + @MonthKey + ' - nothing run.';
    RETURN;
END
PRINT 'V ecodes passed: ' + CAST(LEN(@EmployeeIds) - LEN(REPLACE(@EmployeeIds, ',', '')) + 1 AS VARCHAR(10));

EXEC @return_value = dbo.prc_runecode_iterate_New_Dev_MultiStore
        @MonthKey         = @MonthKey,
        @STCodes          = @STCodes,
        @EmployeeIds      = @EmployeeIds,
        @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;
SELECT @SkippedEcodesMsg AS SkippedEcodesMsg, @return_value AS ReturnValue;
GO

/* ---------------------------------------------------------------------------------
   CHECK after any run (read-only): latest snapshot rows written
   --------------------------------------------------------------------------------- */
SELECT TOP 20 BatchNo, COUNT(*) AS Employees, MIN(Ecode) AS FirstEcode, MAX(Ecode) AS LastEcode
FROM EmpAttendanceViewSnapshot
WHERE [Month] = N'Nov-26'
GROUP BY BatchNo
ORDER BY BatchNo DESC;
GO
