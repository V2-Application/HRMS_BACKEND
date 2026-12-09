/*
    Grant_EmployeeMovement_CM_ZM_20261015.sql

    Employee Movement approvals now go to Cluster Managers (release / receive for stores) and Zonal
    Managers (designation change for stores), so their roles need the "Employee Movement" page.
    Grants the page to roles ClusterManager and RETAIL ZM. Re-run safe.

    SAFETY: guarded INSERT only. No UPDATE / DELETE / TRUNCATE.
*/
SET NOCOUNT ON;

DECLARE @SubId int = (SELECT TOP 1 Id FROM dbo.SubModuleMaster WHERE SubModuleName = N'Employee Movement' AND ISNULL(IsDeleted, 0) = 0);
DECLARE @ModuleId int = (SELECT ModuleId FROM dbo.SubModuleMaster WHERE Id = @SubId);
IF @SubId IS NULL BEGIN RAISERROR('Run Add_EmployeeMovement_Menu_20261013.sql first.', 16, 1); RETURN; END

INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
SELECT ro.RoleId, 'SubModule', @SubId, mn.Id, 1, 'Grant_EmployeeMovement_CM_ZM_20261015', GETDATE()
FROM dbo.tblRole ro
JOIN dbo.RBACNode mn ON mn.RoleId = ro.RoleId AND mn.NodeType = 'Module' AND mn.RefId = @ModuleId
WHERE ro.RoleName IN (N'ClusterManager', N'RETAIL ZM')
  AND NOT EXISTS (SELECT 1 FROM dbo.RBACNode x WHERE x.RoleId = ro.RoleId AND x.NodeType = 'SubModule' AND x.RefId = @SubId);
PRINT CAST(@@ROWCOUNT AS varchar(10)) + ' page grant(s) added.';

SELECT ro.RoleName, n.IsChecked FROM dbo.RBACNode n JOIN dbo.tblRole ro ON ro.RoleId = n.RoleId
WHERE n.NodeType = 'SubModule' AND n.RefId = @SubId ORDER BY ro.RoleName;
