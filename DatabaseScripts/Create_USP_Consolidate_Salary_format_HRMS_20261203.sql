/*
    Create_USP_Consolidate_Salary_format_HRMS_20261203.sql
    Server : 192.168.151.28\hrms   DB: HRMS   (run by the user in SSMS)

    HRMS copy of DataV2.dbo.USP_Consolidate_Salary_format (report 483, "Salary_Consolidate_Data").
    Output columns, names, order and calculations are unchanged. Only differences:
      - reads HRMS objects directly instead of through the linked server / OPENQUERY
      - optional @SalaryMonth ('Nov-26'); NULL keeps the original "latest month" behaviour
      - LAST_PUNCH comes from dbo.tblEmployeeMultiPunches (DataV2.TEMP_ATTENDANCE stopped at Dec-2025)
    The older draft dbo.USP_Consolidate_Salary_format in HRMS is NOT touched.
*/
USE [HRMS]
GO
CREATE OR ALTER PROC [dbo].[USP_Consolidate_Salary_format_HRMS]
    @SalaryMonth VARCHAR(30) = NULL   -- e.g. 'Nov-26'; NULL = latest month (same as the DataV2 report)
AS
BEGIN

    SET NOCOUNT ON;

    DECLARE @MonthStart    DATE      --   = '2026-04-01';
    DECLARE @MonthEnd      DATE         = EOMONTH(@MonthStart);
    DECLARE @Pow_wk        INT;
    DECLARE @SALARY_MONTH  VARCHAR(30)  --= 'APR-26';

		SET @SALARY_MONTH = @SalaryMonth
	IF @SALARY_MONTH IS NULL
	SELECT TOP 1
    @SALARY_MONTH =
	[MONTH]
	FROM dbo.LEAVEOPENINGBALTABLE
	ORDER BY TRY_CONVERT(DATE, '01-' + [MONTH], 106) DESC

	SELECT @SALARY_MONTH

	SET @MonthStart = TRY_CONVERT(DATE, '01-' + @SALARY_MONTH, 106)

	---SELECT @MonthStart, @SALARY_MONTH

    ------------------------------------------------------------------
    -- 1. Weekend count for the month (POW calc)
    ------------------------------------------------------------------
    ;WITH Dates AS
    (
        SELECT @MonthStart AS dt
        UNION ALL
        SELECT DATEADD(DAY, 1, dt)
        FROM Dates
        WHERE dt < @MonthEnd
    )
    SELECT @Pow_wk = COUNT(*)
    FROM Dates
    WHERE DATENAME(WEEKDAY, dt) IN ('Saturday','Sunday')
    OPTION (MAXRECURSION 400);

    ------------------------------------------------------------------
    -- 2. Pull remote data via OPENQUERY to preserve native precision
    --    Four-part-name references (like [server].HRMS.dbo.view)
    --    collapse numeric(18,N) columns to scale 1 during metadata
    --    marshaling. OPENQUERY executes on the remote server and
    --    returns the result set with correct types.
    ------------------------------------------------------------------

    -- 2a. vw_Salary_Format
    IF OBJECT_ID('tempdb..#SalaryFormat') IS NOT NULL DROP TABLE #SalaryFormat;



    -- NOTE: #SalaryFormat created inside sp_executesql would go out of scope.
    -- Use a global temp table or create-then-insert. We use create-then-insert.

    -- Create empty shell with correct types by pulling zero rows first
        SELECT * INTO #SalaryFormat
    FROM dbo.vw_Salary_Format WHERE 1 = 0;

    -- Now insert the filtered data via dynamic SQL
        INSERT INTO #SalaryFormat
    SELECT * FROM dbo.vw_Salary_Format WHERE Month = @SALARY_MONTH;

    -- 2b. tblPaidByBank (not currently used in final select but kept for parity)
    IF OBJECT_ID('tempdb..#PaidByBank') IS NOT NULL DROP TABLE #PaidByBank;

        SELECT * INTO #PaidByBank
    FROM dbo.tblPaidByBank WHERE FORMAT(Date, 'MMM-yy') = @SALARY_MONTH;

    -- 2c. tblPaidInCash (kept for parity)
    IF OBJECT_ID('tempdb..#PaidInCash') IS NOT NULL DROP TABLE #PaidInCash;

        SELECT * INTO #PaidInCash
    FROM dbo.tblPaidInCash WHERE MONTH = @SALARY_MONTH;

    -- 2d. Employee + Location masters (pulled once, no filter needed)
    IF OBJECT_ID('tempdb..#EmpView') IS NOT NULL DROP TABLE #EmpView;
        SELECT * INTO #EmpView
    FROM dbo.NEW_EmployeeViewWithExp;

    IF OBJECT_ID('tempdb..#LocMaster') IS NOT NULL DROP TABLE #LocMaster;
        SELECT * INTO #LocMaster
    FROM dbo.LocationMaster;

    ------------------------------------------------------------------
    -- 3. Main query — now sourced from temp tables with native types
    ------------------------------------------------------------------
    ;WITH CTE_BASE_DATA AS
    (
        SELECT DISTINCT
            ISNULL(STCode ,'')        AS [LOCATION CODE],
            ISNULL(LocationName ,'')  AS [LOCATION],
            ISNULL(StateName,'')      AS STATE,
            [Employee Code],
            ISNULL([Name of Employee],'') AS NAME,
            ISNULL(Sex ,'')           AS GENDER,
            CASE WHEN [D.O.B.] IS NULL THEN '' ELSE CONVERT(VARCHAR(10), [D.O.B.], 120) END AS [D.O.B],
            CASE WHEN [D.O.J.] IS NULL THEN '' ELSE CONVERT(VARCHAR(10), [D.O.J.], 120) END AS [JOINING DATE],
            ISNULL([Mob No.],'')      AS [MOBILE NO.],
            CASE WHEN [D.O.L.] IS NULL THEN '' ELSE CONVERT(VARCHAR(10), [D.O.L.], 120) END AS [LEAVING DATE],
            ISNULL(EMP.Department,'') AS DEPARTMENT,
            ISNULL(Designation,'')    AS DESIGNATION,
            CASE WHEN [Is Active] = 1 THEN 'ACTIVE' ELSE 'NOT ACTIVE' END AS STATUS,
            [Name of Bank],[IFSC Code],[A/c No.],[Universal A/c Number],[P.F. No.],ESIC_NO,
            ISNULL([PAN No.],'')      AS [PAN No.],
            ISNULL([Aadhar No.],0)    AS [Aadhar No.],
            CASE WHEN [P.F. Applicable?]   = 1 THEN 'TRUE' ELSE 'FALSE' END AS [P.F. Applicable?],
            CASE WHEN [E.S.I. Applicable?] = 1 THEN 'TRUE' ELSE 'FALSE' END AS [E.S.I. Applicable?]
        FROM #EmpView EMP
        LEFT JOIN #LocMaster LOC ON EMP.states = LOC.STCode
        WHERE [Is Active] IN (1,0)
    ),

    ATTENDANCE_CTE AS
    (
                -- latest real device punch per employee from HRMS (was DataV2.dbo.TEMP_ATTENDANCE)
        SELECT LTRIM(RTRIM(M.UserID)) AS E_CODE,
               MAX(T.PunchAt) AS PUNCH
        FROM dbo.tblEmployeeMultiPunches M
        CROSS APPLY (VALUES (M.Punch1),(M.Punch2),(M.Punch3),(M.Punch4),(M.Punch5),(M.Punch6),
                            (M.Punch7),(M.Punch8),(M.Punch9),(M.Punch10),(M.Punch11),(M.Punch12)) P(PunchTime)
        CROSS APPLY (SELECT CAST(M.PunchDate AS DATETIME) + CAST(TRY_CAST(P.PunchTime AS TIME(0)) AS DATETIME) AS PunchAt) T
        WHERE M.PunchDate <= CAST(GETDATE() AS DATE)
          AND TRY_CAST(P.PunchTime AS TIME(0)) > '00:00:00'
          AND T.PunchAt <= GETDATE()          -- ignore future-dated punches
        GROUP BY LTRIM(RTRIM(M.UserID))
    ),

    CTE_PaidByBank AS
    (
        SELECT Ecode, PaidByBank, date AS CreatedOn
        FROM (
            SELECT *,
                   ROW_NUMBER() OVER (PARTITION BY Ecode ORDER BY date DESC) AS rn
            FROM #PaidByBank
        ) t
        WHERE rn = 1
    ),

    CTE_PaidInCash AS
    (
        SELECT E_CODE, AMOUNT, MONTH AS [CREATE DATE]
        FROM (
            SELECT *,
                   ROW_NUMBER() OVER (PARTITION BY E_CODE ORDER BY CreatedOn DESC) AS rn
            FROM #PaidInCash
        ) t
        WHERE rn = 1
    ),

    CTE_SALARY AS
    (
        SELECT
            S.[E.CODE],
            ISNULL(CASE WHEN [F.P.F. Applicable?]     = 1 THEN 'TRUE' ELSE 'FALSE' END, 'False') AS [F.P.F. Applicable?],
            CASE WHEN [O.T. Applicable?]              = 1 THEN 'TRUE' ELSE 'FALSE' END AS [O.T. Applicable?],
            CASE WHEN [P.Tax Applicable?]             = 1 THEN 'TRUE' ELSE 'FALSE' END AS [P.Tax Applicable?],
            CASE WHEN [Bonus Applicable?]             = 1 THEN 'TRUE' ELSE 'FALSE' END AS [Bonus Applicable?],
            CASE WHEN [WK-OFF PAY APPLICABLE?]        = 1 THEN 'TRUE' ELSE 'FALSE' END AS [WK-OFF PAY APPLICABLE?],

            '' AS [MACHINE NO],
            '' AS [MACHINE STATUS (ON/OFF)],
            [BGT DAYS WKL-OF] AS [BGT DAY],
            [ACT PRESENT MTH DAYS],
            ISNULL(TRY_CAST([MACHINE ATTENDENCE] AS DECIMAL(18,12)),0) AS [MACHINE_ATTENDENCE],
            ISNULL(TRY_CAST([MANUAL DAYS]        AS DECIMAL(18,12)),0) AS [MANUAL DAYS],
            [GEO FENCE],
            [PAYABLE DAYS] AS [PAY DAYS],

            ISNULL([GROSS SALARY-PAYABLE],0) AS [GROSS SALARY-PAYABLE],
            ISNULL([NET SALARY-PAYABLE],0)   AS [NET SALARY-PAYABLE],
            ISNULL([SALARY HOLD Y/N],'')     AS [SALARY HOLD Y/N],
            ISNULL([SALARY HOLD REASON],'')  AS [SALARY HOLD REASON],
            ISNULL([SALARY SENT TO BANK],'') AS [SALARY SENT TO BANK],

            ISNULL([FINAL STATUS (PAID/DUE)],0) AS [FINAL STATUS (PAID/DUE)],

            ISNULL(TRY_CAST([MINIMUM WAGES] AS DECIMAL(18,2)),0) AS [MINIMUM WAGES],
            ISNULL([Basic Salary Rate],0)      AS [Basic Salary Rate],
            ISNULL([H.R.A. Rate],0)            AS [H.R.A. Rate],
            ISNULL([D.A. RATE],0)              AS [D.A. RATE],
            ISNULL([C.C.A. Rate],0)            AS [C.C.A. Rate],
            ISNULL([SPECIAL ALLOWANCE RATE],0) AS [SPECIAL ALLOWANCE RATE],
            ISNULL([REIMB RATE],0)             AS [REIMB RATE],
            ISNULL([Fuel and Maintenance],0)   AS [Fuel and Maintenance],
            ISNULL([Books and Periodicals],0)  AS [Books and Periodicals],
            ISNULL([Professional Attire],0)    AS [Professional Attire],
            ISNULL([Driver Wages],0)           AS [Driver Wages],
            ISNULL([MOBILE BILL],0)            AS [MOBILE BILL],
            ISNULL([Meal Voucher],0)           AS [Meal Voucher],
            ISNULL([GROSS SALARY RATE],0)      AS [GROSS SALARY RATE],
            ISNULL([BASIC SALARY],0)           AS [BASIC SALARY],
            ISNULL([H.R.A.],0)                 AS [H.R.A.],
            ISNULL([D.A],0)                    AS [D.A],
            ISNULL([C.C.A.],0)                 AS [C.C.A.],
            ISNULL([SPECIAL ALLOWANCE],0)      AS [SPECIAL ALLOWANCE],
            ISNULL([Fuel and Maintenance (REIMB)],0) AS [Fuel and Maintenance (REIMB)],
            ISNULL([Books and Periodicals (REIMB)],0) AS [Books and Periodicals (REIMB)],
            ISNULL([Professional Attire (REIMB)],0)   AS [Professional Attire (REIMB)],
            ISNULL([Driver Wages (REIMB)],0)          AS [Driver Wages (REIMB)],
            ISNULL([Mobile Bill (REIMB)],0)           AS [Mobile Bill (REIMB)],
            ISNULL([Meal Voucher (REIMB)],0)          AS [Meal Voucher (REIMB)],

            ISNULL([BASIC SALARY]+[H.R.A.]+[D.A]+[C.C.A.]+[SPECIAL ALLOWANCE]+
                   [Fuel and Maintenance (REIMB)]+[Books and Periodicals (REIMB)]+
                   [Professional Attire (REIMB)]+[Driver Wages (REIMB)]+
                   [Mobile Bill (REIMB)]+[Meal Voucher (REIMB)],0) AS [GROSS EARNING (WITH REIMB)],

            ISNULL([GROSS EARNING (W/O REIM)],0) AS [GROSS EARNING (W/O REIM)],

            ISNULL(TRY_CAST([OT. AMT]       AS DECIMAL(18,2)),0) AS [OT. AMT],
            ISNULL(TRY_CAST([INCENTIVE AMT] AS DECIMAL(18,2)),0) AS [INCENTIVE AMT],

            ISNULL([FOODING ALL],0)                                AS [FOODING ALL],
            ISNULL(TRY_CAST(ARRERS               AS DECIMAL(18,2)),0) AS ARRERS,
            ISNULL(TRY_CAST(overtime             AS DECIMAL(18,2)),0) AS overtime,
            ISNULL(TRY_CAST([EXTRA DAYS ALLOWANCE] AS DECIMAL(18,2)),0) AS [EXTRA DAYS ALLOWANCE],

            (
                COALESCE(TRY_CAST(NULLIF(REPLACE([BASIC SALARY], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([H.R.A.], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([D.A], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([C.C.A.], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([SPECIAL ALLOWANCE], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([Fuel and Maintenance (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([Books and Periodicals (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([Professional Attire (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([Driver Wages (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([Mobile Bill (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([Meal Voucher (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([OT. AMT], ',', ''), '') AS DECIMAL(38,2)), 0) +
                COALESCE(TRY_CAST(NULLIF(REPLACE([INCENTIVE AMT], ',', ''), '') AS DECIMAL(38,2)), 0)
            ) - COALESCE(TRY_CAST(NULLIF(REPLACE([TOTAL DEDUCTION], ',', ''), '') AS DECIMAL(38,2)), 0)
            AS [FINAL Gross EARNING (Actual After Deduction AND AddONS)],

            ISNULL(REIMB,0) AS [Reimbursement],

            ISNULL((
                (
                    COALESCE(TRY_CAST(NULLIF(REPLACE([BASIC SALARY], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([H.R.A.], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([D.A], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([C.C.A.], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([SPECIAL ALLOWANCE], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([Fuel and Maintenance (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([Books and Periodicals (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([Professional Attire (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([Driver Wages (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([Mobile Bill (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([Meal Voucher (REIMB)], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([OT. AMT], ',', ''), '') AS DECIMAL(38,2)), 0) +
                    COALESCE(TRY_CAST(NULLIF(REPLACE([INCENTIVE AMT], ',', ''), '') AS DECIMAL(38,2)), 0)
                ) - COALESCE(TRY_CAST(NULLIF(REPLACE([TOTAL DEDUCTION], ',', ''), '') AS DECIMAL(38,2)), 0)
            ) - COALESCE(TRY_CAST(NULLIF(REPLACE(REIMB, ',', ''), '') AS DECIMAL(38,2)), 0)
            , 0) AS [NET PAYABLE (W/O REIM)],

            ISNULL([TOTAL DEDUCTION],0) AS [TOTAL DEDUCTION],
            ISNULL(PF,0)                AS PF,
            ISNULL(ESI,0)               AS ESI,
            ISNULL([L.W.F.],0)          AS LWF,
            ISNULL(TRY_CAST(TDS      AS DECIMAL(18,12)),0) AS TDS,
            ISNULL(TRY_CAST([P-TAX]  AS DECIMAL(18,12)),0) AS [P-TAX],
            ISNULL(TRY_CAST([CASH SHORT] AS DECIMAL(18,12)),0) AS [CASH SHORT],
            ISNULL(TRY_CAST(DIESEL   AS DECIMAL(18,12)),0) AS DIESEL,
            ISNULL(TRY_CAST(PENALTY  AS DECIMAL(18,12)),0) AS PENALTY,
            ISNULL(TRY_CAST(LOAN     AS DECIMAL(18,12)),0) AS LOAN,
            ISNULL(TRY_CAST([MONTHLY ADVANCE] AS DECIMAL(18,12)),0) AS [MONTHLY ADVANCE],

            ISNULL([PF (EMPLOYER)],0)   AS [PF (EMPLOYER)],
            ISNULL([ESIC (EMPLOYER)],0) AS [ESIC (EMPLOYER)],

            ISNULL([EL LEAVE OP_BAL] + [CL LEAVE OP_BAL] + [CO LEAVE OP_BAL] +
                   TRY_CAST(CASE WHEN [SL LEAVE OP_BAL] = '' THEN 0 ELSE [SL LEAVE OP_BAL] END AS DECIMAL(8,2)),0) AS [LEAVE OP_BAL],

            ISNULL([EL LEAVE CLS_BAL] + [CL LEAVE CLS_BAL] + [CO LEAVE CLS_BAL] +
                   TRY_CAST(CASE WHEN [SL LEAVE CLS_BAL] = '' THEN 0 ELSE [SL LEAVE CLS_BAL] END AS DECIMAL(8,2)),0) AS [LEAVE CLS_BAL],

            ISNULL([EL LEAVE EARN] + [CL LEAVE EARN] + [CO LEAVE EARN] +
                   TRY_CAST(CASE WHEN [SL LEAVE EARN] = '' THEN 0 ELSE [SL LEAVE EARN] END AS DECIMAL(8,2)),0) AS [LEAVE EARN THIS MTH],

            ISNULL([EL LEAVE AVAILED] + [CL LEAVE AVAILED] + [CO LEAVE AVAILED] +
                   TRY_CAST(CASE WHEN [SL LEAVE AVAILED] = '' THEN 0 ELSE [SL LEAVE AVAILED] END AS DECIMAL(8,2)),0) AS [LEAVE Availed],

            -- Leave balances now come through with native scale intact.
            -- No need to cast to decimal(8,2) to "fix" precision.
            ISNULL([EL LEAVE OP_BAL],0)   AS [EL LEAVE OP_BAL],
            ISNULL([EL LEAVE CLS_BAL],0)  AS [EL LEAVE CLS_BAL],
            ISNULL([EL LEAVE EARN],0)     AS [EL LEAVE EARN],
            ISNULL([EL LEAVE AVAILED],0)  AS [EL LEAVE AVAILED],
            ISNULL([CL LEAVE OP_BAL],0)   AS [CL LEAVE OP_BAL],
            ISNULL([CL LEAVE CLS_BAL],0)  AS [CL LEAVE CLS_BAL],
            ISNULL([CL LEAVE EARN],0)     AS [CL LEAVE EARN],
            ISNULL([CL LEAVE AVAILED],0)  AS [CL LEAVE AVAILED],
            ISNULL([CO LEAVE OP_BAL],0)   AS [CO LEAVE OP_BAL],
            ISNULL([CO LEAVE CLS_BAL],0)  AS [CO LEAVE CLS_BAL],
            ISNULL([CO LEAVE EARN],0)     AS [CO LEAVE EARN],
            ISNULL([CO LEAVE AVAILED],0)  AS [CO LEAVE AVAILED],

            TRY_CAST(CASE WHEN [SL LEAVE OP_BAL]  = '' THEN 0 ELSE [SL LEAVE OP_BAL]  END AS DECIMAL(8,2)) AS [SL LEAVE OP_BAL],
            TRY_CAST(CASE WHEN [SL LEAVE CLS_BAL] = '' THEN 0 ELSE [SL LEAVE CLS_BAL] END AS DECIMAL(8,2)) AS [SL LEAVE CLS_BAL],
            TRY_CAST(CASE WHEN [SL LEAVE EARN]    = '' THEN 0 ELSE [SL LEAVE EARN]    END AS DECIMAL(8,2)) AS [SL LEAVE EARN],
            TRY_CAST(CASE WHEN [SL LEAVE AVAILED] = '' THEN 0 ELSE [SL LEAVE AVAILED] END AS DECIMAL(8,2)) AS [SL LEAVE AVAILED],

            TRY_CAST([BONUS B/F FROM LAST MTH]   AS DECIMAL(18,2)) AS [BONUS B/F FROM LAST MTH],
            TRY_CAST([BONUS EARNED]              AS DECIMAL(18,2)) AS [BONUS EARNED],
            TRY_CAST([BONUS C/F FROM NEXT MTH]   AS DECIMAL(18,2)) AS [BONUS C/F FROM NEXT MTH],
            TRY_CAST([GRATUITY B/F FROM LAST MTH] AS DECIMAL(18,2)) AS [GRATUITY B/F FROM LAST MTH],
            TRY_CAST([GRATUITY EARNED]           AS DECIMAL(18,2)) AS [GRATUITY EARNED],
            TRY_CAST([GRATUITY C/F FROM NEXT MTH] AS DECIMAL(18,2)) AS [GRATUITY C/F FROM NEXT MTH],

            COALESCE(TRY_CAST([MACHINE ATTENDENCE] AS DECIMAL(18,2)), 0)
            + COALESCE(TRY_CAST([MANUAL PRESENT]    AS DECIMAL(18,2)), 0) AS [TTL ATTENDANCE],

            TRY_CAST([MACHINE ATTENDENCE] AS DECIMAL(18,2)) AS [MACHINE ATTENDENCE],
            TRY_CAST([MANUAL PRESENT]     AS DECIMAL(18,2)) AS [MANUAL PRESENT],

            ISNULL(TRY_CAST([BGT DAYS WKL-OF] AS DECIMAL(18,12)),0) AS [BGT DAYS WKL-OF],
            ISNULL([ACT DAYS WK-OFF (WO LEAVE)],0) AS [ACT DAYS WK-OFF (WO LEAVE)],
            TRY_CAST([HolidayOff] AS DECIMAL(18,12)) AS HLD,

            ISNULL(CASE WHEN [ACT DAYS WK-OFF (WO LEAVE)] = 0
                        THEN 0
                        ELSE @Pow_wk - [ACT DAYS WK-OFF (WO LEAVE)] END, 0) AS POW,

            ISNULL([GROSS PAYABLE DAYS (INI) (W/O LEAVE)],0) AS [GROSS PAYABLE DAYS (INI) (W/O LEAVE)],
            ISNULL([TOTAL LEAVE AVAILED],0) AS [TOTAL LEAVE AVAILED],
            ISNULL([EL LEAVE AVAILED],0)    AS [EL AVAILED],
            ISNULL([CL LEAVE AVAILED],0)    AS [CL AVAILED],
            ISNULL([CO LEAVE AVAILED],0)    AS [CO AVAILED],
            ISNULL(TRY_CAST([SL LEAVE AVAILED] AS DECIMAL(18,12)),0) AS [SL AVAILED],
            ISNULL([PAYABLE DAYS],0)  AS [PAYABLE DAYS],
            ISNULL(ABSENT,0)          AS ABSENT,
            ISNULL([EXTRA DAY CNT],0) AS [EXTRA DAY CNT],
            ISNULL(REIMB,0)           AS [REIM PAYAMENT],
            ISNULL(REMARKS,'')        AS [REMARKS]

        FROM #SalaryFormat S
        -- No Month filter needed here; #SalaryFormat was already filtered
    ),

    CTE_FINAL AS
    (
        SELECT DISTINCT *
        FROM CTE_BASE_DATA B
        LEFT JOIN CTE_SALARY S ON B.[Employee Code] = S.[E.CODE]
    )

    SELECT DISTINCT
         [LOCATION CODE]
        ,[LOCATION]
        ,ISNULL([STATE],'') AS [STATE]
        ,[Employee Code]
        ,[NAME]
        ,[GENDER]
        ,[D.O.B]
        ,[JOINING DATE]
        ,[MOBILE NO.]
        ,[LEAVING DATE]
        ,[DEPARTMENT]
        ,[DESIGNATION]
        ,[STATUS]
        ,[Name of Bank]
        ,[IFSC Code]
        ,[A/c No.]
        ,[Universal A/c Number]
        ,[P.F. No.]
        ,[ESIC_NO]
        ,[PAN No.]
        ,[Aadhar No.]
        ,[P.F. Applicable?]
        ,[E.S.I. Applicable?]
        ,ISNULL([F.P.F. Applicable?],'NA')      AS [F.P.F. Applicable?]
        ,ISNULL([O.T. Applicable?],'NA')        AS [O.T. Applicable?]
        ,ISNULL([P.Tax Applicable?],'NA')       AS [P.Tax Applicable?]
        ,ISNULL([Bonus Applicable?],'NA')       AS [Bonus Applicable?]
        ,ISNULL([WK-OFF PAY APPLICABLE?],'NA')  AS [WK-OFF PAY APPLICABLE?]
        ,ISNULL([MACHINE NO],'')                AS [MACHINE NO]
        ,ISNULL([MACHINE STATUS (ON/OFF)],'')   AS [MACHINE STATUS (ON/OFF)]
        ,ISNULL([BGT DAY],0)                    AS [BGT DAY]
        ,ISNULL(CAST([ACT PRESENT MTH DAYS] AS NUMERIC(18,5)),0.0) AS [ACT PRESENT MTH DAYS]
        ,ISNULL(CAST([MACHINE_ATTENDENCE]   AS NUMERIC(18,2)),0.0) AS [MACHINE_ATTENDENCE]
        ,ISNULL(CAST([MANUAL DAYS]          AS NUMERIC(18,2)),0.0) AS [MANUAL DAYS]
        ,ISNULL(CAST([PAY DAYS]             AS NUMERIC(18,2)),0.0) AS [PAY DAYS]
        ,ISNULL([GROSS SALARY-PAYABLE], 0.0) AS [GROSS SALARY-PAYABLE]
        ,ISNULL([NET SALARY-PAYABLE],   0.0) AS [NET SALARY-PAYABLE]
        ,ISNULL([SALARY HOLD Y/N],'')        AS [SALARY HOLD Y/N]
        ,ISNULL([SALARY HOLD REASON],'')     AS [SALARY HOLD REASON]
        ,ISNULL([SALARY SENT TO BANK],'')    AS [SALARY SENT TO BANK]
        ,ISNULL([FINAL STATUS (PAID/DUE)],'') AS [FINAL STATUS (PAID/DUE)]
        ,ISNULL([MINIMUM WAGES],0.0)         AS [MINIMUM WAGES]
        ,ISNULL([Basic Salary Rate],0.0)     AS [Basic Salary Rate]
        ,ISNULL([H.R.A. Rate],0)             AS [H.R.A. Rate]
        ,ISNULL([D.A. RATE],0)               AS [D.A. RATE]
        ,ISNULL([C.C.A. Rate],0)             AS [C.C.A. Rate]
        ,ISNULL([SPECIAL ALLOWANCE RATE],0)  AS [SPECIAL ALLOWANCE RATE]
        ,ISNULL([REIMB RATE],0)              AS [REIMB RATE]
        ,ISNULL([Fuel and Maintenance],0)    AS [Fuel and Maintenance]
        ,ISNULL([Books and Periodicals],0)   AS [Books and Periodicals]
        ,ISNULL([Professional Attire],0)     AS [Professional Attire]
        ,ISNULL([Driver Wages],0)            AS [Driver Wages]
        ,ISNULL([MOBILE BILL],0)             AS [MOBILE BILL]
        ,ISNULL([Meal Voucher],0)            AS [Meal Voucher]
        ,ISNULL([GROSS SALARY RATE],0)       AS [GROSS SALARY RATE]
        ,ISNULL([BASIC SALARY],0)            AS [BASIC SALARY]
        ,ISNULL([H.R.A.],0)                  AS [H.R.A.]
        ,ISNULL([D.A],0)                     AS [D.A]
        ,ISNULL([C.C.A.],0)                  AS [C.C.A.]
        ,ISNULL([SPECIAL ALLOWANCE],0)       AS [SPECIAL ALLOWANCE]
        ,ISNULL([Fuel and Maintenance (REIMB)],0)  AS [Fuel and Maintenance (REIMB)]
        ,ISNULL([Books and Periodicals (REIMB)],0) AS [Books and Periodicals (REIMB)]
        ,ISNULL([Professional Attire (REIMB)],0)   AS [Professional Attire (REIMB)]
        ,ISNULL([Driver Wages (REIMB)],0)          AS [Driver Wages (REIMB)]
        ,ISNULL([Mobile Bill (REIMB)],0)           AS [Mobile Bill (REIMB)]
        ,ISNULL([Meal Voucher (REIMB)],0)          AS [Meal Voucher (REIMB)]
        ,ISNULL([GROSS EARNING (WITH REIMB)],0)    AS [GROSS EARNING (WITH REIMB)]
        ,ISNULL([GROSS EARNING (W/O REIM)],0)      AS [GROSS EARNING (W/O REIM)]
        ,ISNULL([OT. AMT],0)                       AS [OT. AMT]
        ,ISNULL([INCENTIVE AMT],0)                 AS [INCENTIVE AMT]
        ,ISNULL([FOODING ALL],0)                   AS [FOODING ALL]
        ,ISNULL([ARRERS],0)                        AS [ARRERS]
        ,ISNULL([overtime],0)                      AS [overtime]
        ,ISNULL([EXTRA DAYS ALLOWANCE],0)          AS [EXTRA DAYS ALLOWANCE]
        ,ISNULL([FINAL Gross EARNING (Actual After Deduction AND AddONS)],0) AS [FINAL Gross EARNING (Actual After Deduction AND AddONS)]
        ,ISNULL([Reimbursement],0.0)               AS [Reimbursement]
        ,ISNULL([NET PAYABLE (W/O REIM)],0)        AS [NET PAYABLE (W/O REIM)]
        ,ISNULL([TOTAL DEDUCTION],0)               AS [TOTAL DEDUCTION]
        ,ISNULL([PF],0)                            AS [PF]
        ,ISNULL(CAST([ESI] AS NUMERIC(18,2)),0)    AS [ESI]
        ,ISNULL(LWF,0.0)                           AS LWF
        ,ISNULL(CAST([TDS]        AS NUMERIC(18,2)),0) AS [TDS]
        ,ISNULL(CAST([P-TAX]      AS NUMERIC(18,2)),0) AS [P-TAX]
        ,ISNULL(CAST([CASH SHORT] AS NUMERIC(18,2)),0) AS [CASH SHORT]
        ,ISNULL(CAST([DIESEL]     AS NUMERIC(18,2)),0) AS [DIESEL]
        ,ISNULL(CAST([PENALTY]    AS NUMERIC(18,2)),0) AS [PENALTY]
        ,ISNULL(CAST([LOAN]       AS NUMERIC(18,2)),0) AS [LOAN]
        ,ISNULL(CAST([MONTHLY ADVANCE] AS NUMERIC(18,2)),0) AS [MONTHLY ADVANCE]
        ,ISNULL([PF (EMPLOYER)],0)   AS [PF (EMPLOYER)]
        ,ISNULL([ESIC (EMPLOYER)],0) AS [ESIC (EMPLOYER)]
        ,ISNULL([LEAVE OP_BAL],0)         AS [LEAVE OP_BAL]
        ,ISNULL([LEAVE CLS_BAL],0)        AS [LEAVE CLS_BAL]
        ,ISNULL([LEAVE EARN THIS MTH],0)  AS [LEAVE EARN THIS MTH]
        ,ISNULL([LEAVE Availed],0)        AS [LEAVE Availed]

        -- Leave balances now carry their native precision straight through.
        ,ISNULL([EL LEAVE OP_BAL],0)   AS [EL LEAVE OP_BAL]
        ,ISNULL([EL LEAVE CLS_BAL],0)  AS [EL LEAVE CLS_BAL]
        ,ISNULL([EL LEAVE EARN],0)     AS [EL LEAVE EARN]
        ,ISNULL([EL LEAVE AVAILED],0)  AS [EL LEAVE AVAILED]
        ,ISNULL([CL LEAVE OP_BAL],0)   AS [CL LEAVE OP_BAL]
        ,ISNULL([CL LEAVE CLS_BAL],0)  AS [CL LEAVE CLS_BAL]
        ,ISNULL([CL LEAVE EARN],0)     AS [CL LEAVE EARN]
        ,ISNULL([CL LEAVE AVAILED],0)  AS [CL LEAVE AVAILED]
        ,ISNULL([CO LEAVE OP_BAL],0)   AS [CO LEAVE OP_BAL]
        ,ISNULL([CO LEAVE CLS_BAL],0)  AS [CO LEAVE CLS_BAL]
        ,ISNULL([CO LEAVE EARN],0)     AS [CO LEAVE EARN]
        ,ISNULL([CO LEAVE AVAILED],0)  AS [CO LEAVE AVAILED]
        ,ISNULL([SL LEAVE OP_BAL],0)   AS [SL LEAVE OP_BAL]
        ,ISNULL([SL LEAVE CLS_BAL],0)  AS [SL LEAVE CLS_BAL]
        ,ISNULL([SL LEAVE EARN],0)     AS [SL LEAVE EARN]
        ,ISNULL([SL LEAVE AVAILED],0)  AS [SL LEAVE AVAILED]

        ,ISNULL([BONUS B/F FROM LAST MTH],0)     AS [BONUS B/F FROM LAST MTH]
        ,ISNULL([BONUS EARNED],0)                AS [BONUS EARNED]
        ,ISNULL([BONUS C/F FROM NEXT MTH],0)     AS [BONUS C/F FROM NEXT MTH]
        ,ISNULL([GRATUITY B/F FROM LAST MTH],0)  AS [GRATUITY B/F FROM LAST MTH]
        ,ISNULL([GRATUITY EARNED],0)             AS [GRATUITY EARNED]
        ,ISNULL([GRATUITY C/F FROM NEXT MTH],0)  AS [GRATUITY C/F FROM NEXT MTH]
        ,ISNULL([TTL ATTENDANCE],0)              AS [TTL ATTENDANCE]
        ,ISNULL([MACHINE ATTENDENCE],0)          AS [MACHINE ATTENDENCE]
        ,ISNULL([MANUAL PRESENT],0.0)            AS [MANUAL PRESENT]
        ,ISNULL([GEO FENCE],0.0)                 AS [GEO FENCE]
        ,ISNULL(CAST([BGT DAYS WKL-OF] AS NUMERIC(18,2)),0) AS [BGT DAYS WKL-OF]
        ,ISNULL([ACT DAYS WK-OFF (WO LEAVE)],0.0) AS [ACT DAYS WK-OFF (WO LEAVE)]
        ,ISNULL(CAST([HLD] AS DECIMAL(18,2)),0)  AS [HLD]
        ,ISNULL([POW],0.0)                       AS [POW]
        ,ISNULL([GROSS PAYABLE DAYS (INI) (W/O LEAVE)],0.0) AS [GROSS PAYABLE DAYS (INI) (W/O LEAVE)]
        ,ISNULL([TOTAL LEAVE AVAILED],0.0)       AS [TOTAL LEAVE AVAILED]
        ,ISNULL([EL AVAILED],0.0)                AS [EL AVAILED]
        ,ISNULL([CL AVAILED],0.0)                AS [CL AVAILED]
        ,ISNULL([CO AVAILED],0.0)                AS [CO AVAILED]
        ,ISNULL(CAST([SL AVAILED] AS NUMERIC(18,2)),0.0) AS [SL AVAILED]
        ,ISNULL([PAYABLE DAYS],0.0)              AS [PAYABLE DAYS]
        ,ISNULL([ABSENT],0.0)                    AS [ABSENT]
        ,ISNULL([EXTRA DAY CNT],0.0)             AS [EXTRA DAY CNT]
        ,ISNULL([REIM PAYAMENT],0.0)             AS [REIM PAYAMENT]
        ,ISNULL([REMARKS],'')                    AS [REMARKS]
        ,PUNCH                                   AS [LAST_PUNCH]
        ,DAY(EOMONTH(@MonthStart)) - [PAYABLE DAYS] AS [LWP]
    FROM CTE_FINAL A
    LEFT JOIN ATTENDANCE_CTE B ON A.[Employee Code] = B.E_CODE
    WHERE ([NET SALARY-PAYABLE] > 0 OR [TOTAL DEDUCTION] > 0);

    ------------------------------------------------------------------
    -- 4. Cleanup
    ------------------------------------------------------------------
    IF OBJECT_ID('tempdb..#SalaryFormat') IS NOT NULL DROP TABLE #SalaryFormat;
    IF OBJECT_ID('tempdb..#PaidByBank')   IS NOT NULL DROP TABLE #PaidByBank;
    IF OBJECT_ID('tempdb..#PaidInCash')   IS NOT NULL DROP TABLE #PaidInCash;
    IF OBJECT_ID('tempdb..#EmpView')      IS NOT NULL DROP TABLE #EmpView;
    IF OBJECT_ID('tempdb..#LocMaster')    IS NOT NULL DROP TABLE #LocMaster;

END
GO
