-- Original DEV (KARMA) definition of dbo.vw_FNF_AccountsList, saved 04-Dec-2026 before the LEFT JOIN fix.
-- -----------------------------------------------------------------------------
-- dbo.vw_FNF_AccountsList
-- -----------------------------------------------------------------------------
CREATE OR ALTER VIEW [dbo].[vw_FNF_AccountsList]  
AS  
SELECT  
    h.FNFId,  
    h.EmployeeId,  
    e.Ecode,  
    ISNULL(e.[FULL NAME], CONCAT(ISNULL(e.FirstName,''),' ',  
                                 ISNULL(NULLIF(e.MiddleName,''),''),  
                                 CASE WHEN ISNULL(e.LastName,'')<>'' THEN ' '+e.LastName ELSE '' END)) AS EmployeeName,  
     desg.DesignationName,
    e.[PAN NO] as PanNo,
    e.[JOINING DATE] as JoiningDate,
    dept.DepartmentName,
    l.LocationName,
    l.STCode,
    e.[BANK NAME] as BankName,
    e.[A/C NO] as AccountNo,
    e.[BANK IFSC CODE] As IFSC,
    sn.paybledays,
    sn.[Month-Year],
    sn.[PF(Total)] as PF,
    sn.[ESIC(Total)] as ESIC,
    sn.PTax,
    a.FNFDate,  
    a.DateOfLeaving,  
  
    -- Additions  
    a.UnpaidSalaryAmount,  
    a.Rate,  
    a.Days,  
    a.SalaryMonth,  
    a.Bonus,  
    a.BonusPeriodFrom,  
    a.BonusPeriodTill,  
    a.Gratuity,  
    a.CalculatedAs,  
    a.E_LeaveAmount,  
    a.ELDays,  
    a.NoticeSalary,  
    a.OtherAddition1,  
    a.OtherAddition2,  
    a.OtherAddition3,  
    a.OtherAddition4,  
  
    -- Deductions  
    d.LoanBalance,  
    d.AdvanceBalance,  
    d.OtherDeduction1,  
    d.OtherDeduction2,  
    d.OtherDeduction3,  
    d.OtherDeduction4,  
    d.TotalPayable,  
    d.TDS,  
    d.NetPayable,  
    d.DepositOn,  
  
    -- Totals  
    CAST(ISNULL(a.UnpaidSalaryAmount,0)  
       + ISNULL(a.Bonus,0)  
       + ISNULL(a.Gratuity,0)  
       + ISNULL(a.E_LeaveAmount,0)  
       + ISNULL(a.NoticeSalary,0)  
       + ISNULL(a.OtherAddition1,0)  
       + ISNULL(a.OtherAddition2,0)  
       + ISNULL(a.OtherAddition3,0)  
       + ISNULL(a.OtherAddition4,0) AS decimal(18,2)) AS TotalAdditions,  
  
    CAST(ISNULL(d.LoanBalance,0)  
       + ISNULL(d.AdvanceBalance,0)  
       + ISNULL(d.OtherDeduction1,0)  
       + ISNULL(d.OtherDeduction2,0)  
       + ISNULL(d.OtherDeduction3,0)  
       + ISNULL(d.OtherDeduction4,0)  
       + ISNULL(d.TDS,0) AS decimal(18,2)) AS TotalDeductions,  
  
    CAST(  
        (ISNULL(a.UnpaidSalaryAmount,0)+ISNULL(a.Bonus,0)+ISNULL(a.Gratuity,0)+ISNULL(a.E_LeaveAmount,0)+ISNULL(a.NoticeSalary,0)  
         +ISNULL(a.OtherAddition1,0)+ISNULL(a.OtherAddition2,0)+ISNULL(a.OtherAddition3,0)+ISNULL(a.OtherAddition4,0))  
        -  
        (ISNULL(d.LoanBalance,0)+ISNULL(d.AdvanceBalance,0)+ISNULL(d.OtherDeduction1,0)+ISNULL(d.OtherDeduction2,0)  
         +ISNULL(d.OtherDeduction3,0)+ISNULL(d.OtherDeduction4,0)+ISNULL(d.TDS,0))  
        AS decimal(18,2)) AS NetAmount,  
  
    -- Latest payment  
    p.SendForPaymentAmount,  
    p.AmountPaid,  
    p.Status AS PaymentStatus,  
    p.ChequeNo,  
    p.ChequeDate,  
    p.PaymentVoucherNo,  
    p.Remarks AS PaymentRemarks,  
  
    -- âœ… New nullable field  
    r.Attachment AS ResignationAttachment  
  
FROM dbo.FNF_Header h  
LEFT JOIN dbo.tblEmployee e    ON e.EmployeeId = h.EmployeeId  
inner join dbo.tblDesignation desg on e.DesignationId = desg.DesignationId
inner join dbo.tblDepartment dept on e.DepartmentId = dept.DepartmentId
inner join dbo.tblLocation l on e.LocationId = l.LocationId
LEFT JOIN dbo.FNF_Additions a  ON a.FNFId = h.FNFId
inner JOIN dbo.FNF_Payment p ON p.FNFId = h.FNFId
OUTER APPLY
(
    SELECT TOP 1 *
    FROM EmpAttendanceViewSnapshot s
    WHERE s.Ecode = e.Ecode
      AND s.[Month-Year] = a.SalaryMonth
) sn
LEFT JOIN dbo.FNF_Deductions d ON d.FNFId = h.FNFId  
   
  
OUTER APPLY (  
    SELECT TOP 1 er.Attachment  
    FROM dbo.EmployeeResignationChecklistResponse er  
  WHERE TRY_CAST(er.EmployeeId AS BIGINT) = h.EmployeeId  
  AND er.Attachment IS NOT NULL  
    ORDER BY  
        ISNULL(er.LastUpdatedOn, er.CreatedOn) DESC,  
        er.EmployeeResignationChecklistResponseId DESC  
) r;
GO
