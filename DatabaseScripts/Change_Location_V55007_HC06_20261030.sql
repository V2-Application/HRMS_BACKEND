/* Change location of V55007 (AANAND SEN) from RH01 / HO-NEW to HC06 / DHAMTARI -- PROD (30-Oct-2026)
   Only LocationId and PreferredLocation change. Reporting head (V45839) is NOT changed.
   Old values stay in tblEmployee_History (temporal table). No delete / truncate. */
USE [HRMS]
GO

BEGIN TRAN;

UPDATE e
   SET e.LocationId        = 568,          -- HC06 DHAMTARI
       e.PreferredLocation = 'HC06',
       e.UpdatedOn         = GETDATE()
OUTPUT inserted.Ecode, deleted.LocationId AS Old_LocationId, deleted.PreferredLocation AS Old_Preferred,
       inserted.LocationId AS New_LocationId, inserted.PreferredLocation AS New_Preferred
  FROM tblEmployee e
 WHERE e.Ecode = 'V55007' AND e.LocationId = 313;

IF @@ROWCOUNT <> 1
BEGIN
    ROLLBACK;
    PRINT 'Expected 1 row -- rolled back, nothing changed.';
END
ELSE
BEGIN
    COMMIT;
    PRINT 'V55007 moved to HC06.';
END
GO

SELECT e.Ecode, e.LocationId, l.STCode, l.LocationName, e.PreferredLocation, e.UpdatedOn
FROM tblEmployee e LEFT JOIN tblLocation l ON l.LocationId = e.LocationId
WHERE e.Ecode = 'V55007';
