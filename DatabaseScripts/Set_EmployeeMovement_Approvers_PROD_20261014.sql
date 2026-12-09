/*
    Set_EmployeeMovement_Approvers_PROD_20261014.sql   -- PROD (192.168.151.28\hrms)
    Run AFTER Create_EmployeeMovement_20261013.sql, Alter_EmployeeMovement_ApproverEcode_20261014.sql,
    Alter_EmployeeMovement_TransferType_20261014.sql and Add_EmployeeMovement_Menu_20261013.sql.

    Approvers (as tested on dev 14-Oct-2026):
        RELEASE  = employee's current RM     ACCEPT = new RM
        HRBP     = role HR                   HR_HEAD = V21447 (RAJNEESH SHARMA)
        APPLY    = role HR
    Page access: IT Superadmin (menu script) + HR (here). Reporting managers mostly hold the
    'Employee' role -- that grant is NOT made here (it opens the page to every employee);
    give it from the RBAC Panel once decided.

    SAFETY: guarded INSERT + UPDATE of one row in this module's own config table.
            No DELETE / TRUNCATE / DROP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF NOT EXISTS (SELECT 1 FROM dbo.tblEmployee WHERE Ecode = 'V21447' AND IsActive = 1)
BEGIN RAISERROR('V21447 not found / not active.', 16, 1); RETURN; END

BEGIN TRANSACTION;

UPDATE dbo.tblEmployeeMovementStepConfig SET ApproverType = 'ECODE', ApproverEcode = 'V21447' WHERE StepCode = 'HR_HEAD';
PRINT 'HR_HEAD step -> V21447.';

DECLARE @SubId int = (SELECT TOP 1 Id FROM dbo.SubModuleMaster WHERE SubModuleName = N'Employee Movement' AND ISNULL(IsDeleted, 0) = 0);
DECLARE @ModuleId int = (SELECT ModuleId FROM dbo.SubModuleMaster WHERE Id = @SubId);
IF @SubId IS NULL BEGIN RAISERROR('Run Add_EmployeeMovement_Menu_20261013.sql first.', 16, 1); ROLLBACK; RETURN; END

INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
SELECT ro.RoleId, 'SubModule', @SubId, mn.Id, 1, 'Set_EmployeeMovement_Approvers_PROD_20261014', GETDATE()
FROM dbo.tblRole ro
JOIN dbo.RBACNode mn ON mn.RoleId = ro.RoleId AND mn.NodeType = 'Module' AND mn.RefId = @ModuleId
WHERE ro.RoleName = N'HR'
  AND NOT EXISTS (SELECT 1 FROM dbo.RBACNode x WHERE x.RoleId = ro.RoleId AND x.NodeType = 'SubModule' AND x.RefId = @SubId);
PRINT CAST(@@ROWCOUNT AS varchar(10)) + ' page grant(s) added (HR).';

COMMIT TRANSACTION;

SELECT c.StepNo, c.StepCode, c.ApproverType, c.RoleName, c.ApproverEcode, e.[FULL NAME] AS ApproverName
FROM dbo.tblEmployeeMovementStepConfig c LEFT JOIN dbo.tblEmployee e ON e.Ecode = c.ApproverEcode AND e.IsActive = 1
ORDER BY c.StepNo;

SELECT ro.RoleName, n.Id AS NodeId, n.IsChecked, pn.IsChecked AS ModuleTicked
FROM dbo.RBACNode n JOIN dbo.tblRole ro ON ro.RoleId = n.RoleId LEFT JOIN dbo.RBACNode pn ON pn.Id = n.ParentNodeId
WHERE n.NodeType = 'SubModule' AND n.RefId = @SubId;
