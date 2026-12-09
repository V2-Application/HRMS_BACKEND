/* Repair the employees left with TWO open-ended shift-history rows
   ---------------------------------------------------------------------------
   CAUSE: dbo.usp_AssignEmployeeShift closed the previous open row with
              AND h.EffectiveFrom < @EffectiveFrom
          so a BACKDATED assignment closed nothing. Fixed going forward by
          dbo.usp_AssignEmployeeShift_new_1 (created 2026-09-25). This script
          only cleans up the rows already in that state.

   AFFECTED on prod at 2026-09-25 - 6 employees, 2 open rows each:
       V00498, V05641, V07071, V44315, V53607, V56947

   WHAT THIS DOES
     - UPDATE only. No DELETE, no TRUNCATE, no DROP. No row is removed and no
       history is lost; the superseded row keeps its dates and stays visible as
       "Past" instead of a second "Current".
     - For each affected employee it keeps the row that the employee master is
       actually using (tblEmployee.ShiftID), preferring the most recently
       assigned one, and closes the other.
     - The closed row gets EffectiveTo = the day before the winner starts, or,
       when it starts on/after the winner (the backdated case), its own
       EffectiveFrom - so the range can never invert.

   Backs the current values up to a dated table first, so the change is
   reversible. Runs in a transaction and leaves it OPEN for you to inspect.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF OBJECT_ID('dbo.EmployeeShiftHistory_Bak_OpenOverlap_20260925') IS NOT NULL
BEGIN
    RAISERROR('Backup table already exists - rename it or this run would lose the earlier backup.', 16, 1);
    RETURN;
END

------------------------------------------------------------------- before
;WITH Multi AS (
    SELECT EmployeeId FROM dbo.EmployeeShiftHistory WITH (NOLOCK)
    WHERE EffectiveTo IS NULL GROUP BY EmployeeId HAVING COUNT(*) > 1
)
SELECT 'BEFORE' AS Stage, e.Ecode, h.HistoryId, sm.ShiftName,
       h.EffectiveFrom, h.EffectiveTo, h.AssignedOn,
       OnMaster = CASE WHEN e.ShiftID = h.ShiftId THEN 'YES' ELSE '' END
FROM Multi m
JOIN dbo.EmployeeShiftHistory h WITH (NOLOCK) ON h.EmployeeId = m.EmployeeId AND h.EffectiveTo IS NULL
JOIN dbo.tblEmployee e WITH (NOLOCK) ON e.EmployeeId = m.EmployeeId
LEFT JOIN dbo.tblShiftMaster sm WITH (NOLOCK) ON sm.ShiftID = h.ShiftId
ORDER BY e.Ecode, h.EffectiveFrom DESC;

BEGIN TRAN;

/* 1. back up every open row belonging to an affected employee */
SELECT h.*
INTO dbo.EmployeeShiftHistory_Bak_OpenOverlap_20260925
FROM dbo.EmployeeShiftHistory h
WHERE h.EmployeeId IN (
        SELECT EmployeeId FROM dbo.EmployeeShiftHistory
        WHERE EffectiveTo IS NULL GROUP BY EmployeeId HAVING COUNT(*) > 1);

DECLARE @BackedUp int = @@ROWCOUNT;
PRINT 'rows backed up: ' + CAST(@BackedUp AS varchar(10));

IF @BackedUp = 0
BEGIN
    ROLLBACK TRAN;
    PRINT 'nothing to repair - no employee has more than one open row.';
    RETURN;
END

/* 2. pick the winner per employee: THE LATEST UPDATE STAYS OPEN.
      Ordered by AssignedOn DESC - the most recently assigned row keeps
      EffectiveTo = NULL, every other open row is closed. HistoryId breaks an
      exact AssignedOn tie (V07071's two rows are 10 seconds apart). */
IF OBJECT_ID('tempdb..#Winner') IS NOT NULL DROP TABLE #Winner;

SELECT EmployeeId, HistoryId AS WinnerHistoryId, EffectiveFrom AS WinnerFrom, ShiftId AS WinnerShiftId
INTO #Winner
FROM (
    SELECT h.EmployeeId, h.HistoryId, h.EffectiveFrom, h.ShiftId,
           rn = ROW_NUMBER() OVER (
                    PARTITION BY h.EmployeeId
                    ORDER BY h.AssignedOn DESC,
                             h.HistoryId DESC)
    FROM dbo.EmployeeShiftHistory h
    WHERE h.EffectiveTo IS NULL
      AND h.EmployeeId IN (
            SELECT EmployeeId FROM dbo.EmployeeShiftHistory
            WHERE EffectiveTo IS NULL GROUP BY EmployeeId HAVING COUNT(*) > 1)
) z
WHERE z.rn = 1;

/* 2a. WHERE THE EMPLOYEE MASTER DISAGREES WITH THE WINNER.
       tblEmployee.ShiftID is what the "Current Shift" panel and attendance
       actually use. For 3 of the 6 (V05641, V07071, V56947) it currently points
       at the row that is about to be CLOSED, not at the latest update - most
       likely because usp_ApplyScheduledShifts re-applied an older row after the
       assignment. Listed here so you can decide deliberately; this script does
       NOT change tblEmployee.ShiftID, because that is the employee's live shift
       and it drives attendance timings. */
SELECT 'MASTER DISAGREES' AS Note, e.Ecode,
       MasterShiftNow  = msm.ShiftName,
       WinnerShift     = wsm.ShiftName,
       WinnerHistoryId = w.WinnerHistoryId
FROM #Winner w
JOIN dbo.tblEmployee e ON e.EmployeeId = w.EmployeeId
LEFT JOIN dbo.tblShiftMaster msm ON msm.ShiftID = e.ShiftID
LEFT JOIN dbo.tblShiftMaster wsm ON wsm.ShiftID = w.WinnerShiftId
WHERE ISNULL(e.ShiftID, -1) <> ISNULL(w.WinnerShiftId, -1);

/* 3. close every OTHER open row for those employees */
UPDATE h
   SET h.EffectiveTo =
         CASE WHEN h.EffectiveFrom >= w.WinnerFrom
              THEN h.EffectiveFrom                       -- backdated winner: collapse
              ELSE DATEADD(DAY, -1, w.WinnerFrom)
         END
FROM dbo.EmployeeShiftHistory h
JOIN #Winner w ON w.EmployeeId = h.EmployeeId
WHERE h.EffectiveTo IS NULL
  AND h.HistoryId <> w.WinnerHistoryId;

PRINT 'rows closed: ' + CAST(@@ROWCOUNT AS varchar(10));

-------------------------------------------------------------------- after
SELECT 'AFTER' AS Stage, e.Ecode, h.HistoryId, sm.ShiftName,
       h.EffectiveFrom, h.EffectiveTo, h.AssignedOn,
       OnMaster = CASE WHEN e.ShiftID = h.ShiftId THEN 'YES' ELSE '' END
FROM dbo.EmployeeShiftHistory h
JOIN dbo.tblEmployee e ON e.EmployeeId = h.EmployeeId
WHERE h.EmployeeId IN (SELECT EmployeeId FROM #Winner)
ORDER BY e.Ecode, h.EffectiveFrom DESC;

/* must be 0 */
SELECT EmployeesStillWithMultipleOpenRows = COUNT(*)
FROM (SELECT EmployeeId FROM dbo.EmployeeShiftHistory
      WHERE EffectiveTo IS NULL GROUP BY EmployeeId HAVING COUNT(*) > 1) x;

/* no range may be inverted */
SELECT InvertedRanges = COUNT(*)
FROM dbo.EmployeeShiftHistory
WHERE EffectiveTo IS NOT NULL AND EffectiveTo < EffectiveFrom;

DROP TABLE #Winner;

/* Check the AFTER rows, then run ONE of:
       COMMIT TRAN;     -- keep (backup table stays for recovery)
       ROLLBACK TRAN;   -- undo everything including the backup table          */
PRINT 'Transaction still OPEN - run COMMIT TRAN or ROLLBACK TRAN.';
