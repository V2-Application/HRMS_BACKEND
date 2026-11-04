/*
    Add_RBACChangeHistory_Menu_20261006.sql

    Puts "RBAC Change History" in the Settings menu, granted to IT Superadmin.

    WHY A SCRIPT IS NEEDED
        The sidebar (buildMenuFromPermissions in src/_nav.js) shows a nav item only
        when an RBAC SubModule with EXACTLY the same name exists under the same
        Module and is ticked for the user's role. The page itself is reachable by
        URL without this; the menu entry is not.

    MIRRORS "Employee Logs" EXACTLY (checked identical on dev and prod, 06-Oct-2026)
        SubModuleMaster  108  'Employee Logs'   ModuleId 16 (Settings)
        tblPageRouteMap  121  '/employee-logs'  -> SubModuleId 108
        RBACNode        9419  RoleId 24 (IT Superadmin), SubModule 108,
                              Parent 4779 = role 24's 'Settings' Module node

    WHO GETS IT
        IT Superadmin only. The history holds employee IDs and IP addresses, so it
        is deliberately not handed to Master / Master_UAN the way Employee Logs is.
        Grant other roles later from the RBAC Panel -- that change will itself be
        recorded in the history.

    SAFETY
        INSERTs only, each guarded by IF NOT EXISTS. No UPDATE, DELETE or TRUNCATE.
        Every id is resolved by NAME, so the same script is correct on dev and prod.
        Safe to run more than once.

    NOTE: if trg_RBACNode_History exists, the RBACNode insert below is recorded
    in tblRBACChangeHistory with Source = 'DB-DIRECT' -- which is accurate.
*/

SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @SubName   nvarchar(100) = N'RBAC Change History';   -- must equal the _nav.js item name
DECLARE @Route     nvarchar(200) = N'/rbac-change-history';  -- must equal the routes.js path
DECLARE @RoleName  nvarchar(100) = N'IT Superadmin';

DECLARE @ModuleId int = (SELECT TOP 1 Id FROM dbo.ModuleMaster
                         WHERE ModuleName = N'Settings' AND ISNULL(IsDeleted, 0) = 0
                         ORDER BY Id);
DECLARE @RoleId   int = (SELECT TOP 1 RoleId FROM dbo.tblRole WHERE RoleName = @RoleName);

IF @ModuleId IS NULL BEGIN RAISERROR('Settings module not found.', 16, 1); RETURN; END
IF @RoleId   IS NULL BEGIN RAISERROR('Role %s not found.', 16, 1, @RoleName); RETURN; END

BEGIN TRANSACTION;

-- 1. the submodule
DECLARE @SubId int = (SELECT TOP 1 Id FROM dbo.SubModuleMaster
                      WHERE ModuleId = @ModuleId AND SubModuleName = @SubName
                        AND ISNULL(IsDeleted, 0) = 0);
IF @SubId IS NULL
BEGIN
    INSERT INTO dbo.SubModuleMaster (ModuleId, SubModuleName, IsActive, IsDeleted, CreatedBy, CreatedOn)
    VALUES (@ModuleId, @SubName, 1, 0, N'Add_RBACChangeHistory_Menu_20261006', GETDATE());
    SET @SubId = SCOPE_IDENTITY();
    PRINT 'Added SubModuleMaster ' + CAST(@SubId AS varchar(20)) + '.';
END
ELSE PRINT 'SubModuleMaster already present (' + CAST(@SubId AS varchar(20)) + ') -- skipped.';

-- 2. the route -> submodule mapping (backend RequirePageAccess + frontend guard)
IF NOT EXISTS (SELECT 1 FROM dbo.tblPageRouteMap WHERE RoutePath = @Route)
BEGIN
    INSERT INTO dbo.tblPageRouteMap (RoutePath, SubModuleId, IsActive, Notes, CreatedOn)
    VALUES (@Route, @SubId, 1, @SubName, SYSDATETIME());
    PRINT 'Added tblPageRouteMap ' + @Route + '.';
END
ELSE PRINT 'tblPageRouteMap already has ' + @Route + ' -- skipped.';

-- 3. tick it for IT Superadmin, under that role's own Settings module node
DECLARE @ParentNodeId int = (SELECT TOP 1 Id FROM dbo.RBACNode
                             WHERE RoleId = @RoleId AND NodeType = 'Module' AND RefId = @ModuleId);
IF @ParentNodeId IS NULL
    PRINT 'Role has no Settings module node -- tick it from the RBAC Panel instead.';
ELSE IF NOT EXISTS (SELECT 1 FROM dbo.RBACNode
                    WHERE RoleId = @RoleId AND NodeType = 'SubModule' AND RefId = @SubId)
BEGIN
    INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
    VALUES (@RoleId, 'SubModule', @SubId, @ParentNodeId, 1, N'Add_RBACChangeHistory_Menu_20261006', GETDATE());
    PRINT 'Granted to ' + @RoleName + '.';
END
ELSE PRINT 'RBACNode already present for ' + @RoleName + ' -- skipped.';

COMMIT TRANSACTION;

-- verify
SELECT sm.Id AS SubModuleId, sm.SubModuleName, pr.RoutePath, pr.IsActive AS RouteActive,
       r.RoleName, n.Id AS NodeId, n.ParentNodeId, n.IsChecked
FROM dbo.SubModuleMaster sm
LEFT JOIN dbo.tblPageRouteMap pr ON pr.SubModuleId = sm.Id
LEFT JOIN dbo.RBACNode n         ON n.RefId = sm.Id AND n.NodeType = 'SubModule'
LEFT JOIN dbo.tblRole r          ON r.RoleId = n.RoleId
WHERE sm.SubModuleName = @SubName AND sm.ModuleId = @ModuleId;
