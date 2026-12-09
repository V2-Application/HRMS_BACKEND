/*
    usp_MergeMonthlyPunchesRange_Optimized_new_1
    ===========================================================================
    NEW OBJECT. dbo.usp_MergeMonthlyPunchesRange_Optimized is NOT altered,
    dropped or touched. Nothing is deleted or truncated.

    Identical to the live merge proc in every respect except ONE line: it calls

        dbo.usp_GetMonthlyPunchesRange_Optimized_new_3

    instead of _new_1. That is the compute proc with the historical-shift fix -
    a date with no covering EmployeeShiftHistory row now resolves to the shift
    LAST IN FORCE on/before it, rather than falling through to the employee's
    CURRENT shift.

    Why this wrapper exists at all: the fix in _new_3 was unreachable, because
    the live merge proc hard-codes the EXEC of _new_1 and the live merge proc is
    not to be modified. This gives a parallel path; the original chain still
    works untouched and remains the fallback.

    Generated from the live definition of usp_MergeMonthlyPunchesRange_Optimized
    captured 2026-09-25; its CREATE header was verified to name that same object
    before transforming.
*/
CREATE OR ALTER PROCEDURE [dbo].[usp_MergeMonthlyPunchesRange_Optimized_new_1] -- '2026-04-26','2026-05-25',null  
(
    @FromDate DATE,
    @ToDate   DATE,
    @ECode    VARCHAR(MAX) = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    PRINT '----------------------------------------------';
    PRINT 'usp_MergeMonthlyPunchesRange_Optimized STARTED at '
          + CONVERT(VARCHAR(30), GETDATE(), 120);
    PRINT 'From Date: ' + CONVERT(VARCHAR(10), @FromDate, 120)
          + ' | To Date: ' + CONVERT(VARCHAR(10), @ToDate, 120);
    PRINT 'ECODE Input: ' + ISNULL(@ECode, 'NULL (All Employees)');
    PRINT '----------------------------------------------';

    /*========================================================
      STEP 1: Load raw data into #WideStaging (no truncation)
    ========================================================*/
    DROP TABLE IF EXISTS #WideStaging;
    DROP TABLE IF EXISTS #Staging;

    PRINT 'STEP 1: Loading data into #WideStaging (source proc)...';

    -- Create staging tables based on target schema
    SELECT TOP (0) *
    INTO #Staging
    FROM HRMS.dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test;

    SELECT TOP (0) *
    INTO #WideStaging
    FROM HRMS.dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test;

    -- Widen only the problematic column
    ALTER TABLE #WideStaging ALTER COLUMN [Location] NVARCHAR(MAX);

    -- Load from source proc into wide table
    INSERT INTO #WideStaging
    (
        EmpAttendanceId, EmployeeId, EmployeeName, ECode, AttendanceDate,
        Machine_Type, DesignationName, LocationName, STCode,
        DepartmentName, ShiftName, ShiftStartTime, ShiftEndTime,
        IsHoliday, HolidayName, PunchIn, PunchOut,
        Punch1, Punch2, Punch3, Punch4, Punch5, Punch6,
        Punch7, Punch8, Punch9, Punch10, Punch11, Punch12,
        ValidPunchCount, RegularizePunchIn, RegularizePuncOut,
        IsRegularize, IsOnLeave, TotalWorkingMinutes,
        LateMinutes, EarlyMinutes, Status,
        TotalWorkingDays, TotalMonthlyWorkingHours,
        Location,PunchSource
    )
    EXEC dbo.usp_GetMonthlyPunchesRange_Optimized_new_3
         @FromDate = @FromDate,
         @ToDate   = @ToDate,
         @ECode    = @ECode;

    PRINT 'STEP 1A Completed. Wide Rows Loaded: ' + CAST(@@ROWCOUNT AS VARCHAR(20));

    -- Copy into #Staging with trimming to fit target schema
    PRINT 'STEP 1B: Copying into #Staging with trimming...';

    INSERT INTO #Staging
    SELECT
        EmpAttendanceId, EmployeeId, EmployeeName, ECode, AttendanceDate,
        Machine_Type, DesignationName, LocationName, STCode,
        DepartmentName, ShiftName, ShiftStartTime, ShiftEndTime,
        IsHoliday, HolidayName, PunchIn, PunchOut,
        Punch1, Punch2, Punch3, Punch4, Punch5, Punch6,
        Punch7, Punch8, Punch9, Punch10, Punch11, Punch12,
        ValidPunchCount, RegularizePunchIn, RegularizePuncOut,
        IsRegularize, IsOnLeave, TotalWorkingMinutes,
        LateMinutes, EarlyMinutes, Status,
        TotalWorkingDays, TotalMonthlyWorkingHours,
        LEFT([Location], 51) AS [Location],PunchSource
    FROM #WideStaging;

    PRINT 'STEP 1B Completed. Rows in #Staging: ' + CAST(@@ROWCOUNT AS VARCHAR(20));

    /*========================================================
      STEP 2: Deduplicate
    ========================================================*/
    DROP TABLE IF EXISTS #Staging_Final;

    PRINT 'STEP 2: Deduplicating staging data...';

    ;WITH Deduped AS
    (
        SELECT *,
               ROW_NUMBER() OVER
               (
                   PARTITION BY ECode, AttendanceDate
                   ORDER BY PunchIn DESC
               ) AS rn
        FROM #Staging
    )
    SELECT *
    INTO #Staging_Final
    FROM Deduped
    WHERE rn = 1;

    PRINT 'STEP 2 Completed. Deduped Rows: ' + CAST(@@ROWCOUNT AS VARCHAR(20));

    /*========================================================
      STEP 3: Index for MERGE performance
    ========================================================*/
    CREATE CLUSTERED INDEX IX_Staging_Final
        ON #Staging_Final (ECode, AttendanceDate);

    /*========================================================
      STEP 4: MERGE
    ========================================================*/
    PRINT 'STEP 3: Starting MERGE operation...';

    MERGE HRMS.dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test WITH (HOLDLOCK) AS T
    USING #Staging_Final AS S
        ON T.ECode = S.ECode
       AND T.AttendanceDate = S.AttendanceDate

    WHEN MATCHED THEN
        UPDATE SET
            T.EmployeeId               = S.EmployeeId,
            T.EmployeeName             = S.EmployeeName,
            T.Machine_Type             = S.Machine_Type,
            T.DesignationName          = S.DesignationName,
            T.LocationName             = S.LocationName,
            T.STCode                   = S.STCode,
            T.DepartmentName           = S.DepartmentName,
            T.ShiftName                = S.ShiftName,
            T.ShiftStartTime           = S.ShiftStartTime,
            T.ShiftEndTime             = S.ShiftEndTime,
            T.IsHoliday                = S.IsHoliday,
            T.HolidayName              = S.HolidayName,
            T.PunchIn                  = S.PunchIn,
            T.PunchOut                 = S.PunchOut,
            T.Punch1                   = S.Punch1,
            T.Punch2                   = S.Punch2,
            T.Punch3                   = S.Punch3,
            T.Punch4                   = S.Punch4,
            T.Punch5                   = S.Punch5,
            T.Punch6                   = S.Punch6,
            T.Punch7                   = S.Punch7,
            T.Punch8                   = S.Punch8,
            T.Punch9                   = S.Punch9,
            T.Punch10                  = S.Punch10,
            T.Punch11                  = S.Punch11,
            T.Punch12                  = S.Punch12,
            T.ValidPunchCount          = S.ValidPunchCount,
            T.RegularizePunchIn        = S.RegularizePunchIn,
            T.RegularizePuncOut        = S.RegularizePuncOut,
            T.IsRegularize             = S.IsRegularize,
            T.IsOnLeave                = S.IsOnLeave,
            T.TotalWorkingMinutes      = S.TotalWorkingMinutes,
            T.LateMinutes              = S.LateMinutes,
            T.EarlyMinutes             = S.EarlyMinutes,
            T.Status                   = S.Status,
            T.TotalWorkingDays         = S.TotalWorkingDays,
            T.TotalMonthlyWorkingHours = S.TotalMonthlyWorkingHours,
            T.[Location]               = S.[Location],
			t.PunchSource=s.PunchSource

    WHEN NOT MATCHED BY TARGET THEN
        INSERT
        (
            EmpAttendanceId, EmployeeId, EmployeeName, ECode, AttendanceDate,
            Machine_Type, DesignationName, LocationName, STCode,
            DepartmentName, ShiftName, ShiftStartTime, ShiftEndTime,
            IsHoliday, HolidayName, PunchIn, PunchOut,
            Punch1, Punch2, Punch3, Punch4, Punch5, Punch6,
            Punch7, Punch8, Punch9, Punch10, Punch11, Punch12,
            ValidPunchCount, RegularizePunchIn, RegularizePuncOut,
            IsRegularize, IsOnLeave, TotalWorkingMinutes,
            LateMinutes, EarlyMinutes, Status,
            TotalWorkingDays, TotalMonthlyWorkingHours,
            [Location]
        )
        VALUES
        (
            S.EmpAttendanceId, S.EmployeeId, S.EmployeeName, S.ECode, S.AttendanceDate,
            S.Machine_Type, S.DesignationName, S.LocationName, S.STCode,
            S.DepartmentName, S.ShiftName, S.ShiftStartTime, S.ShiftEndTime,
            S.IsHoliday, S.HolidayName, S.PunchIn, S.PunchOut,
            S.Punch1, S.Punch2, S.Punch3, S.Punch4, S.Punch5, S.Punch6,
            S.Punch7, S.Punch8, S.Punch9, S.Punch10, S.Punch11, S.Punch12,
            S.ValidPunchCount, S.RegularizePunchIn, S.RegularizePuncOut,
            S.IsRegularize, S.IsOnLeave, S.TotalWorkingMinutes,
            S.LateMinutes, S.EarlyMinutes, S.Status,
            S.TotalWorkingDays, S.TotalMonthlyWorkingHours,
            S.[Location]
        );

    PRINT 'STEP 3 Completed: MERGE Finished.';

    /*========================================================
      CLEANUP
    ========================================================*/
    DROP TABLE IF EXISTS #WideStaging;
    DROP TABLE IF EXISTS #Staging;
    DROP TABLE IF EXISTS #Staging_Final;

    PRINT '----------------------------------------------';
    PRINT 'usp_MergeMonthlyPunchesRange_Optimized COMPLETED at '
          + CONVERT(VARCHAR(30), GETDATE(), 120);
    PRINT '----------------------------------------------';
END;


