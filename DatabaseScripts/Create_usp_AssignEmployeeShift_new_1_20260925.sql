/*
    usp_AssignEmployeeShift_new_1   -   Emp Shift Alignment overlap fix
    ===========================================================================
    NEW OBJECT. dbo.usp_AssignEmployeeShift is NOT altered, dropped or touched.
    Nothing is deleted or truncated. Generated from the live prod definition of
    usp_AssignEmployeeShift captured 2026-09-25 (its CREATE header was verified
    to name that same object first); only the close-previous-row step differs.

    THE BUG
    -------
    Assigning a shift closed the previous open-ended row with:

        AND h.EffectiveFrom < @EffectiveFrom

    i.e. it only closed rows that START EARLIER than the new one. Assign a shift
    BACKDATED before an already-open row and that filter matches nothing, so the
    old row is never closed and the employee ends up with two open-ended rows.

    Consequences:
      * both rows render "Current" in Shift History - ResolveShiftStatus calls
        anything with EffectiveTo NULL and EffectiveFrom <= today "Current"
      * the two rows claim the same dates with DIFFERENT timings, so attendance
        late/early minutes for those dates depend on which row is picked

    Confirmed on prod 2026-09-25 - 6 employees affected:
        V00498, V05641, V07071, V44315, V53607, V56947

    THE FIX
    -------
    Close EVERY open-ended row for the employee, not just earlier-starting ones.
    For a row that starts on/after the new EffectiveFrom, setting
    EffectiveTo = @EffectiveFrom - 1 would produce EffectiveTo < EffectiveFrom
    (an inverted range), so collapse it to its own EffectiveFrom instead: fully
    superseded, still a valid window, still auditable.

    Everything else is unchanged - the same-day UPDATE branch, the closed-range
    override behaviour (a row with an EffectiveTo still does not permanently
    close the prior one), the tblEmployee.ShiftID apply step, and the
    transaction/THROW handling.

    TO PUT IT LIVE the application must call this name instead of
    usp_AssignEmployeeShift. The old proc stays in place, so reverting is a
    one-word change.
*/
CREATE OR ALTER PROCEDURE dbo.usp_AssignEmployeeShift_new_1
    @EmployeeId    INT,
    @ShiftId       INT,
    @EffectiveFrom DATE,
    @EffectiveTo   DATE          = NULL,
    @AssignedBy    NVARCHAR(50)  = NULL,
    @Remarks       NVARCHAR(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @EffectiveTo IS NOT NULL AND @EffectiveTo < @EffectiveFrom
    BEGIN
        ;THROW 50001, 'EffectiveTo cannot be earlier than EffectiveFrom.', 1;
    END

    DECLARE @Today DATE = CAST(GETDATE() AS DATE);

    BEGIN TRY
        BEGIN TRAN;

        /*====================================================
          CASE 1: Same day assignment â†’ UPDATE ONLY
        ====================================================*/
        IF EXISTS (
            SELECT 1
            FROM dbo.EmployeeShiftHistory
            WHERE EmployeeId = @EmployeeId
              AND EffectiveFrom = @EffectiveFrom
        )
        BEGIN
            UPDATE dbo.EmployeeShiftHistory
               SET ShiftId      = @ShiftId,
                   EffectiveTo  = @EffectiveTo,
                   AssignedBy   = @AssignedBy,
                   Remarks      = @Remarks,
                   AppliedOn    = SYSUTCDATETIME()
             WHERE EmployeeId    = @EmployeeId
               AND EffectiveFrom = @EffectiveFrom;
        END
        ELSE
        BEGIN
            /*================================================
              CASE 2: New row â†’ insert.
              Only permanently close the prior open-ended row
              when the NEW row is also open-ended. For a closed-
              range override, the prior row stays open so it
              resumes after @EffectiveTo passes.
            ================================================*/
            IF @EffectiveTo IS NULL
            BEGIN
                                /* FIX (2026-09-25): the old version carried
                       AND h.EffectiveFrom < @EffectiveFrom
                   so it only closed rows that START EARLIER than the new one.
                   A BACKDATED assignment (new EffectiveFrom before an already-open
                   row) therefore matched nothing, closed nothing, and left TWO
                   open-ended rows - both of which read "Current" on screen, and
                   both of which claim the same dates for attendance timing.

                   Real case: V53607 got General Shift 1 from 08-09 (open), then on
                   25-09 was given Flexible Shift from 01-09. 08-09 < 01-09 is false,
                   so the 08-09 row stayed open. 6 employees are in this state.

                   Now: close EVERY open row. When the open row starts on or after
                   the new EffectiveFrom, DATEADD(DAY,-1,@EffectiveFrom) would put
                   EffectiveTo BEFORE its own EffectiveFrom (an inverted range), so
                   collapse it to its own start date instead - it is fully superseded
                   and keeps a valid one-day window for audit. The new row is not
                   closed by itself: it is inserted after this statement. */
                UPDATE h
                   SET h.EffectiveTo =
                         CASE WHEN h.EffectiveFrom >= @EffectiveFrom
                              THEN h.EffectiveFrom
                              ELSE DATEADD(DAY, -1, @EffectiveFrom)
                         END
                FROM dbo.EmployeeShiftHistory h
                WHERE h.EmployeeId = @EmployeeId
                  AND h.EffectiveTo IS NULL;
            END

            INSERT INTO dbo.EmployeeShiftHistory
            (EmployeeId, ShiftId, EffectiveFrom, EffectiveTo, AssignedBy, Remarks)
            VALUES
            (@EmployeeId, @ShiftId, @EffectiveFrom, @EffectiveTo, @AssignedBy, @Remarks);
        END

        /*====================================================
          Apply immediately if effective today or earlier
          (and not already past its EffectiveTo).
        ====================================================*/
        IF (@EffectiveFrom <= @Today
            AND (@EffectiveTo IS NULL OR @EffectiveTo >= @Today))
        BEGIN
            UPDATE dbo.tblEmployee
               SET ShiftID = @ShiftId
             WHERE EmployeeId = @EmployeeId;

            UPDATE dbo.EmployeeShiftHistory
               SET AppliedOn = SYSUTCDATETIME()
             WHERE EmployeeId    = @EmployeeId
               AND EffectiveFrom = @EffectiveFrom;
        END

        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK;

        THROW;
    END CATCH
END;


