/* Attendance -- MACHINE and TABLE side by side, ALL employees (active + inactive). READ-ONLY.
     MACHINE = raw punches read live from the 6 punch-machine servers (same sources as
               usp_RefreshAttendanceByEcodeList_Range / prc_Daily_Attendance_range), 5-min duplicates removed.
     TABLE   = what HRMS has saved: tblEmployeeMultiPunches (punch table) and
               tbl_fn_GetMonthlyPunchesRange_productionnewnick_test (attendance screen: status, source, hours).
   One row per employee per day found in EITHER the machine or the table.
   Tip: give @Ecode or @StCode -- the whole organisation for a month is a large result. */
SET NOCOUNT ON;
DECLARE @FromDate date = '2026-10-26',
        @ToDate   date = '2026-11-13',
        @Ecode    nvarchar(50) = NULL,     -- e.g. 'V41862'; NULL = everyone
        @StCode   nvarchar(20) = NULL;     -- e.g. 'RH01';   NULL = all stores

/* employees in scope: active AND inactive */
CREATE TABLE #E (Ecode nvarchar(100) PRIMARY KEY, Name nvarchar(300), STCode nvarchar(20), EmpStatus varchar(10), DateOfLeft date);
INSERT #E
SELECT e.Ecode, LTRIM(RTRIM(CONCAT_WS(' ', e.FirstName, e.MiddleName, e.LastName))), l.STCode,
       CASE WHEN e.IsActive = 1 AND ISNULL(e.IsDeleted, 0) = 0 THEN 'Active' ELSE 'Inactive' END, e.DateOfLeft
FROM dbo.tblEmployee e WITH (NOLOCK)
LEFT JOIN dbo.tblLocation l WITH (NOLOCK) ON l.LocationId = e.LocationId
WHERE e.Ecode IS NOT NULL AND LTRIM(RTRIM(e.Ecode)) <> ''
  AND (@Ecode  IS NULL OR e.Ecode  = @Ecode)
  AND (@StCode IS NULL OR l.STCode = @StCode)
  AND NOT EXISTS (SELECT 1 FROM dbo.tblEmployee d WITH (NOLOCK) WHERE d.Ecode = e.Ecode AND d.EmployeeId > e.EmployeeId);

/* MACHINE: raw punches from all 6 sources */
CREATE TABLE #Raw (Src nvarchar(50), E_code nvarchar(100), P datetime);
INSERT #Raw SELECT 'Saviour', cardno, officepunch FROM [192.168.151.31\MSSQLSERVER1].[savior].[dbo].Machinerawpunch
            WHERE officepunch >= @FromDate AND officepunch < DATEADD(DAY, 1, @ToDate) AND (@Ecode IS NULL OR cardno = @Ecode);
INSERT #Raw SELECT 'Saviour', EmpCode, PunchDateTime FROM [192.168.151.31\MSSQLSERVER1].[savior].[dbo].Attendance
            WHERE PunchDateTime >= @FromDate AND PunchDateTime < DATEADD(DAY, 1, @ToDate) AND (@Ecode IS NULL OR EmpCode = @Ecode);
INSERT #Raw SELECT 'Saviour', E_code, Attendance_Punch FROM [192.168.151.31\MSSQLSERVER1].[savior].[dbo].[vw_raw_attendance_data]
            WHERE Attendance_Punch >= @FromDate AND Attendance_Punch < DATEADD(DAY, 1, @ToDate) AND (@Ecode IS NULL OR E_code = @Ecode);
INSERT #Raw SELECT 'Biomax', Employeecode, Logdatetime FROM [192.168.151.25].[SmartOfficedb].[dbo].ATTLOG
            WHERE Logdatetime >= @FromDate AND Logdatetime < DATEADD(DAY, 1, @ToDate) AND (@Ecode IS NULL OR Employeecode = @Ecode);
INSERT #Raw SELECT 'Matrix', E_code, Attendance_Punch FROM [192.168.149.182].[matrix].[dbo].[vw_raw_attendance_data]
            WHERE Attendance_Punch >= @FromDate AND Attendance_Punch < DATEADD(DAY, 1, @ToDate) AND (@Ecode IS NULL OR E_code = @Ecode);
INSERT #Raw SELECT 'eTime', E_code, Attendance_Punch FROM [192.168.149.182].[etimetracklite1].[dbo].[vw_raw_attendance_data]
            WHERE Attendance_Punch >= @FromDate AND Attendance_Punch < DATEADD(DAY, 1, @ToDate) AND (@Ecode IS NULL OR E_code = @Ecode);
DELETE FROM #Raw WHERE E_code IS NULL OR P IS NULL OR NOT EXISTS (SELECT 1 FROM #E WHERE #E.Ecode = #Raw.E_code);   -- temp table only

;WITH O AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY E_code, CAST(P AS date) ORDER BY P) rn FROM #Raw
), F AS (   -- same 5-minute duplicate rule as the procs
    SELECT o1.* FROM O o1
    WHERE NOT EXISTS (SELECT 1 FROM O o2 WHERE o2.E_code = o1.E_code AND CAST(o2.P AS date) = CAST(o1.P AS date)
                        AND o2.rn < o1.rn AND DATEDIFF(SECOND, o2.P, o1.P) < 300)
)
SELECT E_code, CAST(P AS date) AS D,
       COUNT(*) AS MachinePunchCount,
       STRING_AGG(CONVERT(varchar(8), P, 108), ', ') WITHIN GROUP (ORDER BY P) AS MachinePunches,
       STRING_AGG(Src, ',') WITHIN GROUP (ORDER BY P) AS MachineSources
INTO #M FROM F GROUP BY E_code, CAST(P AS date);

/* TABLE: saved punch table */
SELECT mp.UserID, mp.PunchDate, mp.NoOfPunches, mp.TotalHours, mp.IsOnLeave,
       NULLIF(CONCAT_WS(', ', NULLIF(NULLIF(mp.Punch1,''),'00:00:00'), NULLIF(NULLIF(mp.Punch2,''),'00:00:00'),
                        NULLIF(NULLIF(mp.Punch3,''),'00:00:00'), NULLIF(NULLIF(mp.Punch4,''),'00:00:00'),
                        NULLIF(NULLIF(mp.Punch5,''),'00:00:00'), NULLIF(NULLIF(mp.Punch6,''),'00:00:00'),
                        NULLIF(NULLIF(mp.Punch7,''),'00:00:00'), NULLIF(NULLIF(mp.Punch8,''),'00:00:00'),
                        NULLIF(NULLIF(mp.Punch9,''),'00:00:00'), NULLIF(NULLIF(mp.Punch10,''),'00:00:00'),
                        NULLIF(NULLIF(mp.Punch11,''),'00:00:00'), NULLIF(NULLIF(mp.Punch12,''),'00:00:00')), '') AS TablePunches
INTO #T
FROM dbo.tblEmployeeMultiPunches mp WITH (NOLOCK)
JOIN #E ON #E.Ecode = mp.UserID
WHERE mp.PunchDate BETWEEN @FromDate AND @ToDate;

/* employee-days found anywhere */
SELECT DISTINCT Ecode, D INTO #K FROM (
    SELECT E_code AS Ecode, D FROM #M
    UNION SELECT UserID, PunchDate FROM #T
    UNION SELECT a.ECode, a.AttendanceDate FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test a WITH (NOLOCK)
          JOIN #E ON #E.Ecode = a.ECode WHERE a.AttendanceDate BETWEEN @FromDate AND @ToDate
) x;

SELECT e.Ecode, e.Name, e.EmpStatus, CONVERT(varchar(10), e.DateOfLeft, 105) AS DateOfLeft, e.STCode,
       k.D AS AttendanceDate, DATENAME(WEEKDAY, k.D) AS [Day],
       -- MACHINE
       m.MachinePunchCount, m.MachinePunches, m.MachineSources,
       -- TABLE (punch table)
       t.NoOfPunches AS TablePunchCount, t.TablePunches, t.TotalHours AS TableTotalHours, t.IsOnLeave,
       -- TABLE (attendance screen)
       a.PunchIn, a.PunchOut, a.PunchSource, a.TotalWorkingMinutes, a.LateMinutes, a.EarlyMinutes,
       a.IsHoliday, a.HolidayName, a.IsRegularize, a.Status,
       CASE WHEN m.E_code IS NULL AND ISNULL(t.TablePunches, '') <> '' THEN 'Only in table'
            WHEN m.E_code IS NOT NULL AND ISNULL(t.TablePunches, '') = ''  THEN 'Only on machine'
            WHEN m.E_code IS NOT NULL AND m.MachinePunches <> t.TablePunches THEN 'Punches differ'
            WHEN m.E_code IS NOT NULL THEN 'Match'
            ELSE '' END AS MachineVsTable
FROM #K k
JOIN #E e ON e.Ecode = k.Ecode
LEFT JOIN #M m ON m.E_code = k.Ecode AND m.D = k.D
LEFT JOIN #T t ON t.UserID = k.Ecode AND t.PunchDate = k.D
LEFT JOIN dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test a WITH (NOLOCK) ON a.ECode = k.Ecode AND a.AttendanceDate = k.D
ORDER BY k.Ecode, k.D;
