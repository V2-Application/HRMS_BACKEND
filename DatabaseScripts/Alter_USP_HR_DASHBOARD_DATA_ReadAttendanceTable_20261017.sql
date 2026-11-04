/*
    Alter_USP_HR_DASHBOARD_DATA_ReadAttendanceTable_20261017.sql   -- PROD (192.168.151.28\hrms)

    The HR dashboard read yesterday's attendance (TD) and month-to-date (MTD) from
    ATTENDANCE_PUNCH_DETAIL, a copy refreshed only once a day at 12:40 by INSERT_ATTENDANCE_PUNCH
    -- so yesterday was always cut off at 12:40 PM. It now reads the same table the Attendance
    page reads: tbl_fn_GetMonthlyPunchesRange_productionnewnick_test (always current).

    Only change: the two  FROM ATTENDANCE_PUNCH_DETAIL  lines. Everything else is the current
    prod text unchanged (prod version modified 2026-02-09). INSERT_ATTENDANCE_PUNCH and
    ATTENDANCE_PUNCH_DETAIL are not touched.
    Rollback: Rollback_USP_HR_DASHBOARD_DATA_20261017.sql (the current prod definition).
    SAFETY: ALTER PROCEDURE only. No data changed by this script.
*/
GO
ALTER PROC [dbo].[USP_HR_DASHBOARD_DATA]
AS
BEGIN
--delete from HR_DASHBOARD_DATA
--SELECT * FROM HR_DASHBOARD_DATA
--INSERT INTO HR_DASHBOARD_DATA
--(LOC_CD,LOC_NM,LOC_TYPE)
--SELECT STCode,LocationName,ST_TYP
--FROM LocationMaster A
--LEFT JOIN [192.168.151.28].DATAV2.DBO.STORE_PLANT_MASTER B ON A.STCode = B.ST_CD
--WHERE IsActive = 1

DECLARE @TD DATE = GETDATE()-1
DECLARE @MTD_START_DATE DATE = DATEFROMPARTS(YEAR(GETDATE()), MONTH(GETDATE()),'01')
SELECT @TD,@MTD_START_DATE

 --TD ATTENDANCE

UPDATE A 
SET  A.PR_TD = B.PR_TD,
A.AB_TD = B.AB_TD
,A.MP_TD = B.MIS_TD
FROM HR_DASHBOARD_DATA(NOLOCK) A
LEFT JOIN
(
	SELECT STCode, 
	COUNT(CASE WHEN Status = 'Present' THEN 1 END) AS PR_TD,
	COUNT (CASE WHEN Status = 'ABSENT' THEN 1 END ) AS AB_TD,
	COUNT (CASE WHEN Status IN ('Mispunch','MIS') THEN 1  END ) AS MIS_TD
	FROM tbl_fn_GetMonthlyPunchesRange_productionnewnick_test WITH (NOLOCK) 
	WHERE  AttendanceDate = @TD
	--and STCode = 'RH01'
	GROUP BY STCode
)B ON A.LOC_CD =  B.STCode

---- MTD ATTENDANCE

UPDATE A 
SET  A.PR_MTD = B.PR_MTD,
A.AB_MTD = B.AB_MTD
,A.MP_MTD = B.MIS_MTD
FROM HR_DASHBOARD_DATA(NOLOCK) A
LEFT JOIN
(
SELECT STCode, 
COUNT(CASE WHEN Status = 'Present' THEN 1 END) AS PR_MTD,
COUNT (CASE WHEN Status = 'ABSENT' THEN 1 END ) AS AB_MTD,
COUNT (CASE WHEN Status IN ('Mispunch','MIS') THEN 1  END ) AS MIS_MTD
FROM tbl_fn_GetMonthlyPunchesRange_productionnewnick_test WITH (NOLOCK) 
WHERE  AttendanceDate BETWEEN @MTD_START_DATE AND @TD
and STCode = 'RH01'
GROUP BY STCode
) B ON A.LOC_CD =  B.STCode

---- ACT SEAT VS BGT 
--SELECT A.LOC_CODE,
--COUNT(DISTINCT A.SEAT_MASTER_NO) AS TOTAL_SEATS,
--COUNT(DISTINCT B.SEAT_MAS)       AS ASSIGNED_SEATS
--FROM BGTSEATMaster A
--LEFT JOIN BGTSEATAssignment B ON	A.LOC_CODE = LEFT(B.LOC_CODE,4)
--GROUP BY A.LOC_CODE


-- CANDIDATE FILLED FORM AND FILLED PF 
SELECT L.LocationName,STCode,COUNT(*) AS TD_CAND_FILL FROM tblEmployee(NOLOCK)A
LEFT JOIN DBO.tblLocation l ON l.LocationId = A.LocationId
WHERE CandidateId IS NOT NULL AND DOJ = @TD
GROUP BY LocationName,STCode

-- AND FILLED PF 
SELECT L.LocationName,STCode,COUNT(1) AS TD_PF_RES
FROM tblEmployee  (NOLOCK)A
LEFT JOIN DBO.tblLocation l ON l.LocationId = A.LocationId
WHERE CandidateId IS NOT NULL AND DOJ = @TD AND ([UAN NO] IS NOT NULL OR [UAN NO] <> '')
GROUP BY LocationName,STCode

-- MTD CANDIDATE FILLED
SELECT L.LocationName,STCode,COUNT(1) AS MTD_CAND_FILL
FROM tblEmployee (NOLOCK) A
LEFT JOIN DBO.tblLocation l ON l.LocationId = A.LocationId
WHERE CandidateId IS NOT NULL AND DOJ BETWEEN @MTD_START_DATE AND @TD
GROUP BY LocationName,STCode

-- MTD CANDIATE PF RES
SELECT L.LocationName,STCode,COUNT(1) AS  TD_PF_RES
FROM tblEmployee (NOLOCK) A
LEFT JOIN DBO.tblLocation l ON l.LocationId = A.LocationId
WHERE CandidateId IS NOT NULL AND DOJ 
BETWEEN @MTD_START_DATE AND @TD AND ([UAN NO] IS NOT NULL OR [UAN NO] <> '')
GROUP BY LocationName,STCode




SELECT L.LocationName,STCode,COUNT(1) AS TD_ESI_RES
FROM tblEmployee  (NOLOCK)A
LEFT JOIN DBO.tblLocation l ON l.LocationId = A.LocationId
WHERE CandidateId IS NOT NULL AND DOJ = @TD AND (ESICNO IS NOT NULL OR ESICNO <> '')
GROUP BY LocationName,STCode



-- MTD CANDIATE PF RES
SELECT L.LocationName,STCode,COUNT(1) AS MTD_ESI_RES
FROM tblEmployee (NOLOCK) A
LEFT JOIN DBO.tblLocation l ON l.LocationId = A.LocationId
WHERE CandidateId IS NOT NULL AND DOJ 
BETWEEN @MTD_START_DATE AND @TD AND (ESICNO IS NOT NULL OR ESICNO <> '')
GROUP BY LocationName,STCode


--- RESIGNATION FILLED TD AND MTD
SELECT 
    C.LocationName,
    C.STCode,
    SUM(CASE   WHEN A.ResignationDate BETWEEN @MTD_START_DATE AND @TD      THEN 1 ELSE 0  END) AS MTD_RESIGNATION,
	SUM(CASE   WHEN A.ResignationDate = @TD        THEN 1 ELSE 0       END) AS TD_RESIGNATION
FROM TBLEMPLOYEESEPRATION A WITH (NOLOCK)
INNER JOIN tblEmployee B    ON A.EmployeeId = B.EmployeeId
LEFT JOIN LocationMaster C WITH (NOLOCK)   ON B.LocationId = C.LocationId
GROUP BY     C.LocationName,    C.STCode;

-- TD AND MTD RESIGNATION ACTUAL APPROVED BY MANAGER
SELECT 
    C.LocationName,
    C.STCode,
	SUM(CASE  WHEN A.ResignationDate BETWEEN @MTD_START_DATE AND @TD AND IsApprovedByManager=1   THEN 1 ELSE 0   END) AS MTD_BGT_RESIGNATION,
    SUM(CASE  WHEN A.ResignationDate = @TD    AND IsApprovedByManager=1    THEN 1 ELSE 0  END) AS TD_BGT_RESIGNATION
	,
	SUM(CASE  WHEN A.ResignationDate BETWEEN @MTD_START_DATE AND @TD AND IsApprovedByManager=1   THEN 1 ELSE 0   END) AS MTD_ACT_RESIGNATION,
    SUM(CASE  WHEN A.ResignationDate = @TD    AND IsApprovedByManager=1    THEN 1 ELSE 0  END) AS TD_ACT_RESIGNATION

FROM TBLEMPLOYEESEPRATION A WITH (NOLOCK)
INNER JOIN tblEmployee B    ON A.EmployeeId = B.EmployeeId
LEFT JOIN LocationMaster C WITH (NOLOCK)   ON B.LocationId = C.LocationId
GROUP BY   C.LocationName,    C.STCode;

END
GO
