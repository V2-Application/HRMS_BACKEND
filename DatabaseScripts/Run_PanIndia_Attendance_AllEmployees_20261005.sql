/*
    Run_PanIndia_Attendance_AllEmployees_20261005.sql

    PAN-INDIA attendance refresh for EVERY punch the machines returned --
    active AND inactive/left employees.

    WHY @ActiveOnly = 0 MATTERS
        The default (@ActiveOnly = 1) builds a list of employees from
        tblEmployee WHERE IsActive = 1 AND IsDeleted = 0, then DELETES every
        pulled punch whose ecode is not on that list:

            IF @EcodeCount > 0
                DELETE r FROM #Raw r
                WHERE NOT EXISTS (SELECT 1 FROM #Ecodes x WHERE x.Ecode = r.E_code);

        So a person flagged as left keeps punching on the biometric device, the
        punches are fetched from SmartOfficedb, and are then discarded before
        they are ever written to HRMS. The screen shows Absent.

        Measured on prod for 26-Sep..05-Oct-2026: 15,504 ecodes punched on
        BIOMEX, 851 of them were discarded by the default run.

        @ActiveOnly = 0 leaves @EcodeCount at 0, so the DELETE above never runs
        and every punch survives.

    WHAT IT DOES NOT DO
        No DELETE, no TRUNCATE, no procedure is altered. It only calls the
        existing dbo.usp_RefreshAttendanceByEcodeList_Range, which MERGEs
        (inserts/updates) attendance rows.

    MEASURED COST (prod, 01-Oct..05-Oct-2026, @WhatIf = 1)
        5 days -> 189,226 raw punches -> 61,019 employee-day rows -> 29 seconds.
        So a full month lands around 3-6 minutes. Run it off-hours anyway.

    !! READ BEFORE RUNNING STEP 2 !!
        @ActiveOnly = 0 also admits ecodes that are not in tblEmployee at all --
        contractor cards, test enrolments, stale device IDs (V89564, 0100114737,
        024PT10, 028SG08, '11' were all present on 05-Oct-2026). Run STEP 1
        first and look at what you are about to let in.
*/

SET NOCOUNT ON;
GO

-------------------------------------------------------------------------------
-- Date range. @MaxDays defaults to 62 -- a longer range is REJECTED, not run.
-- For a pay cycle use 26th -> 25th. For a calendar month use the 1st -> month end.
-------------------------------------------------------------------------------
DECLARE @FromDate date = '2026-09-26',
        @ToDate   date = '2026-10-05';

-------------------------------------------------------------------------------
-- STEP 1 -- DRY RUN. Writes NOTHING. Returns one row per employee-day it would
-- touch, then a summary. Check the summary's Scope says:
--     "WHOLE ORGANISATION (whatever the machines return)"
-- If it says "ALL ACTIVE EMPLOYEES (n)" then @ActiveOnly did not take effect.
-------------------------------------------------------------------------------
EXEC dbo.usp_RefreshAttendanceByEcodeList_Range
     @FromDate   = @FromDate,
     @ToDate     = @ToDate,
     @Mode       = 'both',      -- machine pull first, then recompute. Matches the UI.
     @Ecodes     = NULL,        -- NULL + NULL store = pan-India
     @StCode     = NULL,
     @ActiveOnly = 0,           -- <<< the whole point: keep left/unknown staff
     @UpdatedBy  = N'PanIndia_AllEmployees_20261005',
     @WhatIf     = 1;           -- <<< report only
GO

-------------------------------------------------------------------------------
-- STEP 1b -- who is about to be admitted that HRMS does not consider active?
-- Review this list before STEP 2.
-------------------------------------------------------------------------------
DECLARE @FromDate date = '2026-09-26',
        @ToDate   date = '2026-10-05';

SELECT DISTINCT a.Employeecode COLLATE SQL_Latin1_General_CP1_CI_AS AS Ecode
INTO #punched
FROM [192.168.151.25].[SmartOfficedb].[dbo].ATTLOG a
WHERE a.Logdatetime >= @FromDate
  AND a.Logdatetime <  DATEADD(DAY, 1, @ToDate)
  AND a.Employeecode IS NOT NULL;

SELECT  Classification = CASE WHEN e.Ecode IS NULL THEN 'NOT IN tblEmployee (card/test/stale?)'
                              ELSE 'In tblEmployee but inactive or deleted' END,
        Ecodes = COUNT(*)
FROM #punched p
LEFT JOIN dbo.tblEmployee e WITH (NOLOCK) ON e.Ecode = p.Ecode
WHERE NOT EXISTS (SELECT 1 FROM dbo.tblEmployee x WITH (NOLOCK)
                  WHERE x.Ecode = p.Ecode AND x.IsActive = 1 AND ISNULL(x.IsDeleted, 0) = 0)
GROUP BY CASE WHEN e.Ecode IS NULL THEN 'NOT IN tblEmployee (card/test/stale?)'
              ELSE 'In tblEmployee but inactive or deleted' END;

DROP TABLE #punched;
GO

-------------------------------------------------------------------------------
-- STEP 2 -- THE REAL RUN. Identical to STEP 1 except @WhatIf is gone.
-- Uncomment and execute only after STEP 1 and 1b look right.
-------------------------------------------------------------------------------
/*
DECLARE @FromDate date = '2026-09-26',
        @ToDate   date = '2026-10-05';

EXEC dbo.usp_RefreshAttendanceByEcodeList_Range
     @FromDate   = @FromDate,
     @ToDate     = @ToDate,
     @Mode       = 'both',
     @Ecodes     = NULL,
     @StCode     = NULL,
     @ActiveOnly = 0,
     @UpdatedBy  = N'PanIndia_AllEmployees_20261005',
     @WhatIf     = 0;
*/
GO

-------------------------------------------------------------------------------
-- STEP 3 -- VERIFY. Run the same statement before and after STEP 2 and compare.
-- "StillAbsentWithPunches" should drop sharply; it will not reach zero, because
-- anyone who worked under 240 minutes is correctly Absent (half-day threshold).
-------------------------------------------------------------------------------
DECLARE @FromDate date = '2026-09-26',
        @ToDate   date = '2026-10-05';

SELECT  m.PunchDate,
        RawPunchRows           = COUNT(*),
        StillAbsentWithPunches = SUM(CASE WHEN t.[Status] = 'Absent' THEN 1 ELSE 0 END),
        NoRowInHRMSAtAll       = SUM(CASE WHEN t.ECode IS NULL THEN 1 ELSE 0 END)
FROM dbo.tblEmployeeMultiPunches m WITH (NOLOCK)
LEFT JOIN dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test t WITH (NOLOCK)
       ON t.ECode = m.UserID AND t.AttendanceDate = m.PunchDate
WHERE m.PunchDate BETWEEN @FromDate AND @ToDate
  AND ISNULL(m.NoOfPunches, 0) > 0
GROUP BY m.PunchDate
ORDER BY m.PunchDate;
GO

-------------------------------------------------------------------------------
-- RANGES LONGER THAN 62 DAYS
-- @MaxDays rejects them. Split rather than raising the guard, e.g.:
--     EXEC ... @FromDate='2026-08-26', @ToDate='2026-09-25', @ActiveOnly=0;
--     EXEC ... @FromDate='2026-09-26', @ToDate='2026-10-25', @ActiveOnly=0;
-- The proc week-aligns the merge internally (it starts from the Monday of the
-- first week) so PriorLates / Quarter-Day are correct at a chunk boundary.
-------------------------------------------------------------------------------
