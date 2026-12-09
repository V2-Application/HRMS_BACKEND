/*
    Add_BankVerification_Rbac_Dev_20261127.sql

    New page "Bank Verification" (/bank-verification, Sandbox.co.in bank account check).
    The sidebar shows a page only when the role has its SubModule ticked (matched by NAME inside the
    "Uploaders" module, like "Medical Card"), and RequirePageAccess resolves pages via tblPageRouteMap.

    INSERT-only, re-runnable (each insert guarded by NOT EXISTS). Nothing updated or deleted.
      1. SubModuleMaster   'Bank Verification' under module 'Uploaders'   (ids resolved by name)
      2. RBACNode          SubModule node for 'IT Superadmin', ticked, under that role's Uploaders node
      3. tblPageRouteMap   '/bank-verification' -> the new sub-module
    Other roles: tick it from the RBAC panel. (The API itself also only allows
    IT Superadmin / SuperAdmin / Master.)

    Applied: DEV (192.168.151.27\KARMA) 27-Nov-2026.   PROD: not applied (dev only, as requested).
*/
SET XACT_ABORT ON;
BEGIN TRAN;

DECLARE @ModuleId INT = (SELECT TOP 1 Id FROM dbo.ModuleMaster WHERE ModuleName = 'Uploaders' AND ISNULL(IsActive,1) = 1);
DECLARE @RoleId INT   = (SELECT TOP 1 RoleId FROM dbo.tblRole WHERE RoleName = 'IT Superadmin');
IF @ModuleId IS NULL OR @RoleId IS NULL
BEGIN
    ROLLBACK; RAISERROR('Uploaders module or IT Superadmin role not found - nothing done.', 16, 1); RETURN;
END

IF NOT EXISTS (SELECT 1 FROM dbo.SubModuleMaster WHERE ModuleId = @ModuleId AND SubModuleName = 'Bank Verification')
    INSERT dbo.SubModuleMaster (ModuleId, SubModuleName, IsActive, IsDeleted, CreatedBy, CreatedOn)
    VALUES (@ModuleId, 'Bank Verification', 1, 0, 'v41797', GETDATE());
DECLARE @SubId INT = (SELECT TOP 1 Id FROM dbo.SubModuleMaster WHERE ModuleId = @ModuleId AND SubModuleName = 'Bank Verification');

DECLARE @ParentNode INT = (SELECT TOP 1 Id FROM dbo.RBACNode WHERE RoleId = @RoleId AND NodeType = 'Module' AND RefId = @ModuleId);
IF @ParentNode IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM dbo.RBACNode WHERE RoleId = @RoleId AND NodeType = 'SubModule' AND RefId = @SubId)
    INSERT dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
    VALUES (@RoleId, 'SubModule', @SubId, @ParentNode, 1, 'V41797', GETDATE());

IF NOT EXISTS (SELECT 1 FROM dbo.tblPageRouteMap WHERE RoutePath = '/bank-verification')
    INSERT dbo.tblPageRouteMap (RoutePath, SubModuleId, IsActive, Notes, CreatedOn)
    VALUES ('/bank-verification', @SubId, 1, 'Bank Verification', SYSUTCDATETIME());

COMMIT;

SELECT s.Id AS SubModuleId, s.SubModuleName, n.Id AS RbacNodeId, n.IsChecked, p.RoutePath
FROM dbo.SubModuleMaster s
LEFT JOIN dbo.RBACNode n ON n.NodeType = 'SubModule' AND n.RefId = s.Id AND n.RoleId = @RoleId
LEFT JOIN dbo.tblPageRouteMap p ON p.SubModuleId = s.Id
WHERE s.Id = @SubId;
GO
