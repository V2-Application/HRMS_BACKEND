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
