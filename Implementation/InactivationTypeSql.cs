namespace HRMSAPI.Implementation
{
    /// <summary>
    /// How an inactive employee was inactivated: the option HR picked in the inactivation popup
    /// (Resignation / Absconding / Blacklist / Termination), its sub-reason, and when.
    /// Shared by the Employee Master Excel export ("Resignation Type" column) and the Employee
    /// Master grid ("Separation Type" column) so both always show the same value.
    ///
    /// The option is not stored in one column; it is reconstructed from the employee's LATEST
    /// inactivation row in tblEmployeeActiveInActiveHistories (ActionPerformed = 'False'):
    ///   Blacklist   = BlackListReasonId present (the popup also sends ResignationTypeId 10 for it)
    ///   Absconding  = AbscondingReasonId present, or ResignationTypeId = 10
    ///   Termination = ResignationTypeId = 3 (Termination option, or Bulk Inactivate type);
    ///                 the reason is the Remarks typed with it
    ///   Resignation = otherwise (sub-reason = tblEmployee.DOL_Reason -> ReasonForLeaving,
    ///                 else the tblResignationType chosen in Bulk Inactivate)
    /// Only for employees who are inactive now. Older inactivations that predate the history table
    /// fall back to the latest separation record (IsAbscond -> Absconding, otherwise Resignation).
    ///
    /// Columns: 0 Ecode, 1 InactivationType, 2 InactivationReason, 3 InactivatedOn (dd-MM-yyyy), 4 EmployeeId.
    /// </summary>
    public static class InactivationTypeSql
    {
        public const string Query = @"
WITH h AS (
    SELECT x.EmpId, x.BlackListReasonId, x.AbscondingReasonId, x.ResignationTypeId, x.CreatedOn, x.Remarks,
           ROW_NUMBER() OVER (PARTITION BY x.EmpId ORDER BY x.Id DESC) AS rn
    FROM dbo.tblEmployeeActiveInActiveHistories x
    WHERE x.ActionPerformed IN ('False', '0') AND ISNULL(x.IsDeleted, 0) = 0  -- nvarchar column
),
s AS (
    SELECT y.EmployeeId, y.IsAbscond, y.ResignationTypeId,
           ROW_NUMBER() OVER (PARTITION BY y.EmployeeId ORDER BY y.EmployeeSeprationId DESC) AS rn
    FROM dbo.tblEmployeeSepration y
)
SELECT e.Ecode,
       CASE WHEN h.EmpId IS NOT NULL THEN
                CASE WHEN h.BlackListReasonId IS NOT NULL THEN 'Blacklist'
                     WHEN h.AbscondingReasonId IS NOT NULL OR h.ResignationTypeId = 10 THEN 'Absconding'
                     WHEN h.ResignationTypeId = 3 THEN 'Termination'
                     ELSE 'Resignation' END
            WHEN s.EmployeeId IS NOT NULL THEN
                CASE WHEN s.IsAbscond = 1 OR s.ResignationTypeId = 10 THEN 'Absconding'
                     WHEN s.ResignationTypeId = 3 THEN 'Termination'
                     ELSE 'Resignation' END
            ELSE 'Resignation'   -- older separations with no inactivation / resignation record
       END AS InactivationType,
       CASE WHEN h.EmpId IS NULL THEN NULL
            WHEN h.BlackListReasonId IS NOT NULL THEN br.BlacklistReasonName
            WHEN h.AbscondingReasonId IS NOT NULL OR h.ResignationTypeId = 10 THEN ar.AbscondingReasonName
            WHEN h.ResignationTypeId = 3 THEN NULLIF(LTRIM(RTRIM(h.Remarks)), '')
            ELSE COALESCE(rl.ReasonForLeaving, rt.ResignationTypeName) END AS InactivationReason,
       CONVERT(VARCHAR(10), h.CreatedOn, 105) AS InactivatedOn,
       e.EmployeeId
FROM dbo.tblEmployee e
LEFT JOIN h ON h.EmpId = CAST(e.EmployeeId AS VARCHAR(20)) AND h.rn = 1
LEFT JOIN s ON s.EmployeeId = e.EmployeeId AND s.rn = 1
LEFT JOIN dbo.tblBlacklistReason br ON br.BlacklistReasonId = h.BlackListReasonId
LEFT JOIN dbo.tblAbscondingReason ar ON ar.AbscondingReasonId = h.AbscondingReasonId
LEFT JOIN dbo.ReasonForLeaving rl ON rl.ReasonID = e.DOL_Reason
LEFT JOIN dbo.tblResignationType rt ON rt.ResignationTypeId = h.ResignationTypeId
WHERE e.IsActive = 0 AND e.Ecode IS NOT NULL";
    }
}
