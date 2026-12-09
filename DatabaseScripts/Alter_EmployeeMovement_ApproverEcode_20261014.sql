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
