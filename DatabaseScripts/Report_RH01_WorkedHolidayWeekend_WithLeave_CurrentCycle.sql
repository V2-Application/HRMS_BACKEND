/* RH01 employees who came on a holiday / Saturday / Sunday AND have an approved leave
   in the current pay cycle (26-Oct-2026 .. 25-Nov-2026). READ-ONLY -- no insert/update/delete.
   Holidays: HolidayMaster, store mapping first (LocationType 1 = LocationId), else group
   (LocationType 2 = GroupWiseStoreCodeMapping.GroupId) -- same rule as ufn_GetEmpHolidayCounts_ForMonth. */
SET NOCOUNT ON;
DECLARE @ST nvarchar(10) = 'RH01', @CS date = '2026-10-26', @CE date = '2026-11-25';
DECLARE @LocId int = (SELECT LocationId FROM tblLocation WHERE STCode = @ST);
DECLARE @Grp int = (SELECT TOP 1 GroupId FROM GroupWiseStoreCodeMapping WHERE ST_CD = @ST);

DECLARE @Hol TABLE (D date PRIMARY KEY, Name nvarchar(200));
INSERT @Hol SELECT CAST(HolidayDate AS date), MAX(HolidayName) FROM HolidayMaster
WHERE ISNULL(IsDeleted,0) = 0 AND ISNULL(IsActive,1) = 1 AND HolidayDate BETWEEN @CS AND @CE
  AND LocationType = 1 AND LocationValue = @LocId
GROUP BY CAST(HolidayDate AS date);
IF NOT EXISTS (SELECT 1 FROM @Hol)
    INSERT @Hol SELECT CAST(HolidayDate AS date), MAX(HolidayName) FROM HolidayMaster
    WHERE ISNULL(IsDeleted,0) = 0 AND ISNULL(IsActive,1) = 1 AND HolidayDate BETWEEN @CS AND @CE
      AND LocationType = 2 AND LocationValue = @Grp
    GROUP BY CAST(HolidayDate AS date);

;WITH Emp AS (
    SELECT e.EmployeeId, e.Ecode, LTRIM(RTRIM(CONCAT_WS(' ', e.FirstName, e.MiddleName, e.LastName))) AS Name
    FROM tblEmployee e
    WHERE e.LocationId = @LocId AND e.IsActive = 1 AND ISNULL(e.IsDeleted,0) = 0
),
Worked AS (   -- days with a real punch that are a holiday, Saturday or Sunday
    SELECT mp.UserID, mp.PunchDate,
           CASE WHEN h.D IS NOT NULL THEN 'Holiday (' + h.Name + ')' ELSE DATENAME(WEEKDAY, mp.PunchDate) END AS DayType
    FROM tblEmployeeMultiPunches mp
    JOIN Emp ON Emp.Ecode = mp.UserID
    LEFT JOIN @Hol h ON h.D = mp.PunchDate
    WHERE mp.PunchDate BETWEEN @CS AND @CE
      AND ISNULL(mp.Punch1, '') NOT IN ('', '00:00:00')
      AND (h.D IS NOT NULL OR DATENAME(WEEKDAY, mp.PunchDate) IN ('Saturday', 'Sunday'))
),
Lv AS (       -- approved, not revoked, overlapping the cycle
    SELECT lr.EmployeeId, lr.StartDate, lr.EndDate, lt.LeaveTypeName
    FROM tblLeaveRequest lr
    LEFT JOIN tblLeaveType lt ON lt.LeaveTypeId = lr.LeaveTypeId
    WHERE lr.StatusId = 1 AND ISNULL(lr.IsRevoked,0) = 0
      AND lr.StartDate <= @CE AND lr.EndDate >= @CS
)
SELECT Emp.Ecode, Emp.Name,
       (SELECT COUNT(*) FROM Worked w WHERE w.UserID = Emp.Ecode AND w.DayType LIKE 'Holiday%') AS HolidaysWorked,
       (SELECT COUNT(*) FROM Worked w WHERE w.UserID = Emp.Ecode AND w.DayType = 'Saturday') AS SaturdaysWorked,
       (SELECT COUNT(*) FROM Worked w WHERE w.UserID = Emp.Ecode AND w.DayType = 'Sunday')   AS SundaysWorked,
       (SELECT STRING_AGG(FORMAT(w.PunchDate, 'dd-MMM') + ' ' + LEFT(w.DayType, 3), ', ') WITHIN GROUP (ORDER BY w.PunchDate)
          FROM Worked w WHERE w.UserID = Emp.Ecode) AS WorkedOn,
       (SELECT STRING_AGG(ISNULL(l.LeaveTypeName,'Leave') + ' ' + FORMAT(l.StartDate, 'dd-MMM')
                          + CASE WHEN l.EndDate > l.StartDate THEN '..' + FORMAT(l.EndDate, 'dd-MMM') ELSE '' END, ', ')
                          WITHIN GROUP (ORDER BY l.StartDate)
          FROM Lv l WHERE l.EmployeeId = Emp.EmployeeId) AS ApprovedLeaves
FROM Emp
WHERE EXISTS (SELECT 1 FROM Worked w WHERE w.UserID = Emp.Ecode)
  AND EXISTS (SELECT 1 FROM Lv l WHERE l.EmployeeId = Emp.EmployeeId)
ORDER BY HolidaysWorked DESC, (SELECT COUNT(*) FROM Worked w WHERE w.UserID = Emp.Ecode) DESC, Emp.Ecode;
