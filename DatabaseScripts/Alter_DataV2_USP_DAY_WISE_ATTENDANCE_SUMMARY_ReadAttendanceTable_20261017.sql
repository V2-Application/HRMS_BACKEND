USE [DataV2]
GO
/*
    Alter_DataV2_USP_DAY_WISE_ATTENDANCE_SUMMARY_ReadAttendanceTable_20261017.sql
    Server: 192.168.151.28 (default instance, DataV2) -- run by the user in SSMS.

    Changes against the version pasted on 17-Oct-2026:
      1. Both reads of [192.168.151.28\hrms].HRMS.DBO.ATTENDANCE_PUNCH_DETAIL (a copy refreshed only
         once a day at 12:40) now read the live attendance table the HRMS Attendance page uses:
         [192.168.151.28\hrms].HRMS.DBO.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test
      2. ATTENDNACE_DATA had a leftover test filter (ecode='v51661' and date='2026-10-16') that limited
         the whole report to one employee on one day. It now uses the pay-cycle range like the other
         parts (AttendanceDate BETWEEN @StartDate AND @EndDate). The old filter is kept as a comment.
      3. Punch1..Punch12 are text in the attendance table (time in ATTENDANCE_PUNCH_DETAIL), so they are
         converted to time in ATTENDNACE_DATA -- the report columns keep exactly the same type/format.
      4. Final SELECT lists the 54 output columns explicitly (same order as RESULT.* gave) so column 19
         can be output under its old report name [MANUAL (FULL)] again.
    Everything else is unchanged.
*/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
ALTER      PROC [dbo].[USP_DAY_WISE_ATTENDANCE_SUMMARY]
AS
BEGIN



--DECLARE @EndDate DATE = '2026-09-19';
DECLARE @EndDate DATE = CAST(DATEADD(DAY, -1, GETDATE()) AS DATE);
    DECLARE @STARTDATE DATE =
        CASE
            WHEN DAY(@EndDate) >= 26
                THEN DATEFROMPARTS(YEAR(@EndDate), MONTH(@EndDate), 26)
            ELSE
                DATEFROMPARTS(YEAR(DATEADD(MONTH, -1, @EndDate)), MONTH(DATEADD(MONTH, -1, @EndDate)), 26)
        END;


    ;WITH ATTENDNACE_DATA AS
    (
        -- live attendance table (same data as the HRMS Attendance page); punches converted to time
        SELECT EmpAttendanceId, EmployeeId, EmployeeName, ECode, AttendanceDate, Machine_Type, DesignationName,
               LocationName, STCode, DepartmentName, ShiftName, ShiftStartTime, ShiftEndTime, IsHoliday, HolidayName,
               PunchIn, PunchOut,
               TRY_CAST(Punch1  AS time) AS Punch1,  TRY_CAST(Punch2  AS time) AS Punch2,  TRY_CAST(Punch3  AS time) AS Punch3,
               TRY_CAST(Punch4  AS time) AS Punch4,  TRY_CAST(Punch5  AS time) AS Punch5,  TRY_CAST(Punch6  AS time) AS Punch6,
               TRY_CAST(Punch7  AS time) AS Punch7,  TRY_CAST(Punch8  AS time) AS Punch8,  TRY_CAST(Punch9  AS time) AS Punch9,
               TRY_CAST(Punch10 AS time) AS Punch10, TRY_CAST(Punch11 AS time) AS Punch11, TRY_CAST(Punch12 AS time) AS Punch12,
               ValidPunchCount, RegularizePunchIn, RegularizePuncOut, IsRegularize, IsOnLeave, TotalWorkingMinutes,
               LateMinutes, EarlyMinutes, Status, TotalWorkingDays, TotalMonthlyWorkingHours
        FROM [192.168.151.28\hrms].HRMS.DBO.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test
        WHERE AttendanceDate BETWEEN @StartDate AND @EndDate
        -- was (test filter, one employee / one day): where ecode='v51661' and cast(attendancedate as date)='2026-10-16'
    ),
    GEO_FENCE_DATA AS
    (
        SELECT
              EmployeeName
            , A.ECode
            , AttendanceDate
            , LocationName
            , STCode
            , DepartmentName
            , ShiftName
            , ShiftStartTime
            , ShiftEndTime
            , IsHoliday
            , HolidayName
            , PunchIn  AS GEO_FENCE_IN
            , PunchOut AS GEO_FENCE_OUT
            , 1        AS IS_GEO_GENCE
        FROM [192.168.151.28\hrms].HRMS.DBO.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test A
        LEFT JOIN [192.168.151.28\hrms].HRMS.DBO.TBLEMPLOYEE B
            ON A.ECODE = B.ECODE
        WHERE AttendanceDate BETWEEN @StartDate AND @EndDate
          AND Status = 'GF'
    ),

	PUNCH_LOCATION AS
(
    SELECT
        ECode,
        EmployeeName,
        AttendanceDate,

       MAX(CASE WHEN PunchNo = 'Punch1'  THEN PunchLocation END) AS PUNCH_LOCATION1,
        MAX(CASE WHEN PunchNo = 'Punch1'  THEN PunchSTCode END) AS PUNCH_STCODE1,

        MAX(CASE WHEN PunchNo = 'Punch2'  THEN PunchLocation END) AS PUNCH_LOCATION2,
        MAX(CASE WHEN PunchNo = 'Punch2'  THEN PunchSTCode END) AS PUNCH_STCODE2,

        MAX(CASE WHEN PunchNo = 'Punch3'  THEN PunchLocation END) AS PUNCH_LOCATION3,
        MAX(CASE WHEN PunchNo = 'Punch3'  THEN PunchSTCode END) AS PUNCH_STCODE3,

        MAX(CASE WHEN PunchNo = 'Punch4'  THEN PunchLocation END) AS PUNCH_LOCATION4,
        MAX(CASE WHEN PunchNo = 'Punch4'  THEN PunchSTCode END) AS PUNCH_STCODE4,

        MAX(CASE WHEN PunchNo = 'Punch5'  THEN PunchLocation END) AS PUNCH_LOCATION5,
        MAX(CASE WHEN PunchNo = 'Punch5'  THEN PunchSTCode END) AS PUNCH_STCODE5,

        MAX(CASE WHEN PunchNo = 'Punch6'  THEN PunchLocation END) AS PUNCH_LOCATION6,
        MAX(CASE WHEN PunchNo = 'Punch6'  THEN PunchSTCode END) AS PUNCH_STCODE6,

        MAX(CASE WHEN PunchNo = 'Punch7'  THEN PunchLocation END) AS PUNCH_LOCATION7,
        MAX(CASE WHEN PunchNo = 'Punch7'  THEN PunchSTCode END) AS PUNCH_STCODE7,

        MAX(CASE WHEN PunchNo = 'Punch8'  THEN PunchLocation END) AS PUNCH_LOCATION8,
        MAX(CASE WHEN PunchNo = 'Punch8'  THEN PunchSTCode END) AS PUNCH_STCODE8,

        MAX(CASE WHEN PunchNo = 'Punch9'  THEN PunchLocation END) AS PUNCH_LOCATION9,
        MAX(CASE WHEN PunchNo = 'Punch9'  THEN PunchSTCode END) AS PUNCH_STCODE9,

        MAX(CASE WHEN PunchNo = 'Punch10' THEN PunchLocation END) AS PUNCH_LOCATION10,
        MAX(CASE WHEN PunchNo = 'Punch10' THEN PunchSTCode END) AS PUNCH_STCODE10,

        MAX(CASE WHEN PunchNo = 'Punch11' THEN PunchLocation END) AS PUNCH_LOCATION11,
        MAX(CASE WHEN PunchNo = 'Punch11' THEN PunchSTCode END) AS PUNCH_STCODE11,

        MAX(CASE WHEN PunchNo = 'Punch12' THEN PunchLocation END) AS PUNCH_LOCATION12,
        MAX(CASE WHEN PunchNo = 'Punch12' THEN PunchSTCode END) AS PUNCH_STCODE12
    FROM [192.168.151.28\hrms].HRMS.DBO.TBLATTENDANCEPUNCHLOCATION
    WHERE AttendanceDate BETWEEN @StartDate AND @EndDate
    GROUP BY
        ECode,
        EmployeeName,
        AttendanceDate
)
,
    RESULT AS
    (
        SELECT
              COALESCE(A.STCode, B.STCode)              AS [EMP-WORK-LOC-CD]
            , COALESCE(A.LocationName, B.LocationName)   AS [EMP-WORK-LOC-NM]
            , COALESCE(A.ECode, B.ECode)                 AS [EMP CODE]
            , COALESCE(A.EmployeeName, B.EmployeeName)   AS [EMP-NM]

            , DOJ
            , DateOfLeft

            , COALESCE(A.DepartmentName, B.DepartmentName) AS [CRNT-DEPT.]
            , ST_TYP                                       AS [STATS-ST/DC/-HO]
            , OLD_NEW                                      AS [STATS-OLD/NEW]

            , '' AS [TRAVEL LOCATIONS]
            , '' AS [CURRENT PUNCHING LOCATION]
            , '' AS [L WORKING DAY]
            , '' AS [PUNCH-IN]

            , COALESCE(A.AttendanceDate, B.AttendanceDate) AS AttendanceDate

            , (
                  COUNT(CASE WHEN Status = 'Present' THEN 1 END)
                      OVER (PARTITION BY COALESCE(A.ECode, B.ECode))
                + COUNT(CASE WHEN Status = 'Manual Present' THEN 1 END)
                      OVER (PARTITION BY COALESCE(A.ECode, B.ECode))
                + (
                      COUNT(CASE WHEN Status = 'Half Day Absent' THEN 1 END)
                          OVER (PARTITION BY COALESCE(A.ECode, B.ECode))
                    + COUNT(CASE WHEN Status = 'Manual Half' THEN 1 END)
                          OVER (PARTITION BY COALESCE(A.ECode, B.ECode))
                  ) * 0.5
              ) AS [TOTAL_PRESENT_DAYS]

            , COUNT(CASE WHEN STATUS = 'Present' THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.ECode, B.ECode)) AS [MACHINE (FULL)]

            , COUNT(CASE WHEN STATUS = 'Half Day Absent' THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.ECode, B.ECode)) AS [MACHINE (HALF)]

            , COUNT(CASE WHEN ISNULL(Status,'') IN ('Manual Present') THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.ECode, B.ECode)) AS [MANUAL (FULL)]

            , COUNT(CASE WHEN ISNULL(Status,'') IN ('Manual Half') THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.ECode, B.ECode)) AS [MANUAL (HALF)]   -- was mislabelled [MANUAL (FULL)]

            , COUNT(CASE WHEN STATUS = 'GF' THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.ECode, B.ECode)) AS [GEO-FENCE(FULL)]

            , COUNT(CASE WHEN STATUS = 'GF Half' THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.ECode, B.ECode)) AS [GEO-FENCE(HALF)]

            , ISNULL(Status,'') AS [FINAL STATUS FROM HRMS]
            , ISNULL(Status,'') AS [FINAL STATUS]

            , CASE
                  WHEN ISNULL(Status,'') = 'Present'         THEN 'P'
                  WHEN ISNULL(Status,'') = 'ABSENT'          THEN 'A'
                  WHEN ISNULL(Status,'') = 'Half Day Absent' THEN 'HLF'
              END AS [MACHINE STATUS]

            , CASE
                  WHEN ISNULL(Status,'') = 'MIS' THEN 'MIS'
                  ELSE 'NA'
              END AS [MIS PUNCH]

            , CASE
                  WHEN ISNULL(Status,'') IN ('Manual Present','Manual Half') THEN 'MANUAL'
                  ELSE 'NA'
              END AS [MANUAL]

            , CASE
                  WHEN ISNULL(Status,'') = 'GF' THEN 'GF'
                  ELSE 'NA'
              END AS [GEO-FENCE]

            , ISNULL(TotalWorkingMinutes, 0) AS [TTL WORK HRS (F)]

			,COALESCE(
				NULLIF(PL.PUNCH_LOCATION1,''),
				NULLIF(PL.PUNCH_LOCATION2,''),
				NULLIF(PL.PUNCH_LOCATION3,''),
				NULLIF(PL.PUNCH_LOCATION4,''),
				NULLIF(PL.PUNCH_LOCATION5,''),
				NULLIF(PL.PUNCH_LOCATION6,''),
				NULLIF(PL.PUNCH_LOCATION7,''),
				NULLIF(PL.PUNCH_LOCATION8,''),
				NULLIF(PL.PUNCH_LOCATION9,''),
				NULLIF(PL.PUNCH_LOCATION10,''),
				NULLIF(PL.PUNCH_LOCATION11,''),
				NULLIF(PL.PUNCH_LOCATION12,'')
			) AS [PUNCH IN LOCATION]


			,COALESCE(
				NULLIF(PL.PUNCH_STCODE1,''),
				NULLIF(PL.PUNCH_STCODE2,''),
				NULLIF(PL.PUNCH_STCODE3,''),
				NULLIF(PL.PUNCH_STCODE4,''),
				NULLIF(PL.PUNCH_STCODE5,''),
				NULLIF(PL.PUNCH_STCODE6,''),
				NULLIF(PL.PUNCH_STCODE7,''),
				NULLIF(PL.PUNCH_STCODE8,''),
				NULLIF(PL.PUNCH_STCODE9,''),
				NULLIF(PL.PUNCH_STCODE10,''),
				NULLIF(PL.PUNCH_STCODE11,''),
				NULLIF(PL.PUNCH_STCODE12,'')
			) AS [PUNCH IN STCODE]


			,COALESCE(
			NULLIF(PL.PUNCH_LOCATION12,''),
			NULLIF(PL.PUNCH_LOCATION11,''),
			NULLIF(PL.PUNCH_LOCATION10,''),
			NULLIF(PL.PUNCH_LOCATION9,''),
			NULLIF(PL.PUNCH_LOCATION8,''),
			NULLIF(PL.PUNCH_LOCATION7,''),
			NULLIF(PL.PUNCH_LOCATION6,''),
			NULLIF(PL.PUNCH_LOCATION5,''),
			NULLIF(PL.PUNCH_LOCATION4,''),
			NULLIF(PL.PUNCH_LOCATION3,''),
			NULLIF(PL.PUNCH_LOCATION2,''),
			NULLIF(PL.PUNCH_LOCATION1,'')
		) AS [PUNCH OUT LOCATION]

		,COALESCE(
			NULLIF(PL.PUNCH_STCODE12,''),
			NULLIF(PL.PUNCH_STCODE11,''),
			NULLIF(PL.PUNCH_STCODE10,''),
			NULLIF(PL.PUNCH_STCODE9,''),
			NULLIF(PL.PUNCH_STCODE8,''),
			NULLIF(PL.PUNCH_STCODE7,''),
			NULLIF(PL.PUNCH_STCODE6,''),
			NULLIF(PL.PUNCH_STCODE5,''),
			NULLIF(PL.PUNCH_STCODE4,''),
			NULLIF(PL.PUNCH_STCODE3,''),
			NULLIF(PL.PUNCH_STCODE2,''),
			NULLIF(PL.PUNCH_STCODE1,'')
		) AS [PUNCH OUT ST CODE]

            , ISNULL(ValidPunchCount, 0)     AS [NO OF PUNCH]

            , ISNULL(Punch1,  '00:00:00.0000000') AS Punch1
            , ISNULL(Punch2,  '00:00:00.0000000') AS Punch2
            , ISNULL(Punch3,  '00:00:00.0000000') AS Punch3
            , ISNULL(Punch4,  '00:00:00.0000000') AS Punch4
            , ISNULL(Punch5,  '00:00:00.0000000') AS Punch5
            , ISNULL(Punch6,  '00:00:00.0000000') AS Punch6
            , ISNULL(Punch7,  '00:00:00.0000000') AS Punch7
            , ISNULL(Punch8,  '00:00:00.0000000') AS Punch8
            , ISNULL(Punch9,  '00:00:00.0000000') AS Punch9
            , ISNULL(Punch10, '00:00:00.0000000') AS Punch10
            , ISNULL(Punch11, '00:00:00.0000000') AS Punch11
            , ISNULL(Punch12, '00:00:00.0000000') AS Punch12

            , ISNULL(B.GEO_FENCE_IN,  '00:00:00.0000000') AS GEO_FENCE_IN
            , ISNULL(B.GEO_FENCE_OUT, '00:00:00.0000000') AS GEO_FENCE_OUT

            , ISNULL(RegularizePunchIn,  '00:00:00.0000000') AS [MANUAL-IN]
            , ISNULL(RegularizePuncOut,  '00:00:00.0000000') AS [MANUAL-OUT]

            -- ===== STORE AND DATE WISE (COUNT) =====

            , COUNT(CASE WHEN ISNULL(Status,'') = 'Present' THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.STCode, B.STCode),
                                     COALESCE(A.AttendanceDate, B.AttendanceDate)) AS [MCH-MTH-P-CNT]

            , COUNT(CASE WHEN ISNULL(Status,'') = 'Manual Present' THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.STCode, B.STCode),
                                     COALESCE(A.AttendanceDate, B.AttendanceDate)) AS [MANUAL-MTH-P-CNT]

            , COUNT(CASE WHEN ISNULL(Status,'') IN ('GF','Manual Present','Present') THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.STCode, B.STCode),
                                     COALESCE(A.AttendanceDate, B.AttendanceDate)) AS [TTL-MTH-P-CNT]

            , COUNT(CASE WHEN ISNULL(Status,'') = 'GF' THEN 1 END)
                  OVER (PARTITION BY COALESCE(A.STCode, B.STCode),
                                     COALESCE(A.AttendanceDate, B.AttendanceDate)) AS [GEO-FENCE MTH-P-CNT]

        FROM ATTENDNACE_DATA A
        LEFT JOIN GEO_FENCE_DATA B
            ON A.ECode = B.ECode
           AND A.AttendanceDate = B.AttendanceDate
        LEFT JOIN [192.168.151.28\hrms].HRMS.DBO.TBLEMPLOYEE C
            ON C.ECODE = COALESCE(A.ECode, B.ECODE)
        LEFT JOIN STORE_PLANT_MASTER (NOLOCK) D
            ON COALESCE(A.STCode, B.STCode) = D.ST_CD
		LEFT JOIN PUNCH_LOCATION PL
		ON PL.ECode = COALESCE(A.ECode, B.ECode)
	   AND PL.AttendanceDate = COALESCE(A.AttendanceDate, B.AttendanceDate)

        WHERE IsActive = 1
          AND COALESCE(A.AttendanceDate, B.AttendanceDate) BETWEEN @StartDate AND @EndDate

    )

    -- Final output: same 54 columns in the same order as before. Column 19 is the half-day
    -- manual count; it is output as [MANUAL (FULL)] (the old report name) -- the CTE above keeps
    -- it as [MANUAL (HALF)] only because a CTE cannot hold two columns with the same name.
    SELECT
          RESULT.[EMP-WORK-LOC-CD]
        , RESULT.[EMP-WORK-LOC-NM]
        , RESULT.[EMP CODE]
        , RESULT.[EMP-NM]
        , RESULT.DOJ
        , RESULT.DateOfLeft
        , RESULT.[CRNT-DEPT.]
        , RESULT.[STATS-ST/DC/-HO]
        , RESULT.[STATS-OLD/NEW]
        , RESULT.[TRAVEL LOCATIONS]
        , RESULT.[CURRENT PUNCHING LOCATION]
        , RESULT.[L WORKING DAY]
        , RESULT.[PUNCH-IN]
        , RESULT.AttendanceDate
        , RESULT.[TOTAL_PRESENT_DAYS]
        , RESULT.[MACHINE (FULL)]
        , RESULT.[MACHINE (HALF)]
        , RESULT.[MANUAL (FULL)]
        , RESULT.[MANUAL (HALF)] AS [MANUAL (FULL)]
        , RESULT.[GEO-FENCE(FULL)]
        , RESULT.[GEO-FENCE(HALF)]
        , RESULT.[FINAL STATUS FROM HRMS]
        , RESULT.[FINAL STATUS]
        , RESULT.[MACHINE STATUS]
        , RESULT.[MIS PUNCH]
        , RESULT.[MANUAL]
        , RESULT.[GEO-FENCE]
        , RESULT.[TTL WORK HRS (F)]
        , RESULT.[PUNCH IN LOCATION]
        , RESULT.[PUNCH IN STCODE]
        , RESULT.[PUNCH OUT LOCATION]
        , RESULT.[PUNCH OUT ST CODE]
        , RESULT.[NO OF PUNCH]
        , RESULT.Punch1
        , RESULT.Punch2
        , RESULT.Punch3
        , RESULT.Punch4
        , RESULT.Punch5
        , RESULT.Punch6
        , RESULT.Punch7
        , RESULT.Punch8
        , RESULT.Punch9
        , RESULT.Punch10
        , RESULT.Punch11
        , RESULT.Punch12
        , RESULT.GEO_FENCE_IN
        , RESULT.GEO_FENCE_OUT
        , RESULT.[MANUAL-IN]
        , RESULT.[MANUAL-OUT]
        , RESULT.[MCH-MTH-P-CNT]
        , RESULT.[MANUAL-MTH-P-CNT]
        , RESULT.[TTL-MTH-P-CNT]
        , RESULT.[GEO-FENCE MTH-P-CNT]
        , ISNULL(
              AVG(NULLIF(RESULT.[TTL-MTH-P-CNT], 0))
                  OVER (PARTITION BY RESULT.[EMP-WORK-LOC-CD])
          , 0) AS [TTL-AVG ATTEND]
    FROM RESULT;

END
GO
