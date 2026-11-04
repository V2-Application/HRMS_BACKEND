/* Add BGT seats so HN11 / HN21 can hire LOBM again
   ---------------------------------------------------------------------------
   WHY: dbo.usp_CheckCandidateSeatAvailability blocks a hire when
        active employees >= budgeted seats, pooled at
        LOC_CODE + DEPT_SNO + DESG_SNO.

        As of 2026-09-23, for DEPT_SNO 570 (RETAIL OPERATIONS) / DESG_SNO 96 (LOBM):

            HN11 : 9 seats budgeted, 9 active employees   -> exactly full
            HN21 : 12 seats budgeted, 12 active employees -> exactly full

        Nothing is broken. The stores are at their budgeted headcount, so the
        block is the control working as designed. To hire, the budget has to go up.

   WHAT THIS DOES: INSERTs new seat rows only.
        - No DELETE, no TRUNCATE, no UPDATE of existing rows
        - No table or stored procedure is altered
        - New rows copy the department / designation / sub-department values from
          the store's existing LOBM seats, so they land in the same pool
        - SEAT_MASTER_NO continues the store's existing numbering

   SET @SeatsToAddHN11 / @SeatsToAddHN21 to the number of extra seats approved.
   Both default to 0 so running this unchanged does nothing.

   Wrapped in a transaction that COMMITs only if the counts look right.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @SeatsToAddHN11 int = 0;   -- <<< set to the approved number
DECLARE @SeatsToAddHN21 int = 0;   -- <<< set to the approved number

DECLARE @Dept  varchar(50) = '570';   -- RETAIL OPERATIONS
DECLARE @Desg  varchar(50) = '96';    -- LOBM

-------------------------------------------------------------------- before
SELECT 'BEFORE' AS Stage, UPPER(LTRIM(RTRIM(LOC_CODE))) AS Store, COUNT(*) AS Seats
FROM dbo.BGTSEATMaster WITH (NOLOCK)
WHERE ISNULL(ACTIVE,1)=1 AND DEPT_SNO=@Dept AND DESG_SNO=@Desg
  AND UPPER(LTRIM(RTRIM(LOC_CODE))) IN ('HN11','HN21')
GROUP BY UPPER(LTRIM(RTRIM(LOC_CODE)));

BEGIN TRAN;

DECLARE @Store varchar(50), @Add int, @i int, @NextNo int;

DECLARE store_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT 'HN11', @SeatsToAddHN11
    UNION ALL SELECT 'HN21', @SeatsToAddHN21;

OPEN store_cur;
FETCH NEXT FROM store_cur INTO @Store, @Add;

WHILE @@FETCH_STATUS = 0
BEGIN
    IF @Add > 0
    BEGIN
        -- continue the store's existing seat numbering
        SELECT @NextNo = ISNULL(MAX(TRY_CONVERT(int, RIGHT(SEAT_MASTER_NO, 4))), 0) + 1
        FROM dbo.BGTSEATMaster WITH (NOLOCK)
        WHERE UPPER(LTRIM(RTRIM(LOC_CODE))) = @Store AND DEPT_SNO = @Dept AND DESG_SNO = @Desg;

        SET @i = 0;
        WHILE @i < @Add
        BEGIN
            INSERT INTO dbo.BGTSEATMaster
                (LOC_CODE, DEPT_SNO, DEPARTMENT, DESG_SNO, DESIGNATION,
                 SEAT_MASTER_NO, SALARY_BGT, ORG_CHART, REPORTING_MANAGER, ACTIVE,
                 SubDepartment1, SubDepartment2, SubDepartment3)
            SELECT TOP 1
                 @Store, @Dept, DEPARTMENT, @Desg, DESIGNATION,
                 @Store + '-' + @Dept + '-' + DESIGNATION + '-' + RIGHT('0000' + CAST(@NextNo + @i AS varchar(10)), 4),
                 SALARY_BGT, ORG_CHART, REPORTING_MANAGER, 1,
                 SubDepartment1, SubDepartment2, SubDepartment3
            FROM dbo.BGTSEATMaster WITH (NOLOCK)
            WHERE UPPER(LTRIM(RTRIM(LOC_CODE))) = @Store AND DEPT_SNO = @Dept AND DESG_SNO = @Desg
              AND ISNULL(ACTIVE,1) = 1
            ORDER BY Id;

            SET @i = @i + 1;
        END
    END

    FETCH NEXT FROM store_cur INTO @Store, @Add;
END

CLOSE store_cur;
DEALLOCATE store_cur;

--------------------------------------------------------------------- after
SELECT 'AFTER' AS Stage, UPPER(LTRIM(RTRIM(LOC_CODE))) AS Store, COUNT(*) AS Seats
FROM dbo.BGTSEATMaster WITH (NOLOCK)
WHERE ISNULL(ACTIVE,1)=1 AND DEPT_SNO=@Dept AND DESG_SNO=@Desg
  AND UPPER(LTRIM(RTRIM(LOC_CODE))) IN ('HN11','HN21')
GROUP BY UPPER(LTRIM(RTRIM(LOC_CODE)));

-- Seats vs active employees after the change; Vacancy must be > 0 to hire.
SELECT l.STCode AS Store,
  (SELECT COUNT(*) FROM dbo.BGTSEATMaster b WITH (NOLOCK)
    WHERE ISNULL(b.ACTIVE,1)=1 AND UPPER(LTRIM(RTRIM(b.LOC_CODE)))=UPPER(l.STCode)
      AND b.DEPT_SNO=@Dept AND b.DESG_SNO=@Desg)                       AS SeatBudget,
  (SELECT COUNT(*) FROM dbo.tblEmployee e WITH (NOLOCK)
    JOIN dbo.tblLocation l2 WITH (NOLOCK) ON e.LocationId=l2.LocationId
    WHERE e.IsActive=1 AND ISNULL(e.IsDeleted,0)=0
      AND UPPER(LTRIM(RTRIM(l2.STCode)))=UPPER(l.STCode)
      AND e.DepartmentId=570 AND e.DesignationId=96)                   AS ActiveEmployees
FROM dbo.tblLocation l WITH (NOLOCK)
WHERE l.STCode IN ('HN11','HN21');

/* Review the AFTER numbers, then run ONE of these:

       COMMIT TRAN;     -- keep the new seats
       ROLLBACK TRAN;   -- discard, nothing changes

   Leaving the transaction open holds locks on BGTSEATMaster, so decide promptly. */
PRINT 'Transaction still OPEN - run COMMIT TRAN or ROLLBACK TRAN.';
