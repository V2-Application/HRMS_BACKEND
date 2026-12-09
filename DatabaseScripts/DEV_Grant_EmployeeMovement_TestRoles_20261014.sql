/*
    DEV_Grant_EmployeeMovement_TestRoles_20261014.sql   -- DEV ONLY (192.168.151.27\KARMA)

    For the end-to-end approver test of Employee Movement with real E-codes:
      - grants the "Employee Movement" page (SubModule 142 on dev) to roles Employee and HR,
        so reporting managers (role Employee) and HR can call the module;
      - points the HR_HEAD step at a named approver (V26552) because no dev user holds
        the HR-HEAD role. Revert with the block at the bottom after the test.

    SAFETY: INSERT (guarded) + UPDATE of this module's own config row. No DELETE / TRUNCATE.
*/
SET NOCOUNT ON;
IF @@SERVERNAME NOT LIKE '%KARMA%' BEGIN RAISERROR('DEV only.', 16, 1); RETURN; END

DECLARE @SubId int = (SELECT TOP 1 Id FROM dbo.SubModuleMaster WHERE SubModuleName = N'Employee Movement' AND ISNULL(IsDeleted, 0) = 0);
DECLARE @ModuleId int = (SELECT ModuleId FROM dbo.SubModuleMaster WHERE Id = @SubId);

INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
SELECT ro.RoleId, 'SubModule', @SubId, mn.Id, 1, 'DEV_Grant_EmployeeMovement_TestRoles_20261014', GETDATE()
FROM dbo.tblRole ro
JOIN dbo.RBACNode mn ON mn.RoleId = ro.RoleId AND mn.NodeType = 'Module' AND mn.RefId = @ModuleId
WHERE ro.RoleName IN (N'Employee', N'HR')
  AND NOT EXISTS (SELECT 1 FROM dbo.RBACNode x WHERE x.RoleId = ro.RoleId AND x.NodeType = 'SubModule' AND x.RefId = @SubId);
PRINT CAST(@@ROWCOUNT AS varchar(10)) + ' page grant(s) added.';

UPDATE dbo.tblEmployeeMovementStepConfig SET ApproverType = 'ECODE', ApproverEcode = 'V26552' WHERE StepCode = 'HR_HEAD';
PRINT 'HR_HEAD step -> ECODE V26552 (test).';

SELECT ro.RoleName, n.Id, n.IsChecked FROM dbo.RBACNode n JOIN dbo.tblRole ro ON ro.RoleId = n.RoleId WHERE n.NodeType = 'SubModule' AND n.RefId = @SubId;
SELECT StepNo, StepCode, ApproverType, RoleName, ApproverEcode FROM dbo.tblEmployeeMovementStepConfig ORDER BY StepNo;

/* ---- REVERT after the test (run separately) ----
UPDATE dbo.tblEmployeeMovementStepConfig SET ApproverType = 'ROLE', ApproverEcode = NULL WHERE StepCode = 'HR_HEAD';
*/
