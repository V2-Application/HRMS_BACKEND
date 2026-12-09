/* FNF page pending list: V ecodes only (matches the Pending export). Applied PROD 02-Dec-2026.
   Rollback: BACKUP_sp_FNF_GetEmployeesByCode_PROD_Original_20261202.sql */

-- -----------------------------------------------------------------------------
-- dbo.sp_FNF_GetEmployeesByCode
-- -----------------------------------------------------------------------------
ALTER PROCEDURE [dbo].[sp_FNF_GetEmployeesByCode]   
    @SearchEcode      NVARCHAR(50)  = NULL,  
    @TopRows          INT           = NULL,  -- backward compatibility (unused)  
    @GlobalSearch     NVARCHAR(100) = NULL,  
    @FromDate         DATETIME      = NULL,  
    @ToDate           DATETIME      = NULL,  
    @Page             INT           = 1,  
    @PageSize         INT           = 20000  
AS  
BEGIN  
    SET NOCOUNT ON;  
  
    IF @Page < 1 SET @Page = 1;  
  
    -- If you want "whole record", call with @PageSize = 0 (or < 1)  
    IF @PageSize IS NULL OR @PageSize < 1  
    BEGIN  
        SET @Page = 1;  
        SET @PageSize = 2147483647; -- return all rows  
    END  
  
    DECLARE @q NVARCHAR(50) = NULLIF(LTRIM(RTRIM(@SearchEcode)), '');  
    DECLARE @GlobalSearchQuery NVARCHAR(100) = NULLIF(LTRIM(RTRIM(@GlobalSearch)), '');  
  
    -- NOTE: now we are filtering by "EffectiveDateOfLeft" (last valid punch day) not tblEmployee.DateOfLeft  
    DECLARE @OneYearAgo DATE = DATEADD(YEAR, -1, GETDATE());  
  
    DECLARE @EffFromDate DATE = CASE WHEN @FromDate IS NULL THEN NULL ELSE CONVERT(DATE, @FromDate) END;  
    DECLARE @EffToDate   DATE = CASE WHEN @ToDate   IS NULL THEN NULL ELSE CONVERT(DATE, @ToDate)   END;  
  
    IF (@EffFromDate IS NOT NULL AND @EffToDate IS NOT NULL AND @EffFromDate > @EffToDate)  
    BEGIN  
        DECLARE @tmp DATE = @EffFromDate;  
        SET @EffFromDate = @EffToDate;  
        SET @EffToDate = @tmp;  
    END  
  
    CREATE TABLE #FilteredData (  
        EmployeeId BIGINT,  
        EmployeeCode NVARCHAR(20),  
        Name NVARCHAR(50),  
        Department NVARCHAR(255),  
        Designation NVARCHAR(255),  
  
        DOJ DATETIME2(0),  
  
        -- ✅ DateOfLeaving = last valid punch day (fallback to tblEmployee.DateOfLeft if no punch)  
        DateOfLeaving DATETIME2(0),  
  
        IsFNFCompleted BIT,  
        UnpaidSalaryAmount DECIMAL(18,2),  
        UnpaidSalaryDays INT,  
        UnpaidSalaryMonth NVARCHAR(50),  
        ResignationType NVARCHAR(50),  
        ResignationDate DATETIME2(0),  
        SeparationLastDay DATETIME2(0),  
        ManagerApproved BIT,  
        HRApproved BIT,  
        ResignationAttachment NVARCHAR(MAX),  
        RowNum INT  
    );  
  
    INSERT INTO #FilteredData  
    SELECT  
        e.EmployeeId,  
        e.Ecode AS EmployeeCode,  
        e.[FULL NAME] AS Name,  
        ISNULL(d.DepartmentName, '') AS Department,  
        ISNULL(g.DesignationName, '') AS Designation,  
  
        -- ✅ DOJ = COALESCE(DOJ, [JOINING DATE])  
        COALESCE(  
            TRY_CONVERT(DATETIME2(0), NULLIF(LTRIM(RTRIM(CONVERT(NVARCHAR(50), e.DOJ))), '')),  
            TRY_CONVERT(DATETIME2(0), NULLIF(LTRIM(RTRIM(CONVERT(NVARCHAR(50), e.[JOINING DATE]))), ''))  
        ) AS DOJ,  
  
        -- ✅ DateOfLeaving = Last Valid Punch Day (ignore bad rows), else fallback to tblEmployee.DateOfLeft  
        COALESCE(p.LastValidPunchDate, TRY_CONVERT(DATETIME2(0), e.[DateOfLeft])) AS DateOfLeaving,  
  
        ISNULL(e.IsFNFCompleted, 0) AS IsFNFCompleted,  
        0 AS UnpaidSalaryAmount,  
        0 AS UnpaidSalaryDays,  
        NULL AS UnpaidSalaryMonth,  
        ISNULL(rt.ResignationTypeName, '') AS ResignationType,  
        TRY_CONVERT(DATETIME2(0), ts.ResignationDate) AS ResignationDate,  
        TRY_CONVERT(DATETIME2(0), ts.LastDay)         AS SeparationLastDay,  
        ISNULL(ts.IsApprovedByManager, 0) AS ManagerApproved,  
        ISNULL(ts.IsApprovedByHR, 0)      AS HRApproved,  
        a.Attachment AS ResignationAttachment,  
  
        ROW_NUMBER() OVER (  
            ORDER BY  
                COALESCE(  
                    -- keep your old priority  
                    CONVERT(date, TRY_CONVERT(DATETIME2(0), ts.LastDay)),  
                    CONVERT(date, TRY_CONVERT(DATETIME2(0), ts.ResignationDate)),  
  
                    -- ✅ use effective leaving date (punch-based) for ordering  
                    CONVERT(date, COALESCE(p.LastValidPunchDate, TRY_CONVERT(DATETIME2(0), e.[DateOfLeft]))),  
  
                CONVERT(date, COALESCE(  
                        TRY_CONVERT(DATETIME2(0), NULLIF(LTRIM(RTRIM(CONVERT(NVARCHAR(50), e.DOJ))), '')),  
                        TRY_CONVERT(DATETIME2(0), NULLIF(LTRIM(RTRIM(CONVERT(NVARCHAR(50), e.[JOINING DATE]))), ''))  
                    )),  
                    CONVERT(date, '19000101')  
                ) DESC  
        ) AS RowNum  
    FROM dbo.tblEmployee e  
  
    -- ✅ Last punch day per employee (ONLY function/table you use in FNF SP)  
    OUTER APPLY  
    (  
        SELECT  
            MAX(x.AttendanceDate) AS LastValidPunchDate  
        FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test x  
        WHERE x.ECode = e.Ecode  
          AND TRY_CAST(x.TotalWorkingMinutes AS time) >= '04:30'  -- ✅ ignore bad rows  
    ) p  
  
    LEFT JOIN dbo.tblEmployeeSepration ts ON ts.EmployeeId = e.EmployeeId  
    LEFT JOIN dbo.tblDepartment d ON d.DepartmentId = e.DepartmentId  
    LEFT JOIN dbo.tblDesignation g ON g.DesignationId = e.DesignationId  
    LEFT JOIN dbo.tblResignationType rt ON rt.ResignationTypeId = ts.ResignationTypeId  
    LEFT JOIN (  
        SELECT  
            er.EmployeeId,  
            MAX(er.Attachment) AS Attachment  
        FROM dbo.EmployeeResignationChecklistResponse er  
        WHERE er.Attachment IS NOT NULL  
        GROUP BY er.EmployeeId  
    ) a ON a.EmployeeId = e.EmployeeId  
    WHERE  
        ISNULL(e.IsStore, 0) = 0  
        AND ISNULL(e.IsActive, 0) = 0  
  
        -- ✅ filter based on effective leaving date (Punch date, else DateOfLeft)  
        AND COALESCE(p.LastValidPunchDate, TRY_CONVERT(DATETIME2(0), e.[DateOfLeft])) IS NOT NULL  
        AND CONVERT(date, COALESCE(p.LastValidPunchDate, TRY_CONVERT(DATETIME2(0), e.[DateOfLeft]))) >= @OneYearAgo  
  
        -- Optional range filter on effective leaving date  
        AND (  
            @EffFromDate IS NULL  
            OR CONVERT(date, COALESCE(p.LastValidPunchDate, TRY_CONVERT(DATETIME2(0), e.[DateOfLeft]))) >= @EffFromDate  
        )  
        AND (  
            @EffToDate IS NULL  
            OR CONVERT(date, COALESCE(p.LastValidPunchDate, TRY_CONVERT(DATETIME2(0), e.[DateOfLeft]))) <= @EffToDate  
        )

        AND NOT EXISTS
        (
            SELECT 1
            FROM dbo.FNF_Header fh
            WHERE fh.EmployeeId = e.EmployeeId
        )

        -- 02-Dec-2026: V ecodes only, same as the FNF Pending export (ExportAllFnfAsync).
        -- CT / DC / other non-V ecodes never get an FNF in HRMS and were inflating the count.
        AND e.Ecode LIKE 'V%' 
  
        AND (@q IS NULL OR e.Ecode LIKE '%' + @q + '%')  
  
        AND (  
            @GlobalSearchQuery IS NULL OR  
            e.Ecode LIKE '%' + @GlobalSearchQuery + '%' OR  
            e.[FULL NAME] LIKE '%' + @GlobalSearchQuery + '%' OR  
            ISNULL(d.DepartmentName, '') LIKE '%' + @GlobalSearchQuery + '%' OR  
            ISNULL(g.DesignationName, '') LIKE '%' + @GlobalSearchQuery + '%' OR  
            ISNULL(rt.ResignationTypeName, '') LIKE '%' + @GlobalSearchQuery + '%'  
        );  
  
    SELECT COUNT(*) AS TotalCount FROM #FilteredData;  
  
    SELECT  
        EmployeeId,  
        EmployeeCode,  
        Name,  
        Department,  
        Designation,  
        DOJ,  
        DateOfLeaving,   -- ✅ now punch-based  
        IsFNFCompleted,  
        UnpaidSalaryAmount,  
        UnpaidSalaryDays,  
        UnpaidSalaryMonth,  
        ResignationType,  
        ResignationDate,  
        SeparationLastDay,  
        ManagerApproved,  
        HRApproved,  
        ResignationAttachment  
    FROM #FilteredData  
    WHERE RowNum BETWEEN (@Page - 1) * @PageSize + 1 AND @Page * @PageSize  
    ORDER BY RowNum DESC;  
  
    DROP TABLE #FilteredData;  
END
