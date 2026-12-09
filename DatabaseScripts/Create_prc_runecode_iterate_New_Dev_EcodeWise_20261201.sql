/*
    Create_prc_runecode_iterate_New_Dev_EcodeWise_20261201.sql
    PROD: APPLIED 01-Dec-2026 08:44 on 192.168.151.28\hrms / HRMS (create-only; stored text verified;
          original prc_runecode_iterate_New_Dev unchanged). DEV: created + tested 01-Dec (JUN-26, V47932 -> batch 6955).

    NEW procedure dbo.prc_runecode_iterate_New_Dev_EcodeWise
    = salary run for ONLY the ecodes you pass (any ecode, V or not, any store).

    Differences from prc_runecode_iterate_New_Dev (which is NOT touched):
      - @EmployeeIds is REQUIRED - it never falls back to "everyone".
      - Attendance merge (usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev) runs per passed
        ecode only, instead of for the whole company - much faster for a few ecodes.
      - Each ecode gets its own outcome; one failing ecode does not stop the rest.
    Same salary procs (prc_runecode_iterate_wrapper_PT_LWF_Dev, prc_snapshot_vw_emp_attendance_Dev)
    and the same skip rule (latest snapshot SalaryStatus in 0/-1/5 or none, and TOTAL_PRESENT > 0).

    Outcomes per ecode: PROCESSED | NOT FOUND | NO ATTENDANCE | ALREADY PROCESSED | ERROR

    ROLLBACK:  DROP PROCEDURE dbo.prc_runecode_iterate_New_Dev_EcodeWise;   -- only this new proc

    USAGE:
        DECLARE @return_value INT, @SkippedEcodesMsg NVARCHAR(MAX);
        EXEC @return_value = dbo.prc_runecode_iterate_New_Dev_EcodeWise
                @MonthKey = N'Nov-26', @EmployeeIds = N'V51190,V56951',
                @SkippedEcodesMsg = @SkippedEcodesMsg OUTPUT;
        SELECT @SkippedEcodesMsg AS SkippedEcodesMsg, @return_value AS ReturnValue;
*/
IF OBJECT_ID('dbo.prc_runecode_iterate_New_Dev_EcodeWise', 'P') IS NOT NULL
BEGIN
    RAISERROR('dbo.prc_runecode_iterate_New_Dev_EcodeWise already exists -- nothing changed.', 16, 1);
    SET NOEXEC ON;
END
GO

CREATE PROCEDURE dbo.prc_runecode_iterate_New_Dev_EcodeWise
    @MonthKey NVARCHAR(7),                   -- e.g. 'Nov-26'
    @EmployeeIds NVARCHAR(MAX),              -- REQUIRED, e.g. 'V51190,V56951,CT00011'
    @SkippedEcodesMsg NVARCHAR(MAX) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET @MonthKey = LTRIM(RTRIM(@MonthKey));

    IF @MonthKey IS NULL OR @MonthKey = N''
    BEGIN
        SET @SkippedEcodesMsg = N'NOTHING PROCESSED - @MonthKey is required (e.g. ''Nov-26'').';
        RETURN 1;
    END
    IF @EmployeeIds IS NULL OR LTRIM(RTRIM(@EmployeeIds)) = N''
    BEGIN
        SET @SkippedEcodesMsg = N'NOTHING PROCESSED - @EmployeeIds is required (e.g. ''V51190,V56951'').';
        RETURN 1;
    END

    -- Ecodes: split, trim, drop blanks and duplicates, keep typed order
    DECLARE @Ecodes TABLE (Seq INT IDENTITY(1,1) PRIMARY KEY, Ecode NVARCHAR(50) NOT NULL);
    ;WITH s AS (
        SELECT Ecode = LTRIM(RTRIM(value)), Ord = ROW_NUMBER() OVER (ORDER BY (SELECT NULL))
        FROM STRING_SPLIT(@EmployeeIds, ',') WHERE LTRIM(RTRIM(value)) <> N''
    ), d AS (SELECT Ecode, Ord = MIN(Ord) FROM s GROUP BY Ecode)
    INSERT INTO @Ecodes (Ecode) SELECT Ecode FROM d ORDER BY Ord;

    IF NOT EXISTS (SELECT 1 FROM @Ecodes)
    BEGIN
        SET @SkippedEcodesMsg = N'NOTHING PROCESSED - @EmployeeIds contained no usable ecode.';
        RETURN 1;
    END

    DECLARE @Result TABLE (Seq INT, Ecode NVARCHAR(50), Outcome NVARCHAR(20),
                           TotalPresent DECIMAL(18,2) NULL, [Message] NVARCHAR(4000) NULL);

    DECLARE @BatchNo INT;
    SELECT @BatchNo = ISNULL(MAX(BatchNo), 0) + 1 FROM EmpAttendanceViewSnapshot;
    PRINT 'New Batch Number: ' + CAST(@BatchNo AS NVARCHAR(10));

    DECLARE @Seq INT, @Ecode NVARCHAR(50), @Allowed BIT, @Present DECIMAL(18,2);

    DECLARE curE CURSOR LOCAL FAST_FORWARD FOR SELECT Seq, Ecode FROM @Ecodes ORDER BY Seq;
    OPEN curE;
    FETCH NEXT FROM curE INTO @Seq, @Ecode;

    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @Present = NULL; SET @Allowed = 0;

        IF NOT EXISTS (SELECT 1 FROM tblEmployee WHERE Ecode = @Ecode)
        BEGIN
            INSERT INTO @Result VALUES (@Seq, @Ecode, N'NOT FOUND', NULL, N'No employee with this ecode.');
        END
        ELSE
        BEGIN
            BEGIN TRY
                -- refresh this ecode's attendance for the month only
                EXEC dbo.usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev @MonthKey, @Ecode;

                SELECT @Present = TOTAL_PRESENT FROM EmpAttendanceMaster
                WHERE E_CODE = @Ecode AND [MONTH] = @MonthKey;

                SELECT @Allowed =
                  CASE
                    WHEN NOT EXISTS (SELECT 1 FROM EmpAttendanceViewSnapshot
                                     WHERE Ecode = @Ecode AND [Month] = @MonthKey)
                      OR EXISTS (SELECT 1 FROM (SELECT TOP (1) SalaryStatus
                                                FROM EmpAttendanceViewSnapshot
                                                WHERE Ecode = @Ecode AND [Month] = @MonthKey
                                                ORDER BY ID DESC) t
                                 WHERE t.SalaryStatus IN (0, -1, 5))
                    THEN 1 ELSE 0
                  END;

                IF ISNULL(@Present, 0) <= 0
                    INSERT INTO @Result VALUES (@Seq, @Ecode, N'NO ATTENDANCE', @Present,
                        N'No attendance (TOTAL_PRESENT > 0) in EmpAttendanceMaster for ' + @MonthKey + N'.');
                ELSE IF @Allowed = 0
                    INSERT INTO @Result VALUES (@Seq, @Ecode, N'ALREADY PROCESSED', @Present,
                        N'Latest snapshot SalaryStatus is not 0/-1/5 - salary already processed.');
                ELSE
                BEGIN
                    PRINT 'Processing salary for Ecode: ' + @Ecode;
                    EXEC dbo.prc_runecode_iterate_wrapper_PT_LWF_Dev @Ecode, @MonthKey;
                    EXEC dbo.prc_snapshot_vw_emp_attendance_Dev @Ecode, @MonthKey, @BatchNo;
                    INSERT INTO @Result VALUES (@Seq, @Ecode, N'PROCESSED', @Present,
                        N'Batch ' + CAST(@BatchNo AS NVARCHAR(10)) + N'.');
                END
            END TRY
            BEGIN CATCH
                IF @@TRANCOUNT > 0 AND XACT_STATE() = -1 ROLLBACK;
                INSERT INTO @Result VALUES (@Seq, @Ecode, N'ERROR', @Present,
                    N'ERROR ' + CAST(ERROR_NUMBER() AS NVARCHAR(10)) + N' at line '
                  + CAST(ERROR_LINE() AS NVARCHAR(10)) + N': ' + LEFT(ERROR_MESSAGE(), 3500));
            END CATCH
        END

        FETCH NEXT FROM curE INTO @Seq, @Ecode;
    END

    CLOSE curE;
    DEALLOCATE curE;

    -- Summary message
    DECLARE @Done INT, @Total INT;
    SELECT @Total = COUNT(*), @Done = SUM(CASE WHEN Outcome = N'PROCESSED' THEN 1 ELSE 0 END) FROM @Result;

    SET @SkippedEcodesMsg =
        CASE WHEN ISNULL(@Done, 0) = 0
             THEN N'NOTHING PROCESSED for ' + @MonthKey + N' - 0 of ' + CAST(@Total AS NVARCHAR(10)) + N' ecode(s).'
             ELSE N'Processed ' + CAST(@Done AS NVARCHAR(10)) + N' of ' + CAST(@Total AS NVARCHAR(10))
                + N' ecode(s) into batch ' + CAST(@BatchNo AS NVARCHAR(10)) + N' for ' + @MonthKey + N'.'
        END;

    SELECT @SkippedEcodesMsg = @SkippedEcodesMsg + N' ' + o.Outcome + N': ' + o.List + N'.'
    FROM (SELECT Outcome, List = STRING_AGG(CAST(Ecode AS NVARCHAR(MAX)), N',') WITHIN GROUP (ORDER BY Seq)
          FROM @Result WHERE Outcome <> N'PROCESSED' GROUP BY Outcome) o;

    -- One row per ecode
    SELECT Seq, Ecode, Outcome, TotalPresent, [Message] FROM @Result ORDER BY Seq;

    RETURN CASE WHEN ISNULL(@Done, 0) = @Total THEN 0 ELSE 1 END;
END
GO

SET NOEXEC OFF;
GO
