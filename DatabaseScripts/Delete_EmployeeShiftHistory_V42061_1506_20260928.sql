/* Remove one past shift-history entry for V42061 (KRISHNA NAND KUMAR)
   ---------------------------------------------------------------------------
   APPLIED on prod (192.168.151.28\hrms, HRMS) 2026-09-28 ~10:30 on the user's
   explicit go-ahead. 1 row backed up, 1 row deleted, committed. Re-running it
   now stops at the backup-table guard.

   TARGET  dbo.EmployeeShiftHistory.HistoryId = 1506
             EmployeeId    117934  (V42061)
             ShiftId       29      General Shift 1  07:30-16:00
             Effective     2026-09-08 -> 2026-09-20
             AssignedOn    2026-09-17 03:28:46 by V41797
             Remarks       'RH01 bulk move General Shift -> General Shift 1'

   WHY IT IS SAFE TO REMOVE
     The same window is already covered by HistoryId 2046 (ShiftId 19,
     Flexible Shift, 2026-09-07 -> 2026-09-20, assigned 2026-09-25 by V36048),
     so no gap opens in the employee's history:

         1778   2025-09-19 -> 2026-09-07   General Shift    (ShiftId 1)
         2046   2026-09-07 -> 2026-09-20   Flexible Shift   (ShiftId 19)  <- covers the window
         1506   2026-09-08 -> 2026-09-20   General Shift 1  (ShiftId 29)  <- DELETED by this script
         2047   2026-09-21 -> open         General Shift 1  (ShiftId 29)  <- Current, untouched
         2069   2026-10-02 -> 2026-10-25   Flexible Shift   (ShiftId 19)  <- Future, untouched

     tblEmployee.ShiftID for V42061 is 29 (General Shift 1) and comes from the
     open row 2047, not from 1506, so the master shift is unaffected.

   WHAT THIS DOES
     - Copies the row to a dated backup table first, so it is reversible.
     - Deletes exactly one row, matched on HistoryId AND EmployeeId AND the
       date range, so a wrong HistoryId deletes nothing.
     - Runs in a transaction that COMMITS only when exactly one row was
       deleted; any other count rolls back and raises.

   NOT DONE HERE -- attendance for 08-Sep..20-Sep is already materialised and
   was computed against whichever shift applied at the time. Deleting this row
   does not recompute it. If those days need to follow Flexible Shift instead,
   re-run the attendance refresh for V42061 over 2026-09-08..2026-09-20 after
   committing.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF OBJECT_ID('dbo.EmployeeShiftHistory_Bak_V42061_20260928') IS NOT NULL
BEGIN
    RAISERROR('Backup table already exists - rename it or this run would lose the earlier backup.', 16, 1);
    RETURN;
END

------------------------------------------------------------------- before
SELECT 'BEFORE' AS Stage, e.Ecode, h.HistoryId, h.ShiftId, sm.ShiftName,
       h.EffectiveFrom, h.EffectiveTo, h.AssignedOn, h.AssignedBy, h.Remarks
FROM dbo.EmployeeShiftHistory h WITH (NOLOCK)
JOIN dbo.tblEmployee e WITH (NOLOCK) ON e.EmployeeId = h.EmployeeId
LEFT JOIN dbo.tblShiftMaster sm WITH (NOLOCK) ON sm.ShiftID = h.ShiftId
WHERE e.Ecode = 'V42061'
ORDER BY h.EffectiveFrom DESC;

BEGIN TRAN;

/* 1. back up the row being removed */
SELECT h.*
INTO dbo.EmployeeShiftHistory_Bak_V42061_20260928
FROM dbo.EmployeeShiftHistory h
WHERE h.HistoryId = 1506;

PRINT 'rows backed up: ' + CAST(@@ROWCOUNT AS varchar(10));

/* 2. delete it -- every identifying column is matched, so a mismatch is a no-op */
DELETE h
FROM dbo.EmployeeShiftHistory h
WHERE h.HistoryId     = 1506
  AND h.EmployeeId    = 117934
  AND h.ShiftId       = 29
  AND h.EffectiveFrom = '2026-09-08'
  AND h.EffectiveTo   = '2026-09-20';

DECLARE @Deleted int = @@ROWCOUNT;
PRINT 'rows deleted: ' + CAST(@Deleted AS varchar(10));

IF @Deleted <> 1
BEGIN
    ROLLBACK TRAN;
    RAISERROR('Expected to delete exactly 1 row. Rolled back - nothing changed.', 16, 1);
    RETURN;
END

COMMIT TRAN;
PRINT 'committed.';

------------------------------------------------------------------- after
SELECT 'AFTER' AS Stage, e.Ecode, h.HistoryId, h.ShiftId, sm.ShiftName,
       h.EffectiveFrom, h.EffectiveTo, h.AssignedOn, h.AssignedBy, h.Remarks
FROM dbo.EmployeeShiftHistory h
JOIN dbo.tblEmployee e ON e.EmployeeId = h.EmployeeId
LEFT JOIN dbo.tblShiftMaster sm ON sm.ShiftID = h.ShiftId
WHERE e.Ecode = 'V42061'
ORDER BY h.EffectiveFrom DESC;

/* master shift must still read General Shift 1 (29) */
SELECT 'MASTER' AS Stage, e.Ecode, e.ShiftID, sm.ShiftName
FROM dbo.tblEmployee e
LEFT JOIN dbo.tblShiftMaster sm ON sm.ShiftID = e.ShiftID
WHERE e.Ecode = 'V42061';


/* To restore later:
   SET IDENTITY_INSERT dbo.EmployeeShiftHistory ON;   -- only if HistoryId is an identity
   INSERT INTO dbo.EmployeeShiftHistory (HistoryId, EmployeeId, ShiftId, EffectiveFrom,
                                         EffectiveTo, AssignedOn, AssignedBy, Remarks, AppliedOn)
   SELECT HistoryId, EmployeeId, ShiftId, EffectiveFrom,
          EffectiveTo, AssignedOn, AssignedBy, Remarks, AppliedOn
   FROM dbo.EmployeeShiftHistory_Bak_V42061_20260928;
   SET IDENTITY_INSERT dbo.EmployeeShiftHistory OFF;
*/
