/* =====================================================================================
   Salary run Nov-26 - ONLY ecodes starting with 'V' in these 37 store codes  (30-Nov-2026)

   Uses the existing proc dbo.prc_runecode_iterate_New_Dev_VOnly (prod since 25-Nov-2026).
   When @EmployeeIds is passed, that proc processes ONLY those ecodes (and only V ones),
   so non-V (CT... contractual) ecodes in these stores are NOT touched.

   Do NOT use prc_runecode_iterate_New_Dev_LocationWise / _MultiStore with @EmployeeIds = NULL
   for this: with no list they run EVERY ecode of the store (that is what batches 7746 DW01
   and 7747 DH24 did on 30-Nov).

   Checked 30-Nov: 424 V ecodes (active, or inactive with Nov attendance); 413 have Nov
   attendance > 0 and will be picked. 12 of the 37 stores have no V ecodes:
   DH30 DK01 DH26 DH25 DK10 DB01 DH21 SEDC SEST DD03 DJ01 DU05.
   ===================================================================================== */
USE [HRMS];
GO

/* ---------- STEP 1: PREVIEW (read-only) ---------- */
DECLARE @MonthKey NVARCHAR(7)   = N'Nov-26';
DECLARE @STCodes  NVARCHAR(MAX) = N'DH24,DH30,DK01,DH26,DH25,DK10,DB01,DN01,DO01,DH21,SEDC,SEST,DB03,DD03,DJ01,DK02,DM01,DO02,DU05,DU06,DU07,DB05,DJ02,DW01,DH27,DP01,DX01,DM02,DW02,DR01,DM03,DN02,DU08,RW01,DL01,DK04,DK05';

SELECT l.STCode, COUNT(*) AS V_Ecodes_To_Run
FROM tblEmployee a
JOIN tblLocation l         ON l.LocationId = a.LocationId
JOIN EMpAttendanceMaster b ON b.E_CODE = a.Ecode AND b.[MONTH] = @MonthKey
WHERE a.Ecode LIKE 'V%' AND b.TOTAL_PRESENT > 0
  AND l.STCode IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@STCodes, ','))
GROUP BY ROLLUP (l.STCode)
ORDER BY GROUPING(l.STCode), l.STCode;          -- last row (NULL) = total, expected ~413
GO

/* ---------- STEP 2: RUN (V ecodes of these stores only) ---------- */
DECLARE @MonthKey NVARCHAR(7)   = N'Nov-26';
DECLARE @STCodes  NVARCHAR(MAX) = N'DH24,DH30,DK01,DH26,DH25,DK10,DB01,DN01,DO01,DH21,SEDC,SEST,DB03,DD03,DJ01,DK02,DM01,DO02,DU05,DU06,DU07,DB05,DJ02,DW01,DH27,DP01,DX01,DM02,DW02,DR01,DM03,DN02,DU08,RW01,DL01,DK04,DK05';
DECLARE @EmployeeIds NVARCHAR(MAX), @return_value INT, @SkippedEcodesMsg NVARCHAR(MAX);

SELECT @EmployeeIds = STRING_AGG(CAST(a.Ecode AS NVARCHAR(MAX)), ',')
FROM tblEmployee a
JOIN tblLocation l         ON l.LocationId = a.LocationId
JOIN EMpAttendanceMaster b ON b.E_CODE = a.Ecode AND b.[MONTH] = @MonthKey
WHERE a.Ecode LIKE 'V%' AND b.TOTAL_PRESENT > 0
  AND l.STCode IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@STCodes, ','));

IF @EmployeeIds IS NULL
BEGIN
    PRINT 'No V ecodes found - nothing run.';
    RETURN;
END
PRINT 'V ecodes passed: ' + CAST(LEN(@EmployeeIds) - LEN(REPLACE(@EmployeeIds, ',', '')) + 1 AS VARCHAR(10));

EXEC @return_value = dbo.prc_runecode_iterate_New_Dev_VOnly
        @MonthKey         = @MonthKey,
        @EmployeeIds      = @EmployeeIds,
        @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;

SELECT @SkippedEcodesMsg AS SkippedEcodesMsg, @return_value AS ReturnValue;
GO

/* ---------- STEP 3: CHECK (read-only) - newest batch must be V ecodes only ---------- */
SELECT TOP 3 BatchNo, COUNT(*) AS Employees,
       SUM(CASE WHEN Ecode NOT LIKE 'V%' THEN 1 ELSE 0 END) AS NonV_ShouldBe0
FROM EmpAttendanceViewSnapshot
WHERE [Month] = N'Nov-26'
GROUP BY BatchNo ORDER BY BatchNo DESC;
GO
