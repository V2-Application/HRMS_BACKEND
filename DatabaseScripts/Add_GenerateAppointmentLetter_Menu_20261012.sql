/*
    Add_GenerateAppointmentLetter_Menu_20261012.sql

    Menu: "Generate Appointment Letter" -> /employees/generate-appointment-letter
    Placed in the SAME module as "Document Generate" (the old appointment letter's
    page), resolved by name, so it sits next to it in the sidebar.

    WHO GETS IT
        IT Superadmin only for now. Grant other roles (HR etc.) from the RBAC Panel --
        that change is recorded in the RBAC Change History.

    SAFETY
        INSERTs only, each guarded by IF NOT EXISTS. No UPDATE / DELETE / TRUNCATE.
        Ids resolved by name, so the same script is correct on dev and prod.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @SubName  nvarchar(100) = N'Generate Appointment Letter';            -- must equal the _nav.js item name
DECLARE @Route    nvarchar(200) = N'/employees/generate-appointment-letter'; -- must equal the routes.js path
DECLARE @RoleName nvarchar(100) = N'IT Superadmin';
DECLARE @Tag      nvarchar(100) = N'Add_GenerateAppointmentLetter_Menu_20261012';

DECLARE @ModuleId int = (SELECT TOP 1 ModuleId FROM dbo.SubModuleMaster
                         WHERE SubModuleName = N'Document Generate' AND ISNULL(IsDeleted, 0) = 0 ORDER BY Id);
DECLARE @RoleId   int = (SELECT TOP 1 RoleId FROM dbo.tblRole WHERE RoleName = @RoleName);

IF @ModuleId IS NULL BEGIN RAISERROR('Module of "Document Generate" not found.', 16, 1); RETURN; END
IF @RoleId   IS NULL BEGIN RAISERROR('Role %s not found.', 16, 1, @RoleName); RETURN; END

BEGIN TRANSACTION;

DECLARE @SubId int = (SELECT TOP 1 Id FROM dbo.SubModuleMaster
                      WHERE ModuleId = @ModuleId AND SubModuleName = @SubName AND ISNULL(IsDeleted, 0) = 0);
IF @SubId IS NULL
BEGIN
    INSERT INTO dbo.SubModuleMaster (ModuleId, SubModuleName, IsActive, IsDeleted, CreatedBy, CreatedOn)
    VALUES (@ModuleId, @SubName, 1, 0, @Tag, GETDATE());
    SET @SubId = SCOPE_IDENTITY();
    PRINT 'Added SubModuleMaster ' + CAST(@SubId AS varchar(20)) + '.';
END

IF NOT EXISTS (SELECT 1 FROM dbo.tblPageRouteMap WHERE RoutePath = @Route)
BEGIN
    INSERT INTO dbo.tblPageRouteMap (RoutePath, SubModuleId, IsActive, Notes, CreatedOn)
    VALUES (@Route, @SubId, 1, @SubName, SYSDATETIME());
    PRINT 'Added tblPageRouteMap ' + @Route + '.';
END

DECLARE @ParentNodeId int = (SELECT TOP 1 Id FROM dbo.RBACNode
                             WHERE RoleId = @RoleId AND NodeType = 'Module' AND RefId = @ModuleId);
IF @ParentNodeId IS NULL
    PRINT 'Role has no node for that module -- tick the page from the RBAC Panel instead.';
ELSE IF NOT EXISTS (SELECT 1 FROM dbo.RBACNode WHERE RoleId = @RoleId AND NodeType = 'SubModule' AND RefId = @SubId)
BEGIN
    INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
    VALUES (@RoleId, 'SubModule', @SubId, @ParentNodeId, 1, @Tag, GETDATE());
    PRINT 'Granted to ' + @RoleName + '.';
END

COMMIT TRANSACTION;

SELECT m.ModuleName, sm.Id AS SubModuleId, sm.SubModuleName, pr.RoutePath, pr.IsActive AS RouteActive,
       r.RoleName, n.Id AS NodeId, n.ParentNodeId, n.IsChecked, ParentModuleTicked = pn.IsChecked
FROM dbo.SubModuleMaster sm
JOIN dbo.ModuleMaster m          ON m.Id = sm.ModuleId
LEFT JOIN dbo.tblPageRouteMap pr ON pr.SubModuleId = sm.Id
LEFT JOIN dbo.RBACNode n         ON n.RefId = sm.Id AND n.NodeType = 'SubModule'
LEFT JOIN dbo.RBACNode pn        ON pn.Id = n.ParentNodeId
LEFT JOIN dbo.tblRole r          ON r.RoleId = n.RoleId
WHERE sm.SubModuleName = @SubName AND sm.ModuleId = @ModuleId;
