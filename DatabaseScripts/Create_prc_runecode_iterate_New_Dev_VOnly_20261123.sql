/*
    PROD: APPLIED 25-Nov-2026 10:35 on 192.168.151.28\hrms / HRMS (verified from prod; create-only, nothing existing changed).
    Create_prc_runecode_iterate_New_Dev_VOnly_20261123.sql

    NEW procedure dbo.prc_runecode_iterate_New_Dev_VOnly -- salary run for ecodes starting
    with 'V' only. It is a copy of dbo.prc_runecode_iterate_New_Dev (the proc the app's
    Salary Recalculate screen calls) with ONE functional difference: the employee cursor
    only picks ecodes LIKE 'V%'. Any non-V ecode passed in @EmployeeIds is ignored and
    listed in the output message.

    The original prc_runecode_iterate_New_Dev is NOT touched. Same parameters, same
    called procs (usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev,
    prc_runecode_iterate_wrapper_PT_LWF_Dev, prc_snapshot_vw_emp_attendance_Dev),
    same skip rules (SalaryStatus / ReturnByBank / TOTAL_PRESENT > 0).

    Usage
        DECLARE @msg NVARCHAR(MAX);
        EXEC dbo.prc_runecode_iterate_New_Dev_VOnly @MonthKey = 'Nov-26', @EmployeeIds = NULL, @SkippedEcodesMsg = @msg OUTPUT;
        SELECT @msg;

    Note: like the original, usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev is called
    with @EmployeeIds = NULL, i.e. the attendance merge for the month runs for everyone.

    ROLLBACK
        DROP PROCEDURE dbo.prc_runecode_iterate_New_Dev_VOnly;   -- only this new proc
*/
IF OBJECT_ID('dbo.prc_runecode_iterate_New_Dev_VOnly', 'P') IS NOT NULL
BEGIN
    RAISERROR('dbo.prc_runecode_iterate_New_Dev_VOnly already exists -- nothing changed.', 16, 1);
    SET NOEXEC ON;
END
GO

CREATE PROCEDURE dbo.prc_runecode_iterate_New_Dev_VOnly
    @MonthKey NVARCHAR(7),                       -- Example: 'Nov-26'
    @EmployeeIds NVARCHAR(MAX) = NULL,           -- Example: 'V20322,V20323' (non-V ecodes are ignored)
    @SkippedEcodesMsg NVARCHAR(MAX) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @EmployeeId NVARCHAR(20);
    DECLARE @BatchNo INT;
    DECLARE @SkippedEcodes NVARCHAR(MAX) = N'';
    DECLARE @IgnoredNonV NVARCHAR(MAX) = N'';
    DECLARE @ProcessedCount INT = 0;

    EXEC usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev @MonthKey, NULL;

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

    -- V ecodes only
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT a.Ecode
    FROM tblEmployee AS a
    LEFT JOIN EMpAttendanceMaster AS b
        ON b.E_CODE = a.Ecode
       AND b.[MONTH] = @MonthKey
    WHERE a.Ecode LIKE 'V%'
      AND b.[MONTH] = @MonthKey
      AND (
            (@EmployeeIds IS NULL AND b.TOTAL_PRESENT > 0)
         OR (@EmployeeIds IS NOT NULL AND a.Ecode IN (SELECT Ecode FROM @EmployeeTable))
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
            PRINT 'Skipping ' + @EmployeeId + ' - salary already processed and not in ReturnByBank.';
            SET @SkippedEcodes = @SkippedEcodes
                + CASE WHEN LEN(@SkippedEcodes) > 0 THEN ',' ELSE '' END + @EmployeeId;
        END

        FETCH NEXT FROM cur INTO @EmployeeId;
    END

    CLOSE cur;
    DEALLOCATE cur;

    -- Output message
    DECLARE @Requested INT = 0;
    SELECT @Requested = COUNT(*) FROM @EmployeeTable;

    IF @ProcessedCount = 0
        SET @SkippedEcodesMsg =
              'NOTHING PROCESSED - 0 V-ecode employees matched for month ' + @MonthKey + '. '
            + CASE WHEN @Requested > 0
                   THEN 'Requested ' + CAST(@Requested AS NVARCHAR(10))
                        + ' ecode(s) but none matched. Only ecodes starting with V are run; check they exist '
                        + 'and have attendance (TOTAL_PRESENT > 0) in EMpAttendanceMaster for ' + @MonthKey + '. '
                   ELSE 'No V-ecode employee had attendance (TOTAL_PRESENT > 0) for ' + @MonthKey + '. '
              END
            + 'No snapshot rows were written and no salary was calculated.';
    ELSE IF LEN(@SkippedEcodes) > 0
        SET @SkippedEcodesMsg =
              'Processed ' + CAST(@ProcessedCount AS NVARCHAR(10)) + ' V-ecode employee(s) into batch '
            + CAST(@BatchNo AS NVARCHAR(10)) + '. '
            + 'Salary not processed for these Ecode(s): ' + @SkippedEcodes
            + ' as Salary already processed and not in ReturnByBank';
    ELSE
        SET @SkippedEcodesMsg =
              'Processed ' + CAST(@ProcessedCount AS NVARCHAR(10)) + ' V-ecode employee(s) successfully into batch '
            + CAST(@BatchNo AS NVARCHAR(10)) + ' for month ' + @MonthKey + '.';

    IF LEN(@IgnoredNonV) > 0
        SET @SkippedEcodesMsg = @SkippedEcodesMsg
            + ' Ignored (not V ecodes): ' + @IgnoredNonV + '.';
END
GO

SET NOEXEC OFF;
GO
