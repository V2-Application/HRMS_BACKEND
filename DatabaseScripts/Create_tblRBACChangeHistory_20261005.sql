/*
    Create_tblRBACChangeHistory_20261005.sql

    RBAC CHANGE HISTORY -- who changed which permission, from what to what,
    from which IP, at what date and time.

    WHY
        RBACNode carries CreatedBy/CreatedOn/UpdatedBy/UpdatedOn, but:
          * UpdatedBy is the hardcoded literal 'System' (RBACService.cs), so the
            person is never recorded;
          * UpdatedOn is OVERWRITTEN on every save, so there is no history -- a
            permission granted today and revoked tomorrow leaves no trace;
          * there are no triggers on any RBAC table;
          * dbo.AuditLog exists but holds 0 rows.
        So "who gave StoreHR edit rights, and when" is currently unanswerable.

    WHAT THIS ADDS
        1. dbo.tblRBACChangeHistory  -- one row per permission change
        2. dbo.trg_RBACNode_History  -- AFTER INSERT/UPDATE/DELETE on RBACNode

        The trigger catches EVERY change, including ones made directly in SSMS,
        which a service-side log alone would miss.

    WHERE IP AND USER COME FROM
        A trigger cannot see the HTTP request. The API sets them on the
        connection with sp_set_session_context just before saving, and the
        trigger reads them back:
            SESSION_CONTEXT(N'rbac_user')  -> the logged-in ecode
            SESSION_CONTEXT(N'rbac_ip')    -> the caller's IP
        When a change is made outside the app those are NULL, the row records
        SUSER_SNAME() instead and Source = 'DB-DIRECT'. That distinction is
        itself useful: it tells you a permission was changed outside the UI.

    WHAT THIS DOES NOT DO
        No DELETE, no TRUNCATE, no existing table altered, no procedure touched.
        It adds one table and one trigger. RBACNode's own columns are unchanged.

        NOTE: adding a trigger does change RBACNode's write behaviour. The
        trigger only INSERTs into the new history table; it never blocks, edits
        or rolls back the original write.

    Idempotent: safe to run more than once.
*/

SET NOCOUNT ON;
GO

-------------------------------------------------------------------------------
-- 1. the history table
-------------------------------------------------------------------------------
IF OBJECT_ID('dbo.tblRBACChangeHistory') IS NULL
BEGIN
    CREATE TABLE dbo.tblRBACChangeHistory
    (
        RBACChangeId    bigint IDENTITY(1,1) NOT NULL
            CONSTRAINT PK_tblRBACChangeHistory PRIMARY KEY CLUSTERED,

        -- what was touched
        NodeId          int            NULL,   -- RBACNode.Id
        RoleId          int            NULL,
        RoleName        nvarchar(100)  NULL,   -- resolved at write time, so the
                                               -- history survives a role rename
        NodeType        nvarchar(50)   NULL,   -- Module | SubModule | Action | FurtherPart
        RefId           int            NULL,   -- -> ModuleMaster/SubModuleMaster/ActionMaster
        NodeName        nvarchar(300)  NULL,   -- resolved name, same reason

        -- the change itself
        ChangeType      varchar(10)    NOT NULL,  -- INSERT | UPDATE | DELETE
        OldIsChecked    bit            NULL,
        NewIsChecked    bit            NULL,

        -- who, from where, when
        ChangedByEmployeeId bigint     NULL,   -- app user's tblEmployee.EmployeeId (JWT claim)
        ChangedByEcode  nvarchar(100)  NULL,   -- app user's ecode, resolved from the id
        ChangedBySql    nvarchar(200)  NULL,   -- SQL login, always available
        IpAddress       nvarchar(100)  NULL,
        UserAgent       nvarchar(500)  NULL,
        [Source]        varchar(20)    NOT NULL,  -- APP | APP-ANON | DB-DIRECT
        ChangedOn       datetime2(3)   NOT NULL
            CONSTRAINT DF_tblRBACChangeHistory_ChangedOn DEFAULT (SYSDATETIME())
    );

    PRINT 'Created dbo.tblRBACChangeHistory.';
END
ELSE PRINT 'dbo.tblRBACChangeHistory already exists -- skipped.';
GO

-- A first version of this table shipped to dev without ChangedByEmployeeId.
-- Add it where missing; harmless where it already exists.
IF COL_LENGTH('dbo.tblRBACChangeHistory', 'ChangedByEmployeeId') IS NULL
BEGIN
    ALTER TABLE dbo.tblRBACChangeHistory ADD ChangedByEmployeeId bigint NULL;
    PRINT 'Added ChangedByEmployeeId.';
END
GO

-- Lookups the UI will actually use: "what changed for this role", and
-- "what changed in this date range".
IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE object_id = OBJECT_ID('dbo.tblRBACChangeHistory')
                 AND name = 'IX_RBACChangeHistory_Role_Changed')
    CREATE INDEX IX_RBACChangeHistory_Role_Changed
        ON dbo.tblRBACChangeHistory (RoleId, ChangedOn DESC)
        INCLUDE (NodeType, NodeName, OldIsChecked, NewIsChecked, ChangedByEcode);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE object_id = OBJECT_ID('dbo.tblRBACChangeHistory')
                 AND name = 'IX_RBACChangeHistory_Changed')
    CREATE INDEX IX_RBACChangeHistory_Changed
        ON dbo.tblRBACChangeHistory (ChangedOn DESC)
        INCLUDE (RoleId, NodeType, ChangedByEcode, IpAddress, [Source]);
GO

-------------------------------------------------------------------------------
-- 2. the trigger
-------------------------------------------------------------------------------
IF OBJECT_ID('dbo.trg_RBACNode_History') IS NOT NULL
    DROP TRIGGER dbo.trg_RBACNode_History;
GO

CREATE TRIGGER dbo.trg_RBACNode_History
ON dbo.RBACNode
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM inserted) AND NOT EXISTS (SELECT 1 FROM deleted)
        RETURN;

    DECLARE @empId bigint       = TRY_CONVERT(bigint, SESSION_CONTEXT(N'rbac_empid'));
    DECLARE @user nvarchar(100) = CONVERT(nvarchar(100), SESSION_CONTEXT(N'rbac_user'));
    DECLARE @ip   nvarchar(100) = CONVERT(nvarchar(100), SESSION_CONTEXT(N'rbac_ip'));
    DECLARE @ua   nvarchar(500) = CONVERT(nvarchar(500), SESSION_CONTEXT(N'rbac_ua'));
    -- The API always sets rbac_src = 'APP'. So:
    --   APP        -> saved through the RBAC panel by a logged-in user
    --   APP-ANON   -> saved through the API with NO user identity -- should never
    --                 happen once the API enforces auth; treat as an incident
    --   DB-DIRECT  -> changed outside the app (SSMS, script, another program)
    DECLARE @app  varchar(20)   = CONVERT(varchar(20), SESSION_CONTEXT(N'rbac_src'));
    DECLARE @src  varchar(20)   = CASE WHEN @app IS NULL                      THEN 'DB-DIRECT'
                                       WHEN @empId IS NULL AND @user IS NULL  THEN 'APP-ANON'
                                       ELSE 'APP' END;

    INSERT INTO dbo.tblRBACChangeHistory
        (NodeId, RoleId, RoleName, NodeType, RefId, NodeName,
         ChangeType, OldIsChecked, NewIsChecked,
         ChangedByEmployeeId, ChangedByEcode, ChangedBySql, IpAddress, UserAgent, [Source], ChangedOn)
    SELECT
        NodeId   = COALESCE(i.Id, d.Id),
        RoleId   = COALESCE(i.RoleId, d.RoleId),
        RoleName = r.RoleName,
        NodeType = COALESCE(i.NodeType, d.NodeType),
        RefId    = COALESCE(i.RefId, d.RefId),
        -- resolve the human-readable name from whichever master the node points at
        NodeName = CASE COALESCE(i.NodeType, d.NodeType)
                        WHEN 'Module'      THEN mm.ModuleName
                        WHEN 'SubModule'   THEN sm.SubModuleName
                        WHEN 'Action'      THEN am.ActionName
                        WHEN 'FurtherPart' THEN fp.ActionFurtherPartName
                        ELSE NULL
                   END,
        ChangeType = CASE WHEN i.Id IS NOT NULL AND d.Id IS NOT NULL THEN 'UPDATE'
                          WHEN i.Id IS NOT NULL                      THEN 'INSERT'
                          ELSE 'DELETE' END,
        OldIsChecked = d.IsChecked,
        NewIsChecked = i.IsChecked,
        ChangedByEmployeeId = @empId,
        ChangedByEcode = @user,
        ChangedBySql   = SUSER_SNAME(),
        IpAddress      = @ip,
        UserAgent      = @ua,
        [Source]       = @src,
        ChangedOn      = SYSDATETIME()
    FROM inserted i
    FULL OUTER JOIN deleted d ON d.Id = i.Id
    LEFT JOIN dbo.tblRole           r  WITH (NOLOCK) ON r.RoleId  = COALESCE(i.RoleId, d.RoleId)
    LEFT JOIN dbo.ModuleMaster      mm WITH (NOLOCK) ON mm.Id = COALESCE(i.RefId, d.RefId)
                                                    AND COALESCE(i.NodeType, d.NodeType) = 'Module'
    LEFT JOIN dbo.SubModuleMaster   sm WITH (NOLOCK) ON sm.Id = COALESCE(i.RefId, d.RefId)
                                                    AND COALESCE(i.NodeType, d.NodeType) = 'SubModule'
    LEFT JOIN dbo.ActionMaster      am WITH (NOLOCK) ON am.Id = COALESCE(i.RefId, d.RefId)
                                                    AND COALESCE(i.NodeType, d.NodeType) = 'Action'
    LEFT JOIN dbo.ActionFurtherPart fp WITH (NOLOCK) ON fp.Id = COALESCE(i.RefId, d.RefId)
                                                    AND COALESCE(i.NodeType, d.NodeType) = 'FurtherPart'
    -- Only record genuine permission movement. The RBAC panel re-saves the whole
    -- tree on every click, so without this the table fills with no-op rows.
    WHERE i.Id IS NULL
       OR d.Id IS NULL
       OR ISNULL(i.IsChecked, 0) <> ISNULL(d.IsChecked, 0);
END
GO

PRINT 'Created dbo.trg_RBACNode_History.';
GO

-------------------------------------------------------------------------------
-- 3. verify
-------------------------------------------------------------------------------
SELECT TableCreated   = CASE WHEN OBJECT_ID('dbo.tblRBACChangeHistory') IS NULL THEN 'NO' ELSE 'YES' END,
       TriggerCreated = CASE WHEN OBJECT_ID('dbo.trg_RBACNode_History') IS NULL THEN 'NO' ELSE 'YES' END,
       TriggerEnabled = CASE WHEN EXISTS (SELECT 1 FROM sys.triggers
                                          WHERE name = 'trg_RBACNode_History' AND is_disabled = 0)
                             THEN 'YES' ELSE 'NO' END,
       RBACNodeRows   = (SELECT COUNT(*) FROM dbo.RBACNode WITH (NOLOCK)),
       HistoryRows    = (SELECT COUNT(*) FROM dbo.tblRBACChangeHistory WITH (NOLOCK));
GO
