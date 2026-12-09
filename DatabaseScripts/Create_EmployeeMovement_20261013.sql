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
