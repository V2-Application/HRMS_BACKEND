/* Delete the BGT seats of department 570 "RETAIL OPERATIONS" for every location EXCEPT RH01
   ---------------------------------------------------------------------------
   Requested 30-Nov-2026 ("pls delete the bgt of retail operations of all locations except RH01",
   table BGTSEATMaster). Same operation as the earlier Dept570_ExRH01 runs
   (backups BGTSEATMaster_DelBak_Dept570_ExRH01_20260725 / _20260803 / _20260916).

   Verified on prod 30-Nov-2026 (read-only) before writing:
     - dept 570 total 15,828 rows: RH01 215 (KEPT), other locations 15,613 (TO DELETE)
     - 515 stores affected, all 15,613 ACTIVE = 1   (largest: RH02 240, HD22 68, HJ08 64)
     - 0 rows in BGTSEATAssignment reference these seats
     - BGTSEATMaster total 19,094 -> expected 3,481 after
     - NOTE: 12,945 active dept-570 employees sit outside RH01. Until a new budget is
       uploaded, the seat-availability check will block new Retail Operations hiring there.

   SAFETY
     - Every row is copied to a dated backup table FIRST.
     - Delete keyed on DEPT_SNO = '570' AND LOC_CODE <> 'RH01' only. RH01 and all other
       departments are untouched. No table dropped or truncated, no procedure altered.
     - ABORTS (rolls back) unless backup count = rows to delete = 15,613 (expected).
     - Leaves the transaction OPEN: check the AFTER row, then COMMIT TRAN or ROLLBACK TRAN.

   APPLIED: PROD 30-Nov-2026 - 15,613 deleted, 215 RH01 kept, backup 15,613, table total 3,481. COMMITTED.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Expected int = 15613;

SELECT 'BEFORE' AS Stage,
       SUM(CASE WHEN LOC_CODE <> 'RH01' THEN 1 ELSE 0 END) AS Dept570_ExRH01,
       SUM(CASE WHEN LOC_CODE =  'RH01' THEN 1 ELSE 0 END) AS Dept570_RH01,
       (SELECT COUNT(*) FROM dbo.BGTSEATMaster)            AS TableTotal
FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '570';

IF OBJECT_ID('dbo.BGTSEATMaster_DelBak_Dept570_ExRH01_20261130') IS NOT NULL
BEGIN
    RAISERROR('Backup table BGTSEATMaster_DelBak_Dept570_ExRH01_20261130 already exists - nothing done.', 16, 1);
    RETURN;
END

BEGIN TRAN;

SELECT * INTO dbo.BGTSEATMaster_DelBak_Dept570_ExRH01_20261130
FROM dbo.BGTSEATMaster
WHERE DEPT_SNO = '570' AND LOC_CODE <> 'RH01';

DECLARE @BackedUp int = (SELECT COUNT(*) FROM dbo.BGTSEATMaster_DelBak_Dept570_ExRH01_20261130);
DECLARE @ToDelete int = (SELECT COUNT(*) FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '570' AND LOC_CODE <> 'RH01');
PRINT 'backed up : ' + CAST(@BackedUp AS varchar(10));
PRINT 'to delete : ' + CAST(@ToDelete AS varchar(10));

IF @BackedUp <> @ToDelete OR @BackedUp = 0 OR @ToDelete <> @Expected
BEGIN
    ROLLBACK TRAN;
    RAISERROR('Counts differ (backup %d, to delete %d, expected %d). Nothing deleted.', 16, 1, @BackedUp, @ToDelete, @Expected);
    RETURN;
END

DELETE FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '570' AND LOC_CODE <> 'RH01';
PRINT 'deleted   : ' + CAST(@@ROWCOUNT AS varchar(10));

SELECT 'AFTER' AS Stage,
       (SELECT COUNT(*) FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '570' AND LOC_CODE <> 'RH01') AS Dept570_ExRH01_Left,   -- expect 0
       (SELECT COUNT(*) FROM dbo.BGTSEATMaster WHERE DEPT_SNO = '570' AND LOC_CODE =  'RH01') AS Dept570_RH01_Kept,     -- expect 215
       (SELECT COUNT(*) FROM dbo.BGTSEATMaster_DelBak_Dept570_ExRH01_20261130)                AS RowsInBackup,          -- expect 15613
       (SELECT COUNT(*) FROM dbo.BGTSEATMaster)                                              AS TableTotal;            -- expect 3481

PRINT 'Transaction still OPEN - run COMMIT TRAN (keep) or ROLLBACK TRAN (undo everything).';
GO

/* RESTORE if needed (Id is identity, not restored):
   INSERT INTO dbo.BGTSEATMaster (LOC_CODE, DEPT_SNO, DEPARTMENT, DESG_SNO, DESIGNATION, SEAT_MASTER_NO,
          SALARY_BGT, ORG_CHART, REPORTING_MANAGER, ACTIVE, SubDepartment1, SubDepartment2, SubDepartment3)
   SELECT LOC_CODE, DEPT_SNO, DEPARTMENT, DESG_SNO, DESIGNATION, SEAT_MASTER_NO,
          SALARY_BGT, ORG_CHART, REPORTING_MANAGER, ACTIVE, SubDepartment1, SubDepartment2, SubDepartment3
   FROM dbo.BGTSEATMaster_DelBak_Dept570_ExRH01_20261130;
*/
