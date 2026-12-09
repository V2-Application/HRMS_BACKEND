/*
    Create_prc_runecode_iterate_New_Dev_NotLocationWise_VOnly_20261201.sql
    PROD: APPLIED 01-Dec-2026 08:27 on 192.168.151.28\hrms / HRMS (create-only; stored text verified;
          original prc_runecode_iterate_New_Dev_NotLocationWise unchanged, modify_date 2026-03-26).

    NEW procedure dbo.prc_runecode_iterate_New_Dev_NotLocationWise_VOnly
    = PAN-INDIA salary run for ecodes starting with 'V' only.

    It is a copy of dbo.prc_runecode_iterate_New_Dev_NotLocationWise (the normal pan-India run)
    with ONE functional difference: the employee cursor only picks Ecode LIKE 'V%'
    (also when @EmployeeIds is passed - non-V ecodes in the list are ignored and named in the message).
    Same selection otherwise:
        active employees, or inactive with TOTAL_PRESENT > 0 this month,
        having an EMpAttendanceMaster row for @MonthKey,
        store STCode <> @STCode   (@STCode = the store EXCLUDED, normally 'VWW01').
    Same called procs (usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev,
    prc_runecode_iterate_wrapper_PT_LWF_Dev, prc_snapshot_vw_emp_attendance_Dev) and the same
    skip rule (latest snapshot SalaryStatus in 0/-1/5 or none, and TOTAL_PRESENT > 0).
    Output message also states how many were processed.

    The original procedure is NOT touched. Create-only: aborts if the name already exists.

    ROLLBACK:  DROP PROCEDURE dbo.prc_runecode_iterate_New_Dev_NotLocationWise_VOnly;   -- only this new proc

    USAGE (run in SSMS on prod):
        DECLARE @return_value INT, @SkippedEcodesMsg NVARCHAR(MAX);
        EXEC @return_value = dbo.prc_runecode_iterate_New_Dev_NotLocationWise_VOnly
                @MonthKey = N'Nov-26', @STCode = N'VWW01', @EmployeeIds = NULL,
                @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;
        SELECT @SkippedEcodesMsg AS SkippedEcodesMsg, @return_value AS ReturnValue;
*/
IF OBJECT_ID('dbo.prc_runecode_iterate_New_Dev_NotLocationWise_VOnly', 'P') IS NOT NULL
BEGIN
    RAISERROR('dbo.prc_runecode_iterate_New_Dev_NotLocationWise_VOnly already exists -- nothing changed.', 16, 1);
    SET NOEXEC ON;
END
GO

CREATE PROCEDURE dbo.prc_runecode_iterate_New_Dev_NotLocationWise_VOnly
    @MonthKey NVARCHAR(7),                    -- e.g. 'Nov-26'
    @STCode NVARCHAR(7),                      -- store EXCLUDED from the run, normally 'VWW01'
    @EmployeeIds NVARCHAR(MAX) = NULL,        -- optional, e.g. 'V20322,V20323' (non-V ignored)
    @SkippedEcodesMsg NVARCHAR(MAX) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @EmployeeId NVARCHAR(20);
    DECLARE @BatchNo INT;
    DECLARE @SkippedEcodes NVARCHAR(MAX) = N'';
    DECLARE @IgnoredNonV NVARCHAR(MAX) = N'';
    DECLARE @ProcessedCount INT = 0;

    IF CURSOR_STATUS('local', 'cur') >= -1
    BEGIN
        BEGIN TRY CLOSE cur; END TRY BEGIN CATCH END CATCH;
        BEGIN TRY DEALLOCATE cur; END TRY BEGIN CATCH END CATCH;
    END

    -- New batch number
    SELECT @BatchNo = ISNULL(MAX(BatchNo), 0) + 1 FROM EmpAttendanceViewSnapshot;
    PRINT 'New Batch Number: ' + CAST(@BatchNo AS NVARCHAR(10));

    -- Employee list (if passed)
    DECLARE @EmployeeTable TABLE (Ecode NVARCHAR(20));
    IF @EmployeeIds IS NOT NULL
    BEGIN
        INSERT INTO @EmployeeTable (Ecode)
        SELECT TRIM(value) FROM STRING_SPLIT(@EmployeeIds, ',') WHERE TRIM(value) <> '';

        SELECT @IgnoredNonV = STRING_AGG(Ecode, ',') FROM @EmployeeTable WHERE Ecode NOT LIKE 'V%';
        SET @IgnoredNonV = ISNULL(@IgnoredNonV, N'');
    END

    -- Same as the normal pan-India run
    EXEC usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev @MonthKey, NULL;

    -- Employees: same rule as prc_runecode_iterate_New_Dev_NotLocationWise + V ecodes only
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT a.Ecode
    FROM tblEmployee AS a
    LEFT JOIN EMpAttendanceMaster AS b
        ON b.E_CODE = a.Ecode
       AND b.[MONTH] = @MonthKey
    LEFT JOIN tblLocation c ON c.LocationId = a.LocationId
    WHERE a.Ecode LIKE 'V%'
      AND b.[MONTH] = @MonthKey
      AND c.STCode <> @STCode
      AND (
            (@EmployeeIds IS NULL
             AND ((b.TOTAL_PRESENT > 0 AND a.IsActive = 0) OR a.IsActive = 1))
         OR (@EmployeeIds IS NOT NULL
             AND a.Ecode IN (SELECT Ecode FROM @EmployeeTable))
          );

    OPEN cur;
    FETCH NEXT FROM cur INTO @EmployeeId;

    WHILE @@FETCH_STATUS = 0
    BEGIN
        DECLARE @ExistsInSnapshot BIT = 0;

        SELECT @ExistsInSnapshot =
          CASE
            WHEN NOT EXISTS (SELECT 1 FROM EmpAttendanceViewSnapshot
                             WHERE Ecode = @EmployeeId AND [Month] = @MonthKey)
              OR EXISTS (SELECT 1 FROM (SELECT TOP (1) SalaryStatus
                                        FROM EmpAttendanceViewSnapshot
                                        WHERE Ecode = @EmployeeId AND [Month] = @MonthKey
                                        ORDER BY ID DESC) t
                         WHERE t.SalaryStatus IN (0, -1, 5))
            THEN 1 ELSE 0
          END;

        DECLARE @totalattendance DECIMAL(18,2) = NULL;
        SELECT @totalattendance = TOTAL_PRESENT FROM EmpAttendanceMaster
        WHERE E_CODE = @EmployeeId AND [MONTH] = @MonthKey;

        IF (@ExistsInSnapshot = 1 AND @totalattendance > 0)
        BEGIN
            PRINT 'Processing salary for Ecode: ' + @EmployeeId;
            EXEC dbo.prc_runecode_iterate_wrapper_PT_LWF_Dev @EmployeeId, @MonthKey;
            EXEC dbo.prc_snapshot_vw_emp_attendance_Dev @EmployeeId, @MonthKey, @BatchNo;
            SET @ProcessedCount = @ProcessedCount + 1;
        END
        ELSE
        BEGIN
            PRINT 'Skipping ' + @EmployeeId + ' - salary already processed or no attendance.';
            SET @SkippedEcodes = @SkippedEcodes
                + CASE WHEN LEN(@SkippedEcodes) > 0 THEN ',' ELSE '' END + @EmployeeId;
        END

        FETCH NEXT FROM cur INTO @EmployeeId;
    END

    CLOSE cur;
    DEALLOCATE cur;

    -- Output message (always says how many were processed)
    IF @ProcessedCount = 0
        SET @SkippedEcodesMsg = 'NOTHING PROCESSED - 0 V ecodes processed for ' + @MonthKey
            + ' (excluding store ' + @STCode + '). No snapshot rows were written.';
    ELSE
        SET @SkippedEcodesMsg = 'Processed ' + CAST(@ProcessedCount AS NVARCHAR(10))
            + ' V ecode(s) pan India into batch ' + CAST(@BatchNo AS NVARCHAR(10))
            + ' for ' + @MonthKey + ' (excluding store ' + @STCode + ').';

    IF LEN(@SkippedEcodes) > 0
        SET @SkippedEcodesMsg = @SkippedEcodesMsg
            + ' Not processed (already processed or no attendance): ' + @SkippedEcodes + '.';

    IF LEN(@IgnoredNonV) > 0
        SET @SkippedEcodesMsg = @SkippedEcodesMsg
            + ' Ignored (not V ecodes): ' + @IgnoredNonV + '.';
END
GO

SET NOEXEC OFF;
GO
