/* Run VWW01 salary on a CALENDAR MONTH cycle (1st to month end)
   ===========================================================================
   Sep-26 for VWW01 means 01-Sep-2026 .. 30-Sep-2026, not the 26-Aug..25-Sep
   that the rest of the company uses.

   NOTHING EXISTING IS TOUCHED
     * No existing procedure is altered or dropped. These are three NEW
       objects with new names, created with CREATE OR ALTER.
     * dbo.SalaryCyclePolicy is NOT modified. Its live row
       (Custom / Previous / 26 / 25) keeps applying to every other store.
     * No table is deleted or truncated and no row is removed anywhere.
     * Drop these three procs afterwards and the system is exactly as before.

   WHY A COPY AND NOT A CONFIG CHANGE
     The cycle is chosen in usp_GetMonthlyAttendanceSummary_WithStoreRules_Single_Dev
     from dbo.SalaryCyclePolicy. That table HAS a LocationCode column, but the
     proc reads it with no LocationCode filter:

         SELECT TOP 1 @PolicyType = [Type], ...
         FROM dbo.SalaryCyclePolicy
         WHERE EffectiveDate <= @MonthStart
         ORDER BY EffectiveDate DESC;

     So adding a VWW01 row does NOT scope to VWW01 -- and if its EffectiveDate
     is the newest, TOP 1 hands that policy to the WHOLE COMPANY. The column
     was designed for this and never wired up. Until it is, per-store cycles
     have to come from a separate object.

   WHAT THE THREE COPIES CHANGE, and nothing else
     1. usp_GetMonthlyAttendanceSummary_WithStoreRules_Single_VWW01
        Forces @StartDate/@EndDate to the calendar month after the policy
        block. Every other line is identical to the original.
     2. usp_MergeEmpAttendanceFromMonthlySummary_Single_VWW01
        Identical, except it calls the summary copy above.
     3. prc_runecode_iterate_New_Dev_LocationWise_VWW01
        Identical, except the attendance refresh runs PER EMPLOYEE of the
        given store instead of with a NULL ecode. See the comment in the body:
        the NULL form rebuilds all 68,850 employees for the month.

   READ THIS BEFORE RUNNING
     * VWW01 has 52 active employees, 58 with Sep-26 attendance.
     * Salary for Sep-26 has ALREADY been run for VWW01: 4 batches, 55
       snapshot rows. Re-running allocates a NEW BatchNo; the old batches are
       left in place, nothing is overwritten there.
     * The run DOES overwrite those 58 employees' rows in EmpAttendanceMaster
       for Sep-26, replacing 26-25 figures with 1-30 figures. That is the
       point of the exercise, but STEP 1 below backs them up first so it is
       reversible.
     * Run it from SSMS, not the API: the inner work is slow and the API
       times out at 600 s.
   ===========================================================================*/
SET NOCOUNT ON;
GO

/*===========================================================================
  STEP 1 - back up the attendance rows this run will overwrite.
  SELECT INTO only; reads the live table, writes a new dated one.
===========================================================================*/
IF OBJECT_ID('dbo.EmpAttendanceMaster_Bak_VWW01_Sep26_20261001') IS NOT NULL
BEGIN
    PRINT 'backup table already exists - rename it first if you want a fresh one';
END
ELSE
BEGIN
    SELECT m.*
    INTO dbo.EmpAttendanceMaster_Bak_VWW01_Sep26_20261001
    FROM dbo.EmpAttendanceMaster m
    JOIN dbo.tblEmployee  e ON e.Ecode = m.E_CODE
    JOIN dbo.tblLocation  l ON l.LocationId = e.LocationId
    WHERE m.[MONTH] = 'Sep-26' AND l.STCode = 'VWW01';

    PRINT 'attendance rows backed up: ' + CAST(@@ROWCOUNT AS VARCHAR(10));
END
GO

/*=========================================================================== 
  STEP 2 - the attendance summary, forced to the calendar month.
===========================================================================*/
/*=========================================================================
  usp_GetMonthlyAttendanceSummary_WithStoreRules_Single_VWW01  (v2 - CONSERVATIVE)
  -----------------------------------------------------------------------
  GOAL:
    Preserve v1 bucket logic EXACTLY (MachineVal, ManualVal, WeekendVal,
    GeoVal mappings stay 1:1) -- only fix the silent-zero gaps where
    v1 maps a real status to 0.0 because it has no branch for it.

  FIXES vs v1 (additive only, no existing branch is rewritten):
    1. Status = 'Half Day Present'    -> credit 0.5  (v1 -> 0.0 silently)
    2. Status = 'Manual Present'      -> credit 1.0  (v1 -> 0.0 silently
                                                       unless minutes parse cleanly)
    3. Status = 'MIS' with minutes    -> minutes-based credit
                                         (v1 -> 0.0 silently)
    4. Mispunch '00:00' bug bypass    -> already protected; no change
    5. NC view picks up new statuses too

  EVERYTHING ELSE stays identical:
    - Same minute-parser inline (both formats, same thresholds)
    - Same IsWeeklyOffByStore rules (same store list, same designation
      exclusions, same DATEPART(WEEKDAY) checks)
    - Same v1 quirks preserved (e.g. GF on weekend lands in WeekendVal AND
      GeoVal -- if production reports rely on this, do not change it here)
    - Same column names, same output shape, same DECIMAL(9,2) casts
=========================================================================*/

CREATE   PROCEDURE [dbo].[usp_GetMonthlyAttendanceSummary_WithStoreRules_Single_VWW01]
    @MonthToken VARCHAR(7),
    @ECode      NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET DATEFIRST 7;

    DECLARE @StartDate  DATE,
            @EndDate    DATE,
            @MonthLabel CHAR(7);

    DECLARE @MonthStart DATE;
    DECLARE @MonthEnd   DATE;

    DECLARE @PolicyType VARCHAR(20);
    DECLARE @CustomType VARCHAR(20);
    DECLARE @FromDay    INT;
    DECLARE @ToDay      INT;

    DECLARE @MonthName  VARCHAR(3);
    DECLARE @MonthNo    INT;
    DECLARE @Year       INT;

    DECLARE @TokenUpper VARCHAR(7) = UPPER(@MonthToken);

    SET @MonthName = LEFT(@TokenUpper, 3);

    SET @MonthNo = CASE @MonthName
        WHEN 'JAN' THEN 1  WHEN 'FEB' THEN 2  WHEN 'MAR' THEN 3
        WHEN 'APR' THEN 4  WHEN 'MAY' THEN 5  WHEN 'JUN' THEN 6
        WHEN 'JUL' THEN 7  WHEN 'AUG' THEN 8  WHEN 'SEP' THEN 9
        WHEN 'OCT' THEN 10 WHEN 'NOV' THEN 11 WHEN 'DEC' THEN 12
    END;

    SET @Year = 2000 + CAST(RIGHT(@TokenUpper, 2) AS INT);

    IF @MonthNo IS NULL OR RIGHT(@TokenUpper, 2) NOT LIKE '[0-9][0-9]'
    BEGIN
        RAISERROR('Invalid @MonthToken. Expect MMM-YY, e.g. JUN-25.', 16, 1);
        RETURN;
    END

    SET @MonthStart = DATEFROMPARTS(@Year, @MonthNo, 1);
    SET @MonthEnd   = EOMONTH(@MonthStart);

    SELECT TOP 1
        @PolicyType = [Type],
        @CustomType = [Custom_type],
        @FromDay    = [From],
        @ToDay      = [To]
    FROM dbo.SalaryCyclePolicy
    WHERE EffectiveDate <= @MonthStart
    ORDER BY EffectiveDate DESC;

    SET @PolicyType = ISNULL(@PolicyType, 'Monthly');
    SET @CustomType = ISNULL(@CustomType, '');

    IF (@PolicyType = 'Monthly')
    BEGIN
        SET @StartDate = @MonthStart;
        SET @EndDate   = @MonthEnd;
    END
    ELSE IF (@PolicyType = 'Custom' AND @CustomType = 'Same')
    BEGIN
        DECLARE @CurrMonthLastDay INT = DAY(@MonthEnd);
        SET @StartDate = DATEFROMPARTS(YEAR(@MonthStart), MONTH(@MonthStart),
                            CASE WHEN @FromDay > @CurrMonthLastDay THEN @CurrMonthLastDay ELSE @FromDay END);
        SET @EndDate   = DATEFROMPARTS(YEAR(@MonthStart), MONTH(@MonthStart),
                            CASE WHEN @ToDay   > @CurrMonthLastDay THEN @CurrMonthLastDay ELSE @ToDay   END);
    END
    ELSE IF (@PolicyType = 'Custom' AND @CustomType = 'Previous')
    BEGIN
        DECLARE @PrevMonthStart DATE = DATEADD(MONTH, -1, @MonthStart);
        DECLARE @PrevMonthLastDay INT = DAY(EOMONTH(@PrevMonthStart));
        DECLARE @CurrMonthLastDay2 INT = DAY(@MonthEnd);

        SET @StartDate = DATEFROMPARTS(YEAR(@PrevMonthStart), MONTH(@PrevMonthStart),
                            CASE WHEN @FromDay > @PrevMonthLastDay THEN @PrevMonthLastDay ELSE @FromDay END);
        SET @EndDate   = DATEFROMPARTS(YEAR(@MonthStart), MONTH(@MonthStart),
                            CASE WHEN @ToDay   > @CurrMonthLastDay2 THEN @CurrMonthLastDay2 ELSE @ToDay   END);
    END
    ELSE
    BEGIN
        SET @StartDate = @MonthStart;
        SET @EndDate   = @MonthEnd;
    END;

    /*=====================================================================
      VWW01 OVERRIDE -- the only behavioural change in this copy.
      The policy block above is left exactly as it is (so this proc stays
      easy to diff against the original), and the window is then forced to
      the CALENDAR MONTH: 1st to the last day. For Sep-26 that is
      01-Sep-2026 .. 30-Sep-2026, instead of the 26-Aug..25-Sep the live
      SalaryCyclePolicy row (Custom/Previous/26/25) would otherwise give.
      dbo.SalaryCyclePolicy is NOT read differently and NOT modified.
    =====================================================================*/
    SET @StartDate = @MonthStart;
    SET @EndDate   = @MonthEnd;

    SET @MonthLabel = @TokenUpper;

    /*=====================================================================
      Daily CTE: same as v1 plus an inline parsed minutes column so we
      stop repeating the parser six times. Behaviour is identical:
        - Mispunch -> '00:00' (forced by v1)
        - 'X hours and Y minutes' -> H*60+M
        - 'HH:MM'                 -> H*60+M
        - else                    -> 0
    =====================================================================*/
    ;WITH Daily AS
    (
        SELECT
            f.ECode,
            f.AttendanceDate,
            f.Status,

            /* NC-Status: v1 logic preserved -- treats Quarter Day Absent
               as Present if minutes >= 8h30m */
            [NC Status] = CASE
                WHEN f.Status = 'Quarter Day Absent'
                 AND (
                    CASE
                        WHEN CHARINDEX('hours',   f.TotalWorkingMinutes) > 0
                         AND CHARINDEX('minutes', f.TotalWorkingMinutes) > 0
                        THEN
                            TRY_CAST(LTRIM(RTRIM(LEFT(f.TotalWorkingMinutes,
                                CHARINDEX(' hours', f.TotalWorkingMinutes) - 1))) AS INT) * 60
                          + TRY_CAST(LTRIM(RTRIM(SUBSTRING(f.TotalWorkingMinutes,
                                CHARINDEX('and', f.TotalWorkingMinutes) + 4,
                                CHARINDEX(' minutes', f.TotalWorkingMinutes)
                                    - (CHARINDEX('and', f.TotalWorkingMinutes) + 4)
                            ))) AS INT)
                        WHEN CHARINDEX(':', f.TotalWorkingMinutes) > 0
                        THEN TRY_CAST(LEFT(f.TotalWorkingMinutes,
                                CHARINDEX(':', f.TotalWorkingMinutes) - 1) AS INT) * 60
                           + TRY_CAST(SUBSTRING(f.TotalWorkingMinutes,
                                CHARINDEX(':', f.TotalWorkingMinutes) + 1, 2) AS INT)
                        ELSE 0
                    END
                 ) >= (8 * 60 + 30)
                THEN 'Present'
                ELSE f.Status
            END,

            f.IsRegularize,
            f.STCode,
            f.DesignationName,

            /* Mispunch is forced to 0 minutes per v1 */
            TotalWorkingMinutes = CASE WHEN f.Status = 'Mispunch' THEN '00:00'
                                       ELSE f.TotalWorkingMinutes END,

            /* Pre-parsed minutes - DRY replacement for the 6x inline blocks */
            ParsedMinutes =
                CASE
                    WHEN f.Status = 'Mispunch' THEN 0
                    WHEN f.TotalWorkingMinutes IS NULL OR f.TotalWorkingMinutes = '' THEN 0
                    WHEN CHARINDEX('hours',   f.TotalWorkingMinutes) > 0
                     AND CHARINDEX('minutes', f.TotalWorkingMinutes) > 0
                    THEN
                        TRY_CAST(LTRIM(RTRIM(LEFT(f.TotalWorkingMinutes,
                            CHARINDEX(' hours', f.TotalWorkingMinutes) - 1))) AS INT) * 60
                      + TRY_CAST(LTRIM(RTRIM(SUBSTRING(f.TotalWorkingMinutes,
                            CHARINDEX('and', f.TotalWorkingMinutes) + 4,
                            CHARINDEX(' minutes', f.TotalWorkingMinutes)
                                - (CHARINDEX('and', f.TotalWorkingMinutes) + 4)
                        ))) AS INT)
                    WHEN CHARINDEX(':', f.TotalWorkingMinutes) > 0
                    THEN TRY_CAST(LEFT(f.TotalWorkingMinutes,
                            CHARINDEX(':', f.TotalWorkingMinutes) - 1) AS INT) * 60
                       + TRY_CAST(SUBSTRING(f.TotalWorkingMinutes,
                            CHARINDEX(':', f.TotalWorkingMinutes) + 1, 2) AS INT)
                    ELSE 0
                END,

            /* Same store-rule weekly off as v1 -- unchanged */
            IsWeeklyOffByStore =
                CASE
                    WHEN UPPER(f.STCode) IN ('RH01','RD04')
                        THEN CASE WHEN DATEPART(WEEKDAY, f.AttendanceDate) IN (1,7) THEN 1 ELSE 0 END

                    WHEN UPPER(f.STCode) IN
                        ('DB03','DJ01','DK02','DM01','DN01','DO01',
                         'DU05','DU06','DW01','DW02','DH24','DH26','RH02')
                    THEN CASE
                            WHEN UPPER(ISNULL(f.DesignationName,'')) IN ('HELPER','DRIVER') THEN 0
                            WHEN DATEPART(WEEKDAY, f.AttendanceDate) = 1 THEN 1
                            ELSE 0
                         END

                    ELSE 0
                END
        FROM dbo.fn_GetMonthlyPunchesRange_productionnewnick_live(@StartDate, @EndDate, @ECode) AS f
        WHERE f.ECode = @ECode OR @ECode IS NULL
    ),

    /*=====================================================================
      Scored: same four buckets as v1.
      Each bucket preserves v1's exact CASE structure -- additions are
      inline marked with -- ADD: comments.
    =====================================================================*/
    Scored AS
    (
        SELECT
            d.ECode,
            d.AttendanceDate,

            /*-------------------------------------------------------------
              MachineVal -- v1 logic preserved + Half Day Present + MIS + Manual Present
            -------------------------------------------------------------*/
            MachineVal = CAST(
                CASE
                    WHEN d.IsRegularize = 0 AND d.Status = 'Present'             THEN 1.0
                    WHEN d.IsRegularize = 0 AND d.Status = 'Quarter Day Absent'  THEN 0.75
                    WHEN d.IsRegularize = 0 AND d.Status = 'Half Day Absent'     THEN 0.5

                    -- ADD: Half Day Present (v1 missed this -> silent 0.5 loss)
                    WHEN d.IsRegularize = 0 AND d.Status = 'Half Day Present'    THEN 0.5

                    -- NOTE: Manual Present is NOT added here on purpose.
                    --       In v1, regularized days are owned by ManualVal (the MANUAL
                    --       column). Adding them here would DOUBLE-COUNT into TOTAL_PRESENT
                    --       (once via MACHINE, once via MANUAL).
                    --       The only edge case where v1 lost the day was when minutes
                    --       failed to parse -- handled below in the 'MIS' branch and by
                    --       the existing fallback minute parser.

                    -- ADD: MIS (odd punches; v1 had no branch -> silent 0)
                    WHEN d.IsRegularize = 0 AND d.Status = 'MIS' THEN
                        CASE
                            WHEN d.ParsedMinutes >= (8*60+30) THEN 1.0
                            WHEN d.ParsedMinutes >= (4*60)    THEN 0.5
                            ELSE 0.0
                        END

                    /* v1 "Holiday OR (regularize on weekly-off)" branch — minutes-based */
                    WHEN (d.IsRegularize = 0 AND d.Status = 'Holiday')
                      OR (d.IsRegularize = 1 AND d.IsWeeklyOffByStore = 1)
                    THEN
                        CASE
                            WHEN d.ParsedMinutes >= (8*60+30) THEN 1.0
                            WHEN d.ParsedMinutes >= (4*60)    THEN 0.5
                            ELSE 0.0
                        END

                    ELSE 0.0
                END
            AS DECIMAL(9,2)),

            /*-------------------------------------------------------------
              NC_MachineVal -- v1 logic preserved + same additions
            -------------------------------------------------------------*/
            NC_MachineVal = CAST(
                CASE
                    WHEN d.IsRegularize = 0 AND d.[NC Status] = 'Present'            THEN 1.0
                    WHEN d.IsRegularize = 0 AND d.[NC Status] = 'Quarter Day Absent' THEN 0.75
                    WHEN d.IsRegularize = 0 AND d.[NC Status] = 'Half Day Absent'    THEN 0.5

                    -- ADD: same additions as MachineVal so NC view stays consistent
                    WHEN d.IsRegularize = 0 AND d.[NC Status] = 'Half Day Present'   THEN 0.5
                    -- (Manual Present intentionally NOT added here -- see MachineVal note)
                    WHEN d.IsRegularize = 0 AND d.[NC Status] = 'MIS' THEN
                        CASE
                            WHEN d.ParsedMinutes >= (8*60+30) THEN 1.0
                            WHEN d.ParsedMinutes >= (4*60)    THEN 0.5
                            ELSE 0.0
                        END

                    /* v1 NC variant: Holiday/IsRegularize=1/IsRegularize=0 fallback to minutes */
                    WHEN (d.IsRegularize = 0 AND d.Status = 'Holiday')
                      OR (d.IsRegularize = 1)
                      OR (d.IsRegularize = 0)
                    THEN
                        CASE
                            WHEN d.ParsedMinutes >= (8*60+30) THEN 1.0
                            WHEN d.ParsedMinutes >= (4*60)    THEN 0.5
                            ELSE 0.0
                        END

                    ELSE 0.0
                END
            AS DECIMAL(9,2)),

            /*-------------------------------------------------------------
              ManualVal -- v1 logic preserved
            -------------------------------------------------------------*/
            ManualVal = CAST(
                CASE
                    WHEN d.IsRegularize = 1 AND d.IsWeeklyOffByStore = 0 THEN
                        CASE
                            WHEN d.ParsedMinutes >= (8*60+30) THEN 1.0
                            WHEN d.ParsedMinutes >= (4*60)    THEN 0.5
                            ELSE 0.0
                        END
                    ELSE 0.0
                END
            AS DECIMAL(9,2)),

            /*-------------------------------------------------------------
              WeekendVal -- v1 logic preserved EXACTLY
              (Yes, this means GF on weekend is ALSO counted in GeoVal --
               that's a v1 quirk we are NOT changing here.)
            -------------------------------------------------------------*/
            WeekendVal = CAST(
                CASE
                    WHEN d.IsRegularize = 0 AND d.IsWeeklyOffByStore = 1 AND d.Status = 'Present'             THEN 1.0
                    WHEN d.IsRegularize = 0 AND d.IsWeeklyOffByStore = 1 AND d.Status = 'Quarter Day Absent'  THEN 0.75
                    WHEN d.IsRegularize = 0 AND d.IsWeeklyOffByStore = 1 AND d.Status = 'Half Day Absent'     THEN 0.5
                    WHEN d.IsRegularize = 0 AND d.IsWeeklyOffByStore = 1 AND d.Status = 'POW'                 THEN 1.0

                    -- ADD: Half Day Present on weekly-off (v1 silent 0)
                    WHEN d.IsRegularize = 0 AND d.IsWeeklyOffByStore = 1 AND d.Status = 'Half Day Present'    THEN 0.5

                    /* Regularized work on weekly-off -- v1 minutes-based */
                    WHEN d.IsRegularize = 1 AND d.IsWeeklyOffByStore = 1 THEN
                        CASE
                            WHEN d.ParsedMinutes >= (8*60+30) THEN 1.0
                            WHEN d.ParsedMinutes >= (4*60)    THEN 0.5
                            ELSE 0.0
                        END

                    /* GF on weekly-off -- v1 minutes-based */
                    WHEN d.Status = 'GF' AND d.IsWeeklyOffByStore = 1 THEN
                        CASE
                            WHEN d.ParsedMinutes >= (8*60+30) THEN 1.0
                            WHEN d.ParsedMinutes >= (4*60)    THEN 0.5
                            ELSE 0.0
                        END

                    ELSE 0.0
                END
            AS DECIMAL(9,2)),

            /*-------------------------------------------------------------
              GeoVal -- v1 logic preserved EXACTLY.
              v1 had this comment: "if gf on weekend then also consider"
              meaning it INTENTIONALLY runs whether or not it's a weekly off.
              We keep that.
            -------------------------------------------------------------*/
            GeoVal = CAST(
                CASE
                    WHEN d.Status = 'GF' THEN
                        CASE
                            WHEN d.ParsedMinutes >= (8*60+30) THEN 1.0
                            WHEN d.ParsedMinutes >= (4*60)    THEN 0.5
                            ELSE 0.0
                        END
                    ELSE 0.0
                END
            AS DECIMAL(9,2))

        FROM Daily d
    ),

    Monthly AS
    (
        SELECT
            s.ECode,
            @MonthLabel AS [MONTH],
            SUM(s.MachineVal)    AS MACHINE,
            SUM(s.ManualVal)     AS MANUAL,
            SUM(s.GeoVal)        AS GF,
            (SUM(s.MachineVal) + SUM(s.ManualVal) + SUM(s.GeoVal))  AS TOTAL_PRESENT,
            SUM(s.NC_MachineVal) AS NC_TOTAL_PRESENT,
            SUM(s.WeekendVal)    AS PRESENT_ON_WEEKLYOFF
        FROM Scored s
        GROUP BY s.ECode
    )
    SELECT
        Id        = 1,
        E_CODE    = m.ECode,
        [MONTH]   = m.[MONTH],
        MACHINE   = CAST(m.MACHINE              AS DECIMAL(9,2)),
        MANUAL    = CAST(m.MANUAL               AS DECIMAL(9,2)),
        GF        = TRY_CAST(m.GF               AS DECIMAL(9,2)),
        TOTAL_PRESENT        = CAST(m.TOTAL_PRESENT        AS DECIMAL(9,2)),
        NC_TOTAL_PRESENT     = CAST(m.NC_TOTAL_PRESENT     AS DECIMAL(9,2)),
        PRESENT_ON_WEEKLYOFF = CAST(m.PRESENT_ON_WEEKLYOFF AS DECIMAL(9,2)),
        IsActive  = CAST(1 AS BIT),
        IsDeleted = CAST(0 AS BIT),
        CreatedOn = DATEADD(MILLISECOND, 0, CAST(@EndDate AS DATETIME2(3))),
        UpdatedOn = CAST(NULL AS DATETIME2(3)),
        CreatedBy = CAST(NULL AS NVARCHAR(100)),
        UpdatedBy = CAST(NULL AS NVARCHAR(100)),
        b.STCode,
        c.DesignationName
    FROM Monthly m
    LEFT JOIN dbo.tblEmployee    a ON m.ECode = a.ECode
    LEFT JOIN dbo.tblLocation    b ON b.LocationId = a.LocationId
    LEFT JOIN dbo.tblDesignation c ON a.DesignationId = c.DesignationId;
END

GO

/*===========================================================================
  STEP 3 - the merge, pointed at the summary above.
===========================================================================*/
              
CREATE PROCEDURE dbo.usp_MergeEmpAttendanceFromMonthlySummary_Single_VWW01   
--'Nov-25','V43312'            
    @MonthToken VARCHAR(7),      -- e.g. 'Sep-25' (MMM-YY)              
    @ECode      NVARCHAR(50)=NULL     -- target ECode              
AS              
BEGIN              
    SET NOCOUNT ON;              
        DECLARE @IsAllowed BIT = 0;  
  
-- Try to fetch allowed status  
SELECT   
    @IsAllowed = CASE WHEN ActionStatus = 'A' THEN 1 ELSE 0 END  
FROM EmpAttendanceMaster (NOLOCK)  
WHERE E_CODE = @ECode   
  AND MONTH = @MonthToken;  
  
-- If no record found, treat as allowed  
IF @@ROWCOUNT = 0  
BEGIN  
    SET @IsAllowed = 1;  -- No row = Allowed  
END  
  
-- If still not allowed, return  
IF ISNULL(@IsAllowed, 0) = 0  
BEGIN  
    RETURN;  
END  
     
              
    BEGIN TRY              
        BEGIN TRAN;              
      
    PRINT('Updating Attendance')  
    PRINT('sdsd'+'sdsdsd')  
        -- Safety: drop temp table if exists (leftover from prior runs)              
        IF OBJECT_ID('tempdb..#src') IS NOT NULL DROP TABLE #src;              
              
        -- Shape must match the SINGLE proc output              
        CREATE TABLE #src              
        (              
            Id                     INT,              
            E_CODE                 NVARCHAR(50),              
            [MONTH]                CHAR(7),              
            MACHINE                DECIMAL(9,2),              
            MANUAL                 DECIMAL(9,2),              
            GF DECIMAL(9,2),          
            TOTAL_PRESENT          DECIMAL(9,2),              
            NC_TOTAL_PRESENT          DECIMAL(9,2),              
            PRESENT_ON_WEEKLYOFF   DECIMAL(9,2),              
            IsActive               BIT,              
            IsDeleted              BIT,              
            CreatedOn              DATETIME2(3),              
            UpdatedOn              DATETIME2(3) NULL,              
            CreatedBy              NVARCHAR(100) NULL,              
            UpdatedBy              NVARCHAR(100) NULL,              
            STCode                 NVARCHAR(50) NULL,              
            DesignationName        NVARCHAR(200) NULL              
        );              
              
        INSERT INTO #src              
        EXEC dbo.[usp_GetMonthlyAttendanceSummary_WithStoreRules_Single_VWW01]   
        --'Nov-25','V43312'              
             @MonthToken = @MonthToken,              
             @ECode      = @ECode;              
              
        MERGE dbo.EmpAttendanceMaster AS tgt
USING
(
    SELECT
        s.E_CODE,
        s.[MONTH],
        s.MACHINE,
        s.MANUAL,
        s.GF,
        s.TOTAL_PRESENT,
        s.NC_TOTAL_PRESENT,
        s.PRESENT_ON_WEEKLYOFF,
        s.IsActive,
        s.IsDeleted,
        s.CreatedOn,
        s.CreatedBy
    FROM #src AS s
) AS src
ON  tgt.E_CODE = src.E_CODE
AND tgt.[MONTH] = src.[MONTH]
AND tgt.actionstatus = 'A'

WHEN MATCHED THEN
    UPDATE SET
        tgt.MACHINE              = src.MACHINE,
        tgt.MANUAL               = src.MANUAL,
        tgt.GF                   = src.GF,
        tgt.TOTAL_PRESENT        = src.TOTAL_PRESENT,
        tgt.NC_TOTAL_PRESENT     = src.NC_TOTAL_PRESENT,
        tgt.PRESENT_ON_WEEKLYOFF = src.PRESENT_ON_WEEKLYOFF,
        tgt.IsActive             = src.IsActive,
        tgt.IsDeleted            = src.IsDeleted,
        tgt.UpdatedOn            = GETDATE(),
        tgt.UpdatedBy            = 'SalaryRun'

WHEN NOT MATCHED BY TARGET
     AND NOT EXISTS
     (
         SELECT 1
         FROM dbo.EmpAttendanceMaster x
         WHERE x.E_CODE = src.E_CODE
           AND x.[MONTH] = src.[MONTH]
     )
THEN
    INSERT
    (
        E_CODE,
        [MONTH],
        MACHINE,
        MANUAL,
        GF,
        TOTAL_PRESENT,
        NC_TOTAL_PRESENT,
        PRESENT_ON_WEEKLYOFF,
        IsActive,
        IsDeleted,
        CreatedOn,
        CreatedBy,
        UpdatedOn,
        UpdatedBy,
        actionstatus
    )
    VALUES
    (
        src.E_CODE,
        src.[MONTH],
        src.MACHINE,
        src.MANUAL,
        src.GF,
        src.TOTAL_PRESENT,
        src.NC_TOTAL_PRESENT,
        src.PRESENT_ON_WEEKLYOFF,
        src.IsActive,
        src.IsDeleted,
        src.CreatedOn,
        COALESCE(src.CreatedBy, 'SalaryRun'),
        GETDATE(),
        'SalaryRun',
        'A'
    );         
              
       -- Cleanup              
        DROP TABLE IF EXISTS #src;              
              
        COMMIT TRAN;              
    END TRY              
    BEGIN CATCH              
        IF XACT_STATE() <> 0 ROLLBACK TRAN;              
        IF OBJECT_ID('tempdb..#src') IS NOT NULL DROP TABLE #src;              
              
        DECLARE @ErrMsg NVARCHAR(4000) = ERROR_MESSAGE(),              
                @ErrNo  INT            = ERROR_NUMBER(),              
                @ErrSev INT            = ERROR_SEVERITY(),              
                @ErrSta INT           = ERROR_STATE(),              
                @ErrLin INT            = ERROR_LINE();              
        RAISERROR('usp_MergeEmpAttendanceFromMonthlySummary_Single_VWW01 failed (%d, line %d): %s',              
                  @ErrSev, @ErrSta, @ErrNo, @ErrLin, @ErrMsg);              
        RETURN;              
    END CATCH              
END 
GO

/*===========================================================================
  STEP 4 - the runner, merging per employee of the store only.
===========================================================================*/
CREATE OR ALTER PROCEDURE [dbo].[prc_runecode_iterate_New_Dev_LocationWise_VWW01]           
    @MonthKey NVARCHAR(7),          -- Example: 'Sep-25'          
    @STCode NVARCHAR(7) = N'VWW01',   -- the store to run on the calendar-month cycle          
    @EmployeeIds NVARCHAR(MAX) = NULL,          -- Example: 'V20322,V20323'          
    @SkippedEcodesMsg NVARCHAR(MAX) OUTPUT      -- Will hold the skipped Ecode list          
AS          
BEGIN          
    SET NOCOUNT ON;          
          
    DECLARE @EmployeeId NVARCHAR(20);          
    DECLARE @BatchNo INT;          
    DECLARE @SkippedEcodes NVARCHAR(MAX) = N'';          
    DECLARE @ProcessedCount INT = 0;   -- FIX 2026-08-26: count what was actually done
          
    -- =====================================================          
    -- 1ï¸âƒ£ Cleanup any existing cursor          
    -- =====================================================          
    IF CURSOR_STATUS('local','cur') >= -1          
    BEGIN          
        BEGIN TRY CLOSE cur; END TRY BEGIN CATCH END CATCH;          
        BEGIN TRY DEALLOCATE cur; END TRY BEGIN CATCH END CATCH;          
    END          
          
    -- =====================================================          
    -- 2ï¸âƒ£ Get new Batch Number          
    -- =====================================================          
    SELECT @BatchNo = ISNULL(MAX(BatchNo), 0) + 1          
    FROM EmpAttendanceViewSnapshot;          
          
    PRINT 'New Batch Number: ' + CAST(@BatchNo AS NVARCHAR(10));          
          
    -- =====================================================          
    -- 3ï¸âƒ£ Prepare Employee List (if passed)          
    -- =====================================================          
    DECLARE @EmployeeTable TABLE (Ecode NVARCHAR(20));          
          
    IF @EmployeeIds IS NOT NULL          
    BEGIN          
        INSERT INTO @EmployeeTable (Ecode)          
        SELECT TRIM(value)          
        FROM STRING_SPLIT(@EmployeeIds, ',');          
    END          
        --update employee attendance 26-25 cycle  
    /*=====================================================================
      THE CRITICAL DIFFERENCE FROM THE ORIGINAL.

      The original runs:
          Exec usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev @MonthKey, null
      A NULL ecode makes that merge rebuild EmpAttendanceMaster for EVERY
      employee in the month -- 68,850 rows on prod for Sep-26 -- not just the
      store being processed. On a calendar-month basis that would silently
      move every other store off its 26-25 cycle.

      So here the merge is called ONCE PER EMPLOYEE of this store only. The
      blast radius is exactly the employees of @STCode and nobody else.
    =====================================================================*/
    IF CURSOR_STATUS('local','curMerge') >= -1
    BEGIN
        BEGIN TRY CLOSE curMerge; END TRY BEGIN CATCH END CATCH;
        BEGIN TRY DEALLOCATE curMerge; END TRY BEGIN CATCH END CATCH;
    END

    DECLARE @MergeEcode NVARCHAR(50);
    DECLARE @MergedCount INT = 0;

    DECLARE curMerge CURSOR LOCAL FAST_FORWARD FOR
        SELECT a.Ecode
        FROM tblEmployee AS a
        JOIN tblLocation AS c ON c.LocationId = a.LocationId
        WHERE c.STCode = @STCode
          AND (@EmployeeIds IS NULL OR a.Ecode IN (SELECT Ecode FROM @EmployeeTable));

    OPEN curMerge;
    FETCH NEXT FROM curMerge INTO @MergeEcode;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.usp_MergeEmpAttendanceFromMonthlySummary_Single_VWW01 @MonthKey, @MergeEcode;
        SET @MergedCount = @MergedCount + 1;
        FETCH NEXT FROM curMerge INTO @MergeEcode;
    END
    CLOSE curMerge;
    DEALLOCATE curMerge;

    PRINT 'Calendar-month attendance refreshed for ' + CAST(@MergedCount AS NVARCHAR(10))
        + ' employee(s) of store ' + @STCode + '.';
  
  
    -- =====================================================          
    -- 4ï¸âƒ£ Cursor for employees          
    -- =====================================================          
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR          
    SELECT a.Ecode          
    FROM tblEmployee AS a          
    LEFT JOIN EMpAttendanceMaster AS b       
        ON b.E_CODE = a.Ecode          
       AND b.[MONTH] = @MonthKey          
    Left Join tblLocation c on c.LocationId=a.LocationId    
    WHERE           
        (    
            @EmployeeIds IS NULL   -- No employee list â†’ apply attendance logic    
            --AND b.TOTAL_PRESENT > 0    
            and c.STCode=@STCode    
        )    
        OR    
        (    
            @EmployeeIds IS NOT NULL  -- Employee list passed â†’ ignore attendance    
            AND a.Ecode IN (SELECT Ecode FROM @EmployeeTable)    
   --AND b.TOTAL_PRESENT > 0    
            and c.STCode=@STCode    
        )    
  and b.MONTH=@MonthKey    
  ;    
         
          
    OPEN cur;          
          
    FETCH NEXT FROM cur INTO @EmployeeId;          
          
    WHILE @@FETCH_STATUS = 0          
    BEGIN          
        DECLARE @ExistsInSnapshot BIT = 0,          
                @ExistsInReturnByBank BIT = 0;          
          
        -- =====================================================          
        -- 5ï¸âƒ£ Check validation          
        -- =====================================================          
         SELECT @ExistsInSnapshot =        
          CASE        
            WHEN NOT EXISTS (        
                   SELECT 1        
                   FROM EmpAttendanceViewSnapshot        
                   WHERE Ecode = @EmployeeId AND [Month] = @MonthKey        
                 )        
              OR EXISTS (        
                   SELECT 1        
                   FROM (        
                     SELECT TOP (1) SalaryStatus        
                     FROM EmpAttendanceViewSnapshot                             WHERE Ecode = @EmployeeId AND [Month] = @MonthKey        
                     ORDER BY ID DESC        
                   ) t        
                   WHERE t.SalaryStatus IN (0,-1,5)        
                 )        
            THEN 1 ELSE 0        
          END;        
        
          
        SELECT @ExistsInReturnByBank = CASE WHEN EXISTS (          
            SELECT 1 FROM ReturnByBankNew           
            WHERE Ecode = @EmployeeId AND [Month] = @MonthKey          
        ) THEN 1 ELSE 0 END;          
        -- =====================================================          
        -- 6ï¸âƒ£ Decision: Process or Skip          
        -- =====================================================          
        declare @totalattendance decimal(18,2);    
    --Exec usp_MergeEmpAttendanceFromMonthlySummary_Single_Dev @MonthKey,@EmployeeId     
  select @totalattendance = TOTAL_PRESENT from EmpAttendanceMaster where    
  E_CODE = @EmployeeId AND MONTH = @MonthKey    
        IF (@ExistsInSnapshot = 1 AND @totalattendance > 0)          
        BEGIN          
            PRINT 'Processing salary for Ecode: ' + @EmployeeId;          
          
            EXEC dbo.prc_runecode_iterate_wrapper_PT_LWF_Dev @EmployeeId, @MonthKey;          
            EXEC dbo.[prc_snapshot_vw_emp_attendance_Dev] @EmployeeId, @MonthKey, @BatchNo;          
            SET @ProcessedCount = @ProcessedCount + 1;
        END          
        ELSE          
        BEGIN          
            PRINT 'âŒ Skipping ' + @EmployeeId +           
                  ' â€” Salary already processed and not in ReturnByBank.';          
          
            -- Append skipped Ecode to message          
            SET @SkippedEcodes =           
                @SkippedEcodes +           
                CASE WHEN LEN(@SkippedEcodes) > 0 THEN ',' ELSE '' END +           
                @EmployeeId;          
        END          
          
        FETCH NEXT FROM cur INTO @EmployeeId;          
    END          
          
    CLOSE cur;          
    DEALLOCATE cur;          
          
    -- =====================================================
    -- 7 Prepare output message
    --
    -- FIX 2026-08-26: this block used to report
    --     'All employees processed successfully.'
    -- whenever @SkippedEcodes was empty -- INCLUDING when the cursor matched
    -- zero employees and nothing at all was done. A mistyped @STCode, a month
    -- with no attendance, or an ecode that does not belong to the given store
    -- all produced a cheerful success message and an empty snapshot table,
    -- which is how a broken payroll run went unnoticed for days.
    -- Now the message always states how many employees were actually
    -- processed, and says so plainly when that number is zero.
    -- =====================================================
    DECLARE @Requested INT = 0;
    SELECT @Requested = COUNT(*) FROM @EmployeeTable;

    IF @ProcessedCount = 0
    BEGIN
        SET @SkippedEcodesMsg =
              'NOTHING PROCESSED - 0 employees matched for month ' + @MonthKey + '. '
            + CASE WHEN @Requested > 0
                   THEN 'Requested ' + CAST(@Requested AS NVARCHAR(10))
                        + ' ecode(s) but none matched. Check the ecode(s) exist, '
                        + 'belong to the store you passed, and have attendance '
                        + '(TOTAL_PRESENT > 0) in EMpAttendanceMaster for ' + @MonthKey + '. '
                   ELSE 'No employee had attendance (TOTAL_PRESENT > 0) for ' + @MonthKey + '. '
              END
            + 'No snapshot rows were written and no salary was calculated.';
    END
    ELSE IF LEN(@SkippedEcodes) > 0
    BEGIN
        SET @SkippedEcodesMsg =
              'Processed ' + CAST(@ProcessedCount AS NVARCHAR(10)) + ' employee(s) into batch '
            + CAST(@BatchNo AS NVARCHAR(10)) + '. '
            + 'Salary not processed for these Ecode(s): ' + @SkippedEcodes
            + ' as Salary already processed and not in ReturnByBank';
    END
    ELSE
    BEGIN
        SET @SkippedEcodesMsg =
              'Processed ' + CAST(@ProcessedCount AS NVARCHAR(10)) + ' employee(s) successfully into batch '
            + CAST(@BatchNo AS NVARCHAR(10)) + ' for month ' + @MonthKey + '.';
    END
END

GO

/*===========================================================================
  STEP 5 - RUN IT.  Check the before/after numbers around it.
===========================================================================*/
/*
-- BEFORE: what the 26-25 cycle currently says for VWW01 / Sep-26
SELECT 'BEFORE' AS Stage, m.E_CODE, m.TOTAL_PRESENT, m.MACHINE, m.MANUAL, m.GF
FROM dbo.EmpAttendanceMaster m WITH (NOLOCK)
JOIN dbo.tblEmployee e WITH (NOLOCK) ON e.Ecode = m.E_CODE
JOIN dbo.tblLocation l WITH (NOLOCK) ON l.LocationId = e.LocationId
WHERE m.[MONTH] = 'Sep-26' AND l.STCode = 'VWW01'
ORDER BY m.E_CODE;

DECLARE @Msg nvarchar(max), @rv int;

EXEC @rv = dbo.prc_runecode_iterate_New_Dev_LocationWise_VWW01
     @MonthKey         = N'Sep-26',
     @STCode           = N'VWW01',
     @SkippedEcodesMsg = @Msg OUTPUT;

SELECT @Msg AS [@SkippedEcodesMsg], @rv AS ReturnValue;

-- AFTER: same rows, now on the 1-30 basis
SELECT 'AFTER' AS Stage, m.E_CODE, m.TOTAL_PRESENT, m.MACHINE, m.MANUAL, m.GF
FROM dbo.EmpAttendanceMaster m WITH (NOLOCK)
JOIN dbo.tblEmployee e WITH (NOLOCK) ON e.Ecode = m.E_CODE
JOIN dbo.tblLocation l WITH (NOLOCK) ON l.LocationId = e.LocationId
WHERE m.[MONTH] = 'Sep-26' AND l.STCode = 'VWW01'
ORDER BY m.E_CODE;

-- PROOF no other store moved: this must return 0 rows.
SELECT TOP 20 m.E_CODE, m.UpdatedOn, l.STCode
FROM dbo.EmpAttendanceMaster m WITH (NOLOCK)
JOIN dbo.tblEmployee e WITH (NOLOCK) ON e.Ecode = m.E_CODE
JOIN dbo.tblLocation l WITH (NOLOCK) ON l.LocationId = e.LocationId
WHERE m.[MONTH] = 'Sep-26'
  AND ISNULL(l.STCode,'') <> 'VWW01'
  AND m.UpdatedOn >= DATEADD(MINUTE, -30, GETDATE());
*/

/*===========================================================================
  TO UNDO
===========================================================================*/
/*
-- 1. restore the 58 attendance rows
UPDATE m
SET m.MACHINE = b.MACHINE, m.MANUAL = b.MANUAL, m.GF = b.GF,
    m.TOTAL_PRESENT = b.TOTAL_PRESENT, m.NC_TOTAL_PRESENT = b.NC_TOTAL_PRESENT,
    m.PRESENT_ON_WEEKLYOFF = b.PRESENT_ON_WEEKLYOFF,
    m.UpdatedOn = b.UpdatedOn, m.UpdatedBy = b.UpdatedBy
FROM dbo.EmpAttendanceMaster m
JOIN dbo.EmpAttendanceMaster_Bak_VWW01_Sep26_20261001 b
  ON b.E_CODE = m.E_CODE AND b.[MONTH] = m.[MONTH];

-- 2. the salary batch this run created can simply be ignored; earlier
--    batches for Sep-26 are untouched. Identify it from @Msg above.

-- 3. remove the three copies, leaving the system exactly as before
DROP PROCEDURE dbo.prc_runecode_iterate_New_Dev_LocationWise_VWW01;
DROP PROCEDURE dbo.usp_MergeEmpAttendanceFromMonthlySummary_Single_VWW01;
DROP PROCEDURE dbo.usp_GetMonthlyAttendanceSummary_WithStoreRules_Single_VWW01;
*/
