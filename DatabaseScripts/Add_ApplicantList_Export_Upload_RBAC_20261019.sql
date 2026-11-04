/*
    Add_ApplicantList_Export_Upload_RBAC_20261019.sql

    Moves the Applicant List toolbar buttons "All Data" (export), "Current Tab"
    (export), "Resumes" (ZIP download) and "Upload Applicants" behind RBAC
    actions, so they can be granted per role from the RBAC Panel instead of
    showing for everyone.

    FRONTEND (src/components/applicant/ApplicantList.jsx) reads, for /applicant/list:
        actionsMap['export all']          -> "All Data" button
        actionsMap['export current tab']  -> "Current Tab" button
        actionsMap['download resumes']    -> "Resumes" button
        actionsMap['upload']              -> "Upload Applicants" button
    (useActionsMap keys on the lower-cased ActionName, so the names below must
    stay exactly as written.)

    WHAT IT DOES
        1. Adds four ActionMaster rows under SubModule "Applicant List"
           (Module "Applicant"): Export All, Export Current Tab,
           Download Resumes, Upload.
        2. For EVERY role that has an "Applicant List" SubModule node, adds an
           Action RBACNode for each, parented to that role's SubModule node, so
           the actions show up as toggles in the RBAC Panel for all roles.
        3. Ticks them (IsChecked = 1) for every role that has Applicant List
           ticked today, EXCEPT Employee -- i.e. nobody but Employee loses the
           buttons. Everyone else gets IsChecked = 0. Adjust later from the
           RBAC Panel.

    SAFETY
        INSERTs only, each guarded by NOT EXISTS. No UPDATE, DELETE or TRUNCATE.
        Ids resolved by NAME, so the same script is correct on dev and prod.
        Safe to run more than once. RBACNode inserts are recorded by
        trg_RBACNode_History (Source = 'DB-DIRECT').

    DEPLOY ORDER
        Run this BEFORE (or together with) the frontend build. If the frontend
        goes out first, the four buttons disappear for every role until this runs.

    ROLLBACK (only if ever needed)
        Untick from the RBAC Panel, or:
        UPDATE n SET IsChecked = 0 FROM dbo.RBACNode n JOIN dbo.ActionMaster a
          ON a.Id = n.RefId AND n.NodeType = 'Action'
        WHERE a.CreatedBy = N'Add_ApplicantList_Export_Upload_RBAC_20261019';
*/

SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @Tag       nvarchar(100) = N'Add_ApplicantList_Export_Upload_RBAC_20261019';
DECLARE @ModuleId  int = (SELECT TOP 1 Id FROM dbo.ModuleMaster
                          WHERE ModuleName = N'Applicant' AND ISNULL(IsDeleted, 0) = 0 ORDER BY Id);
DECLARE @SubId     int = (SELECT TOP 1 Id FROM dbo.SubModuleMaster
                          WHERE ModuleId = @ModuleId AND SubModuleName = N'Applicant List'
                            AND ISNULL(IsDeleted, 0) = 0 ORDER BY Id);
DECLARE @EmpRoleId int = (SELECT TOP 1 RoleId FROM dbo.tblRole WHERE RoleName = N'Employee');

IF @ModuleId  IS NULL BEGIN RAISERROR('Module "Applicant" not found.', 16, 1); RETURN; END
IF @SubId     IS NULL BEGIN RAISERROR('SubModule "Applicant List" not found.', 16, 1); RETURN; END
IF @EmpRoleId IS NULL BEGIN RAISERROR('Role "Employee" not found.', 16, 1); RETURN; END

DECLARE @Actions TABLE (ActionName nvarchar(100));
INSERT INTO @Actions VALUES (N'Export All'), (N'Export Current Tab'), (N'Download Resumes'), (N'Upload');

BEGIN TRY
BEGIN TRANSACTION;

-- 1. action definitions
INSERT INTO dbo.ActionMaster (ModuleId, SubModuleId, ActionName, IsActive, IsDeleted, CreatedBy, CreatedOn)
SELECT @ModuleId, @SubId, x.ActionName, 1, 0, @Tag, GETDATE()
FROM @Actions x
WHERE NOT EXISTS (SELECT 1 FROM dbo.ActionMaster a
                  WHERE a.SubModuleId = @SubId AND a.ActionName = x.ActionName
                    AND ISNULL(a.IsDeleted, 0) = 0);
PRINT 'ActionMaster rows added: ' + CAST(@@ROWCOUNT AS varchar(20));

-- 2 + 3. one Action node per role per action, under the role's Applicant List node
INSERT INTO dbo.RBACNode (RoleId, NodeType, RefId, ParentNodeId, IsChecked, CreatedBy, CreatedOn)
SELECT sn.RoleId, 'Action', a.Id, sn.Id,
       CASE WHEN ISNULL(sn.IsChecked, 0) = 1 AND sn.RoleId <> @EmpRoleId THEN 1 ELSE 0 END,
       @Tag, GETDATE()
FROM dbo.RBACNode sn
JOIN dbo.ActionMaster a ON a.SubModuleId = @SubId AND ISNULL(a.IsDeleted, 0) = 0
JOIN @Actions x         ON x.ActionName = a.ActionName
WHERE sn.NodeType = 'SubModule' AND sn.RefId = @SubId
  AND NOT EXISTS (SELECT 1 FROM dbo.RBACNode n
                  WHERE n.RoleId = sn.RoleId AND n.NodeType = 'Action' AND n.RefId = a.Id);
PRINT 'RBACNode action rows added: ' + CAST(@@ROWCOUNT AS varchar(20));

COMMIT TRANSACTION;
PRINT 'DONE - COMMITTED';
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    PRINT 'ROLLED BACK - no changes applied: ' + ERROR_MESSAGE();
    THROW;
END CATCH
GO

/* ---------- verification ---------- */
SELECT r.RoleId, r.RoleName, a.ActionName, n.IsChecked
FROM dbo.RBACNode n
JOIN dbo.ActionMaster a ON a.Id = n.RefId AND n.NodeType = 'Action'
JOIN dbo.tblRole r      ON r.RoleId = n.RoleId
WHERE a.CreatedBy = N'Add_ApplicantList_Export_Upload_RBAC_20261019'
  AND n.IsChecked = 1
ORDER BY r.RoleId, a.ActionName;
-- expect: no Employee rows; every other role that has Applicant List ticked appears 4 times.
