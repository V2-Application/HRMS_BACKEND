/*
    Add_SalarySlipV2Upload_Menu_20261007.sql

    Payroll > "Salary Slips V2 Upload"  ->  /salary-slips-v2-upload
    The month-wise uploader for dbo.tblSalarySlipData, as its own page.

    WHO GETS IT
        IT Superadmin only (Master / SuperAdmin / IT Superadmin pass the page check
        anyway). Salary data: grant other roles from the RBAC Panel when needed --
        the API gates upload / template / history on this same route.

    SAFETY
        INSERTs only, each guarded by IF NOT EXISTS; ids resolved by name. Re-runnable.

    Applied: DEV (192.168.151.27\KARMA) only.
*/

SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @SubName  nvarchar(100) = N'Salary Slips V2 Upload';   -- must equal the _nav.js item name
DECLARE @Route    nvarchar(200) = N'/salary-slips-v2-upload';  -- must equal the routes.js path
DECLARE @RoleName nvarchar(100) = N'IT Superadmin';
DECLARE @Tag      nvarchar(100) = N'Add_SalarySlipV2Upload_Menu_20261007';

DECLARE @ModuleId int = (SELECT TOP 1 Id FROM dbo.ModuleMaster
                         WHERE ModuleName = N'Payroll' AND ISNULL(IsDeleted, 0) = 0 ORDER BY Id);
DECLARE @RoleId   int = (SELECT TOP 1 RoleId FROM dbo.tblRole WHERE RoleName = @RoleName);

IF @ModuleId IS NULL BEGIN RAISERROR('Payroll module not found.', 16, 1); RETURN; END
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
    PRINT 'Role has no Payroll module node -- tick it from the RBAC Panel instead.';
ELSE IF NOT EXISTS (SELECT 1 FROM dbo.RBACNode WHERE RoleId = @RoleId AND NodeType = 'SubModule' AND RefId = @SubId)
BEGIN
    INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
    VALUES (@RoleId, 'SubModule', @SubId, @ParentNodeId, 1, @Tag, GETDATE());
    PRINT 'Granted to ' + @RoleName + '.';
END

COMMIT TRANSACTION;

SELECT sm.Id AS SubModuleId, sm.SubModuleName, pr.RoutePath, pr.IsActive AS RouteActive,
       r.RoleName, n.Id AS NodeId, n.ParentNodeId, n.IsChecked
FROM dbo.SubModuleMaster sm
LEFT JOIN dbo.tblPageRouteMap pr ON pr.SubModuleId = sm.Id
LEFT JOIN dbo.RBACNode n         ON n.RefId = sm.Id AND n.NodeType = 'SubModule'
LEFT JOIN dbo.tblRole r          ON r.RoleId = n.RoleId
WHERE sm.SubModuleName = @SubName AND sm.ModuleId = @ModuleId;
