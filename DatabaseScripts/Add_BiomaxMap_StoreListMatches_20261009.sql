/* Applied to PROD 09-Oct-2026. 20 device names resolved against the Store List (tblLocation). INSERT only.
   Rollback: UPDATE dbo.tblBiomaxAttendanceLocationMap SET IsDeleted=1, IsActive=0 WHERE CreatedBy='Add_BiomaxMap_RenamedDevices_20261009' AND DeviceLocation IN (...these 20...) */
SET XACT_ABORT ON;
DECLARE @p TABLE (DeviceLocation nvarchar(400), STCode nvarchar(100));
INSERT INTO @p VALUES
(N'MOTIHARI(HB56)', N'HB56'),
(N'BHANGEL(HU74)', N'HU74'),
(N'SITAPUR2(HU81)', N'HU81'),
(N'NAJAFGARH(HD29)', N'HD29'),
(N'DEHRADUN-2(HT19)', N'HT19'),
(N'SITAPUR(HU86)', N'HU86'),
(N'HB75', N'HB75'),
(N'HW50', N'HW50'),
(N'HJ32', N'HJ32'),
(N'HB73', N'HB73'),
(N'HB74', N'HB74'),
(N'HW52', N'HW52'),
(N'HL13', N'HL13'),
(N'HJ33', N'HJ33'),
(N'HB72', N'HB72'),
(N'HW48', N'HW48'),
(N'DM03', N'DM03'),
(N'KOTA (DADABARI)', N'HR30'),
(N'DC(BANGALORE)DK04-1', N'DK04'),
(N'GWALIOR HUB DM03', N'DM03');
IF EXISTS (SELECT 1 FROM @p p WHERE NOT EXISTS (SELECT 1 FROM dbo.tblLocation l WHERE ISNULL(l.IsDeleted,0)=0 AND l.STCode = p.STCode))
BEGIN RAISERROR('A store code is not in tblLocation - nothing added.', 16, 1); RETURN; END
BEGIN TRANSACTION;
INSERT INTO dbo.tblBiomaxAttendanceLocationMap (DeviceLocation, STCode, IsActive, IsDeleted, CreatedBy, CreatedOn)
SELECT p.DeviceLocation, p.STCode, 1, 0, N'Add_BiomaxMap_RenamedDevices_20261009', GETDATE()
FROM @p p
WHERE NOT EXISTS (SELECT 1 FROM dbo.tblBiomaxAttendanceLocationMap bm WHERE bm.IsDeleted = 0 AND bm.DeviceLocation = p.DeviceLocation);
PRINT 'Added ' + CAST(@@ROWCOUNT AS varchar(10)) + ' map row(s).';
COMMIT;
SELECT p.DeviceLocation, bm.STCode, l.LocationName,
       Punches = (SELECT COUNT(*) FROM dbo.tblAttendancePunchLocation a WHERE a.PunchLocation = p.DeviceLocation)
FROM @p p
JOIN dbo.tblBiomaxAttendanceLocationMap bm ON bm.DeviceLocation = p.DeviceLocation AND bm.IsDeleted = 0
LEFT JOIN dbo.tblLocation l ON l.STCode = bm.STCode AND ISNULL(l.IsDeleted,0)=0
ORDER BY Punches DESC;
SELECT StillUnmapped = SUM(CASE WHEN bm.STCode IS NULL THEN 1 ELSE 0 END), Total = COUNT(*), UnmappedDevices = COUNT(DISTINCT CASE WHEN bm.STCode IS NULL THEN apl.PunchLocation END)
FROM dbo.tblAttendancePunchLocation apl
LEFT JOIN dbo.tblBiomaxAttendanceLocationMap bm ON bm.DeviceLocation COLLATE DATABASE_DEFAULT = apl.PunchLocation COLLATE DATABASE_DEFAULT AND bm.IsDeleted = 0
WHERE apl.AttendanceDate >= '2026-06-01';