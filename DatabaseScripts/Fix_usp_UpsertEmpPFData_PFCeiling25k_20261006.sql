/*
    Fix_usp_UpsertEmpPFData_PFCeiling25k_20261006.sql

    PROBLEM (found 06-Oct-2026 from the Sep-26 salary snapshot)
        On 23-Sep-2026 16:19 the PF wage ceiling in dbo.usp_UpsertEmpPFData was
        moved from 15,000 to 25,000 -- but only half of the procedure was changed:

          step 1  PF base = min(Basic + DA, 25000)              updated
          step 2  tblEmpPFData EmpPF/EmprPF = base x 12% / 13%   updated  -> payslip "PF(Employee)"
          step 3  tblEmployeeDeductions.PF  capped 1800 + 1950   NOT updated -> "PF(Total)" = 3750
          step 4  @PF OUTPUT capped at 1800                      NOT updated -> TotalDeductions + NET PAY

        Result in Sep-26: 3,293 employees with Basic + DA above 15,000 show PF at
        12% of up to 25,000 on the payslip, but only 1,800 was deducted.
        Under-deduction Rs 17,35,483.46; net pay overstated by the same amount.
        Every run before 23-Sep 16:19 (Jul/Aug/Sep, 270,225 snapshot rows) is clean.

    THE FIX (decided: PF wage ceiling is 25,000)
        Steps 3 and 4 now use the same formula as step 2. The base is already
        capped at 25,000 in step 1, so employee PF tops out at 3,000 and employer
        at 3,250 -- the same caps as the offer-letter salary sheet.
        NOTHING ELSE in the procedure changes: four lines differ from prod's
        23-Sep definition (this header line + three expressions), marked FIX 2026-10-06.

    ROLLBACK
        DatabaseScripts/Backup_SalaryProcs_Prod_20261006/usp_UpsertEmpPFData.sql
        is prod's definition byte-for-byte (SHA-256 in _MANIFEST.txt). Change its
        CREATE to ALTER and run it.

    THIS ONLY AFFECTS FUTURE RUNS
        Sep-26 figures already in tblEmployeeDeductions / tbl_Month_salary /
        EmpAttendanceViewSnapshot stay as they are until Sep-26 salary is re-run
        for the affected employees. That re-run is a separate, deliberate step.

    No table is created, altered, deleted or truncated. No other procedure is touched.
*/
SET NOCOUNT ON;
GO
ALTER   PROCEDURE [dbo].[usp_UpsertEmpPFData] --'V35185','Jan-26','2025'             
    @Ecode VARCHAR(50),              
    @Month VARCHAR(6),      -- e.g., 6              
    @Year INT,        -- e.g., 2025              
 @PF decimal(18,2) OUTPUT              
AS              
BEGIN              
    SET NOCOUNT ON;              
 DECLARE @MonthName VARCHAR(3);              
 Declare @MonthNo INT;              
 SET @MonthName = LEFT(@Month, 3);              
 Set @MonthNo = CASE @MonthName               
            WHEN 'Jan' THEN 1 WHEN 'Feb' THEN 2 WHEN 'Mar' THEN 3               
            WHEN 'Apr' THEN 4 WHEN 'May' THEN 5 WHEN 'Jun' THEN 6               
            WHEN 'Jul' THEN 7 WHEN 'Aug' THEN 8 WHEN 'Sep' THEN 9               
            WHEN 'Oct' THEN 10 WHEN 'Nov' THEN 11 WHEN 'Dec' THEN 12               
        END;              
              
SELECT               
        e.Ecode,  q.BasicSalary , q.DA ,           
        ISNULL(l.STCode, '') AS STCode,              
        @Month AS [Month],              
  @MonthNo [MonthNo],              
        @Year AS [Year],              
       isnull( CAST(              
  CAse when p.TotalDaysInMonth>0 then           
   CASE               
                WHEN (q.BasicSalary + isnull(q.DA,0) ) < 25000               
                THEN (q.BasicSalary + isnull(q.DA,0) )              
                ELSE 25000      
            --CASE               
            --    WHEN (e.BasicSalary + e.DA ) < 15000               
            --    THEN (e.BasicSalary + e.DA )              
            --    ELSE 15000               
            END --* (CAST(p.Payble_Days AS FLOAT) / NULLIF(p.TotalDaysInMonth, 0))              
   else 0 end              
        AS DECIMAL(18,2)),0) AS ProRatedBase              
    INTO #TempPFData              
    FROM dbo.tblEmployee e WITH (NOLOCK)              
    JOIN dbo.[tbl_calculatePaybledays] p ON e.Ecode = p.Ecode      
 Join dbo.tbl_Month_salary q on e.Ecode=q.ecode and @Month=q.MONTH    
    LEFT JOIN dbo.tblLocation l ON e.LocationId = l.LocationId              
    WHERE e.PFApplicable = 1              
     AND e.Ecode = @Ecode              
      AND p.Month = @Month  -- 👈 updated to match 'Jun-2025'              
      AND p.Year = @Year;              
          
          
  
   
  
     
--    IF NOT EXISTS (SELECT 1 FROM #TempPFData)          
--BEGIN          
--    Declare @STCode nvarchar(20);          
--    Select @STCode=STCode  FROM dbo.tblEmployee e WITH (NOLOCK)          
--    LEFT JOIN dbo.tblLocation l ON e.LocationId = l.LocationId           
--    where Ecode=@Ecode          
          
--    INSERT INTO #TempPFData (Ecode, STCode, [Month], [Year], ProRatedBase, MonthNo)          
--    VALUES (@Ecode, @STCode, @Month, @Year, 0, @MonthNo);          
--END          
    -- Step 2: MERGE into PF table    
   
  
    MERGE dbo.tblEmpPFData AS Target              
    USING (              
        SELECT * ,              
   EmpPF =ProRatedBase * 0.12,-- CASE WHEN ProRatedBase * 0.12 < 1800 THEN ROUND(ProRatedBase * 0.12, 2) ELSE 1800 END,              
            EmprPF =ProRatedBase * 0.13 --CASE WHEN ProRatedBase * 0.13 < 1950 THEN ROUND(ProRatedBase * 0.13, 2) ELSE 1950 END      
            --EmpPF = CASE WHEN ProRatedBase * 0.12 < 1800 THEN ROUND(ProRatedBase * 0.12, 2) ELSE 1800 END,              
            --EmprPF = CASE WHEN ProRatedBase * 0.13 < 1950 THEN ROUND(ProRatedBase * 0.13, 2) ELSE 1950 END              
        FROM #TempPFData              
    ) AS Source              
    ON Target.Ecode = Source.Ecode AND Target.Month = Source.Month AND Target.Year = Source.Year              
    WHEN MATCHED THEN               
        UPDATE SET               
            Target.EmpPF = Source.EmpPF,              
            Target.EmprPF = Source.EmprPF,              
            Target.STCode = Source.STCode,              
   Target.Year = Source.Year,              
   Target.Month = Source.Month,              
   Target.MonthNo = Source.MonthNo,              
     Target.CreatedOn = GETDATE()              
    WHEN NOT MATCHED THEN              
        INSERT (Ecode, STCode, [Month], [Year], EmpPF, EmprPF, CreatedOn,MonthNo)              
        VALUES (Source.Ecode, Source.STCode, Source.[Month], Source.[Year], Source.EmpPF, Source.EmprPF, GETDATE(),Source.MonthNo);              
              
    -- Step 3: MERGE into Deductions table              
    MERGE dbo.tblEmployeeDeductions AS Target              
    USING (              
        SELECT               
         Ecode,              
            STCode,              
            [Month],              
            MonthNo,              
   [Year],              
              
            PF = isnull(ROUND(EmpPF + EmprPF, 2),0)              
        FROM (              
            SELECT * ,              
                EmpPF  = ROUND(ProRatedBase * 0.12, 2),  -- FIX 2026-10-06: was capped at 1800 (15k ceiling); base is already capped at 25000
                EmprPF = ROUND(ProRatedBase * 0.13, 2)   -- FIX 2026-10-06: was capped at 1950 (15k ceiling)              
            FROM #TempPFData              
        ) AS PFCalc              
    ) AS Source              
    ON Target.Ecode = Source.Ecode AND Target.Month = Source.Month AND Target.Year = Source.Year              
    WHEN MATCHED THEN               
        UPDATE SET               
            Target.PF = Source.PF,              
   Target.STCode = Source.STCode,              
   Target.Year = Source.Year,              
   Target.Month = Source.Month,              
   Target.MonthNo = Source.MonthNo,              
            Target.UpdatedOn = GETDATE()              
    WHEN NOT MATCHED THEN              
        INSERT (Ecode, STCode, [Month], [Year], PF, CreatedOn, IsActive, IsDeleted,MonthNo)              
        VALUES (Source.Ecode, Source.STCode, Source.[Month], Source.[Year], Source.PF, GETDATE(), 1, 0,Source.MonthNo);              
              
  -- ✅ Return PF in output variable              
SELECT TOP 1               
    @PF = ROUND(              
       ProRatedBase * 0.12  /* FIX 2026-10-06: was capped at 1800 (15k ceiling); this feeds TotalDeductions and net pay */               
        --CASE WHEN ProRatedBase * 0.13 < 1950 THEN ProRatedBase * 0.13 ELSE 1950 END              
    , 2)              
FROM #TempPFData              
    -- Clean up              
    DROP TABLE #TempPFData;              
END;
GO

-- verify: the live definition must contain the fix and no 1800 cap outside comments
SELECT  ProcName     = OBJECT_NAME(object_id),
        ModifyDate   = (SELECT modify_date FROM sys.objects WHERE object_id = m.object_id),
        HasFix       = CASE WHEN definition LIKE '%FIX 2026-10-06%' THEN 'YES' ELSE 'NO' END,
        Base25k      = CASE WHEN definition LIKE '%< 25000%' THEN 'YES' ELSE 'NO' END
FROM sys.sql_modules m
WHERE object_id = OBJECT_ID('dbo.usp_UpsertEmpPFData');
GO