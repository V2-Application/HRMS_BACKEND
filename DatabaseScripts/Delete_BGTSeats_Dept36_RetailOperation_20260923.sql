/* Remove the BGT seats held by department 36 "RETAIL OPERATION"
   ---------------------------------------------------------------------------
   WHAT AND WHY
   Department 36 ("RETAIL OPERATION", singular) is a dead department: 4,890
   historical employees, ZERO active. It nevertheless holds 648 active budgeted
   seats across 164 stores, all LOBM (DESG_SNO 96). The live hiring form uses
   department 570 ("RETAIL OPERATIONS", plural), so these seats can never be
   consumed — they only inflate budget reports.

   Verified on prod 2026-09-23 before writing this script:
     - 648 rows, all ACTIVE = 1, Ids 274333-274980 (one contiguous block)
     - 164 distinct stores, a single designation (96 / LOBM)
     - 0 active employees on department 36
     - 0 rows in dbo.BGTSEATAssignment reference any of these seats
       (checked on SEAT_MAS alone and on LOC_CODE + SEAT_MAS)
     - no foreign key anywhere references dbo.BGTSEATMaster
     - their SEAT_MASTER_NO pattern '<STORE>-ROP-LOBM-NNNN' appears ONLY in
       department 36, so nothing outside this set matches

   SAFETY
     - Every row is copied to a dated backup table FIRST, matching the existing
       BGTSEATMaster_DelBak_* convention already used on this database.
     - The delete is keyed on DEPT_SNO = '36' only.
     - No table is dropped or truncated. No stored procedure is altered.
     - Runs in a transaction and ABORTS if the backup count does not match the
       number of rows about to be deleted.

   ---------------------------------------------------------------------------
   NOTE — THIS DOES NOT UNBLOCK HIRING AT HN11 / HN21.
   Those stores are blocked because department 570 / LOBM is exactly full
   (HN11 9 seats vs 9 employees, HN21 12 vs 12). Deleting department 36's seats
   removes unusable budget; it adds nothing to the 570 pool. To let those stores
   hire, either add seats under 570, or re-point these rows to 570 instead of
   deleting them (see the alternative at the bottom of this file).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @BackupTable sysname = 'BGTSEATMaster_DelBak_Dept36_RetailOperation_20260923';

------------------------------------------------------------------ before
SELECT 'BEFORE' AS Stage,
       COUNT(*) AS RowsForDept36,
       COUNT(DISTINCT LOC_CODE) AS Stores
FROM dbo.BGTSEATMaster WITH (NOLOCK)
WHERE DEPT_SNO = '36';

IF OBJECT_ID('dbo.' + @BackupTable) IS NOT NULL
BEGIN
    RAISERROR('Backup table %s already exists - rename or drop it first, or this run would lose the earlier backup.', 16, 1, @BackupTable);
    RETURN;
END

BEGIN TRAN;

/* 1. back up every row that is about to go */
SELECT *
INTO dbo.BGTSEATMaster_DelBak_Dept36_RetailOperation_20260923
FROM dbo.BGTSEATMaster
WHERE DEPT_SNO = '36';

DECLARE @BackedUp int = (SELECT COUNT(*) FROM dbo.BGTSEATMaster_DelBak_Dept36_RetailOperation_20260923);
DECLARE @ToDelete int = (SELECT COUNT(*) FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '36');

PRINT 'backed up : ' + CAST(@BackedUp AS varchar(10));
PRINT 'to delete : ' + CAST(@ToDelete AS varchar(10));

/* 2. refuse to proceed unless the backup is complete */
IF @BackedUp <> @ToDelete OR @BackedUp = 0
BEGIN
    ROLLBACK TRAN;
    RAISERROR('Backup count (%d) does not match rows to delete (%d). Nothing was deleted.', 16, 1, @BackedUp, @ToDelete);
    RETURN;
END

/* 3. delete */
DELETE FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '36';
PRINT 'deleted   : ' + CAST(@@ROWCOUNT AS varchar(10));

------------------------------------------------------------------- after
SELECT 'AFTER' AS Stage,
       (SELECT COUNT(*) FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '36')                                  AS RowsLeftForDept36,
       (SELECT COUNT(*) FROM dbo.BGTSEATMaster_DelBak_Dept36_RetailOperation_20260923)                 AS RowsInBackup,
       (SELECT COUNT(*) FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '570' AND ISNULL(ACTIVE,1) = 1)        AS Dept570_SeatsUntouched;

/* Dept 570 must be unchanged at 14,024 active seats; dept 36 must be 0. Then run:

       COMMIT TRAN;     -- keep the deletion (backup table stays for recovery)
       ROLLBACK TRAN;   -- undo everything, including the backup table

   Leaving the transaction open holds locks on BGTSEATMaster, so decide promptly. */
PRINT 'Transaction still OPEN - run COMMIT TRAN or ROLLBACK TRAN.';
GO

/* ===========================================================================
   TO RESTORE, if the deletion turns out to be wrong:

       INSERT INTO dbo.BGTSEATMaster
             (LOC_CODE, DEPT_SNO, DEPARTMENT, DESG_SNO, DESIGNATION, SEAT_MASTER_NO,
              SALARY_BGT, ORG_CHART, REPORTING_MANAGER, ACTIVE,
              SubDepartment1, SubDepartment2, SubDepartment3)
       SELECT LOC_CODE, DEPT_SNO, DEPARTMENT, DESG_SNO, DESIGNATION, SEAT_MASTER_NO,
              SALARY_BGT, ORG_CHART, REPORTING_MANAGER, ACTIVE,
              SubDepartment1, SubDepartment2, SubDepartment3
       FROM dbo.BGTSEATMaster_DelBak_Dept36_RetailOperation_20260923;

   (Id is an identity column and is deliberately not restored.)

   ===========================================================================
   ALTERNATIVE — instead of deleting, MOVE the budget so it becomes usable.
   This releases 648 seats into the live pool across 164 stores, which WOULD
   unblock HN11, HN21 and others. Do this INSTEAD of the delete, not after it.

       BEGIN TRAN;
         UPDATE dbo.BGTSEATMaster
            SET DEPT_SNO = '570', DEPARTMENT = 'RETAIL OPERATIONS'
          WHERE DEPT_SNO = '36';
         -- check the numbers, then COMMIT TRAN or ROLLBACK TRAN
       -- COMMIT TRAN;

   Note this hands every one of those 164 stores extra LOBM headcount at once,
   so it needs business sign-off rather than being a cleanup.
   =========================================================================== */
