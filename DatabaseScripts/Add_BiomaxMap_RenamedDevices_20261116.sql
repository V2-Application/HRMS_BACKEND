/*
    Add_BiomaxMap_RenamedDevices_20261116.sql

    RE-RUN 16-Nov-2026
        Same script as Add_BiomaxMap_RenamedDevices_20261009.sql, new tag. Since 09-Oct more
        devices were renamed, e.g. 'HATHRAS(HU98)', 'KOLKATA-RDC(DW01)-1', 'FRKH-NGR-RDC-3(DH24)',
        'ASIKA(HO51)-NEW'; about 2,100 employees showed a blank last-punch store in the
        employee master / reports because their latest punch was on one of them.

    PROBLEM
        Since ~01-Sep-2026 the biometric devices report their name with the store code
        appended, e.g. 'HO02-1' became 'HO02-1(RH01)' in ATTLOG. dbo.tblBiomaxAttendanceLocationMap
        only knows the old names, so those punches resolve to no ST Code and the
        attendance page's Location column is empty (Oct-2026: 57,008 of 296,256 punches).

    WHAT THIS DOES (INSERT ONLY)
        For every device name seen in dbo.tblAttendancePunchLocation that has NO active
        map row, work out its ST Code and ADD one map row:
          rule A  the name minus its trailing "(...)" is an already-mapped device
                  -> reuse that device's ST Code         ('HO02-1(RH01)' -> 'HO02-1' -> RH01)
          rule B  the code in the last "(...)", or after the last '-', is a real
                  ST Code in dbo.tblLocation          ('ADOOR(HF01)' -> HF01,
                                                        'RATUA (WEST BENGAL)-HW44' -> HW44)
        If A and B both give a code and they DISAGREE, the device is NOT added -- it is
        listed for a person to decide. Names neither rule resolves are listed too.

    SAFETY
        @Apply = 0 (default): preview only, writes nothing.
        @Apply = 1: INSERTs the resolved rows in one transaction. No UPDATE, no DELETE,
        no TRUNCATE; existing map rows and punch rows are not touched. Re-runnable
        (only names still unmapped are added). CreatedBy tags the rows for rollback.

    ROLLBACK
        UPDATE dbo.tblBiomaxAttendanceLocationMap SET IsDeleted = 1, IsActive = 0
        WHERE CreatedBy = 'Add_BiomaxMap_RenamedDevices_20261116';
*/

SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Apply bit = 0;            -- 0 = preview, 1 = insert
DECLARE @Tag nvarchar(100) = N'Add_BiomaxMap_RenamedDevices_20261116';

IF OBJECT_ID('tempdb..#cand') IS NOT NULL DROP TABLE #cand;

;WITH names AS (
    SELECT apl.PunchLocation AS DeviceLocation, COUNT(*) AS Punches, MAX(apl.AttendanceDate) AS LastSeen
    FROM dbo.tblAttendancePunchLocation apl
    WHERE apl.PunchLocation IS NOT NULL AND LTRIM(RTRIM(apl.PunchLocation)) <> ''
      AND NOT EXISTS (SELECT 1 FROM dbo.tblBiomaxAttendanceLocationMap bm
                      WHERE bm.IsDeleted = 0
                        AND bm.DeviceLocation COLLATE DATABASE_DEFAULT = apl.PunchLocation COLLATE DATABASE_DEFAULT)
    GROUP BY apl.PunchLocation
),
parts AS (
    SELECT n.*,
           r     = REVERSE(RTRIM(n.DeviceLocation)),
           cpos  = CHARINDEX(')', REVERSE(RTRIM(n.DeviceLocation))),
           opos  = CHARINDEX('(', REVERSE(RTRIM(n.DeviceLocation))),
           dpos  = CHARINDEX('-', REVERSE(RTRIM(n.DeviceLocation)))
    FROM names n
),
codes AS (
    SELECT p.DeviceLocation, p.Punches, p.LastSeen,
           -- text inside the last (...)
           ParenCode = CASE WHEN p.cpos > 0 AND p.opos > p.cpos
                            THEN LTRIM(RTRIM(REVERSE(SUBSTRING(p.r, p.cpos + 1, p.opos - p.cpos - 1)))) END,
           -- text after the last '-'
           DashCode  = CASE WHEN p.dpos > 1 THEN LTRIM(RTRIM(REVERSE(LEFT(p.r, p.dpos - 1)))) END,
           -- name without a trailing (...)
           BaseName  = CASE WHEN p.cpos = 1 AND p.opos > 1
                            THEN LTRIM(RTRIM(LEFT(RTRIM(p.DeviceLocation), LEN(RTRIM(p.DeviceLocation)) - p.opos))) END
    FROM parts p
)
SELECT c.*,
       RuleA = (SELECT TOP 1 bm.STCode FROM dbo.tblBiomaxAttendanceLocationMap bm
                WHERE bm.IsDeleted = 0 AND c.BaseName IS NOT NULL
                  AND bm.DeviceLocation COLLATE DATABASE_DEFAULT = c.BaseName COLLATE DATABASE_DEFAULT),
       RuleB = COALESCE(
                 (SELECT TOP 1 l.STCode FROM dbo.tblLocation l
                  WHERE ISNULL(l.IsDeleted, 0) = 0 AND l.STCode COLLATE DATABASE_DEFAULT = c.ParenCode COLLATE DATABASE_DEFAULT),
                 (SELECT TOP 1 l.STCode FROM dbo.tblLocation l
                  WHERE ISNULL(l.IsDeleted, 0) = 0 AND l.STCode COLLATE DATABASE_DEFAULT = c.DashCode COLLATE DATABASE_DEFAULT))
INTO #cand
FROM codes c;

ALTER TABLE #cand ADD STCode nvarchar(100) NULL, Decision varchar(30) NULL;
UPDATE #cand SET
    STCode   = CASE WHEN RuleA IS NOT NULL AND RuleB IS NOT NULL AND RuleA <> RuleB THEN NULL
                    ELSE COALESCE(RuleA, RuleB) END,
    Decision = CASE WHEN RuleA IS NOT NULL AND RuleB IS NOT NULL AND RuleA <> RuleB THEN 'CONFLICT - review'
                    WHEN RuleA IS NOT NULL THEN 'add (old name)'
                    WHEN RuleB IS NOT NULL THEN 'add (code in name)'
                    ELSE 'UNRESOLVED - review' END;

-- summary
SELECT Decision, Devices = COUNT(*), Punches = SUM(Punches) FROM #cand GROUP BY Decision ORDER BY Decision;

-- every device, biggest first
SELECT Decision, DeviceLocation, STCode, RuleA, RuleB, Punches, LastSeen FROM #cand ORDER BY Decision, Punches DESC;

IF @Apply = 1
BEGIN
    BEGIN TRANSACTION;
    INSERT INTO dbo.tblBiomaxAttendanceLocationMap (DeviceLocation, STCode, IsActive, IsDeleted, CreatedBy, CreatedOn)
    SELECT c.DeviceLocation, c.STCode, 1, 0, @Tag, GETDATE()
    FROM #cand c
    WHERE c.STCode IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dbo.tblBiomaxAttendanceLocationMap bm
                      WHERE bm.IsDeleted = 0
                        AND bm.DeviceLocation COLLATE DATABASE_DEFAULT = c.DeviceLocation COLLATE DATABASE_DEFAULT);
    PRINT 'Added ' + CAST(@@ROWCOUNT AS varchar(20)) + ' map row(s).';
    COMMIT;

    -- verify: punches still without an ST Code since 01-Sep
    SELECT StillUnmapped = SUM(CASE WHEN bm.STCode IS NULL THEN 1 ELSE 0 END), Total = COUNT(*)
    FROM dbo.tblAttendancePunchLocation apl
    LEFT JOIN dbo.tblBiomaxAttendanceLocationMap bm
           ON bm.DeviceLocation COLLATE DATABASE_DEFAULT = apl.PunchLocation COLLATE DATABASE_DEFAULT AND bm.IsDeleted = 0
    WHERE apl.AttendanceDate >= '2026-09-01';
END
ELSE PRINT 'Preview only (@Apply = 0) - nothing written.';
