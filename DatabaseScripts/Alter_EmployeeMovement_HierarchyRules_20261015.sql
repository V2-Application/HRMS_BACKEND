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
