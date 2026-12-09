/*
    PROD_GoLive_AllPending_DB_20261023.sql
    Server: 192.168.151.28\hrms   Database: HRMS   -- run by the user in SSMS (F5, whole file)

    Every database change that is on dev but not yet on prod (checked read-only 23-Oct-2026),
    in one file. Run it BEFORE deploying the new frontend build.
        PART 1  Add_ApplicantList_Export_Upload_RBAC_20261019.sql
                Applicant List buttons as RBAC actions (Export All / Export Current Tab /
                Download Resumes / Upload). Every role that has Applicant List ticked today keeps the
                buttons, EXCEPT Employee.
        PART 2  Add_CandidateRegistration_TrainingLocation_20261005.sql
                3 new nullable columns on tblCandidateRegistration (Training State / City / Locality).
        PART 3  PROD_Apply_EmployeeMovement_ITSuperadminOnly_20261023.sql
                Employee Movement tables + menu, page access for IT Superadmin ONLY.
        PART 4  Add_GenerateAppointmentLetter_Menu_20261012.sql
                "Generate Appointment Letter" menu, IT Superadmin only.

    SAFETY
        Creates new objects / adds new nullable columns / inserts new rows only. No DELETE, TRUNCATE
        or DROP; no existing row is changed (the only UPDATEs are on Employee Movement's own new
        config table). Every step is guarded, so re-running the file is safe.
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'HRMS' BEGIN RAISERROR('Run this in the HRMS database.', 16, 1); SET NOEXEC ON; END
PRINT 'Server: ' + @@SERVERNAME + '   Database: ' + DB_NAME();
GO

/* ############################## PART 1: Add_ApplicantList_Export_Upload_RBAC_20261019.sql ############################## */
PRINT '### PART 1: Add_ApplicantList_Export_Upload_RBAC_20261019.sql';
GO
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

GO

/* ############################## PART 2: Add_CandidateRegistration_TrainingLocation_20261005.sql ############################## */
PRINT '### PART 2: Add_CandidateRegistration_TrainingLocation_20261005.sql';
GO
/*
    Add_CandidateRegistration_TrainingLocation_20261005.sql

    V2 Pathshala registration form -- "Training Preferred Location" section.

    The reference form (REGISTRATION FORM FOR STORE CANDIDATES.docx) replaces the
    old "Preferred Learning Mode" question with three location fields:

        State: ______   City: ______   Locality (If Any): ______

    WHAT THIS DOES
        Adds three NULLable columns to dbo.tblCandidateRegistration.

    WHAT THIS DELIBERATELY DOES NOT DO
        It does NOT drop ModeOfTraining or PreferredLearningMode. Both are
        populated on all 330 prod rows, so dropping them would destroy real
        submissions. The form simply stops asking for them; the columns stay,
        the listing and the Excel export keep showing them for historic rows,
        and new rows leave them NULL.

        No DELETE, no TRUNCATE, no change to any existing procedure.

    Idempotent: safe to run more than once.
*/

SET NOCOUNT ON;
GO

IF OBJECT_ID('dbo.tblCandidateRegistration') IS NULL
BEGIN
    RAISERROR('dbo.tblCandidateRegistration does not exist on this server. Nothing to do.', 16, 1);
    RETURN;
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.columns
               WHERE object_id = OBJECT_ID('dbo.tblCandidateRegistration')
                 AND name = 'TrainingState')
BEGIN
    ALTER TABLE dbo.tblCandidateRegistration ADD TrainingState nvarchar(100) NULL;
    PRINT 'Added TrainingState.';
END
ELSE PRINT 'TrainingState already exists -- skipped.';
GO

IF NOT EXISTS (SELECT 1 FROM sys.columns
               WHERE object_id = OBJECT_ID('dbo.tblCandidateRegistration')
                 AND name = 'TrainingCity')
BEGIN
    ALTER TABLE dbo.tblCandidateRegistration ADD TrainingCity nvarchar(200) NULL;
    PRINT 'Added TrainingCity.';
END
ELSE PRINT 'TrainingCity already exists -- skipped.';
GO

IF NOT EXISTS (SELECT 1 FROM sys.columns
               WHERE object_id = OBJECT_ID('dbo.tblCandidateRegistration')
                 AND name = 'TrainingLocality')
BEGIN
    ALTER TABLE dbo.tblCandidateRegistration ADD TrainingLocality nvarchar(400) NULL;
    PRINT 'Added TrainingLocality.';
END
ELSE PRINT 'TrainingLocality already exists -- skipped.';
GO

-- Verification: the three new columns plus the two retained legacy ones.
SELECT  c.name AS ColumnName,
        t.name AS DataType,
        c.max_length,
        c.is_nullable
FROM sys.columns c
JOIN sys.types   t ON t.user_type_id = c.user_type_id
WHERE c.object_id = OBJECT_ID('dbo.tblCandidateRegistration')
  AND c.name IN ('TrainingState','TrainingCity','TrainingLocality',
                 'ModeOfTraining','PreferredLearningMode')
ORDER BY c.column_id;
GO

-- Row count must be unchanged by this script.
SELECT TotalRows = COUNT(*) FROM dbo.tblCandidateRegistration;
GO

GO

/* ############################## PART 3: PROD_Apply_EmployeeMovement_ITSuperadminOnly_20261023.sql ############################## */
PRINT '### PART 3: PROD_Apply_EmployeeMovement_ITSuperadminOnly_20261023.sql';
GO
/*
    PROD_Apply_EmployeeMovement_ITSuperadminOnly_20261023.sql
    Server: 192.168.151.28\hrms   Database: HRMS   -- run by the user in SSMS (F5, whole file)

    Employee Movement module -- database part, page access for IT Superadmin ONLY.
    It is the dev-tested scripts, in order, unchanged:
        1. Create_EmployeeMovement_20261013.sql               3 new tables + step config rows
        2. Alter_EmployeeMovement_ApproverEcode_20261014.sql  new column on the module's config table
        3. Alter_EmployeeMovement_TransferType_20261014.sql   new columns on the module's request table
        4. Alter_EmployeeMovement_AutoApply_20261015.sql      module config
        5. Alter_EmployeeMovement_HierarchyRules_20261015.sql new tblDepartmentHOD + module config
        6. Add_EmployeeMovement_Menu_20261013.sql             menu + route; page ticked for IT Superadmin only
        7. HR Head approver = V21447 (from Set_EmployeeMovement_Approvers_PROD_20261014.sql,
           WITHOUT its HR role grant)
    NOT included: Grant_EmployeeMovement_CM_ZM (ClusterManager / RETAIL ZM), the HR grant, DEV_* scripts.
    Other roles can be given the page later from the RBAC Panel (recorded in RBAC Change History).

    SAFETY
        Creates new objects and inserts new rows only. The only UPDATEs are on the module's OWN
        new config table created in step 1. No DELETE / TRUNCATE / DROP. No existing table, column
        or row is changed. Every step is guarded (IF NOT EXISTS / IF COL_LENGTH ...), so re-running
        the file is safe.
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'HRMS' BEGIN RAISERROR('Run this in the HRMS database.', 16, 1); SET NOEXEC ON; END
PRINT 'Server: ' + @@SERVERNAME + '   Database: ' + DB_NAME();
GO

/* ======================= STEP 1: Create_EmployeeMovement_20261013.sql ======================= */
PRINT '>> STEP 1: Create_EmployeeMovement_20261013.sql';
GO
/*
    Create_EmployeeMovement_20261013.sql

    Employee Movement module (BRD: Employee_Movement_BRD.docx, 12-Oct-2026).
    One request per employee per movement, covering any mix of Location / Department
    (+SD1-SD3) / Reporting Manager / Designation changes, approved step by step, then
    applied to tblEmployee by HR (tblEmployee is temporal, so the change lands in the
    Employee Change Log automatically).

    TABLES
        tblEmployeeMovementStepConfig  approval matrix (BRD open item) -- edit rows, no code change
        tblEmployeeMovementRequest     one row per request
        tblEmployeeMovementStep        approval trail, one row per step of a request

    STATUS VALUES
        Request: 4 Pending, 1 Approved (awaiting apply), 6 Completed, 2 Rejected, 7 Cancelled
        Step   : 0 Waiting, 4 Pending (current), 1 Approved, 2 Rejected, 9 Skipped / Closed

    SAFETY
        CREATE TABLE / INSERT only, each guarded by IF NOT EXISTS.
        No UPDATE / DELETE / TRUNCATE / DROP of anything.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF OBJECT_ID('dbo.tblEmployeeMovementStepConfig', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.tblEmployeeMovementStepConfig
    (
        Id            int IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblEmployeeMovementStepConfig PRIMARY KEY,
        StepNo        int           NOT NULL,
        StepCode      varchar(30)   NOT NULL,
        StepName      nvarchar(150) NOT NULL,
        ApproverType  varchar(20)   NOT NULL,          -- CURRENT_RM | NEW_RM | ROLE
        RoleName      nvarchar(100) NULL,              -- tblRole.RoleName when ApproverType = ROLE
        AppliesTo     varchar(20)   NOT NULL,          -- any of L,D,R,G (Location, Dept, RM, desiGnation)
        IsActive      bit           NOT NULL CONSTRAINT DF_tblEmployeeMovementStepConfig_IsActive DEFAULT 1,
        CreatedOn     datetime      NOT NULL CONSTRAINT DF_tblEmployeeMovementStepConfig_CreatedOn DEFAULT GETDATE(),
        CreatedBy     varchar(100)  NULL
    );
    PRINT 'Created tblEmployeeMovementStepConfig.';
END

IF OBJECT_ID('dbo.tblEmployeeMovementRequest', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.tblEmployeeMovementRequest
    (
        Id                   bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblEmployeeMovementRequest PRIMARY KEY,
        RequestNo            varchar(30)    NULL,
        EmployeeId           bigint         NOT NULL,
        Ecode                varchar(20)    NOT NULL,
        IsLocationChange     bit            NOT NULL CONSTRAINT DF_tblEMR_IsLoc  DEFAULT 0,
        IsDeptChange         bit            NOT NULL CONSTRAINT DF_tblEMR_IsDept DEFAULT 0,
        IsRMChange           bit            NOT NULL CONSTRAINT DF_tblEMR_IsRM   DEFAULT 0,
        IsDesignationChange  bit            NOT NULL CONSTRAINT DF_tblEMR_IsDesg DEFAULT 0,
        FromLocationId       int            NULL,
        ToLocationId         int            NULL,
        FromDepartmentId     int            NULL,
        ToDepartmentId       int            NULL,
        FromSubDepartmentId1 int            NULL,
        ToSubDepartmentId1   int            NULL,
        FromSubDepartmentId2 int            NULL,
        ToSubDepartmentId2   int            NULL,
        FromSubDepartmentId3 int            NULL,
        ToSubDepartmentId3   int            NULL,
        FromDesignationId    int            NULL,
        ToDesignationId      int            NULL,
        FromReportHeadEcode  varchar(100)   NULL,
        ToReportHeadEcode    varchar(100)   NULL,
        EffectiveDate        date           NOT NULL,
        Reason               nvarchar(500)  NOT NULL,
        ProposedCTC          decimal(18,2)  NULL,
        Remarks              nvarchar(1000) NULL,
        SeatCheckJson        nvarchar(max)  NULL,
        StatusId             int            NOT NULL CONSTRAINT DF_tblEMR_Status DEFAULT 4,
        CurrentStepNo        int            NULL,
        AppliedOn            datetime       NULL,
        AppliedBy            varchar(100)   NULL,
        CreatedOn            datetime       NOT NULL CONSTRAINT DF_tblEMR_CreatedOn DEFAULT GETDATE(),
        CreatedBy            varchar(100)   NULL,
        UpdatedOn            datetime       NULL,
        UpdatedBy            varchar(100)   NULL
    );
    CREATE INDEX IX_tblEmployeeMovementRequest_Employee ON dbo.tblEmployeeMovementRequest (EmployeeId, StatusId);
    CREATE INDEX IX_tblEmployeeMovementRequest_Status   ON dbo.tblEmployeeMovementRequest (StatusId, CreatedOn);
    PRINT 'Created tblEmployeeMovementRequest.';
END

IF OBJECT_ID('dbo.tblEmployeeMovementStep', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.tblEmployeeMovementStep
    (
        Id             bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblEmployeeMovementStep PRIMARY KEY,
        RequestId      bigint         NOT NULL CONSTRAINT FK_tblEmployeeMovementStep_Request
                                      REFERENCES dbo.tblEmployeeMovementRequest (Id),
        StepNo         int            NOT NULL,
        StepCode       varchar(30)    NOT NULL,
        StepName       nvarchar(150)  NOT NULL,
        ApproverType   varchar(20)    NOT NULL,
        ApproverRole   nvarchar(100)  NULL,
        ApproverEcode  varchar(100)   NULL,
        StatusId       int            NOT NULL CONSTRAINT DF_tblEMS_Status DEFAULT 0,
        ActionBy       varchar(100)   NULL,
        ActionByName   nvarchar(150)  NULL,
        ActionOn       datetime       NULL,
        Remarks        nvarchar(1000) NULL,
        ChecklistJson  nvarchar(max)  NULL
    );
    CREATE INDEX IX_tblEmployeeMovementStep_Request ON dbo.tblEmployeeMovementStep (RequestId, StepNo);
    CREATE INDEX IX_tblEmployeeMovementStep_Pending ON dbo.tblEmployeeMovementStep (StatusId, ApproverEcode);
    PRINT 'Created tblEmployeeMovementStep.';
END
GO

-- Default approval matrix (BRD section 3; HR Head to confirm per open item 3.10).
-- Insert-only: rows already present (by StepCode) are left as they are.
DECLARE @Tag varchar(100) = 'Create_EmployeeMovement_20261013';
DECLARE @Seed TABLE (StepNo int, StepCode varchar(30), StepName nvarchar(150), ApproverType varchar(20), RoleName nvarchar(100), AppliesTo varchar(20));
INSERT INTO @Seed VALUES
 (1, 'RELEASE',  N'Release approval (Current RM / HOD)',             'CURRENT_RM', NULL,      'L,D,R,G'),
 (2, 'ACCEPT',   N'Acceptance (New RM / Receiving head)',            'NEW_RM',     NULL,      'L,D,R'),
 (3, 'HRBP',     N'HRBP validation (BGT seat / eligibility / RM)',   'ROLE',       N'HR',     'L,D,R,G'),
 (4, 'HR_HEAD',  N'Final approval (HR Head)',                        'ROLE',       N'HR-HEAD','L,D,R,G'),
 (5, 'APPLY',    N'Apply to Employee Master (HR Operations)',        'ROLE',       N'HR',     'L,D,R,G');

INSERT INTO dbo.tblEmployeeMovementStepConfig (StepNo, StepCode, StepName, ApproverType, RoleName, AppliesTo, CreatedBy)
SELECT s.StepNo, s.StepCode, s.StepName, s.ApproverType, s.RoleName, s.AppliesTo, @Tag
FROM @Seed s
WHERE NOT EXISTS (SELECT 1 FROM dbo.tblEmployeeMovementStepConfig c WHERE c.StepCode = s.StepCode);
PRINT CAST(@@ROWCOUNT AS varchar(10)) + ' step config row(s) added.';

IF NOT EXISTS (SELECT 1 FROM dbo.tblRole WHERE RoleName = N'HR-HEAD')
    PRINT 'WARNING: role HR-HEAD not found -- HR_HEAD step will only be actionable by admin roles until it exists.';

SELECT StepNo, StepCode, StepName, ApproverType, RoleName, AppliesTo, IsActive
FROM dbo.tblEmployeeMovementStepConfig ORDER BY StepNo;

GO

/* ======================= STEP 2: Alter_EmployeeMovement_ApproverEcode_20261014.sql ======================= */
PRINT '>> STEP 2: Alter_EmployeeMovement_ApproverEcode_20261014.sql';
GO
/*
    Alter_EmployeeMovement_ApproverEcode_20261014.sql

    1. Approval matrix can name a specific approver: ApproverType = 'ECODE' with
       tblEmployeeMovementStepConfig.ApproverEcode (e.g. a fixed HRBP / HR Head for testing).
    2. BGT seat check moves from the HRBP step to the HR Head step -- step names updated
       to say so (the check itself is in EmployeeMovementController).

    SAFETY
        ADD COLUMN (guarded) + UPDATE of the two StepName texts in this module's own
        config table. No DELETE / TRUNCATE / DROP.
*/
SET NOCOUNT ON;

IF COL_LENGTH('dbo.tblEmployeeMovementStepConfig', 'ApproverEcode') IS NULL
BEGIN
    ALTER TABLE dbo.tblEmployeeMovementStepConfig ADD ApproverEcode varchar(100) NULL;
    PRINT 'Added tblEmployeeMovementStepConfig.ApproverEcode.';
END
GO

UPDATE dbo.tblEmployeeMovementStepConfig
SET StepName = N'HRBP validation (eligibility / RM)'
WHERE StepCode = 'HRBP' AND StepName = N'HRBP validation (BGT seat / eligibility / RM)';

UPDATE dbo.tblEmployeeMovementStepConfig
SET StepName = N'Final approval (HR Head) - BGT seat check'
WHERE StepCode = 'HR_HEAD' AND StepName = N'Final approval (HR Head)';

SELECT StepNo, StepCode, StepName, ApproverType, RoleName, ApproverEcode, AppliesTo, IsActive
FROM dbo.tblEmployeeMovementStepConfig ORDER BY StepNo;

GO

/* ======================= STEP 3: Alter_EmployeeMovement_TransferType_20261014.sql ======================= */
PRINT '>> STEP 3: Alter_EmployeeMovement_TransferType_20261014.sql';
GO
/*
    Alter_EmployeeMovement_TransferType_20261014.sql

    Location changes in Employee Movement are PERMANENT or TEMPORARY.
      PERMANENT : Apply updates tblEmployee.LocationId (as before).
      TEMPORARY : Apply inserts an AssignLocationHistory row (EffectiveDate .. TempToDate,
                  TemporaryTransfer = 1, pre-approved) -- the same table login / geofence
                  already read for temporary postings; tblEmployee.LocationId stays the home store.

    SAFETY
        ADD COLUMN only (guarded). Existing requests are treated as PERMANENT (NULL = PERMANENT).
        No UPDATE / DELETE / TRUNCATE / DROP.
*/
SET NOCOUNT ON;

IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'LocationTransferType') IS NULL
BEGIN
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD LocationTransferType varchar(10) NULL;  -- PERMANENT | TEMPORARY
    PRINT 'Added LocationTransferType.';
END

IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'TempToDate') IS NULL
BEGIN
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD TempToDate date NULL;
    PRINT 'Added TempToDate.';
END

IF COL_LENGTH('dbo.tblEmployeeMovementRequest', 'AssignLocationHistoryId') IS NULL
BEGIN
    ALTER TABLE dbo.tblEmployeeMovementRequest ADD AssignLocationHistoryId int NULL;      -- row created by a TEMPORARY apply
    PRINT 'Added AssignLocationHistoryId.';
END
GO

SELECT name, TYPE_NAME(system_type_id) AS type, is_nullable
FROM sys.columns
WHERE object_id = OBJECT_ID('dbo.tblEmployeeMovementRequest')
  AND name IN ('LocationTransferType', 'TempToDate', 'AssignLocationHistoryId');

GO

/* ======================= STEP 4: Alter_EmployeeMovement_AutoApply_20261015.sql ======================= */
PRINT '>> STEP 4: Alter_EmployeeMovement_AutoApply_20261015.sql';
GO
/*
    Alter_EmployeeMovement_AutoApply_20261015.sql

    Employee Movement: no separate "Apply to Employee Master" approval. Once every approval is
    done the change is written to the Employee Master automatically -- at final approval when
    the effective date is today or earlier, otherwise by the nightly EmployeeMovementApplyService
    on the effective date. The APPLY step is switched off in the approval matrix (kept, not
    deleted, so it can be switched back on).

    Run after Create_EmployeeMovement_20261013.sql (+ the two 20261014 alters).
    SAFETY: UPDATE of one row in this module's own config table. No DELETE / TRUNCATE / DROP.
*/
SET NOCOUNT ON;

UPDATE dbo.tblEmployeeMovementStepConfig SET IsActive = 0 WHERE StepCode = 'APPLY' AND IsActive = 1;
PRINT CAST(@@ROWCOUNT AS varchar(10)) + ' APPLY step switched off.';

SELECT StepNo, StepCode, StepName, ApproverType, RoleName, ApproverEcode, IsActive
FROM dbo.tblEmployeeMovementStepConfig ORDER BY StepNo;

GO

/* ======================= STEP 5: Alter_EmployeeMovement_HierarchyRules_20261015.sql ======================= */
PRINT '>> STEP 5: Alter_EmployeeMovement_HierarchyRules_20261015.sql';
GO
/*
    Alter_EmployeeMovement_HierarchyRules_20261015.sql

    Employee Movement approval rules from the HR sheet (15-Oct-2026):
      - Store staff: location releasing = Cluster Manager of the current store, receiving = CM of the
        new store; designation change = Zonal Manager of the store. CM / ZM are found from the
        reporting chain in code (store account -> CLUSTER MANAGER -> ... -> Zonal Manager).
      - Head Office staff (STCode RH*): releasing / receiving = HOD of the department (new master
        tblDepartmentHOD below); designation change = the employee's reporting manager.
      - HRBP step removed (switched off). HR Head stays the final approver.

    SAFETY: CREATE TABLE (guarded) + guarded INSERT / UPDATE of this module's own config rows.
            No DELETE / TRUNCATE / DROP.
*/
SET NOCOUNT ON;

IF OBJECT_ID('dbo.tblDepartmentHOD', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.tblDepartmentHOD
    (
        Id           int IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblDepartmentHOD PRIMARY KEY,
        DepartmentId int          NOT NULL,
        HODEcode     varchar(20)  NOT NULL,
        IsActive     bit          NOT NULL CONSTRAINT DF_tblDepartmentHOD_IsActive DEFAULT 1,
        CreatedOn    datetime     NOT NULL CONSTRAINT DF_tblDepartmentHOD_CreatedOn DEFAULT GETDATE(),
        CreatedBy    varchar(100) NULL,
        UpdatedOn    datetime     NULL,
        UpdatedBy    varchar(100) NULL
    );
    -- one active HOD per department
    CREATE UNIQUE INDEX UX_tblDepartmentHOD_ActiveDept ON dbo.tblDepartmentHOD (DepartmentId) WHERE IsActive = 1;
    PRINT 'Created tblDepartmentHOD.';
END
GO

DECLARE @Tag varchar(100) = 'Alter_EmployeeMovement_HierarchyRules_20261015';

-- HRBP no longer in the flow (row kept, switched off)
UPDATE dbo.tblEmployeeMovementStepConfig SET IsActive = 0 WHERE StepCode = 'HRBP' AND IsActive = 1;
PRINT CAST(@@ROWCOUNT AS varchar(10)) + ' HRBP step switched off.';

-- RM-based release / acceptance now only for department / reporting-manager changes
UPDATE dbo.tblEmployeeMovementStepConfig SET StepNo = 1, AppliesTo = 'D,R' WHERE StepCode = 'RELEASE';
UPDATE dbo.tblEmployeeMovementStepConfig SET StepNo = 3, AppliesTo = 'D,R' WHERE StepCode = 'ACCEPT';
UPDATE dbo.tblEmployeeMovementStepConfig SET StepNo = 6 WHERE StepCode = 'HR_HEAD';

DECLARE @Seed TABLE (StepNo int, StepCode varchar(30), StepName nvarchar(150), ApproverType varchar(20), AppliesTo varchar(20));
INSERT INTO @Seed VALUES
 (2, 'LOC_RELEASE', N'Releasing location (CM of store / HOD for HO)',       'RELEASE_HEAD', 'L'),
 (4, 'LOC_RECEIVE', N'Receiving location (CM of new store / HOD for HO)',   'RECEIVE_HEAD', 'L'),
 (5, 'DESIG_HEAD',  N'Designation change (ZM for store / RM for HO)',       'DESIG_HEAD',   'G');

INSERT INTO dbo.tblEmployeeMovementStepConfig (StepNo, StepCode, StepName, ApproverType, RoleName, AppliesTo, CreatedBy)
SELECT s.StepNo, s.StepCode, s.StepName, s.ApproverType, NULL, s.AppliesTo, @Tag
FROM @Seed s
WHERE NOT EXISTS (SELECT 1 FROM dbo.tblEmployeeMovementStepConfig c WHERE c.StepCode = s.StepCode);
PRINT CAST(@@ROWCOUNT AS varchar(10)) + ' new step(s) added.';

SELECT StepNo, StepCode, StepName, ApproverType, RoleName, ApproverEcode, AppliesTo, IsActive
FROM dbo.tblEmployeeMovementStepConfig ORDER BY IsActive DESC, StepNo;

GO

/* ======================= STEP 6: Add_EmployeeMovement_Menu_20261013.sql ======================= */
PRINT '>> STEP 6: Add_EmployeeMovement_Menu_20261013.sql';
GO
/*
    Add_EmployeeMovement_Menu_20261013.sql

    Menu: "Employee Movement" -> /employees/employee-movement
    Placed in the SAME module as "Document Generate" (Employee group)
    resolved by name, so it sits under Employee in the sidebar.

    WHO GETS IT
        IT Superadmin only for now. Grant other roles (HR etc.) from the RBAC Panel --
        that change is recorded in the RBAC Change History.

    SAFETY
        INSERTs only, each guarded by IF NOT EXISTS. No UPDATE / DELETE / TRUNCATE.
        Ids resolved by name, so the same script is correct on dev and prod.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @SubName  nvarchar(100) = N'Employee Movement';            -- must equal the _nav.js item name
DECLARE @Route    nvarchar(200) = N'/employees/employee-movement'; -- must equal the routes.js path
DECLARE @RoleName nvarchar(100) = N'IT Superadmin';
DECLARE @Tag      nvarchar(100) = N'Add_EmployeeMovement_Menu_20261013';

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

GO

/* ======================= STEP 7: HR Head approver (no role grant) ======================= */
PRINT '>> STEP 7: HR Head approver = V21447';
GO
SET NOCOUNT ON;
IF NOT EXISTS (SELECT 1 FROM dbo.tblEmployee WHERE Ecode = 'V21447' AND IsActive = 1)
    RAISERROR('V21447 not found / not active -- HR Head step left as it is.', 10, 1);
ELSE
BEGIN
    UPDATE dbo.tblEmployeeMovementStepConfig SET ApproverType = 'ECODE', ApproverEcode = 'V21447'
    WHERE StepCode = 'HR_HEAD' AND ISNULL(ApproverEcode, '') <> 'V21447';
    PRINT 'HR_HEAD step -> V21447 (' + CAST(@@ROWCOUNT AS varchar(10)) + ' row).';
END
GO

/* ======================= VERIFY ======================= */
SET NOEXEC OFF;
GO
SELECT 'tables' AS chk,
       CASE WHEN OBJECT_ID('dbo.tblEmployeeMovementStepConfig') IS NOT NULL AND OBJECT_ID('dbo.tblEmployeeMovementRequest') IS NOT NULL
             AND OBJECT_ID('dbo.tblEmployeeMovementStep') IS NOT NULL AND OBJECT_ID('dbo.tblDepartmentHOD') IS NOT NULL THEN 'OK' ELSE 'MISSING' END AS result;
SELECT c.StepNo, c.StepCode, c.StepName, c.ApproverType, c.RoleName, c.ApproverEcode, c.AppliesTo, c.IsActive
FROM dbo.tblEmployeeMovementStepConfig c ORDER BY c.IsActive DESC, c.StepNo;
-- expect exactly ONE row: IT Superadmin, ticked
SELECT r.RoleName, n.Id AS NodeId, n.IsChecked, pn.IsChecked AS ModuleTicked, pr.RoutePath
FROM dbo.SubModuleMaster sm
JOIN dbo.tblPageRouteMap pr ON pr.SubModuleId = sm.Id
LEFT JOIN dbo.RBACNode n ON n.RefId = sm.Id AND n.NodeType = 'SubModule'
LEFT JOIN dbo.tblRole r ON r.RoleId = n.RoleId
LEFT JOIN dbo.RBACNode pn ON pn.Id = n.ParentNodeId
WHERE sm.SubModuleName = N'Employee Movement' AND ISNULL(sm.IsDeleted, 0) = 0;
GO

GO

/* ############################## PART 4: Add_GenerateAppointmentLetter_Menu_20261012.sql ############################## */
PRINT '### PART 4: Add_GenerateAppointmentLetter_Menu_20261012.sql';
GO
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

GO

/* ############################## FINAL CHECK ############################## */
SET NOEXEC OFF;
GO
SELECT 'Applicant List RBAC actions' AS item,
       CAST((SELECT COUNT(*) FROM dbo.ActionMaster a JOIN dbo.SubModuleMaster s ON s.Id = a.SubModuleId
             WHERE s.SubModuleName = N'Applicant List' AND ISNULL(a.IsDeleted,0) = 0
               AND a.ActionName IN (N'Export All', N'Export Current Tab', N'Download Resumes', N'Upload')) AS varchar(10)) + ' of 4' AS result
UNION ALL SELECT 'Candidate registration training columns',
       CASE WHEN COL_LENGTH('dbo.tblCandidateRegistration','TrainingState') IS NOT NULL AND COL_LENGTH('dbo.tblCandidateRegistration','TrainingCity') IS NOT NULL
             AND COL_LENGTH('dbo.tblCandidateRegistration','TrainingLocality') IS NOT NULL THEN 'OK' ELSE 'MISSING' END
UNION ALL SELECT 'Employee Movement tables',
       CASE WHEN OBJECT_ID('dbo.tblEmployeeMovementRequest') IS NOT NULL AND OBJECT_ID('dbo.tblEmployeeMovementStep') IS NOT NULL
             AND OBJECT_ID('dbo.tblEmployeeMovementStepConfig') IS NOT NULL AND OBJECT_ID('dbo.tblDepartmentHOD') IS NOT NULL THEN 'OK' ELSE 'MISSING' END;
-- page access: expect IT Superadmin only, for both new menus
SELECT sm.SubModuleName, r.RoleName, n.IsChecked
FROM dbo.SubModuleMaster sm
LEFT JOIN dbo.RBACNode n ON n.RefId = sm.Id AND n.NodeType = 'SubModule'
LEFT JOIN dbo.tblRole r ON r.RoleId = n.RoleId
WHERE sm.SubModuleName IN (N'Employee Movement', N'Generate Appointment Letter') AND ISNULL(sm.IsDeleted,0) = 0
ORDER BY sm.SubModuleName, r.RoleName;
-- Applicant List buttons: Employee must show 0
SELECT r.RoleName, SUM(CASE WHEN n.IsChecked = 1 THEN 1 ELSE 0 END) AS buttons_on
FROM dbo.RBACNode n JOIN dbo.ActionMaster a ON a.Id = n.RefId AND n.NodeType = 'Action'
JOIN dbo.SubModuleMaster s ON s.Id = a.SubModuleId AND s.SubModuleName = N'Applicant List'
JOIN dbo.tblRole r ON r.RoleId = n.RoleId
WHERE a.ActionName IN (N'Export All', N'Export Current Tab', N'Download Resumes', N'Upload')
GROUP BY r.RoleId, r.RoleName HAVING SUM(CASE WHEN n.IsChecked = 1 THEN 1 ELSE 0 END) > 0 OR r.RoleName = N'Employee'
ORDER BY r.RoleId;
GO
