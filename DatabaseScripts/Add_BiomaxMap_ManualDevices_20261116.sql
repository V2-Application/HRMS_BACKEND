/*
    Add_BiomaxMap_ManualDevices_20261116.sql

    Device names with no ST Code in them, mapped by hand after checking the name and the home
    store of the employees who punch on them (16-Nov-2026):
      'SAHARANPUR'          -> U128 SAHARANPUR (CHIRUKI)       (75% of its punchers; 'SAHARANPUR(U128)' already maps to U128)
      'GHZ RAJNENDER NGER'  -> U129 GHAZIABAD (RAJENDRA NAGAR) (name match; largest group of its punchers)

    INSERT ONLY, re-runnable (skips names already mapped). Run with sqlcmd -I (QUOTED_IDENTIFIER ON).

    ROLLBACK
        UPDATE dbo.tblBiomaxAttendanceLocationMap SET IsDeleted = 1, IsActive = 0
        WHERE CreatedBy = 'Add_BiomaxMap_ManualDevices_20261116';
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

DECLARE @Tag nvarchar(100) = N'Add_BiomaxMap_ManualDevices_20261116';
DECLARE @m TABLE (DeviceLocation nvarchar(200), STCode nvarchar(100));
INSERT @m VALUES (N'SAHARANPUR', N'U128'), (N'GHZ RAJNENDER NGER', N'U129');

BEGIN TRANSACTION;
INSERT INTO dbo.tblBiomaxAttendanceLocationMap (DeviceLocation, STCode, IsActive, IsDeleted, CreatedBy, CreatedOn)
SELECT m.DeviceLocation, m.STCode, 1, 0, @Tag, GETDATE()
FROM @m m
WHERE EXISTS (SELECT 1 FROM dbo.tblLocation l WHERE l.STCode = m.STCode)
  AND NOT EXISTS (SELECT 1 FROM dbo.tblBiomaxAttendanceLocationMap bm
                  WHERE bm.IsDeleted = 0
                    AND bm.DeviceLocation COLLATE DATABASE_DEFAULT = m.DeviceLocation COLLATE DATABASE_DEFAULT);
PRINT 'Added ' + CAST(@@ROWCOUNT AS varchar(20)) + ' map row(s).';
COMMIT;

SELECT Id, DeviceLocation, STCode, CreatedBy, CreatedOn FROM dbo.tblBiomaxAttendanceLocationMap WHERE CreatedBy = @Tag;
