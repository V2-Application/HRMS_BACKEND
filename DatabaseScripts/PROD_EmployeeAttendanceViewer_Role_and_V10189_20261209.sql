/* =====================================================================
   New role: "Employee Attendance Viewer"
   = every right of the Employee role (RoleId 3, cloned as it is today)
   + View Attendance -> "Allemployeesallowed" action, which shows the
     employee search box on /attandance/track so the user can view the
     attendance of ANY employee.

   - Resolves everything by name / route (ids differ dev vs prod).
   - Idempotent: re-running does not duplicate the role or its nodes.
   - Does NOT assign the role to anyone (see the optional block at the end).
   - Users hold ONE role (first tblEmployeeRole row), so assigning = change
     their Employee row to this role, not add a second row.
   - trg_RBACNode_History logs every inserted node as Source = DB-DIRECT.
   ===================================================================== */
SET XACT_ABORT ON;
SET NOCOUNT ON;
BEGIN TRAN;

DECLARE @RoleName  nvarchar(100) = N'Employee Attendance Viewer';
DECLARE @SrcRoleId int = (SELECT RoleId FROM dbo.tblRole WHERE RoleName = N'Employee');
DECLARE @NewRoleId int = (SELECT RoleId FROM dbo.tblRole WHERE RoleName = @RoleName);

IF @SrcRoleId IS NULL THROW 50001, 'Employee role not found', 1;

/* 1. Role */
IF @NewRoleId IS NULL
BEGIN
    INSERT dbo.tblRole (RoleName, Description, CreatedOn, CreatedBy, IsActive)
    VALUES (@RoleName, N'All Employee rights + view attendance of any employee', GETDATE(), 'System', 1);
    SET @NewRoleId = SCOPE_IDENTITY();
END

/* 2. Clone the Employee RBAC tree (only if the new role has no nodes yet) */
IF NOT EXISTS (SELECT 1 FROM dbo.RBACNode WHERE RoleId = @NewRoleId)
BEGIN
    DECLARE @map TABLE (OldId int PRIMARY KEY, NewId int);

    MERGE dbo.RBACNode AS t
    USING (SELECT * FROM dbo.RBACNode WHERE RoleId = @SrcRoleId) AS s
       ON 1 = 0
    WHEN NOT MATCHED THEN
        INSERT (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
        VALUES (@NewRoleId, s.NodeType, s.RefId, s.ParentNodeId, s.IsChecked, 'System', GETDATE())
    OUTPUT s.Id, inserted.Id INTO @map (OldId, NewId);

    /* re-point parents from the Employee node ids to the cloned node ids */
    UPDATE n
       SET n.ParentNodeId = m.NewId
      FROM dbo.RBACNode n
      JOIN @map m ON m.OldId = n.ParentNodeId
     WHERE n.RoleId = @NewRoleId;
END

/* 3. Tick View Attendance (+ its module) and the "Allemployeesallowed" action */
DECLARE @ViewAttSub int = (SELECT TOP 1 SubModuleId FROM dbo.tblPageRouteMap
                            WHERE RoutePath = '/attandance/track' AND IsActive = 1);
IF @ViewAttSub IS NULL THROW 50002, 'Route /attandance/track not mapped', 1;

DECLARE @SubNode int = (SELECT Id FROM dbo.RBACNode
                         WHERE RoleId = @NewRoleId AND NodeType = 'SubModule' AND RefId = @ViewAttSub);
IF @SubNode IS NULL THROW 50003, 'View Attendance node missing in cloned tree', 1;

UPDATE dbo.RBACNode SET IsChecked = 1, UpdatedBy = 'System', UpdatedOn = GETDATE()
 WHERE Id IN (@SubNode, (SELECT ParentNodeId FROM dbo.RBACNode WHERE Id = @SubNode))
   AND IsChecked = 0;

UPDATE a SET a.IsChecked = 1, a.UpdatedBy = 'System', a.UpdatedOn = GETDATE()
  FROM dbo.RBACNode a
  JOIN dbo.ActionMaster am ON am.Id = a.RefId
 WHERE a.RoleId = @NewRoleId AND a.NodeType = 'Action' AND a.ParentNodeId = @SubNode
   AND am.ActionName = 'Allemployeesallowed' AND a.IsChecked = 0;

IF NOT EXISTS (SELECT 1 FROM dbo.RBACNode a JOIN dbo.ActionMaster am ON am.Id = a.RefId
                WHERE a.RoleId = @NewRoleId AND a.ParentNodeId = @SubNode
                  AND am.ActionName = 'Allemployeesallowed' AND a.IsChecked = 1)
    THROW 50004, 'Allemployeesallowed action not ticked', 1;

/* 4. Verify: same nodes as Employee; only difference = the ticks above */
SELECT @NewRoleId AS NewRoleId, @RoleName AS RoleName,
       (SELECT COUNT(*) FROM dbo.RBACNode WHERE RoleId = @SrcRoleId) AS EmployeeNodes,
       (SELECT COUNT(*) FROM dbo.RBACNode WHERE RoleId = @NewRoleId) AS NewRoleNodes;

SELECT n.NodeType, n.RefId, e.IsChecked AS EmployeeChecked, n.IsChecked AS NewRoleChecked
  FROM dbo.RBACNode n
  LEFT JOIN dbo.RBACNode e ON e.RoleId = @SrcRoleId AND e.NodeType = n.NodeType AND e.RefId = n.RefId
 WHERE n.RoleId = @NewRoleId AND ISNULL(e.IsChecked, 0) <> n.IsChecked;

COMMIT;
GO

/* =====================================================================
   PROD - assign the role to V10189 (HARKESH), currently 'Employee'.
   Moves the existing role row; V10189 must log out and log in again.
   ===================================================================== */
SET XACT_ABORT ON;
BEGIN TRAN;
UPDATE er SET er.RoleId = r.RoleId, er.LastUpdatedBy = 'System', er.LastUpdatedOn = GETDATE()
  FROM dbo.tblEmployeeRole er
  JOIN dbo.tblEmployee e ON e.EmployeeId = er.EmployeeId
  JOIN dbo.tblRole r ON r.RoleName = N'Employee Attendance Viewer'
 WHERE e.Ecode = 'V10189'
   AND er.RoleId = (SELECT RoleId FROM dbo.tblRole WHERE RoleName = N'Employee');
IF @@ROWCOUNT <> 1 THROW 50010, 'Expected exactly 1 role row updated for V10189', 1;
COMMIT;

/* verify */
SELECT e.Ecode, e.FirstName, r.RoleId, r.RoleName
  FROM dbo.tblEmployee e
  JOIN dbo.tblEmployeeRole er ON er.EmployeeId = e.EmployeeId
  JOIN dbo.tblRole r ON r.RoleId = er.RoleId
 WHERE e.Ecode = 'V10189';
