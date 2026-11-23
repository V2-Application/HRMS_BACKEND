/*
    Add_EmployeeMovement_RbacActions_20261119.sql

    Employee Movement rights become assignable per role in the RBAC panel (IT Superadmin only
    can open /rbac-panel). Adds 5 Actions under the "Employee Movement" sub-module:
        View All Requests   -- All Requests tab, any employee's history, Department HOD tab
        Approve Any Step    -- approve / reject whatever step is pending
        Raise For Anyone    -- raise a request for any employee
        Own Requests Only   -- raise / see only their own requests
        Movement Report     -- date-range report download
    IT Superadmin always has every right (in code), whatever is ticked.

    Seeds the ticks that match today's behaviour, so nothing changes on the day it runs:
        HR       -> View All Requests, Approve Any Step, Raise For Anyone
        Employee -> Own Requests Only
    After that, IT Superadmin changes the ticks in the RBAC panel.

    INSERT ONLY and re-runnable: skips actions / ticks that already exist. No UPDATE, DELETE or
    TRUNCATE; no procedure is touched. RBAC change history logs the ticks as Source DB-DIRECT.
    @Apply = 0 previews only; @Apply = 1 inserts.

    ROLLBACK (soft, nothing deleted)
        UPDATE dbo.ActionMaster SET IsActive = 0, IsDeleted = 1
        WHERE CreatedBy = 'Add_EmployeeMovement_RbacActions_20261119';
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

DECLARE @Apply bit = 0;
DECLARE @Tag varchar(100) = 'Add_EmployeeMovement_RbacActions_20261119';
-- Resolved from the page route (prod 143, dev 142), so the same script runs on both.
DECLARE @SubModuleId int = (SELECT TOP 1 SubModuleId FROM dbo.tblPageRouteMap WHERE RoutePath = N'/employees/employee-movement');
DECLARE @ModuleId int = (SELECT ModuleId FROM dbo.SubModuleMaster WHERE Id = @SubModuleId);

IF @ModuleId IS NULL
BEGIN
    RAISERROR('Employee Movement sub-module not found -- nothing done.', 16, 1);
    RETURN;
END

DECLARE @a TABLE (ActionName varchar(100));
INSERT @a VALUES ('View All Requests'), ('Approve Any Step'), ('Raise For Anyone'), ('Own Requests Only'), ('Movement Report');

DECLARE @tick TABLE (RoleName varchar(100), ActionName varchar(100));
INSERT @tick VALUES ('HR', 'View All Requests'), ('HR', 'Approve Any Step'), ('HR', 'Raise For Anyone'),
                    ('Employee', 'Own Requests Only');

-- preview
SELECT 'action to add' AS what, a.ActionName
FROM @a a
WHERE NOT EXISTS (SELECT 1 FROM dbo.ActionMaster x WHERE x.SubModuleId = @SubModuleId AND x.ActionName = a.ActionName AND ISNULL(x.IsDeleted, 0) = 0);

SELECT 'tick to add' AS what, r.RoleId, r.RoleName, t.ActionName, sn.Id AS SubModuleNodeId
FROM @tick t
JOIN dbo.tblRole r ON r.RoleName = t.RoleName
LEFT JOIN dbo.RBACNode sn ON sn.RoleId = r.RoleId AND sn.NodeType = 'SubModule' AND sn.RefId = @SubModuleId;

IF @Apply = 0
BEGIN
    PRINT 'Preview only. Set @Apply = 1 to insert.';
    RETURN;
END

BEGIN TRANSACTION;

INSERT INTO dbo.ActionMaster (ModuleId, SubModuleId, ActionName, IsActive, IsDeleted, CreatedBy, CreatedOn)
SELECT @ModuleId, @SubModuleId, a.ActionName, 1, 0, @Tag, GETDATE()
FROM @a a
WHERE NOT EXISTS (SELECT 1 FROM dbo.ActionMaster x WHERE x.SubModuleId = @SubModuleId AND x.ActionName = a.ActionName AND ISNULL(x.IsDeleted, 0) = 0);
PRINT 'Actions added: ' + CAST(@@ROWCOUNT AS varchar(10));

-- Same shape the RBAC panel writes: Action node under the role's sub-module node.
INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
SELECT r.RoleId, 'Action', am.Id, sn.Id, 1, @Tag, GETDATE()
FROM @tick t
JOIN dbo.tblRole r ON r.RoleName = t.RoleName
JOIN dbo.ActionMaster am ON am.SubModuleId = @SubModuleId AND am.ActionName = t.ActionName AND ISNULL(am.IsDeleted, 0) = 0
JOIN dbo.RBACNode sn ON sn.RoleId = r.RoleId AND sn.NodeType = 'SubModule' AND sn.RefId = @SubModuleId
WHERE NOT EXISTS (SELECT 1 FROM dbo.RBACNode x WHERE x.RoleId = r.RoleId AND x.NodeType = 'Action' AND x.RefId = am.Id);
PRINT 'Ticks added: ' + CAST(@@ROWCOUNT AS varchar(10));

COMMIT;

SELECT am.Id, am.ActionName, r.RoleName, n.IsChecked
FROM dbo.ActionMaster am
LEFT JOIN dbo.RBACNode n ON n.NodeType = 'Action' AND n.RefId = am.Id
LEFT JOIN dbo.tblRole r ON r.RoleId = n.RoleId
WHERE am.SubModuleId = @SubModuleId
ORDER BY am.Id, r.RoleName;
