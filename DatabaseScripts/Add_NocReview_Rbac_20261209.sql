/*
    Add_NocReview_Rbac_20261209.sql

    New page "NOC Review" (/noc-review) under the "Full And Final" module, next to F&F.
    Sidebar shows it when the role has the SubModule ticked; the API checks it via tblPageRouteMap
    (NocReviewController has [RequirePageAccess("/noc-review")]).

    INSERT-only, re-runnable (NOT EXISTS guards). Ids resolved by name/route, so the same script works on
    dev and prod (ids differ between them).
      1. SubModuleMaster 'NOC Review' under module 'Full And Final'
      2. RBACNode: ticked for role 'IT Superadmin' ONLY (user's decision 09-Dec-2026)
      3. tblPageRouteMap '/noc-review' -> the new sub-module

    Applied: DEV (192.168.151.27\KARMA) 09-Dec-2026 (SubModule 144).
             PROD (192.168.151.28\hrms) 09-Dec-2026 (SubModule 146), on request.
             First run ticked all 8 F&F roles; the other 7 roles' rows were deleted the same day on both DBs,
             so only IT Superadmin has the page.
*/
SET XACT_ABORT ON;
BEGIN TRAN;

DECLARE @ModuleId INT = (SELECT TOP 1 Id FROM dbo.ModuleMaster WHERE ModuleName = 'Full And Final');
DECLARE @FnfSub  INT = (SELECT TOP 1 SubModuleId FROM dbo.tblPageRouteMap WHERE RoutePath = '/fnf');
IF @ModuleId IS NULL OR @FnfSub IS NULL
BEGIN
    ROLLBACK; RAISERROR('Full And Final module or /fnf route not found - nothing done.', 16, 1); RETURN;
END

IF NOT EXISTS (SELECT 1 FROM dbo.SubModuleMaster WHERE ModuleId = @ModuleId AND SubModuleName = 'NOC Review')
    INSERT dbo.SubModuleMaster (ModuleId, SubModuleName, IsActive, IsDeleted, CreatedBy, CreatedOn)
    VALUES (@ModuleId, 'NOC Review', 1, 0, 'v41797', GETDATE());
DECLARE @SubId INT = (SELECT TOP 1 Id FROM dbo.SubModuleMaster WHERE ModuleId = @ModuleId AND SubModuleName = 'NOC Review');

-- IT Superadmin only: a SubModule node under that role's Full And Final module node
INSERT dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
SELECT f.RoleId, 'SubModule', @SubId, f.ParentNodeId, 1, 'V41797', GETDATE()
FROM dbo.RBACNode f
JOIN dbo.tblRole r ON r.RoleId = f.RoleId AND r.RoleName = 'IT Superadmin'
WHERE f.NodeType = 'SubModule' AND f.RefId = @FnfSub
  AND NOT EXISTS (SELECT 1 FROM dbo.RBACNode x WHERE x.RoleId = f.RoleId AND x.NodeType = 'SubModule' AND x.RefId = @SubId);

IF NOT EXISTS (SELECT 1 FROM dbo.tblPageRouteMap WHERE RoutePath = '/noc-review')
    INSERT dbo.tblPageRouteMap (RoutePath, SubModuleId, IsActive, Notes, CreatedOn)
    VALUES ('/noc-review', @SubId, 1, 'NOC Review', SYSUTCDATETIME());

COMMIT;

SELECT s.Id AS SubModuleId, s.SubModuleName, r.RoleName, n.IsChecked, p.RoutePath
FROM dbo.SubModuleMaster s
LEFT JOIN dbo.RBACNode n ON n.NodeType = 'SubModule' AND n.RefId = s.Id
LEFT JOIN dbo.tblRole r ON r.RoleId = n.RoleId
LEFT JOIN dbo.tblPageRouteMap p ON p.SubModuleId = s.Id
WHERE s.Id = @SubId;
GO
